//! macOS Packet Filter (`pfctl`) anchor-based firewall backend (`anchor "hiddify"`).
//!
//! Hardened implementation:
//! - Registers `anchor "hiddify"` (WITHOUT `/*`, avoiding XNU PF's alphabetical sub-anchor override!)
//!   and loads a single flat ordered ruleset in one atomic `pfctl -q -a hiddify -f -` transaction.
//! - Preserves macOS `scrub-anchor "com.apple/*"` and repairs XNU `pfctl -sr`'s `/*` wildcard
//!   truncation bug (`scrub-anchor "/*"` / `anchor "/*"` -> `"com.apple/*"`).
//! - Expands wildcard `utun+` to `{ utun0, ..., utun31 }` because Darwin/XNU lacks OpenBSD `ifgroup`.
//! - Uses `flags any keep state` on outbound rules so pre-existing TCP streams are not RST-killed
//!   and return packets pass statefully without exposing unsolicited inbound ports to remote peers.

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::net::IpAddr;
use std::path::Path;
use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};

use crate::backends::{build_rule_preview, BackendApplyOutcome, FirewallBackend};
use crate::model::{
    FirewallBackendKind, FirewallConnectionPhase, FirewallError, FirewallPolicy, RuleAnchorPreview,
    RulePreview,
};
use crate::state::{atomic_write_private_file, macos_dns_backup_path, pf_token_file_path};
use crate::validate::{
    parse_block_list, parse_bypass_list, ValidatedInterface, DEFAULT_TUN_DNS_IPS, IPV4_LAN_CIDRS,
    IPV6_LAN_CIDRS,
};

pub const PF_ROOT_ANCHOR: &str = "hiddify";
const PFCTL_BIN: &str = "/sbin/pfctl";
const SCUTIL_BIN: &str = "/usr/sbin/scutil";
const NETWORKSETUP_BIN: &str = "/usr/sbin/networksetup";
const DSCACHEUTIL_BIN: &str = "/usr/bin/dscacheutil";
const KILLALL_BIN: &str = "/usr/bin/killall";
const PRIMARY_TUN_DNS_IP: &str = "172.19.0.2";

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct MacosDnsBackup {
    #[serde(default)]
    services: BTreeMap<String, Vec<String>>,
}

#[derive(Debug, Default, Clone)]
pub struct MacosPfBackend;

impl MacosPfBackend {
    pub const fn new() -> Self {
        Self
    }

