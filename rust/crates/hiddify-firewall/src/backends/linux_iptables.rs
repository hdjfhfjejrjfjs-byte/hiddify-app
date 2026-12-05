//! Linux `iptables` / `ip6tables` fallback firewall backend (`HIDDIFY_OUT` & `HIDDIFY_IN` chains).
//!
//! Hardened implementation:
//! - Applies rules atomically via `iptables-restore -w --noflush` & `ip6tables-restore -w --noflush`
//!   (0ms packet leak window on reload, with discrete `iptables -w` fallback only if `*-restore` is absent).
//! - Uses `-j RETURN` instead of `-j ACCEPT` across all permit rules so host UFW / firewalld chains in
//!   `INPUT` and `OUTPUT` are NEVER bypassed.
//! - Exempts `sing-box` `SO_MARK = 0x2024` sockets when `tunnel_ready` is true and supports both
//!   `tun+` and `HiddifyAdminBg`.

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

pub const IPTABLES_OUT_CHAIN: &str = "HIDDIFY_OUT";
pub const IPTABLES_IN_CHAIN: &str = "HIDDIFY_IN";
const SINGBOX_MARK_HEX: &str = "0x2024";

/// One discrete `iptables` or `ip6tables` invocation (`ipv6`, `args`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IptablesCommandSpec {
    pub ipv6: bool,
    pub args: Vec<String>,
}

#[derive(Debug, Default, Clone)]
pub struct LinuxIptablesBackend;

impl LinuxIptablesBackend {
    pub const fn new() -> Self {
        Self
    }

