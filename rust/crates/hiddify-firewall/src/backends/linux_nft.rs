//! Linux `nftables` atomic firewall backend (`table inet hiddify_firewall`).
//!
//! Hardened implementation:
//! - Uses a dedicated `table inet hiddify_firewall` applied in a single atomic transaction via
//!   `nft -f -`, isolated from UFW, firewalld, Docker, and sing-box's own `sing-box` table.
//! - Exempts `sing-box` upstream sockets marked with `SO_MARK = 0x2024` (`DefaultAutoRedirectOutputMark`)
//!   during active sessions so domain-based proxies and bootstrap DNS never deadlock without leaking
//!   unrelated `uid 0` processes.
//! - Uses extension-header-safe `meta nfproto ipv6 meta l4proto ...` matching and stateful outbound-only
//!   whitelisting for remote proxy server IPs.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::backends::{build_rule_preview, BackendApplyOutcome, FirewallBackend};
use crate::model::{
    FirewallBackendKind, FirewallConnectionPhase, FirewallError, FirewallPolicy, RuleAnchorPreview,
    RulePreview,
};
use crate::privilege::find_in_path;
use crate::validate::{
    parse_block_list, parse_bypass_list, ValidatedInterface, DEFAULT_TUN_DNS_IPS, IPV4_LAN_CIDRS,
    IPV6_LAN_CIDRS,
};

pub const NFT_TABLE_NAME: &str = "hiddify_firewall";
/// `sing-box` `DefaultAutoRedirectOutputMark` (`0x2024`) set via `SO_MARK` (`CAP_NET_ADMIN` required).
pub const SINGBOX_OUTPUT_MARK: &str = "0x00002024";

#[derive(Debug, Default, Clone)]
pub struct LinuxNftBackend;

impl LinuxNftBackend {
    pub const fn new() -> Self {
        Self
    }

    pub fn resolve_nft_bin() -> Option<PathBuf> {
        for fixed in ["/usr/sbin/nft", "/sbin/nft", "/usr/bin/nft"] {
            let p = Path::new(fixed);
            if p.is_file() {
                return Some(p.to_path_buf());
            }
        }
        find_in_path("nft")
    }

    pub fn is_nft_binary_available() -> bool {
        cfg!(target_os = "linux") && Self::resolve_nft_bin().is_some()
    }