    /// Builds ordered PF rule sections for `policy`.
    pub fn generate_anchors(
        policy: &FirewallPolicy,
    ) -> Result<Vec<RuleAnchorPreview>, FirewallError> {
        let endpoint_cidrs = parse_bypass_list(&policy.allowed_endpoints)?;
        let user_bypass_cidrs = parse_bypass_list(&policy.allowed_cidrs)?;
        let block_cidrs = parse_block_list(&policy.blocked_cidrs)?;

        let mut dns_inputs: Vec<String> = DEFAULT_TUN_DNS_IPS
            .iter()
            .map(|s| (*s).to_string())
            .collect();
        dns_inputs.extend(policy.allowed_dns.iter().cloned());
        let dns_cidrs = parse_bypass_list(&dns_inputs)?;

        let tun_iface =
            ValidatedInterface::parse(policy.tun_interface.as_deref().unwrap_or("utun+"))?.to_pf();

        let tunnel_ready = matches!(
            policy.phase,
            FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting
        );

        let mut anchors = Vec::with_capacity(10);

        // 1. 000.allowLoopback
        anchors.push(RuleAnchorPreview {
            name: "000.allowLoopback".to_string(),
            description: "Always permit loopback (lo0) IPC & local sockets".to_string(),
            enabled: true,
            content: "pass quick on lo0 all flags any no state\n".to_string(),
        });

        // 2. 290.allowDHCP (+ DHCPv6 & ICMPv6 NDP when IPv6 is permitted)
        let mut dhcp_rules = String::from(
            "pass out quick inet proto udp from any port 68 to any port 67 no state\n\
             pass in quick inet proto udp from any port 67 to any port 68 no state\n",
        );
        if !policy.block_ipv6 {
            dhcp_rules.push_str(
                "pass out quick inet6 proto udp from fe80::/10 port 546 to ff02::1:2 port 547 no state\n\
                 pass in quick inet6 proto udp from fe80::/10 port 547 to fe80::/10 port 546 no state\n\
                 pass out quick inet6 proto ipv6-icmp all icmp6-type { 133, 134, 135, 136 } keep state\n\
                 pass in quick inet6 proto ipv6-icmp all icmp6-type { 133, 134, 135, 136 } keep state\n",
            );
        }
        anchors.push(RuleAnchorPreview {
            name: "290.allowDHCP".to_string(),
            description: "Allow DHCPv4 (and DHCPv6 + ICMPv6 NDP when IPv6 is permitted)".to_string(),
            enabled: true,
            content: dhcp_rules,
        });

        // 3. 120.blockNets
        let block_nets_content = if block_cidrs.is_empty() {
            String::new()
        } else {
            let entries: Vec<String> = block_cidrs.iter().map(|c| c.format(true)).collect();
            format!(
                "table <blockNets> persist {{ {} }}\n\
                 block return out quick to <blockNets>\n\
                 block drop in quick from <blockNets>\n",
                entries.join(", ")
            )
        };
        anchors.push(RuleAnchorPreview {
            name: "120.blockNets".to_string(),
            description: "Reject explicit blocked destination networks".to_string(),
            enabled: !block_cidrs.is_empty(),
            content: block_nets_content,
        });

        // 4. 400.allowCore (MUST precede 310.blockDNS so privileged `root` tunnel daemon sockets
        // can resolve upstream DNS, DoH/DoT, WARP/Psiphon, and node endpoints over physical NICs
        // while non-root desktop applications remain strictly confined to `utun`)
        let core_exempt_active = policy.service_mode.uses_tun() && tunnel_ready;
        let core_content = if core_exempt_active {
            let mut buf =
                String::from("pass out quick inet proto { tcp, udp } all user root flags any keep state\n");
            if !policy.block_ipv6 {
                buf.push_str(
                    "pass out quick inet6 proto { tcp, udp } all user root flags any keep state\n",
                );
            }
            if let Some(port) = policy.local_proxy_port {
                buf.push_str(&format!(
                    "pass quick on lo0 proto {{ tcp, udp }} to 127.0.0.1 port {port} flags any no state\n"
                ));
            }
            buf
        } else {
            String::new()
        };
        anchors.push(RuleAnchorPreview {
            name: "400.allowCore".to_string(),
            description: "Exempt privileged root tunnel service sockets before DNS leak block"
                .to_string(),
            enabled: core_exempt_active,
            content: core_content,
        });

        // 5. 310.blockDNS (precedes 300.allowLAN so LAN router DNS 192.168.x.1:53 cannot leak)
        let dns_content = if policy.dns_leak_protection {
            let mut buf = String::new();
            let filtered_dns: Vec<String> = dns_cidrs
                .iter()
                .filter(|c| !policy.block_ipv6 || c.is_ipv4())
                .map(|c| c.format(true))
                .collect();
            if !filtered_dns.is_empty() {
                buf.push_str(&format!(
                    "table <allowedDns> persist {{ {} }}\n\
                     pass out quick proto {{ tcp, udp }} to <allowedDns> port {{ 53, 853 }} flags any keep state\n",
                    filtered_dns.join(", ")
                ));
            }
            if policy.service_mode.uses_tun() && tunnel_ready {
                buf.push_str(&format!(
                    "pass out quick on {tun_iface} inet proto {{ tcp, udp }} to any port {{ 53, 853 }} flags any keep state\n"
                ));
                if !policy.block_ipv6 {
                    buf.push_str(&format!(
                        "pass out quick on {tun_iface} inet6 proto {{ tcp, udp }} to any port {{ 53, 853 }} flags any keep state\n"
                    ));
                }
            }
            buf.push_str("block return out quick proto { tcp, udp } to any port { 53, 853 }\n");
            buf
        } else {
            String::new()
        };
        anchors.push(RuleAnchorPreview {
            name: "310.blockDNS".to_string(),
            description:
                "Allow tunnel/whitelisted DNS and block untunneled DNS/DoT (ports 53 & 853)"
                    .to_string(),
            enabled: policy.dns_leak_protection,
            content: dns_content,
        });

        // 6. 110.allowNets (stateful outbound-only so remote proxy servers cannot dial local ports)
        let mut combined_allow = endpoint_cidrs;
        for c in user_bypass_cidrs {
            if !combined_allow.contains(&c) {
                combined_allow.push(c);
            }
        }
        let allow_nets_content = if combined_allow.is_empty() {
            String::new()
        } else {
            let entries: Vec<String> = combined_allow.iter().map(|c| c.format(false)).collect();
            format!(
                "table <allowNets> persist {{ {} }}\n\
                 pass out quick to <allowNets> flags any keep state\n",
                entries.join(", ")
            )
        };
        anchors.push(RuleAnchorPreview {
            name: "110.allowNets".to_string(),
            description: "Permit outbound VPN/hop endpoints and user bypass CIDRs statefully"
                .to_string(),
            enabled: !combined_allow.is_empty(),
            content: allow_nets_content,
        });

        // 7. 200.allowVPN
        let vpn_enabled = policy.service_mode.uses_tun() && tunnel_ready;
        let vpn_content = if vpn_enabled {
            if policy.block_ipv6 {
                format!("pass quick on {tun_iface} inet all flags any no state\n")
            } else {
                format!("pass quick on {tun_iface} all flags any no state\n")
            }
        } else {
            String::new()
        };
        anchors.push(RuleAnchorPreview {
            name: "200.allowVPN".to_string(),
            description: format!("Permit tunnel traffic over '{tun_iface}'"),
            enabled: vpn_enabled,
            content: vpn_content,
        });

        // 8. 250.blockIPv6
        let ipv6_content = if policy.block_ipv6 {
            "block return out quick inet6 all\nblock drop in quick inet6 all\n".to_string()
        } else {
            String::new()
        };
        anchors.push(RuleAnchorPreview {
            name: "250.blockIPv6".to_string(),
            description: "Block untunneled IPv6 traffic to prevent dual-stack IPv6 leaks"
                .to_string(),
            enabled: policy.block_ipv6,
            content: ipv6_content,
        });

        // 9. 300.allowLAN (stateful outbound + multicast/broadcast discovery inbound)
        let lan_content = if policy.allow_lan {
            let mut nets: Vec<&str> = IPV4_LAN_CIDRS.to_vec();
            if !policy.block_ipv6 {
                nets.extend_from_slice(IPV6_LAN_CIDRS);
            }
            let mut buf = format!(
                "table <lanNets> persist {{ {} }}\n\
                 pass out quick to <lanNets> flags any keep state\n\
                 pass in quick inet proto udp from <lanNets> to {{ 224.0.0.0/4, 255.255.255.255/32 }} no state\n",
                nets.join(", ")
            );
            if !policy.block_ipv6 {
                buf.push_str(
                    "pass in quick inet6 proto udp from <lanNets> to ff00::/8 no state\n",
                );
            }
            buf
        } else {
            String::new()
        };
        anchors.push(RuleAnchorPreview {
            name: "300.allowLAN".to_string(),
            description: "Allow stateful outbound LAN access and multicast/Bonjour discovery"
                .to_string(),
            enabled: policy.allow_lan,
            content: lan_content,
        });

        // 10. 100.blockAll (default deny at tail of `quick` chain)
        anchors.push(RuleAnchorPreview {
            name: "100.blockAll".to_string(),
            description: "Default deny all remaining untunneled outbound and inbound traffic"
                .to_string(),
            enabled: true,
            content: "block return out quick all\nblock drop in quick all\n".to_string(),
        });

        Ok(anchors)
    }