    fn resolve_bin(ipv6: bool) -> Option<PathBuf> {
        let name = if ipv6 { "ip6tables" } else { "iptables" };
        for prefix in ["/usr/sbin", "/sbin", "/usr/bin"] {
            let candidate = Path::new(prefix).join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
        find_in_path(name)
    }

    fn resolve_restore_bin(ipv6: bool) -> Option<PathBuf> {
        let name = if ipv6 {
            "ip6tables-restore"
        } else {
            "iptables-restore"
        };
        for prefix in ["/usr/sbin", "/sbin", "/usr/bin"] {
            let candidate = Path::new(prefix).join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
        find_in_path(name)
    }

    fn host_has_ipv6() -> bool {
        Path::new("/proc/net/if_inet6").exists()
    }

    /// Builds deterministic `iptables` & `ip6tables` rule sequences for `policy`.
    pub fn generate_commands(
        policy: &FirewallPolicy,
    ) -> Result<(Vec<RuleAnchorPreview>, Vec<IptablesCommandSpec>), FirewallError> {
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

        let tun_iface = ValidatedInterface::parse(
            policy.tun_interface.as_deref().unwrap_or("tun+"),
        )?
        .to_iptables();
        let tun_ifaces: Vec<String> = if tun_iface == "HiddifyAdminBg" {
            vec!["HiddifyAdminBg".to_string()]
        } else {
            vec![tun_iface, "HiddifyAdminBg".to_string()]
        };

        let tunnel_ready = matches!(
            policy.phase,
            FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting
        );

        let mut cmds = Vec::new();
        let push_cmd = |cmds: &mut Vec<IptablesCommandSpec>, ipv6: bool, args: &[&str]| {
            cmds.push(IptablesCommandSpec {
                ipv6,
                args: args.iter().map(|s| (*s).to_string()).collect(),
            });
        };

        for ipv6 in [false, true] {
            push_cmd(&mut cmds, ipv6, &["-N", IPTABLES_OUT_CHAIN]);
            push_cmd(&mut cmds, ipv6, &["-F", IPTABLES_OUT_CHAIN]);
            push_cmd(&mut cmds, ipv6, &["-N", IPTABLES_IN_CHAIN]);
            push_cmd(&mut cmds, ipv6, &["-F", IPTABLES_IN_CHAIN]);

            // 000.allowLoopback + state (using -j RETURN so host firewall rules still run)
            push_cmd(
                &mut cmds,
                ipv6,
                &["-A", IPTABLES_OUT_CHAIN, "-o", "lo", "-j", "RETURN"],
            );
            push_cmd(
                &mut cmds,
                ipv6,
                &["-A", IPTABLES_IN_CHAIN, "-i", "lo", "-j", "RETURN"],
            );
            push_cmd(
                &mut cmds,
                ipv6,
                &[
                    "-A",
                    IPTABLES_OUT_CHAIN,
                    "-m",
                    "conntrack",
                    "--ctstate",
                    "ESTABLISHED,RELATED",
                    "-j",
                    "RETURN",
                ],
            );
            push_cmd(
                &mut cmds,
                ipv6,
                &[
                    "-A",
                    IPTABLES_IN_CHAIN,
                    "-m",
                    "conntrack",
                    "--ctstate",
                    "ESTABLISHED,RELATED",
                    "-j",
                    "RETURN",
                ],
            );

            // 290.allowDHCP (+ inbound DHCPv6 & ICMPv6 NDP when IPv6 is allowed)
            if !ipv6 {
                push_cmd(
                    &mut cmds,
                    false,
                    &[
                        "-A",
                        IPTABLES_OUT_CHAIN,
                        "-p",
                        "udp",
                        "--sport",
                        "68",
                        "--dport",
                        "67",
                        "-j",
                        "RETURN",
                    ],
                );
                push_cmd(
                    &mut cmds,
                    false,
                    &[
                        "-A",
                        IPTABLES_IN_CHAIN,
                        "-p",
                        "udp",
                        "--sport",
                        "67",
                        "--dport",
                        "68",
                        "-j",
                        "RETURN",
                    ],
                );
            } else if !policy.block_ipv6 {
                push_cmd(
                    &mut cmds,
                    true,
                    &[
                        "-A",
                        IPTABLES_OUT_CHAIN,
                        "-p",
                        "udp",
                        "--sport",
                        "546",
                        "--dport",
                        "547",
                        "-j",
                        "RETURN",
                    ],
                );
                push_cmd(
                    &mut cmds,
                    true,
                    &[
                        "-A",
                        IPTABLES_IN_CHAIN,
                        "-p",
                        "udp",
                        "--sport",
                        "547",
                        "--dport",
                        "546",
                        "-j",
                        "RETURN",
                    ],
                );
                for icmp_type in ["133", "134", "135", "136"] {
                    push_cmd(
                        &mut cmds,
                        true,
                        &[
                            "-A",
                            IPTABLES_OUT_CHAIN,
                            "-p",
                            "ipv6-icmp",
                            "--icmpv6-type",
                            icmp_type,
                            "-j",
                            "RETURN",
                        ],
                    );
                    push_cmd(
                        &mut cmds,
                        true,
                        &[
                            "-A",
                            IPTABLES_IN_CHAIN,
                            "-p",
                            "ipv6-icmp",
                            "--icmpv6-type",
                            icmp_type,
                            "-j",
                            "RETURN",
                        ],
                    );
                }
            }

            // 120.blockNets
            for c in &block_cidrs {
                if c.is_ipv6() == ipv6 {
                    let s = c.format(false);
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_OUT_CHAIN, "-d", &s, "-j", "REJECT"],
                    );
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_IN_CHAIN, "-s", &s, "-j", "DROP"],
                    );
                }
            }