    /// Generates the atomic `nft -f -` script and structured anchor breakdown.
    pub fn generate_ruleset(
        policy: &FirewallPolicy,
    ) -> Result<(Vec<RuleAnchorPreview>, String), FirewallError> {
        let mut combined_bypass = policy.allowed_endpoints.clone();
        combined_bypass.extend(policy.allowed_cidrs.iter().cloned());
        let bypass_cidrs = parse_bypass_list(&combined_bypass)?;
        let block_cidrs = parse_block_list(&policy.blocked_cidrs)?;

        let mut dns_inputs: Vec<String> = DEFAULT_TUN_DNS_IPS
            .iter()
            .map(|s| (*s).to_string())
            .collect();
        dns_inputs.extend(policy.allowed_dns.iter().cloned());
        let dns_cidrs = parse_bypass_list(&dns_inputs)?;

        let tun_iface =
            ValidatedInterface::parse(policy.tun_interface.as_deref().unwrap_or("tun+"))?.to_nft();
        let tun_set = if tun_iface == "HiddifyAdminBg" {
            "\"HiddifyAdminBg\"".to_string()
        } else {
            format!("{{ \"{tun_iface}\", \"HiddifyAdminBg\" }}")
        };

        let tunnel_ready = matches!(
            policy.phase,
            FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting
        );

        let bypass_v4: Vec<String> = bypass_cidrs
            .iter()
            .filter(|c| c.is_ipv4())
            .map(|c| c.format(false))
            .collect();
        let bypass_v6: Vec<String> = bypass_cidrs
            .iter()
            .filter(|c| c.is_ipv6())
            .map(|c| c.format(false))
            .collect();

        let block_v4: Vec<String> = block_cidrs
            .iter()
            .filter(|c| c.is_ipv4())
            .map(|c| c.format(false))
            .collect();
        let block_v6: Vec<String> = block_cidrs
            .iter()
            .filter(|c| c.is_ipv6())
            .map(|c| c.format(false))
            .collect();

        let dns_v4: Vec<String> = dns_cidrs
            .iter()
            .filter(|c| c.is_ipv4())
            .map(|c| c.format(true))
            .collect();
        let dns_v6: Vec<String> = dns_cidrs
            .iter()
            .filter(|c| c.is_ipv6() && !policy.block_ipv6)
            .map(|c| c.format(true))
            .collect();

        let mut anchors = Vec::new();
        let mut out_lines = Vec::new();
        let mut in_lines = Vec::new();

        // 000.allowLoopback + established/related
        out_lines.push("oifname \"lo\" accept".to_string());
        out_lines.push("ct state established,related accept".to_string());
        in_lines.push("iifname \"lo\" accept".to_string());
        in_lines.push("ct state established,related accept".to_string());
        anchors.push(RuleAnchorPreview {
            name: "000.allowLoopback".to_string(),
            description: "Permit loopback interface and established stateful replies".to_string(),
            enabled: true,
            content:
                "oifname \"lo\" accept\niifname \"lo\" accept\nct state established,related accept\n"
                    .to_string(),
        });

        // 290.allowDHCP (+ extension-header-safe IPv6 DHCPv6 & ICMPv6 NDP)
        out_lines.push("ip protocol udp udp sport 68 udp dport 67 accept".to_string());
        in_lines.push("ip protocol udp udp sport 67 udp dport 68 accept".to_string());
        if !policy.block_ipv6 {
            out_lines.push(
                "meta nfproto ipv6 meta l4proto udp udp sport 546 udp dport 547 accept".to_string(),
            );
            in_lines.push(
                "meta nfproto ipv6 meta l4proto udp udp sport 547 udp dport 546 accept".to_string(),
            );
            out_lines.push("meta nfproto ipv6 meta l4proto ipv6-icmp icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept".to_string());
            in_lines.push("meta nfproto ipv6 meta l4proto ipv6-icmp icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept".to_string());
        }
        anchors.push(RuleAnchorPreview {
            name: "290.allowDHCP".to_string(),
            description: "Allow DHCPv4/v6 and IPv6 Neighbor Discovery when IPv6 is enabled"
                .to_string(),
            enabled: true,
            content: "udp sport 68 udp dport 67 accept\n".to_string(),
        });

        // 120.blockNets
        if !block_v4.is_empty() {
            out_lines.push(format!("ip daddr {{ {} }} reject", block_v4.join(", ")));
            in_lines.push(format!("ip saddr {{ {} }} drop", block_v4.join(", ")));
        }
        if !block_v6.is_empty() {
            out_lines.push(format!("ip6 daddr {{ {} }} reject", block_v6.join(", ")));
            in_lines.push(format!("ip6 saddr {{ {} }} drop", block_v6.join(", ")));
        }
        anchors.push(RuleAnchorPreview {
            name: "120.blockNets".to_string(),
            description: "Reject explicit blocked destination CIDRs".to_string(),
            enabled: !block_cidrs.is_empty(),
            content: format!("blocked CIDRs: {}", block_cidrs.len()),
        });

        // 310.blockDNS (before 300.allowLAN so LAN router DNS 192.168.1.1:53 cannot leak)
        if policy.dns_leak_protection {
            if tunnel_ready {
                out_lines.push(format!(
                    "meta mark {SINGBOX_OUTPUT_MARK} meta l4proto {{ tcp, udp }} th dport {{ 53, 853 }} accept"
                ));
            }
            if !dns_v4.is_empty() {
                out_lines.push(format!(
                    "ip daddr {{ {} }} meta l4proto {{ tcp, udp }} th dport {{ 53, 853 }} accept",
                    dns_v4.join(", ")
                ));
            }
            if !dns_v6.is_empty() {
                out_lines.push(format!(
                    "ip6 daddr {{ {} }} meta l4proto {{ tcp, udp }} th dport {{ 53, 853 }} accept",
                    dns_v6.join(", ")
                ));
            }
            if policy.service_mode.uses_tun() && tunnel_ready {
                out_lines.push(format!(
                    "oifname {tun_set} meta l4proto {{ tcp, udp }} th dport {{ 53, 853 }} accept"
                ));
            }
            out_lines.push("meta l4proto { tcp, udp } th dport { 53, 853 } reject".to_string());
        }
        anchors.push(RuleAnchorPreview {
            name: "310.blockDNS".to_string(),
            description: "Allow tunnel/marked/whitelisted DNS and reject untunneled port 53/853"
                .to_string(),
            enabled: policy.dns_leak_protection,
            content: "meta l4proto { tcp, udp } th dport { 53, 853 } reject\n".to_string(),
        });

        // 110.allowNets (outbound-only; return traffic passes via ct state established,related)
        if !bypass_v4.is_empty() {
            out_lines.push(format!("ip daddr {{ {} }} accept", bypass_v4.join(", ")));
        }
        if !bypass_v6.is_empty() {
            out_lines.push(format!("ip6 daddr {{ {} }} accept", bypass_v6.join(", ")));
        }
        anchors.push(RuleAnchorPreview {
            name: "110.allowNets".to_string(),
            description: "Permit outbound VPN/hop endpoints and user bypass CIDRs".to_string(),
            enabled: !bypass_cidrs.is_empty(),
            content: format!("allowed CIDRs: {}", bypass_cidrs.len()),
        });

        // 200.allowVPN
        let vpn_enabled = policy.service_mode.uses_tun() && tunnel_ready;
        if vpn_enabled {
            if policy.block_ipv6 {
                out_lines.push(format!("oifname {tun_set} meta nfproto ipv4 accept"));
                in_lines.push(format!("iifname {tun_set} meta nfproto ipv4 accept"));
            } else {
                out_lines.push(format!("oifname {tun_set} accept"));
                in_lines.push(format!("iifname {tun_set} accept"));
            }
        }
        anchors.push(RuleAnchorPreview {
            name: "200.allowVPN".to_string(),
            description: format!("Permit tunnel traffic on {tun_set}"),
            enabled: vpn_enabled,
            content: if vpn_enabled {
                format!("oifname {tun_set} accept\n")
            } else {
                String::new()
            },
        });

        // 400.allowCore (`sing-box` `SO_MARK = 0x2024` sockets in TUN & Proxy modes; zero `skuid 0` leak)
        if tunnel_ready {
            if policy.block_ipv6 {
                out_lines.push(format!(
                    "meta mark {SINGBOX_OUTPUT_MARK} meta nfproto ipv4 accept"
                ));
            } else {
                out_lines.push(format!("meta mark {SINGBOX_OUTPUT_MARK} accept"));
            }
        }
        anchors.push(RuleAnchorPreview {
            name: "400.allowCore".to_string(),
            description: format!("Exempt sing-box marked ({SINGBOX_OUTPUT_MARK}) upstream sockets"),
            enabled: tunnel_ready,
            content: if tunnel_ready {
                format!("meta mark {SINGBOX_OUTPUT_MARK} accept\n")
            } else {
                String::new()
            },
        });

        // 250.blockIPv6
        if policy.block_ipv6 {
            out_lines.push("meta nfproto ipv6 reject".to_string());
            in_lines.push("meta nfproto ipv6 drop".to_string());
        }
        anchors.push(RuleAnchorPreview {
            name: "250.blockIPv6".to_string(),
            description: "Reject untunneled IPv6 packets to prevent dual-stack leaks".to_string(),
            enabled: policy.block_ipv6,
            content: if policy.block_ipv6 {
                "meta nfproto ipv6 reject\n".to_string()
            } else {
                String::new()
            },
        });

        // 300.allowLAN (outbound LAN + multicast/broadcast discovery inbound; never punch holes for unicast inbound)
        if policy.allow_lan {
            let v4_lan = IPV4_LAN_CIDRS.join(", ");
            out_lines.push(format!("ip daddr {{ {v4_lan} }} accept"));
            in_lines.push(
                "ip saddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } ip daddr { 224.0.0.0/4, 255.255.255.255/32 } ip protocol udp accept".to_string(),
            );
            if !policy.block_ipv6 {
                let v6_lan = IPV6_LAN_CIDRS.join(", ");
                out_lines.push(format!("ip6 daddr {{ {v6_lan} }} accept"));
                in_lines.push(
                    "ip6 saddr { fe80::/10, fc00::/7 } ip6 daddr ff00::/8 meta l4proto udp accept"
                        .to_string(),
                );
            }
        }
        anchors.push(RuleAnchorPreview {
            name: "300.allowLAN".to_string(),
            description: "Allow stateful outbound LAN access and multicast LAN discovery"
                .to_string(),
            enabled: policy.allow_lan,
            content: if policy.allow_lan {
                format!("ip daddr {{ {} }} accept\n", IPV4_LAN_CIDRS.join(", "))
            } else {
                String::new()
            },
        });

        // 100.blockAll
        out_lines.push("reject".to_string());
        in_lines.push("drop".to_string());
        anchors.push(RuleAnchorPreview {
            name: "100.blockAll".to_string(),
            description: "Default reject outbound and drop unsolicited inbound packets".to_string(),
            enabled: true,
            content: "reject\ndrop\n".to_string(),
        });

        let mut script = String::with_capacity(2048);
        script.push_str(&format!("table inet {NFT_TABLE_NAME}\n"));
        script.push_str(&format!("delete table inet {NFT_TABLE_NAME}\n"));
        script.push_str(&format!("table inet {NFT_TABLE_NAME} {{\n"));
        script.push_str("    chain output {\n");
        script.push_str("        type filter hook output priority -10; policy accept;\n");
        for l in &out_lines {
            script.push_str(&format!("        {l}\n"));
        }
        script.push_str("    }\n");
        script.push_str("    chain input {\n");
        script.push_str("        type filter hook input priority -10; policy accept;\n");
        for l in &in_lines {
            script.push_str(&format!("        {l}\n"));
        }
        script.push_str("    }\n");
        script.push_str("}\n");

        Ok((anchors, script))
    }