    /// Concatenates enabled rule sections in exact deterministic priority order for atomic loading
    /// into `anchor "hiddify"`.
    pub fn render_flat_ruleset(anchors: &[RuleAnchorPreview]) -> String {
        let mut out = String::with_capacity(1536);
        for a in anchors {
            if a.enabled && !a.content.trim().is_empty() {
                out.push_str(&format!("# --- {} ---\n{}", a.name, a.content));
            }
        }
        out
    }

    /// Normalizes `pfctl -sr` output to:
    /// 1. Preserve `scrub` / `scrub-anchor` rules BEFORE filter/anchor rules (required by PF grammar).
    /// 2. Repair XNU's `pfctl -sr` truncation bug (`scrub-anchor "/*"` -> `scrub-anchor "com.apple/*"`
    ///    and `anchor "/*"` -> `anchor "com.apple/*"`).
    /// 3. Append `anchor "hiddify"` (without `/*`) when `present == true`, or strip it when `false`.
    pub fn normalize_root_sr_output(sr_out: &str, present: bool) -> String {
        let anchor_needle = format!("anchor \"{PF_ROOT_ANCHOR}");
        let mut scrub_lines = Vec::new();
        let mut filter_lines = Vec::new();

        for raw_line in sr_out.lines() {
            let trimmed = raw_line.trim();
            if trimmed.is_empty() || trimmed.contains(&anchor_needle) {
                continue;
            }
            if trimmed.starts_with("scrub") {
                let fixed = if trimmed.starts_with("scrub-anchor \"/*\"") {
                    trimmed.replacen("\"/*\"", "\"com.apple/*\"", 1)
                } else {
                    trimmed.to_string()
                };
                if !scrub_lines.contains(&fixed) {
                    scrub_lines.push(fixed);
                }
            } else {
                let fixed = if trimmed == "anchor \"/*\"" || trimmed.starts_with("anchor \"/*\" ") {
                    trimmed.replacen("\"/*\"", "\"com.apple/*\"", 1)
                } else {
                    trimmed.to_string()
                };
                filter_lines.push(fixed);
            }
        }

        if present {
            filter_lines.push(format!("anchor \"{PF_ROOT_ANCHOR}\""));
        }

        let mut all = scrub_lines;
        all.extend(filter_lines);
        let mut payload = all.join("\n");
        if !payload.is_empty() {
            payload.push('\n');
        }
        payload
    }