            // 310.blockDNS
            if policy.dns_leak_protection {
                if !ipv6 || !policy.block_ipv6 {
                    if tunnel_ready {
                        for proto in ["udp", "tcp"] {
                            for port in ["53", "853"] {
                                push_cmd(
                                    &mut cmds,
                                    ipv6,
                                    &[
                                        "-A",
                                        IPTABLES_OUT_CHAIN,
                                        "-m",
                                        "mark",
                                        "--mark",
                                        SINGBOX_MARK_HEX,
                                        "-p",
                                        proto,
                                        "--dport",
                                        port,
                                        "-j",
                                        "RETURN",
                                    ],
                                );
                            }
                        }
                    }
                    for c in &dns_cidrs {
                        if c.is_ipv6() == ipv6 {
                            let s = c.format(true);
                            for proto in ["udp", "tcp"] {
                                for port in ["53", "853"] {
                                    push_cmd(
                                        &mut cmds,
                                        ipv6,
                                        &[
                                            "-A",
                                            IPTABLES_OUT_CHAIN,
                                            "-d",
                                            &s,
                                            "-p",
                                            proto,
                                            "--dport",
                                            port,
                                            "-j",
                                            "RETURN",
                                        ],
                                    );
                                }
                            }
                        }
                    }
                    if policy.service_mode.uses_tun() && tunnel_ready {
                        for iface in &tun_ifaces {
                            for proto in ["udp", "tcp"] {
                                for port in ["53", "853"] {
                                    push_cmd(
                                        &mut cmds,
                                        ipv6,
                                        &[
                                            "-A",
                                            IPTABLES_OUT_CHAIN,
                                            "-o",
                                            iface,
                                            "-p",
                                            proto,
                                            "--dport",
                                            port,
                                            "-j",
                                            "RETURN",
                                        ],
                                    );
                                }
                            }
                        }
                    }
                }
                for proto in ["udp", "tcp"] {
                    for port in ["53", "853"] {
                        push_cmd(
                            &mut cmds,
                            ipv6,
                            &[
                                "-A",
                                IPTABLES_OUT_CHAIN,
                                "-p",
                                proto,
                                "--dport",
                                port,
                                "-j",
                                "REJECT",
                            ],
                        );
                    }
                }
            }