    fn run_nft(args: &[&str], stdin_script: Option<&str>) -> Result<String, FirewallError> {
        let nft_bin = Self::resolve_nft_bin().ok_or_else(|| FirewallError::BackendFailure {
            backend: "linux_nftables".to_string(),
            message: "nft binary not found".to_string(),
        })?;
        let mut cmd = Command::new(&nft_bin);
        cmd.args(args);
        if stdin_script.is_some() {
            cmd.stdin(Stdio::piped());
        } else {
            cmd.stdin(Stdio::null());
        }
        cmd.stdout(Stdio::piped()).stderr(Stdio::piped());

        let mut child = cmd.spawn().map_err(|e| FirewallError::BackendFailure {
            backend: "linux_nftables".to_string(),
            message: format!("failed to spawn {}: {e}", nft_bin.display()),
        })?;

        if let Some(script) = stdin_script {
            if let Some(mut stdin) = child.stdin.take() {
                stdin
                    .write_all(script.as_bytes())
                    .map_err(|e| FirewallError::BackendFailure {
                        backend: "linux_nftables".to_string(),
                        message: format!("failed writing nft ruleset: {e}"),
                    })?;
            }
        }

        let output = child
            .wait_with_output()
            .map_err(|e| FirewallError::BackendFailure {
                backend: "linux_nftables".to_string(),
                message: format!("failed waiting on nft: {e}"),
            })?;
        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
            return Err(FirewallError::BackendFailure {
                backend: "linux_nftables".to_string(),
                message: stderr,
            });
        }
        Ok(String::from_utf8_lossy(&output.stdout).to_string())
    }
}