    fn run_pfctl(args: &[&str], stdin_data: Option<&str>) -> Result<(String, String), FirewallError> {
        let mut cmd = Command::new(PFCTL_BIN);
        cmd.args(args);
        if stdin_data.is_some() {
            cmd.stdin(Stdio::piped());
        } else {
            cmd.stdin(Stdio::null());
        }
        cmd.stdout(Stdio::piped()).stderr(Stdio::piped());

        let mut child = cmd.spawn().map_err(|e| FirewallError::BackendFailure {
            backend: "macos_pf".to_string(),
            message: format!("failed to spawn {PFCTL_BIN}: {e}"),
        })?;

        if let Some(input) = stdin_data {
            if let Some(mut stdin) = child.stdin.take() {
                stdin
                    .write_all(input.as_bytes())
                    .map_err(|e| FirewallError::BackendFailure {
                        backend: "macos_pf".to_string(),
                        message: format!("failed to write rules to pfctl stdin: {e}"),
                    })?;
            }
        }

        let output = child
            .wait_with_output()
            .map_err(|e| FirewallError::BackendFailure {
                backend: "macos_pf".to_string(),
                message: format!("failed waiting on pfctl: {e}"),
            })?;

        let stdout = String::from_utf8_lossy(&output.stdout).to_string();
        let stderr = String::from_utf8_lossy(&output.stderr).to_string();
        if !output.status.success() {
            return Err(FirewallError::BackendFailure {
                backend: "macos_pf".to_string(),
                message: format!(
                    "pfctl {:?} exited with {:?}: {}",
                    args,
                    output.status.code(),
                    stderr.trim()
                ),
            });
        }
        Ok((stdout, stderr))
    }

    fn ensure_root_anchor_registered(present: bool) -> Result<(), FirewallError> {
        let (sr_out, _) = Self::run_pfctl(&["-sr"], None)?;
        let payload = Self::normalize_root_sr_output(&sr_out, present);
        if !payload.is_empty() {
            let _ = Self::run_pfctl(&["-q", "-R", "-f", "-"], Some(&payload))?;
        }
        Ok(())
    }

    fn token_exists_in_references(refs_text: &str, tok: &str) -> bool {
        refs_text
            .lines()
            .any(|line| line.split_whitespace().any(|word| word == tok))
    }

    fn acquire_pf_token(working_dir: &Path) -> Result<Option<String>, FirewallError> {
        let token_file = pf_token_file_path(working_dir);
        if let Ok(existing) = fs::read_to_string(&token_file) {
            let tok = existing.trim().to_string();
            if !tok.is_empty() && tok.bytes().all(|b| b.is_ascii_digit()) {
                if let Ok((refs_out, refs_err)) = Self::run_pfctl(&["-s", "References"], None) {
                    let combined = format!("{refs_out}\n{refs_err}");
                    if Self::token_exists_in_references(&combined, &tok) {
                        return Ok(Some(tok));
                    }
                }
            }
        }

        // `pfctl -E` (without `-q`) prints `Token : <number>` to stderr and exits 0 even if PF is enabled
        let (stdout, stderr) = Self::run_pfctl(&["-E"], None)?;
        let combined = format!("{stdout}\n{stderr}");
        for line in combined.lines() {
            if let Some(rest) = line.trim().strip_prefix("Token :") {
                let token = rest.trim().to_string();
                if !token.is_empty() && token.bytes().all(|b| b.is_ascii_digit()) {
                    let _ = atomic_write_private_file(working_dir, &token_file, token.as_bytes());
                    return Ok(Some(token));
                }
            }
        }
        Ok(None)
    }