            // 110.allowNets (outbound-only so remote proxy servers never bypass UFW in INPUT)
            for c in &bypass_cidrs {
                if c.is_ipv6() == ipv6 {
                    let s = c.format(false);
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_OUT_CHAIN, "-d", &s, "-j", "RETURN"],
                    );
                }
            }

            // 200.allowVPN
            if policy.service_mode.uses_tun() && tunnel_ready && (!ipv6 || !policy.block_ipv6) {
                for iface in &tun_ifaces {
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_OUT_CHAIN, "-o", iface, "-j", "RETURN"],
                    );
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_IN_CHAIN, "-i", iface, "-j", "RETURN"],
                    );
                }
            }

            // 400.allowCore (`sing-box` `SO_MARK = 0x2024` exemption in TUN & Proxy modes)
            if tunnel_ready && (!ipv6 || !policy.block_ipv6) {
                push_cmd(
                    &mut cmds,
                    ipv6,
                    &[
                        "-A",
                        IPTABLES_OUT_CHAIN,
                        "-m",
                        "mark",
                        "--mark",
                        SINGBOX_MARK_HEX,
                        "-j",
                        "RETURN",
                    ],
                );
            }

            // 250.blockIPv6
            if ipv6 && policy.block_ipv6 {
                push_cmd(&mut cmds, true, &["-A", IPTABLES_OUT_CHAIN, "-j", "REJECT"]);
                push_cmd(&mut cmds, true, &["-A", IPTABLES_IN_CHAIN, "-j", "DROP"]);
                continue;
            }

            // 300.allowLAN (outbound LAN + multicast/broadcast discovery inbound, using -j RETURN)
            if policy.allow_lan {
                let lan_list = if ipv6 { IPV6_LAN_CIDRS } else { IPV4_LAN_CIDRS };
                for lan in lan_list {
                    push_cmd(
                        &mut cmds,
                        ipv6,
                        &["-A", IPTABLES_OUT_CHAIN, "-d", lan, "-j", "RETURN"],
                    );
                }
                if !ipv6 {
                    for mcast in ["224.0.0.0/4", "255.255.255.255/32"] {
                        push_cmd(
                            &mut cmds,
                            false,
                            &[
                                "-A",
                                IPTABLES_IN_CHAIN,
                                "-p",
                                "udp",
                                "-d",
                                mcast,
                                "-j",
                                "RETURN",
                            ],
                        );
                    }
                } else {
                    push_cmd(
                        &mut cmds,
                        true,
                        &[
                            "-A",
                            IPTABLES_IN_CHAIN,
                            "-p",
                            "udp",
                            "-d",
                            "ff00::/8",
                            "-j",
                            "RETURN",
                        ],
                    );
                }
            }

            // 100.blockAll
            push_cmd(&mut cmds, ipv6, &["-A", IPTABLES_OUT_CHAIN, "-j", "REJECT"]);
            push_cmd(&mut cmds, ipv6, &["-A", IPTABLES_IN_CHAIN, "-j", "DROP"]);
        }

        let anchors = vec![
            RuleAnchorPreview {
                name: IPTABLES_OUT_CHAIN.to_string(),
                description: "Outbound IPv4/IPv6 KillSwitch filter chain (-j RETURN)".to_string(),
                enabled: true,
                content: Self::render_restore_payload(&cmds, false),
            },
            RuleAnchorPreview {
                name: IPTABLES_IN_CHAIN.to_string(),
                description: "Inbound IPv4/IPv6 KillSwitch filter chain (-j RETURN)".to_string(),
                enabled: true,
                content: Self::render_restore_payload(&cmds, true),
            },
        ];

        Ok((anchors, cmds))
    }

    /// Renders an atomic `iptables-restore --noflush` payload for IPv4 (`ipv6 = false`) or IPv6 (`ipv6 = true`).
    pub fn render_restore_payload(cmds: &[IptablesCommandSpec], ipv6: bool) -> String {
        let mut buf = String::from("*filter\n");
        buf.push_str(&format!(":{IPTABLES_OUT_CHAIN} - [0:0]\n"));
        buf.push_str(&format!(":{IPTABLES_IN_CHAIN} - [0:0]\n"));
        buf.push_str(&format!("-F {IPTABLES_OUT_CHAIN}\n"));
        buf.push_str(&format!("-F {IPTABLES_IN_CHAIN}\n"));
        for c in cmds {
            if c.ipv6 != ipv6 {
                continue;
            }
            if matches!(c.args.first().map(String::as_str), Some("-N" | "-F")) {
                continue;
            }
            buf.push_str(&c.args.join(" "));
            buf.push('\n');
        }
        buf.push_str("COMMIT\n");
        buf
    }

    fn run_restore(ipv6: bool, payload: &str) -> Result<bool, FirewallError> {
        let Some(bin) = Self::resolve_restore_bin(ipv6) else {
            return Ok(false);
        };
        let mut child = Command::new(&bin)
            .args(["-w", "--noflush"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: format!("failed spawning {}: {e}", bin.display()),
            })?;
        if let Some(mut stdin) = child.stdin.take() {
            stdin
                .write_all(payload.as_bytes())
                .map_err(|e| FirewallError::BackendFailure {
                    backend: "linux_iptables".to_string(),
                    message: format!("failed piping to {}: {e}", bin.display()),
                })?;
        }
        let out = child
            .wait_with_output()
            .map_err(|e| FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: format!("failed waiting on {}: {e}", bin.display()),
            })?;
        if !out.status.success() {
            return Err(FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: String::from_utf8_lossy(&out.stderr).trim().to_string(),
            });
        }
        Ok(true)
    }

    fn exec_cmd(ipv6: bool, args: &[&str], ignore_err: bool) -> Result<(), FirewallError> {
        let Some(bin) = Self::resolve_bin(ipv6) else {
            if ignore_err || (ipv6 && !Self::host_has_ipv6()) {
                return Ok(());
            }
            return Err(FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: format!(
                    "{} binary not found",
                    if ipv6 { "ip6tables" } else { "iptables" }
                ),
            });
        };
        let output = Command::new(&bin)
            .arg("-w")
            .args(args)
            .output()
            .map_err(|e| FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: format!("failed spawning {}: {e}", bin.display()),
            })?;
        if !output.status.success() && !ignore_err {
            return Err(FirewallError::BackendFailure {
                backend: "linux_iptables".to_string(),
                message: String::from_utf8_lossy(&output.stderr).trim().to_string(),
            });
        }
        Ok(())
    }

    fn ensure_hook_at_top(ipv6: bool, base_chain: &str, target_chain: &str) -> Result<(), FirewallError> {
        // Remove any lower-priority duplicate jumps, then insert at position 1
        while Self::exec_cmd(ipv6, &["-D", base_chain, "-j", target_chain], false).is_ok() {}
        Self::exec_cmd(ipv6, &["-I", base_chain, "1", "-j", target_chain], false)
    }
}