impl FirewallBackend for LinuxNftBackend {
    fn kind(&self) -> FirewallBackendKind {
        FirewallBackendKind::LinuxNftables
    }

    fn is_supported(&self) -> bool {
        Self::is_nft_binary_available()
    }

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError> {
        let (anchors, script) = Self::generate_ruleset(policy)?;
        Ok(build_rule_preview(
            FirewallBackendKind::LinuxNftables,
            policy,
            anchors,
            script,
        ))
    }

    fn is_installed(&self, _working_dir: &Path) -> bool {
        if !self.is_supported() {
            return false;
        }
        Self::run_nft(&["list", "table", "inet", NFT_TABLE_NAME], None).is_ok()
    }

    fn apply(
        &self,
        policy: &FirewallPolicy,
        _working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        let (_, script) = Self::generate_ruleset(policy)?;
        Self::run_nft(&["-f", "-"], Some(&script))?;
        let rule_count = script
            .lines()
            .filter(|l| {
                let t = l.trim();
                !t.is_empty()
                    && !t.starts_with("table ")
                    && !t.starts_with("delete ")
                    && !t.starts_with("chain ")
                    && !t.starts_with("type ")
                    && t != "}"
            })
            .count();
        Ok(BackendApplyOutcome {
            active_rule_count: rule_count,
            pf_token: None,
            wfp_filter_ids: Vec::new(),
        })
    }

    fn remove(&self, _working_dir: &Path) -> Result<(), FirewallError> {
        if !self.is_supported() {
            return Ok(());
        }
        match Self::run_nft(&["delete", "table", "inet", NFT_TABLE_NAME], None) {
            Ok(_) => Ok(()),
            Err(FirewallError::BackendFailure { message, .. })
                if message.contains("No such file or directory")
                    || message.contains("does not exist") =>
            {
                Ok(())
            }
            Err(other) => Err(other),
        }
    }
}