    fn release_pf_token(working_dir: &Path) {
        let token_file = pf_token_file_path(working_dir);
        if let Ok(raw) = fs::read_to_string(&token_file) {
            let tok = raw.trim();
            if !tok.is_empty() && tok.bytes().all(|b| b.is_ascii_digit()) {
                let _ = Self::run_pfctl(&["-q", "-X", tok], None);
            }
            let _ = fs::remove_file(&token_file);
        }
    }
}

impl FirewallBackend for MacosPfBackend {
    fn kind(&self) -> FirewallBackendKind {
        FirewallBackendKind::MacosPf
    }

    fn is_supported(&self) -> bool {
        cfg!(target_os = "macos") && Path::new(PFCTL_BIN).exists()
    }

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError> {
        let anchors = Self::generate_anchors(policy)?;
        let mut full = format!("# Root anchor: anchor \"{PF_ROOT_ANCHOR}\"\n");
        full.push_str(&Self::render_flat_ruleset(&anchors));
        Ok(build_rule_preview(
            FirewallBackendKind::MacosPf,
            policy,
            anchors,
            full,
        ))
    }

    fn is_installed(&self, _working_dir: &Path) -> bool {
        if !cfg!(target_os = "macos") || !Path::new(PFCTL_BIN).exists() {
            return false;
        }
        let Ok((info_out, info_err)) = Self::run_pfctl(&["-s", "info"], None) else {
            return false;
        };
        if !format!("{info_out}\n{info_err}").contains("Status: Enabled") {
            return false;
        }
        let Ok((root_sr, _)) = Self::run_pfctl(&["-sr"], None) else {
            return false;
        };
        if !root_sr.contains(&format!("anchor \"{PF_ROOT_ANCHOR}")) {
            return false;
        }
        let Ok((rules, _)) = Self::run_pfctl(&["-q", "-a", PF_ROOT_ANCHOR, "-sr"], None) else {
            return false;
        };
        !rules.trim().is_empty()
    }

    fn apply(
        &self,
        policy: &FirewallPolicy,
        working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        if !self.is_supported() {
            return Err(FirewallError::BackendFailure {
                backend: "macos_pf".to_string(),
                message: "pfctl is only available on macOS".to_string(),
            });
        }

        let anchors = Self::generate_anchors(policy)?;
        let flat_ruleset = Self::render_flat_ruleset(&anchors);

        // Load flat ruleset atomically into `hiddify` anchor first, then ensure root registration & PF enabled
        Self::run_pfctl(&["-q", "-a", PF_ROOT_ANCHOR, "-f", "-"], Some(&flat_ruleset))?;
        Self::ensure_root_anchor_registered(true)?;
        let pf_token = Self::acquire_pf_token(working_dir)?;

        // When `310.blockDNS` blocks LAN/physical-NIC DNS (e.g. `192.168.0.1` on `en0`) during an
        // active TUN session, redirect macOS primary service DNS into the TUN resolver (`172.19.0.2`)
        // so `mDNSResponder` routes DNS through the tunnel instead of deadlocking.
        let tunnel_ready = matches!(
            policy.phase,
            FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting
        );
        if policy.dns_leak_protection && policy.service_mode.uses_tun() && tunnel_ready {
            Self::ensure_macos_tun_dns(working_dir);
        } else {
            Self::restore_macos_dns(working_dir, !tunnel_ready);
        }

        let active_count = flat_ruleset
            .lines()
            .filter(|l| {
                let t = l.trim();
                !t.is_empty() && !t.starts_with('#')
            })
            .count();

        Ok(BackendApplyOutcome {
            active_rule_count: active_count,
            pf_token,
            wfp_filter_ids: Vec::new(),
        })
    }