impl FirewallBackend for LinuxIptablesBackend {
    fn kind(&self) -> FirewallBackendKind {
        FirewallBackendKind::LinuxIptables
    }

    fn is_supported(&self) -> bool {
        cfg!(target_os = "linux") && Self::resolve_bin(false).is_some()
    }

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError> {
        let (anchors, cmds) = Self::generate_commands(policy)?;
        let script = format!(
            "# --- iptables-restore --noflush ---\n{}\n# --- ip6tables-restore --noflush ---\n{}",
            Self::render_restore_payload(&cmds, false),
            Self::render_restore_payload(&cmds, true)
        );
        Ok(build_rule_preview(
            FirewallBackendKind::LinuxIptables,
            policy,
            anchors,
            script,
        ))
    }

    fn is_installed(&self, _working_dir: &Path) -> bool {
        if !self.is_supported() {
            return false;
        }
        Self::exec_cmd(false, &["-C", "OUTPUT", "-j", IPTABLES_OUT_CHAIN], false).is_ok()
    }

    fn apply(
        &self,
        policy: &FirewallPolicy,
        _working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        let (_, cmds) = Self::generate_commands(policy)?;
        let need_v6 = Self::host_has_ipv6();

        for ipv6 in [false, true] {
            if ipv6 && !need_v6 {
                continue;
            }
            let payload = Self::render_restore_payload(&cmds, ipv6);
            if !Self::run_restore(ipv6, &payload)? {
                for c in cmds.iter().filter(|c| c.ipv6 == ipv6) {
                    let refs: Vec<&str> = c.args.iter().map(String::as_str).collect();
                    let is_new_chain = refs.first() == Some(&"-N");
                    Self::exec_cmd(ipv6, &refs, is_new_chain)?;
                }
            }
            Self::ensure_hook_at_top(ipv6, "OUTPUT", IPTABLES_OUT_CHAIN)?;
            Self::ensure_hook_at_top(ipv6, "INPUT", IPTABLES_IN_CHAIN)?;
        }

        Ok(BackendApplyOutcome {
            active_rule_count: cmds.len(),
            pf_token: None,
            wfp_filter_ids: Vec::new(),
        })
    }

    fn remove(&self, _working_dir: &Path) -> Result<(), FirewallError> {
        if !self.is_supported() {
            return Ok(());
        }
        for ipv6 in [false, true] {
            if ipv6 && !Self::host_has_ipv6() {
                continue;
            }
            while Self::exec_cmd(ipv6, &["-D", "OUTPUT", "-j", IPTABLES_OUT_CHAIN], false).is_ok() {}
            while Self::exec_cmd(ipv6, &["-D", "INPUT", "-j", IPTABLES_IN_CHAIN], false).is_ok() {}
            if let Err(err) = Self::exec_cmd(ipv6, &["-F", IPTABLES_OUT_CHAIN], false) {
                if let FirewallError::BackendFailure { ref message, .. } = err {
                    if !message.contains("No chain/target/match") {
                        return Err(err);
                    }
                }
            }
            let _ = Self::exec_cmd(ipv6, &["-X", IPTABLES_OUT_CHAIN], true);
            let _ = Self::exec_cmd(ipv6, &["-F", IPTABLES_IN_CHAIN], true);
            let _ = Self::exec_cmd(ipv6, &["-X", IPTABLES_IN_CHAIN], true);
        }
        Ok(())
    }
}