    fn remove(&self, working_dir: &Path) -> Result<(), FirewallError> {
        if !self.is_supported() {
            return Ok(());
        }
        Self::run_pfctl(&["-q", "-a", PF_ROOT_ANCHOR, "-F", "all"], None)?;
        Self::ensure_root_anchor_registered(false)?;
        Self::release_pf_token(working_dir);
        Self::restore_macos_dns(working_dir, true);
        Ok(())
    }
}

impl MacosPfBackend {
    pub(crate) fn is_synthetic_tun_dns(ip: &str) -> bool {
        matches!(
            ip.trim(),
            "172.19.0.2" | "172.18.0.2" | "fdfe:dcba:9876::2"
        )
    }

    pub(crate) fn parse_scutil_primary_interface(output: &str) -> Option<String> {
        for line in output.lines() {
            let trimmed = line.trim();
            if let Some(rest) = trimmed.strip_prefix("PrimaryInterface") {
                if let Some((_, val)) = rest.split_once(':') {
                    let iface = val.trim();
                    if !iface.is_empty() {
                        return Some(iface.to_string());
                    }
                }
            }
        }
        None
    }

    pub(crate) fn parse_networkserviceorder(output: &str) -> Vec<(String, String)> {
        let mut out = Vec::new();
        let mut pending_service: Option<String> = None;
        for raw in output.lines() {
            let line = raw.trim();
            if line.is_empty() {
                continue;
            }
            if let Some(rest) = line.strip_prefix('(') {
                if let Some((prefix, tail)) = rest.split_once(')') {
                    let prefix = prefix.trim();
                    if !prefix.is_empty() && prefix.chars().all(|c| c.is_ascii_digit()) {
                        let svc = tail.trim();
                        if !svc.is_empty() && !svc.starts_with('*') {
                            pending_service = Some(svc.to_string());
                        } else {
                            pending_service = None;
                        }
                        continue;
                    }
                }
            }
            if let Some(svc) = pending_service.take() {
                if let Some(idx) = line.find("Device:") {
                    let dev = line[idx + "Device:".len()..]
                        .trim()
                        .trim_end_matches(')')
                        .trim();
                    if !dev.is_empty() {
                        out.push((svc, dev.to_string()));
                    }
                }
            }
        }
        out
    }

    pub(crate) fn parse_getdnsservers(output: &str) -> Vec<String> {
        let mut servers = Vec::new();
        for raw in output.lines() {
            let line = raw.trim();
            if line.is_empty() || line.contains("There aren't any DNS Servers") {
                continue;
            }
            if line.parse::<IpAddr>().is_ok() {
                servers.push(line.to_string());
            }
        }
        servers
    }

    fn list_physical_services() -> Vec<(String, String)> {
        let Ok(out) = Command::new(NETWORKSETUP_BIN)
            .arg("-listnetworkserviceorder")
            .output()
        else {
            return Vec::new();
        };
        if !out.status.success() {
            return Vec::new();
        }
        Self::parse_networkserviceorder(&String::from_utf8_lossy(&out.stdout))
    }

    fn detect_primary_macos_service() -> Option<String> {
        let mut child = Command::new(SCUTIL_BIN)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .ok()?;
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(b"show State:/Network/Global/IPv4\n");
        }
        let sc_out = child.wait_with_output().ok()?;
        let primary_iface =
            Self::parse_scutil_primary_interface(&String::from_utf8_lossy(&sc_out.stdout))?;
        Self::list_physical_services()
            .into_iter()
            .find(|(_, dev)| dev == &primary_iface)
            .map(|(svc, _)| svc)
    }

    fn read_service_dns(service: &str) -> Option<Vec<String>> {
        let out = Command::new(NETWORKSETUP_BIN)
            .args(["-getdnsservers", service])
            .output()
            .ok()?;
        if !out.status.success() {
            return None;
        }
        Some(Self::parse_getdnsservers(&String::from_utf8_lossy(
            &out.stdout,
        )))
    }

    fn write_service_dns(service: &str, servers: &[String]) -> bool {
        let mut cmd = Command::new(NETWORKSETUP_BIN);
        cmd.args(["-setdnsservers", service]);
        if servers.is_empty() {
            cmd.arg("Empty");
        } else {
            for ip in servers {
                cmd.arg(ip);
            }
        }
        cmd.status().map(|s| s.success()).unwrap_or(false)
    }

    fn flush_macos_dns_cache() {
        let _ = Command::new(DSCACHEUTIL_BIN).arg("-flushcache").status();
        let _ = Command::new(KILLALL_BIN)
            .args(["-HUP", "mDNSResponder"])
            .status();
    }

    fn ensure_macos_tun_dns(working_dir: &Path) {
        if !cfg!(target_os = "macos")
            || !Path::new(SCUTIL_BIN).exists()
            || !Path::new(NETWORKSETUP_BIN).exists()
        {
            return;
        }
        let Some(service) = Self::detect_primary_macos_service() else {
            return;
        };
        let Some(current) = Self::read_service_dns(&service) else {
            return;
        };
        // Already pointed at a synthetic TUN DNS resolver (e.g. managed by `darwin.rs` or prior apply).
        if !current.is_empty() && current.iter().all(|ip| Self::is_synthetic_tun_dns(ip)) {
            return;
        }

        let backup_path = macos_dns_backup_path(working_dir);
        let mut backup: MacosDnsBackup = fs::read_to_string(&backup_path)
            .ok()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default();

        if !backup.services.contains_key(&service) {
            let orig: Vec<String> = current
                .into_iter()
                .filter(|ip| !Self::is_synthetic_tun_dns(ip))
                .collect();
            backup.services.insert(service.clone(), orig);
            if let Ok(bytes) = serde_json::to_vec_pretty(&backup) {
                let _ = atomic_write_private_file(working_dir, &backup_path, &bytes);
            }
        }

        if Self::write_service_dns(&service, &[PRIMARY_TUN_DNS_IP.to_string()]) {
            Self::flush_macos_dns_cache();
        }
    }

    fn restore_macos_dns(working_dir: &Path, sweep_orphaned_tun_dns: bool) {
        if !cfg!(target_os = "macos") || !Path::new(NETWORKSETUP_BIN).exists() {
            return;
        }
        let backup_path = macos_dns_backup_path(working_dir);
        let mut changed = false;

        if let Ok(raw) = fs::read_to_string(&backup_path) {
            if let Ok(backup) = serde_json::from_str::<MacosDnsBackup>(&raw) {
                for (service, orig) in &backup.services {
                    if Self::write_service_dns(service, orig) {
                        changed = true;
                    }
                }
            }
            let _ = fs::remove_file(&backup_path);
        }

        if sweep_orphaned_tun_dns {
            for (service, _) in Self::list_physical_services() {
                if let Some(current) = Self::read_service_dns(&service) {
                    if !current.is_empty()
                        && current.iter().all(|ip| Self::is_synthetic_tun_dns(ip))
                        && Self::write_service_dns(&service, &[])
                    {
                        changed = true;
                    }
                }
            }
        }

        if changed {
            Self::flush_macos_dns_cache();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::MacosPfBackend;

    #[test]
    fn parses_scutil_primary_interface_and_networkserviceorder() {
        let sc = "<dictionary> {\n  PrimaryInterface : en0\n  PrimaryService : ABC-123\n  Router : 192.168.0.1\n}\n";
        assert_eq!(
            MacosPfBackend::parse_scutil_primary_interface(sc).as_deref(),
            Some("en0")
        );

        let order = "\
An asterisk (*) denotes that a network service is disabled.
(1) AX88179A
(Hardware Port: AX88179A, Device: en8)

(2) Wi-Fi
(Hardware Port: Wi-Fi, Device: en0)

(3) Hiddify VPN
(Hardware Port: apple.hiddify.com, Device: )
";
        let pairs = MacosPfBackend::parse_networkserviceorder(order);
        assert_eq!(
            pairs,
            vec![
                ("AX88179A".to_string(), "en8".to_string()),
                ("Wi-Fi".to_string(), "en0".to_string()),
            ]
        );
    }

    #[test]
    fn parses_getdnsservers_and_identifies_synthetic_tun_dns() {
        assert!(
            MacosPfBackend::parse_getdnsservers("There aren't any DNS Servers set on Wi-Fi.\n")
                .is_empty()
        );
        assert_eq!(
            MacosPfBackend::parse_getdnsservers("172.19.0.2\n"),
            vec!["172.19.0.2".to_string()]
        );
        assert!(MacosPfBackend::is_synthetic_tun_dns("172.19.0.2"));
        assert!(!MacosPfBackend::is_synthetic_tun_dns("1.1.1.1"));
    }
}
