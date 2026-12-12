//! Windows Filtering Platform (`Fwpuclnt.dll`) transactional firewall backend.
//!
//! Hardened implementation:
//! - Exact 64-bit Win32 ABI struct layouts (`FwpmFilter0` 200 bytes with 16-byte `FwpmFilterContext`
//!   union, `FwpmSubLayer0` 72 bytes with `u32` flags) verified by compile-time assertions, plus
//!   exact `FWP_V4_ADDR_MASK = 0x100` & `FWP_V6_ADDR_MASK = 0x101` constants.
//! - State-independent cleanup via `FwpmFilterCreateEnumHandle0` + `FwpmFilterEnum0`, guaranteeing
//!   100% sublayer & filter removal even if `firewall_state.json` is lost or corrupted.
//! - Multi-binary core process exemption (`HiddifyCore.exe`, `HiddifyCli.exe`, `HiddifyCoreEngine.exe`)
//!   scoped to `tunnel_ready` (and ports 53/853 in `310.blockDNS`).
//! - Dynamic Wintun adapter LUID discovery (`tun0..3`, `HiddifyAdminBg`, `Hiddify`, `HiddifyTunnel`).

use std::net::IpAddr;
use std::path::Path;
#[cfg(target_os = "windows")]
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

use crate::backends::{build_rule_preview, BackendApplyOutcome, FirewallBackend};
use crate::model::{
    FirewallBackendKind, FirewallConnectionPhase, FirewallError, FirewallPolicy, RuleAnchorPreview,
    RulePreview,
};
use crate::validate::{
    parse_block_list, parse_bypass_list, validate_executable_path, ParsedCidr, DEFAULT_TUN_DNS_IPS,
    IPV4_LAN_CIDRS, IPV6_LAN_CIDRS,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WfpAction {
    Permit,
    Block,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WfpLayer {
    OutboundV4,
    InboundV4,
    OutboundV6,
    InboundV6,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum WfpConditionSpec {
    Loopback,
    DhcpV4,
    DhcpV6,
    IcmpV6Ndp { icmp_type: u16 },
    RemoteCidr { cidr: String },
    LocalCidr { cidr: String },
    RemotePort { protocol: u8, port: u16 },
    RemoteCidrAndPort { cidr: String, protocol: u8, port: u16 },
    LocalInterfaceLuid { luid: u64 },
    LocalInterfaceCandidates { aliases: Vec<String> },
    AppExecutable { path: String },
    AppExecutableAndPort { path: String, protocol: u8, port: u16 },
    MatchAll,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WfpFilterSpec {
    pub anchor: String,
    pub name: String,
    pub weight: u8,
    pub action: WfpAction,
    pub layer: WfpLayer,
    pub condition: WfpConditionSpec,
}

#[cfg(target_os = "windows")]
static DYNAMIC_SESSION_HANDLE: Mutex<usize> = Mutex::new(0);

#[derive(Debug, Default, Clone)]
pub struct WindowsWfpBackend;

impl WindowsWfpBackend {
    pub const fn new() -> Self {
        Self
    }

    /// Generates the complete ordered WFP filter plan for `policy` on any OS.
    pub fn generate_filter_plan(
        policy: &FirewallPolicy,
    ) -> Result<Vec<WfpFilterSpec>, FirewallError> {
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

        let core_paths: Vec<String> = policy
            .effective_core_paths()
            .into_iter()
            .map(|p| validate_executable_path(&p))
            .collect::<Result<Vec<_>, _>>()?;

        let tunnel_ready = matches!(
            policy.phase,
            FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting
        );

        let mut filters = Vec::new();

        // Weight 15: 000.allowLoopback (IPv4 & IPv6)
        for layer in [
            WfpLayer::OutboundV4,
            WfpLayer::InboundV4,
            WfpLayer::OutboundV6,
            WfpLayer::InboundV6,
        ] {
            filters.push(WfpFilterSpec {
                anchor: "000.allowLoopback".to_string(),
                name: format!("Hiddify Allow Loopback ({layer:?})"),
                weight: 15,
                action: WfpAction::Permit,
                layer,
                condition: WfpConditionSpec::Loopback,
            });
        }

        // Weight 14: 290.allowDHCP (+ inbound DHCPv6 & ICMPv6 NDP when IPv6 is permitted)
        filters.push(WfpFilterSpec {
            anchor: "290.allowDHCP".to_string(),
            name: "Hiddify Allow DHCPv4 Out".to_string(),
            weight: 14,
            action: WfpAction::Permit,
            layer: WfpLayer::OutboundV4,
            condition: WfpConditionSpec::DhcpV4,
        });
        filters.push(WfpFilterSpec {
            anchor: "290.allowDHCP".to_string(),
            name: "Hiddify Allow DHCPv4 In".to_string(),
            weight: 14,
            action: WfpAction::Permit,
            layer: WfpLayer::InboundV4,
            condition: WfpConditionSpec::DhcpV4,
        });
        if !policy.block_ipv6 {
            filters.push(WfpFilterSpec {
                anchor: "290.allowDHCP".to_string(),
                name: "Hiddify Allow DHCPv6 Out".to_string(),
                weight: 14,
                action: WfpAction::Permit,
                layer: WfpLayer::OutboundV6,
                condition: WfpConditionSpec::DhcpV6,
            });
            filters.push(WfpFilterSpec {
                anchor: "290.allowDHCP".to_string(),
                name: "Hiddify Allow DHCPv6 In".to_string(),
                weight: 14,
                action: WfpAction::Permit,
                layer: WfpLayer::InboundV6,
                condition: WfpConditionSpec::DhcpV6,
            });
            for icmp_type in [133u16, 134, 135, 136] {
                for layer in [WfpLayer::OutboundV6, WfpLayer::InboundV6] {
                    filters.push(WfpFilterSpec {
                        anchor: "290.allowDHCP".to_string(),
                        name: format!("Hiddify Allow ICMPv6 NDP {icmp_type} ({layer:?})"),
                        weight: 14,
                        action: WfpAction::Permit,
                        layer,
                        condition: WfpConditionSpec::IcmpV6Ndp { icmp_type },
                    });
                }
            }
        }

        // Weight 13: 120.blockNets
        for c in &block_cidrs {
            let (out_l, in_l) = layers_for_cidr(c);
            let cidr_str = c.format(false);
            filters.push(WfpFilterSpec {
                anchor: "120.blockNets".to_string(),
                name: format!("Hiddify Block Net {cidr_str}"),
                weight: 13,
                action: WfpAction::Block,
                layer: out_l,
                condition: WfpConditionSpec::RemoteCidr {
                    cidr: cidr_str.clone(),
                },
            });
            filters.push(WfpFilterSpec {
                anchor: "120.blockNets".to_string(),
                name: format!("Hiddify Block Net In {cidr_str}"),
                weight: 13,
                action: WfpAction::Block,
                layer: in_l,
                condition: WfpConditionSpec::RemoteCidr { cidr: cidr_str },
            });
        }

        // Weight 12 & 11: 310.blockDNS (precedes Allow LAN weight 6)
        if policy.dns_leak_protection {
            for c in &dns_cidrs {
                if policy.block_ipv6 && c.is_ipv6() {
                    continue;
                }
                let (out_l, _) = layers_for_cidr(c);
                let cidr_str = c.format(false);
                for proto in [17u8, 6u8] {
                    for port in [53u16, 853u16] {
                        filters.push(WfpFilterSpec {
                            anchor: "310.blockDNS".to_string(),
                            name: format!("Hiddify Allow DNS {cidr_str}:{port}/{proto}"),
                            weight: 12,
                            action: WfpAction::Permit,
                            layer: out_l,
                            condition: WfpConditionSpec::RemoteCidrAndPort {
                                cidr: cidr_str.clone(),
                                protocol: proto,
                                port,
                            },
                        });
                    }
                }
            }

            // Exempt core engine binaries on ports 53/853 ONLY when tunnel_ready is true
            if tunnel_ready {
                for exe in &core_paths {
                    for proto in [17u8, 6u8] {
                        for port in [53u16, 853u16] {
                            filters.push(WfpFilterSpec {
                                anchor: "310.blockDNS".to_string(),
                                name: format!("Hiddify Allow Core DNS V4 {port}/{proto}"),
                                weight: 12,
                                action: WfpAction::Permit,
                                layer: WfpLayer::OutboundV4,
                                condition: WfpConditionSpec::AppExecutableAndPort {
                                    path: exe.clone(),
                                    protocol: proto,
                                    port,
                                },
                            });
                            if !policy.block_ipv6 {
                                filters.push(WfpFilterSpec {
                                    anchor: "310.blockDNS".to_string(),
                                    name: format!("Hiddify Allow Core DNS V6 {port}/{proto}"),
                                    weight: 12,
                                    action: WfpAction::Permit,
                                    layer: WfpLayer::OutboundV6,
                                    condition: WfpConditionSpec::AppExecutableAndPort {
                                        path: exe.clone(),
                                        protocol: proto,
                                        port,
                                    },
                                });
                            }
                        }
                    }
                }
            }

            for layer in [WfpLayer::OutboundV4, WfpLayer::OutboundV6] {
                for proto in [17u8, 6u8] {
                    for port in [53u16, 853u16] {
                        filters.push(WfpFilterSpec {
                            anchor: "310.blockDNS".to_string(),
                            name: format!("Hiddify Block Leak DNS {layer:?} {port}/{proto}"),
                            weight: 11,
                            action: WfpAction::Block,
                            layer,
                            condition: WfpConditionSpec::RemotePort {
                                protocol: proto,
                                port,
                            },
                        });
                    }
                }
            }
        }

        // Weight 10: 110.allowNets (outbound-only; ALE is stateful for outbound connections)
        for c in &bypass_cidrs {
            let (out_l, _) = layers_for_cidr(c);
            let cidr_str = c.format(false);
            filters.push(WfpFilterSpec {
                anchor: "110.allowNets".to_string(),
                name: format!("Hiddify Allow Endpoint {cidr_str}"),
                weight: 10,
                action: WfpAction::Permit,
                layer: out_l,
                condition: WfpConditionSpec::RemoteCidr { cidr: cidr_str },
            });
        }

        // Weight 9: 400.allowCore (Core engine executables when tunnel_ready is true)
        if tunnel_ready {
            for exe in &core_paths {
                filters.push(WfpFilterSpec {
                    anchor: "400.allowCore".to_string(),
                    name: "Hiddify Exempt Core App V4".to_string(),
                    weight: 9,
                    action: WfpAction::Permit,
                    layer: WfpLayer::OutboundV4,
                    condition: WfpConditionSpec::AppExecutable { path: exe.clone() },
                });
                if !policy.block_ipv6 {
                    filters.push(WfpFilterSpec {
                        anchor: "400.allowCore".to_string(),
                        name: "Hiddify Exempt Core App V6".to_string(),
                        weight: 9,
                        action: WfpAction::Permit,
                        layer: WfpLayer::OutboundV6,
                        condition: WfpConditionSpec::AppExecutable { path: exe.clone() },
                    });
                }
            }
        }

        // Weight 12: 200.allowVPN (TUN interface LUID or candidate aliases; precedes 310.blockDNS Block at Weight 11
        // so DNS queries routed into Wintun for hijack-dns are permitted while 120.blockNets at Weight 13 still blocks)
        if policy.service_mode.uses_tun() && tunnel_ready {
            let iface_cond = if let Some(luid) = policy.tun_adapter_luid {
                WfpConditionSpec::LocalInterfaceLuid { luid }
            } else {
                let mut aliases = Vec::new();
                if let Some(explicit) = policy
                    .tun_interface
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty() && !s.ends_with('+') && !s.ends_with('*'))
                {
                    aliases.push(explicit.to_string());
                }
                for default_alias in [
                    "tun0",
                    "tun1",
                    "tun2",
                    "tun3",
                    "HiddifyAdminBg",
                    "Hiddify",
                    "HiddifyTunnel",
                ] {
                    if !aliases.iter().any(|a| a == default_alias) {
                        aliases.push(default_alias.to_string());
                    }
                }
                WfpConditionSpec::LocalInterfaceCandidates { aliases }
            };
            for layer in [WfpLayer::OutboundV4, WfpLayer::InboundV4] {
                filters.push(WfpFilterSpec {
                    anchor: "200.allowVPN".to_string(),
                    name: format!("Hiddify Allow TUN ({layer:?})"),
                    weight: 12,
                    action: WfpAction::Permit,
                    layer,
                    condition: iface_cond.clone(),
                });
            }
            if !policy.block_ipv6 {
                for layer in [WfpLayer::OutboundV6, WfpLayer::InboundV6] {
                    filters.push(WfpFilterSpec {
                        anchor: "200.allowVPN".to_string(),
                        name: format!("Hiddify Allow TUN ({layer:?})"),
                        weight: 12,
                        action: WfpAction::Permit,
                        layer,
                        condition: iface_cond.clone(),
                    });
                }
            }
        }

        // Weight 7: 250.blockIPv6
        if policy.block_ipv6 {
            for layer in [WfpLayer::OutboundV6, WfpLayer::InboundV6] {
                filters.push(WfpFilterSpec {
                    anchor: "250.blockIPv6".to_string(),
                    name: format!("Hiddify Block IPv6 ({layer:?})"),
                    weight: 7,
                    action: WfpAction::Block,
                    layer,
                    condition: WfpConditionSpec::MatchAll,
                });
            }
        }

        // Weight 6: 300.allowLAN (outbound LAN + multicast/broadcast discovery inbound)
        if policy.allow_lan {
            let v4_lans = parse_block_list(
                &IPV4_LAN_CIDRS
                    .iter()
                    .map(|s| (*s).to_string())
                    .collect::<Vec<_>>(),
            )?;
            for c in &v4_lans {
                let cidr_str = c.format(false);
                filters.push(WfpFilterSpec {
                    anchor: "300.allowLAN".to_string(),
                    name: format!("Hiddify Allow LAN Out {cidr_str}"),
                    weight: 6,
                    action: WfpAction::Permit,
                    layer: WfpLayer::OutboundV4,
                    condition: WfpConditionSpec::RemoteCidr {
                        cidr: cidr_str.clone(),
                    },
                });
            }
            for mcast in ["224.0.0.0/4", "255.255.255.255/32"] {
                filters.push(WfpFilterSpec {
                    anchor: "300.allowLAN".to_string(),
                    name: format!("Hiddify Allow Multicast In {mcast}"),
                    weight: 6,
                    action: WfpAction::Permit,
                    layer: WfpLayer::InboundV4,
                    condition: WfpConditionSpec::LocalCidr {
                        cidr: mcast.to_string(),
                    },
                });
            }
            if !policy.block_ipv6 {
                let v6_lans = parse_block_list(
                    &IPV6_LAN_CIDRS
                        .iter()
                        .map(|s| (*s).to_string())
                        .collect::<Vec<_>>(),
                )?;
                for c in &v6_lans {
                    let cidr_str = c.format(false);
                    filters.push(WfpFilterSpec {
                        anchor: "300.allowLAN".to_string(),
                        name: format!("Hiddify Allow LAN6 Out {cidr_str}"),
                        weight: 6,
                        action: WfpAction::Permit,
                        layer: WfpLayer::OutboundV6,
                        condition: WfpConditionSpec::RemoteCidr { cidr: cidr_str },
                    });
                }
                filters.push(WfpFilterSpec {
                    anchor: "300.allowLAN".to_string(),
                    name: "Hiddify Allow Multicast6 In ff00::/8".to_string(),
                    weight: 6,
                    action: WfpAction::Permit,
                    layer: WfpLayer::InboundV6,
                    condition: WfpConditionSpec::LocalCidr {
                        cidr: "ff00::/8".to_string(),
                    },
                });
            }
        }

        // Weight 1: 100.blockAll
        for layer in [
            WfpLayer::OutboundV4,
            WfpLayer::InboundV4,
            WfpLayer::OutboundV6,
            WfpLayer::InboundV6,
        ] {
            filters.push(WfpFilterSpec {
                anchor: "100.blockAll".to_string(),
                name: format!("Hiddify Default Block ({layer:?})"),
                weight: 1,
                action: WfpAction::Block,
                layer,
                condition: WfpConditionSpec::MatchAll,
            });
        }

        Ok(filters)
    }

    /// Returns the 64-bit Win32 ABI struct sizes `(FwpmSubLayer0, FwpmFilterCondition0, FwpmFilter0)`
    /// for cross-platform ABI regression verification.
    pub const fn win64_abi_struct_sizes() -> (usize, usize, usize) {
        (72, 40, 200)
    }
}

fn layers_for_cidr(c: &ParsedCidr) -> (WfpLayer, WfpLayer) {
    match c.addr {
        IpAddr::V4(_) => (WfpLayer::OutboundV4, WfpLayer::InboundV4),
        IpAddr::V6(_) => (WfpLayer::OutboundV6, WfpLayer::InboundV6),
    }
}

impl FirewallBackend for WindowsWfpBackend {
    fn kind(&self) -> FirewallBackendKind {
        FirewallBackendKind::WindowsWfp
    }

    fn is_supported(&self) -> bool {
        cfg!(target_os = "windows")
    }

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError> {
        let plan = Self::generate_filter_plan(policy)?;
        let anchor_names = [
            "000.allowLoopback",
            "290.allowDHCP",
            "120.blockNets",
            "310.blockDNS",
            "110.allowNets",
            "400.allowCore",
            "200.allowVPN",
            "250.blockIPv6",
            "300.allowLAN",
            "100.blockAll",
        ];
        let mut anchors = Vec::new();
        for name in anchor_names {
            let matching: Vec<&WfpFilterSpec> = plan.iter().filter(|f| f.anchor == name).collect();
            let content = matching
                .iter()
                .map(|f| {
                    format!(
                        "[w={:02}] {:?} {:?} :: {:?} ({})",
                        f.weight, f.action, f.layer, f.condition, f.name
                    )
                })
                .collect::<Vec<_>>()
                .join("\n");
            anchors.push(RuleAnchorPreview {
                name: name.to_string(),
                description: format!("WFP Sublayer filters for {name} ({} rules)", matching.len()),
                enabled: !matching.is_empty(),
                content,
            });
        }
        let script = serde_json::to_string_pretty(&plan)?;
        Ok(build_rule_preview(
            FirewallBackendKind::WindowsWfp,
            policy,
            anchors,
            script,
        ))
    }

    fn is_installed(&self, working_dir: &Path) -> bool {
        #[cfg(target_os = "windows")]
        {
            if let Ok(guard) = DYNAMIC_SESSION_HANDLE.lock() {
                if *guard != 0 {
                    return true;
                }
            }
            let _ = working_dir;
            win32_wfp::is_sublayer_installed()
        }
        #[cfg(not(target_os = "windows"))]
        {
            let _ = working_dir;
            false
        }
    }

    fn apply(
        &self,
        policy: &FirewallPolicy,
        working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        #[cfg(target_os = "windows")]
        {
            let plan = Self::generate_filter_plan(policy)?;
            win32_wfp::apply_plan(policy, &plan, working_dir)
        }
        #[cfg(not(target_os = "windows"))]
        {
            let _ = (policy, working_dir);
            Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: "WFP is only supported on Windows".to_string(),
            })
        }
    }

    fn remove(&self, working_dir: &Path) -> Result<(), FirewallError> {
        #[cfg(target_os = "windows")]
        {
            win32_wfp::remove_all(working_dir)
        }
        #[cfg(not(target_os = "windows"))]
        {
            let _ = working_dir;
            Ok(())
        }
    }
}

#[cfg(target_os = "windows")]
mod win32_wfp {
    use super::*;
    use crate::model::KillSwitchMode;
    use crate::validate::parse_ip_or_cidr;
    use std::ffi::{c_void, OsStr};
    use std::os::windows::ffi::OsStrExt;
    use std::ptr;

    #[repr(C)]
    #[derive(Clone, Copy, Default, PartialEq, Eq)]
    struct Guid {
        data1: u32,
        data2: u16,
        data3: u16,
        data4: [u8; 8],
    }

    // Deterministic Hiddify WFP Sublayer GUID: {7B945E61-4D83-4B0A-9E3A-1D6F8A24C901}
    const HIDDIFY_SUBLAYER_GUID: Guid = Guid {
        data1: 0x7B94_5E61,
        data2: 0x4D83,
        data3: 0x4B0A,
        data4: [0x9E, 0x3A, 0x1D, 0x6F, 0x8A, 0x24, 0xC9, 0x01],
    };

    const FWPM_LAYER_ALE_AUTH_CONNECT_V4: Guid = Guid {
        data1: 0xc38d_57d1,
        data2: 0x05a7,
        data3: 0x4c33,
        data4: [0x90, 0x4f, 0x7f, 0xbc, 0xee, 0xe6, 0x0e, 0x82],
    };
    const FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V4: Guid = Guid {
        data1: 0xe1cd_9fe7,
        data2: 0xf4b5,
        data3: 0x4273,
        data4: [0x96, 0xc0, 0x59, 0x2e, 0x48, 0x7b, 0x86, 0x50],
    };
    const FWPM_LAYER_ALE_AUTH_CONNECT_V6: Guid = Guid {
        data1: 0x4a72_393b,
        data2: 0x319f,
        data3: 0x44bc,
        data4: [0x84, 0xc3, 0xba, 0x54, 0xdc, 0xb3, 0xb6, 0xb4],
    };
    const FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V6: Guid = Guid {
        data1: 0xa3b4_2c97,
        data2: 0x9f04,
        data3: 0x4672,
        data4: [0xb8, 0x7e, 0xce, 0xe9, 0xc4, 0x83, 0x25, 0x7f],
    };

    const FWPM_CONDITION_FLAGS: Guid = Guid {
        data1: 0x632c_e23b,
        data2: 0x5167,
        data3: 0x435c,
        data4: [0x86, 0xd7, 0xe9, 0x03, 0x68, 0x4a, 0xa8, 0x0c],
    };
    const FWPM_CONDITION_IP_REMOTE_ADDRESS: Guid = Guid {
        data1: 0xb235_ae9a,
        data2: 0x1d64,
        data3: 0x49b8,
        data4: [0xa4, 0x4c, 0x5f, 0xf3, 0xd9, 0x09, 0x50, 0x45],
    };
    const FWPM_CONDITION_IP_LOCAL_ADDRESS: Guid = Guid {
        data1: 0xd9ee_00de,
        data2: 0xc1ef,
        data3: 0x4617,
        data4: [0xbf, 0xe3, 0xff, 0xd8, 0xf5, 0xa0, 0x89, 0x57],
    };
    const FWPM_CONDITION_IP_REMOTE_PORT: Guid = Guid {
        data1: 0xc35a_604d,
        data2: 0xd22b,
        data3: 0x4e1a,
        data4: [0x91, 0xb4, 0x68, 0xf6, 0x74, 0xee, 0x67, 0x4b],
    };
    // Note: FWPM_CONDITION_ICMP_TYPE shares the exact GUID of FWPM_CONDITION_IP_LOCAL_PORT in fwpmu.h
    const FWPM_CONDITION_IP_LOCAL_PORT: Guid = Guid {
        data1: 0x0c1b_a1af,
        data2: 0x5765,
        data3: 0x453f,
        data4: [0xaf, 0x22, 0xa8, 0xf7, 0x91, 0xac, 0x77, 0x5b],
    };
    const FWPM_CONDITION_IP_PROTOCOL: Guid = Guid {
        data1: 0x3971_ef2b,
        data2: 0x623e,
        data3: 0x4f9a,
        data4: [0x8c, 0xb1, 0x6e, 0x79, 0xb8, 0x06, 0xb9, 0xa7],
    };
    const FWPM_CONDITION_IP_LOCAL_INTERFACE: Guid = Guid {
        data1: 0x4cd6_2a49,
        data2: 0x59c3,
        data3: 0x4969,
        data4: [0xb7, 0xf3, 0xbd, 0xa5, 0xd3, 0x28, 0x90, 0xa4],
    };
    const FWPM_CONDITION_ALE_APP_ID: Guid = Guid {
        data1: 0xd78e_1e87,
        data2: 0x8644,
        data3: 0x4ea5,
        data4: [0x94, 0x37, 0xd8, 0x09, 0xec, 0xef, 0xc9, 0x71],
    };

    const RPC_C_AUTHN_WINNT: u32 = 10;
    const FWPM_SESSION_FLAG_DYNAMIC: u32 = 0x0000_0001;
    const FWPM_SUBLAYER_FLAG_PERSISTENT: u32 = 0x0000_0001;
    const FWPM_FILTER_FLAG_PERSISTENT: u32 = 0x0000_0001;
    const FWP_ACTION_BLOCK: u32 = 0x0000_1001;
    const FWP_ACTION_PERMIT: u32 = 0x0000_1002;
    const FWP_EMPTY: u32 = 0;
    const FWP_UINT8: u32 = 1;
    const FWP_UINT16: u32 = 2;
    const FWP_UINT32: u32 = 3;
    const FWP_UINT64: u32 = 4;
    const FWP_BYTE_BLOB_TYPE: u32 = 12;
    const FWP_V4_ADDR_MASK: u32 = 0x0000_0100; // 256 in fwptypes.h
    const FWP_V6_ADDR_MASK: u32 = 0x0000_0101; // 257 in fwptypes.h

    const FWP_MATCH_EQUAL: u32 = 0;
    const FWP_MATCH_FLAGS_ALL_SET: u32 = 6;
    const FWP_CONDITION_FLAG_IS_LOOPBACK: u32 = 0x0000_0001;
    const FWP_E_ALREADY_EXISTS: u32 = 0x8032_0009;
    const FWP_E_SUBLAYER_NOT_FOUND: u32 = 0x8032_0007;
    const FWP_E_FILTER_NOT_FOUND: u32 = 0x8032_0003;

    #[repr(C)]
    struct FwpmDisplayData0 {
        name: *const u16,
        description: *const u16,
    }

    #[repr(C)]
    struct FwpmSession0 {
        session_key: Guid,
        display_data: FwpmDisplayData0,
        flags: u32,
        txn_wait_timeout_in_milli_sec: u32,
        process_id: u32,
        sid: *mut c_void,
        username: *const u16,
        kernel_mode: i32,
    }

    #[repr(C)]
    struct FwpmSubLayer0 {
        sub_layer_key: Guid,
        display_data: FwpmDisplayData0,
        flags: u32,
        provider_key: *const Guid,
        provider_data: FwpByteBlob,
        weight: u16,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FwpByteBlob {
        size: u32,
        data: *mut u8,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FwpV4AddrAndMask {
        addr: u32,
        mask: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FwpV6AddrAndMask {
        addr: [u8; 16],
        prefix_length: u8,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    union FwpValueUnion {
        uint8: u8,
        uint16: u16,
        uint32: u32,
        uint64: *const u64,
        byte_blob: *const FwpByteBlob,
        v4_addr_mask: *const FwpV4AddrAndMask,
        v6_addr_mask: *const FwpV6AddrAndMask,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FwpValue0 {
        value_type: u32,
        value: FwpValueUnion,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FwpConditionValue0 {
        value_type: u32,
        value: FwpValueUnion,
    }

    #[repr(C)]
    struct FwpmFilterCondition0 {
        field_key: Guid,
        match_type: u32,
        condition_value: FwpConditionValue0,
    }

    #[repr(C)]
    union FwpmActionUnion {
        filter_type: Guid,
        callout_key: Guid,
    }

    #[repr(C)]
    struct FwpmAction0 {
        action_type: u32,
        action_union: FwpmActionUnion,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    union FwpmFilterContext {
        raw_context: u64,
        provider_context_key: Guid,
    }

    #[repr(C)]
    struct FwpmFilter0 {
        filter_key: Guid,
        display_data: FwpmDisplayData0,
        flags: u32,
        provider_key: *const Guid,
        provider_data: FwpByteBlob,
        layer_key: Guid,
        sub_layer_key: Guid,
        weight: FwpValue0,
        num_filter_conditions: u32,
        filter_condition: *const FwpmFilterCondition0,
        action: FwpmAction0,
        context: FwpmFilterContext,
        reserved: *mut Guid,
        filter_id: u64,
        effective_weight: FwpValue0,
    }

    #[cfg(target_pointer_width = "64")]
    const _: () = {
        assert!(std::mem::size_of::<FwpmSubLayer0>() == 72);
        assert!(std::mem::size_of::<FwpmFilterCondition0>() == 40);
        assert!(std::mem::size_of::<FwpmFilter0>() == 200);
    };

    #[link(name = "fwpuclnt")]
    extern "system" {
        fn FwpmEngineOpen0(
            server_name: *const u16,
            authn_service: u32,
            auth_identity: *const c_void,
            session: *const FwpmSession0,
            engine_handle: *mut *mut c_void,
        ) -> u32;
        fn FwpmEngineClose0(engine_handle: *mut c_void) -> u32;
        fn FwpmTransactionBegin0(engine_handle: *mut c_void, flags: u32) -> u32;
        fn FwpmTransactionCommit0(engine_handle: *mut c_void) -> u32;
        fn FwpmTransactionAbort0(engine_handle: *mut c_void) -> u32;
        fn FwpmSubLayerGetByKey0(
            engine_handle: *mut c_void,
            key: *const Guid,
            sublayer: *mut *mut c_void,
        ) -> u32;
        fn FwpmSubLayerAdd0(
            engine_handle: *mut c_void,
            sublayer: *const FwpmSubLayer0,
            sd: *const c_void,
        ) -> u32;
        fn FwpmSubLayerDeleteByKey0(engine_handle: *mut c_void, key: *const Guid) -> u32;
        fn FwpmFilterAdd0(
            engine_handle: *mut c_void,
            filter: *const FwpmFilter0,
            sd: *const c_void,
            id: *mut u64,
        ) -> u32;
        fn FwpmFilterDeleteById0(engine_handle: *mut c_void, id: u64) -> u32;
        fn FwpmFilterCreateEnumHandle0(
            engine_handle: *mut c_void,
            enum_template: *const c_void,
            enum_handle: *mut *mut c_void,
        ) -> u32;
        fn FwpmFilterEnum0(
            engine_handle: *mut c_void,
            enum_handle: *mut c_void,
            num_entries_requested: u32,
            entries: *mut *mut *mut FwpmFilter0,
            num_entries_returned: *mut u32,
        ) -> u32;
        fn FwpmFilterDestroyEnumHandle0(
            engine_handle: *mut c_void,
            enum_handle: *mut c_void,
        ) -> u32;
        fn FwpmGetAppIdFromFileName0(
            file_name: *const u16,
            app_id: *mut *mut FwpByteBlob,
        ) -> u32;
        fn FwpmFreeMemory0(p: *mut *mut c_void);
    }

    #[link(name = "iphlpapi")]
    extern "system" {
        fn ConvertInterfaceAliasToLuid(
            interface_alias: *const u16,
            interface_luid: *mut u64,
        ) -> u32;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(Some(0)).collect()
    }

    fn open_engine(dynamic: bool) -> Result<*mut c_void, FirewallError> {
        let name_w = to_wide("Hiddify Firewall Engine");
        let desc_w = to_wide("Hiddify KillSwitch WFP Session");
        let session = FwpmSession0 {
            session_key: Guid::default(),
            display_data: FwpmDisplayData0 {
                name: name_w.as_ptr(),
                description: desc_w.as_ptr(),
            },
            flags: if dynamic { FWPM_SESSION_FLAG_DYNAMIC } else { 0 },
            txn_wait_timeout_in_milli_sec: 10_000,
            process_id: 0,
            sid: ptr::null_mut(),
            username: ptr::null(),
            kernel_mode: 0,
        };
        let mut handle: *mut c_void = ptr::null_mut();
        let rc = unsafe {
            FwpmEngineOpen0(
                ptr::null(),
                RPC_C_AUTHN_WINNT,
                ptr::null(),
                &session,
                &mut handle,
            )
        };
        if rc != 0 || handle.is_null() {
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmEngineOpen0 failed with 0x{rc:08x}"),
            });
        }
        Ok(handle)
    }

    pub fn is_sublayer_installed() -> bool {
        let Ok(engine) = open_engine(false) else {
            return false;
        };
        let mut ptr_sub: *mut c_void = ptr::null_mut();
        let rc = unsafe { FwpmSubLayerGetByKey0(engine, &HIDDIFY_SUBLAYER_GUID, &mut ptr_sub) };
        unsafe {
            if !ptr_sub.is_null() {
                FwpmFreeMemory0(&mut ptr_sub);
            }
            let _ = FwpmEngineClose0(engine);
        }
        rc == 0
    }

    unsafe fn delete_existing_in_txn(
        engine: *mut c_void,
        working_dir: &Path,
    ) -> Result<(), FirewallError> {
        if let Some(st) = crate::state::load_state(working_dir) {
            for id in st.wfp_filter_ids {
                let rc = unsafe { FwpmFilterDeleteById0(engine, id) };
                let _ = rc == FWP_E_FILTER_NOT_FOUND;
            }
        }

        let mut enum_handle: *mut c_void = ptr::null_mut();
        let enum_rc =
            unsafe { FwpmFilterCreateEnumHandle0(engine, ptr::null(), &mut enum_handle) };
        if enum_rc == 0 && !enum_handle.is_null() {
            let mut ids_to_delete = Vec::new();
            loop {
                let mut entries: *mut *mut FwpmFilter0 = ptr::null_mut();
                let mut count: u32 = 0;
                let rc = unsafe {
                    FwpmFilterEnum0(engine, enum_handle, 512, &mut entries, &mut count)
                };
                if rc != 0 || count == 0 || entries.is_null() {
                    if !entries.is_null() {
                        let mut raw = entries as *mut c_void;
                        unsafe { FwpmFreeMemory0(&mut raw) };
                    }
                    break;
                }
                unsafe {
                    for i in 0..(count as usize) {
                        let item = *entries.add(i);
                        if !item.is_null() && (*item).sub_layer_key == HIDDIFY_SUBLAYER_GUID {
                            ids_to_delete.push((*item).filter_id);
                        }
                    }
                    let mut raw = entries as *mut c_void;
                    FwpmFreeMemory0(&mut raw);
                }
            }
            unsafe {
                let _ = FwpmFilterDestroyEnumHandle0(engine, enum_handle);
                for id in ids_to_delete {
                    let _ = FwpmFilterDeleteById0(engine, id);
                }
            }
        }

        let sub_rc = unsafe { FwpmSubLayerDeleteByKey0(engine, &HIDDIFY_SUBLAYER_GUID) };
        if sub_rc != 0 && sub_rc != FWP_E_SUBLAYER_NOT_FOUND {
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmSubLayerDeleteByKey0 failed: 0x{sub_rc:08x}"),
            });
        }
        Ok(())
    }

    /// Deletes ALL WFP filters attached to `HIDDIFY_SUBLAYER_GUID` by enumerating live BFE filters
    /// directly (never relying solely on `firewall_state.json`), then deletes the sublayer.
    pub fn remove_all(working_dir: &Path) -> Result<(), FirewallError> {
        if let Ok(mut guard) = DYNAMIC_SESSION_HANDLE.lock() {
            if *guard != 0 {
                unsafe {
                    let _ = FwpmEngineClose0(*guard as *mut c_void);
                }
                *guard = 0;
            }
        }
        let engine = open_engine(false)?;
        let txn_rc = unsafe { FwpmTransactionBegin0(engine, 0) };
        if txn_rc != 0 {
            unsafe {
                let _ = FwpmEngineClose0(engine);
            }
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmTransactionBegin0 failed: 0x{txn_rc:08x}"),
            });
        }

        if let Err(err) = unsafe { delete_existing_in_txn(engine, working_dir) } {
            unsafe {
                let _ = FwpmTransactionAbort0(engine);
                let _ = FwpmEngineClose0(engine);
            }
            return Err(err);
        }

        let commit_rc = unsafe { FwpmTransactionCommit0(engine) };
        unsafe {
            let _ = FwpmEngineClose0(engine);
        }
        if commit_rc != 0 {
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmTransactionCommit0 failed: 0x{commit_rc:08x}"),
            });
        }
        Ok(())
    }

    pub fn apply_plan(
        policy: &FirewallPolicy,
        plan: &[WfpFilterSpec],
        working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        // Use FWPM_SESSION_FLAG_DYNAMIC when running inside a long-lived process (in-process app or session daemon),
        // NEVER inside a short-lived one-shot `hiddify-firewall-ctl apply` invocation.
        let use_dynamic = policy.mode == KillSwitchMode::Soft && !policy.in_helper_process;
        let persistent_flags = if policy.mode == KillSwitchMode::Strict {
            FWPM_FILTER_FLAG_PERSISTENT
        } else {
            0
        };

        // Close any prior dynamic session BEFORE opening the replacement session so BFE purges
        // the old session's dynamic filters/sublayer instead of returning FWP_E_WRONG_SESSION.
        if let Ok(mut guard) = DYNAMIC_SESSION_HANDLE.lock() {
            if *guard != 0 {
                unsafe {
                    let _ = FwpmEngineClose0(*guard as *mut c_void);
                }
                *guard = 0;
            }
        }

        // When entering a dynamic session (e.g. Strict -> Soft), purge any leftover persistent
        // sublayer/filters on a non-dynamic handle first to avoid FWP_E_DYNAMIC_SESSION_IN_PROGRESS.
        if use_dynamic {
            let _ = remove_all(working_dir);
        }

        let engine = open_engine(use_dynamic)?;

        let txn_rc = unsafe { FwpmTransactionBegin0(engine, 0) };
        if txn_rc != 0 {
            unsafe {
                let _ = FwpmEngineClose0(engine);
            }
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmTransactionBegin0 failed: 0x{txn_rc:08x}"),
            });
        }

        // Replace any remaining persistent filters/sublayer atomically inside the transaction.
        if !use_dynamic {
            if let Err(err) = unsafe { delete_existing_in_txn(engine, working_dir) } {
                unsafe {
                    let _ = FwpmTransactionAbort0(engine);
                    let _ = FwpmEngineClose0(engine);
                }
                return Err(err);
            }
        }

        let sub_name = to_wide("Hiddify KillSwitch Sublayer");
        let sub_desc = to_wide("Hiddify VPN Leak Protection & KillSwitch");
        let sublayer = FwpmSubLayer0 {
            sub_layer_key: HIDDIFY_SUBLAYER_GUID,
            display_data: FwpmDisplayData0 {
                name: sub_name.as_ptr(),
                description: sub_desc.as_ptr(),
            },
            flags: if policy.mode == KillSwitchMode::Strict {
                FWPM_SUBLAYER_FLAG_PERSISTENT
            } else {
                0
            },
            provider_key: ptr::null(),
            provider_data: FwpByteBlob {
                size: 0,
                data: ptr::null_mut(),
            },
            weight: 0xFFFF,
        };
        let sub_rc = unsafe { FwpmSubLayerAdd0(engine, &sublayer, ptr::null()) };
        if sub_rc != 0 && sub_rc != FWP_E_ALREADY_EXISTS {
            unsafe {
                let _ = FwpmTransactionAbort0(engine);
                let _ = FwpmEngineClose0(engine);
            }
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmSubLayerAdd0 failed: 0x{sub_rc:08x}"),
            });
        }

        let require_tun_luid = policy.service_mode.uses_tun()
            && policy.phase == FirewallConnectionPhase::Connected;
        let mut added_ids = Vec::with_capacity(plan.len());
        for spec in plan {
            match add_spec_filters(engine, spec, persistent_flags, require_tun_luid) {
                Ok(ids) => added_ids.extend(ids),
                Err(e) => {
                    unsafe {
                        let _ = FwpmTransactionAbort0(engine);
                        let _ = FwpmEngineClose0(engine);
                    }
                    return Err(e);
                }
            }
        }

        let commit_rc = unsafe { FwpmTransactionCommit0(engine) };
        if commit_rc != 0 {
            unsafe {
                let _ = FwpmTransactionAbort0(engine);
                let _ = FwpmEngineClose0(engine);
            }
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmTransactionCommit0 failed: 0x{commit_rc:08x}"),
            });
        }

        if let Ok(mut guard) = DYNAMIC_SESSION_HANDLE.lock() {
            if *guard != 0 {
                unsafe {
                    let _ = FwpmEngineClose0(*guard as *mut c_void);
                }
                *guard = 0;
            }
            if use_dynamic {
                *guard = engine as usize;
            }
        }
        if !use_dynamic {
            unsafe {
                let _ = FwpmEngineClose0(engine);
            }
        }

        Ok(BackendApplyOutcome {
            active_rule_count: added_ids.len(),
            pf_token: None,
            wfp_filter_ids: added_ids,
        })
    }

    fn layer_guid(layer: WfpLayer) -> Guid {
        match layer {
            WfpLayer::OutboundV4 => FWPM_LAYER_ALE_AUTH_CONNECT_V4,
            WfpLayer::InboundV4 => FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V4,
            WfpLayer::OutboundV6 => FWPM_LAYER_ALE_AUTH_CONNECT_V6,
            WfpLayer::InboundV6 => FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V6,
        }
    }

    fn resolve_candidate_luids(aliases: &[String]) -> Vec<u64> {
        let mut luids = Vec::new();
        for alias in aliases {
            let alias_w = to_wide(alias);
            let mut luid: u64 = 0;
            let rc = unsafe { ConvertInterfaceAliasToLuid(alias_w.as_ptr(), &mut luid) };
            if rc == 0 && luid != 0 && !luids.contains(&luid) {
                luids.push(luid);
            }
        }
        luids
    }

    fn add_spec_filters(
        engine: *mut c_void,
        spec: &WfpFilterSpec,
        filter_flags: u32,
        require_tun_luid: bool,
    ) -> Result<Vec<u64>, FirewallError> {
        if let WfpConditionSpec::LocalInterfaceCandidates { aliases } = &spec.condition {
            let luids = resolve_candidate_luids(aliases);
            if luids.is_empty() {
                if require_tun_luid {
                    return Err(FirewallError::BackendFailure {
                        backend: "windows_wfp".to_string(),
                        message: format!(
                            "unable to resolve active Wintun adapter LUID across {:?}",
                            aliases
                        ),
                    });
                }
                return Ok(Vec::new());
            }
            let mut out = Vec::with_capacity(luids.len());
            for luid in luids {
                let single_spec = WfpFilterSpec {
                    anchor: spec.anchor.clone(),
                    name: spec.name.clone(),
                    weight: spec.weight,
                    action: spec.action,
                    layer: spec.layer,
                    condition: WfpConditionSpec::LocalInterfaceLuid { luid },
                };
                if let Some(id) = add_single_filter(engine, &single_spec, filter_flags)? {
                    out.push(id);
                }
            }
            return Ok(out);
        }

        match add_single_filter(engine, spec, filter_flags)? {
            Some(id) => Ok(vec![id]),
            None => Ok(Vec::new()),
        }
    }

    fn add_single_filter(
        engine: *mut c_void,
        spec: &WfpFilterSpec,
        filter_flags: u32,
    ) -> Result<Option<u64>, FirewallError> {
        let name_w = to_wide(&spec.name);
        let desc_w = to_wide(&spec.anchor);

        let mut conds: Vec<FwpmFilterCondition0> = Vec::new();
        let mut v4_holder = FwpV4AddrAndMask { addr: 0, mask: 0 };
        let mut v6_holder = FwpV6AddrAndMask {
            addr: [0u8; 16],
            prefix_length: 0,
        };
        let luid_holder: u64;
        let mut app_blob_ptr: *mut FwpByteBlob = ptr::null_mut();

        struct AppBlobDrop(*mut FwpByteBlob);
        impl Drop for AppBlobDrop {
            fn drop(&mut self) {
                if !self.0.is_null() {
                    unsafe {
                        let mut raw = self.0 as *mut c_void;
                        FwpmFreeMemory0(&mut raw);
                    }
                }
            }
        }

        match &spec.condition {
            WfpConditionSpec::MatchAll | WfpConditionSpec::LocalInterfaceCandidates { .. } => {}
            WfpConditionSpec::Loopback => {
                conds.push(FwpmFilterCondition0 {
                    field_key: FWPM_CONDITION_FLAGS,
                    match_type: FWP_MATCH_FLAGS_ALL_SET,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_UINT32,
                        value: FwpValueUnion {
                            uint32: FWP_CONDITION_FLAG_IS_LOOPBACK,
                        },
                    },
                });
            }
            WfpConditionSpec::DhcpV4 => {
                // WFP ALE always labels host port as IP_LOCAL_PORT (68) and DHCP server as IP_REMOTE_PORT (67)
                // on both outbound requests and inbound offers/ACKs.
                push_proto_ports(&mut conds, 17, Some(68u16), Some(67u16));
            }
            WfpConditionSpec::DhcpV6 => {
                push_proto_ports(&mut conds, 17, Some(546u16), Some(547u16));
            }
            WfpConditionSpec::IcmpV6Ndp { icmp_type } => {
                // IPPROTO_ICMPV6 = 58; ICMPv6 type uses FWPM_CONDITION_ICMP_TYPE (== IP_LOCAL_PORT GUID)
                push_proto_ports(&mut conds, 58, Some(*icmp_type), None);
            }
            WfpConditionSpec::RemotePort { protocol, port } => {
                push_proto_ports(&mut conds, *protocol, None, Some(*port));
            }
            WfpConditionSpec::RemoteCidr { cidr } => {
                push_cidr_cond(
                    &mut conds,
                    FWPM_CONDITION_IP_REMOTE_ADDRESS,
                    cidr,
                    &mut v4_holder,
                    &mut v6_holder,
                )?;
            }
            WfpConditionSpec::LocalCidr { cidr } => {
                push_cidr_cond(
                    &mut conds,
                    FWPM_CONDITION_IP_LOCAL_ADDRESS,
                    cidr,
                    &mut v4_holder,
                    &mut v6_holder,
                )?;
            }
            WfpConditionSpec::RemoteCidrAndPort {
                cidr,
                protocol,
                port,
            } => {
                push_cidr_cond(
                    &mut conds,
                    FWPM_CONDITION_IP_REMOTE_ADDRESS,
                    cidr,
                    &mut v4_holder,
                    &mut v6_holder,
                )?;
                push_proto_ports(&mut conds, *protocol, None, Some(*port));
            }
            WfpConditionSpec::LocalInterfaceLuid { luid } => {
                luid_holder = *luid;
                conds.push(FwpmFilterCondition0 {
                    field_key: FWPM_CONDITION_IP_LOCAL_INTERFACE,
                    match_type: FWP_MATCH_EQUAL,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_UINT64,
                        value: FwpValueUnion {
                            uint64: &luid_holder,
                        },
                    },
                });
            }
            WfpConditionSpec::AppExecutable { path } => {
                let path_w = to_wide(path);
                let rc = unsafe { FwpmGetAppIdFromFileName0(path_w.as_ptr(), &mut app_blob_ptr) };
                if rc != 0 || app_blob_ptr.is_null() {
                    return Ok(None);
                }
                conds.push(FwpmFilterCondition0 {
                    field_key: FWPM_CONDITION_ALE_APP_ID,
                    match_type: FWP_MATCH_EQUAL,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_BYTE_BLOB_TYPE,
                        value: FwpValueUnion {
                            byte_blob: app_blob_ptr,
                        },
                    },
                });
            }
            WfpConditionSpec::AppExecutableAndPort {
                path,
                protocol,
                port,
            } => {
                let path_w = to_wide(path);
                let rc = unsafe { FwpmGetAppIdFromFileName0(path_w.as_ptr(), &mut app_blob_ptr) };
                if rc != 0 || app_blob_ptr.is_null() {
                    return Ok(None);
                }
                conds.push(FwpmFilterCondition0 {
                    field_key: FWPM_CONDITION_ALE_APP_ID,
                    match_type: FWP_MATCH_EQUAL,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_BYTE_BLOB_TYPE,
                        value: FwpValueUnion {
                            byte_blob: app_blob_ptr,
                        },
                    },
                });
                push_proto_ports(&mut conds, *protocol, None, Some(*port));
            }
        }

        let _blob_guard = AppBlobDrop(app_blob_ptr);

        let filter = FwpmFilter0 {
            filter_key: Guid::default(),
            display_data: FwpmDisplayData0 {
                name: name_w.as_ptr(),
                description: desc_w.as_ptr(),
            },
            flags: filter_flags,
            provider_key: ptr::null(),
            provider_data: FwpByteBlob {
                size: 0,
                data: ptr::null_mut(),
            },
            layer_key: layer_guid(spec.layer),
            sub_layer_key: HIDDIFY_SUBLAYER_GUID,
            weight: FwpValue0 {
                value_type: FWP_UINT8,
                value: FwpValueUnion {
                    uint8: spec.weight,
                },
            },
            num_filter_conditions: conds.len() as u32,
            filter_condition: if conds.is_empty() {
                ptr::null()
            } else {
                conds.as_ptr()
            },
            action: FwpmAction0 {
                action_type: match spec.action {
                    WfpAction::Permit => FWP_ACTION_PERMIT,
                    WfpAction::Block => FWP_ACTION_BLOCK,
                },
                action_union: FwpmActionUnion {
                    filter_type: Guid::default(),
                },
            },
            context: FwpmFilterContext { raw_context: 0 },
            reserved: ptr::null_mut(),
            filter_id: 0,
            effective_weight: FwpValue0 {
                value_type: FWP_EMPTY,
                value: FwpValueUnion { uint8: 0 },
            },
        };

        let mut id: u64 = 0;
        let rc = unsafe { FwpmFilterAdd0(engine, &filter, ptr::null(), &mut id) };
        if rc != 0 {
            return Err(FirewallError::BackendFailure {
                backend: "windows_wfp".to_string(),
                message: format!("FwpmFilterAdd0 ({}) failed: 0x{rc:08x}", spec.name),
            });
        }
        Ok(Some(id))
    }

    fn push_proto_ports(
        conds: &mut Vec<FwpmFilterCondition0>,
        protocol: u8,
        local_port: Option<u16>,
        remote_port: Option<u16>,
    ) {
        conds.push(FwpmFilterCondition0 {
            field_key: FWPM_CONDITION_IP_PROTOCOL,
            match_type: FWP_MATCH_EQUAL,
            condition_value: FwpConditionValue0 {
                value_type: FWP_UINT8,
                value: FwpValueUnion { uint8: protocol },
            },
        });
        if let Some(lp) = local_port {
            conds.push(FwpmFilterCondition0 {
                field_key: FWPM_CONDITION_IP_LOCAL_PORT,
                match_type: FWP_MATCH_EQUAL,
                condition_value: FwpConditionValue0 {
                    value_type: FWP_UINT16,
                    value: FwpValueUnion { uint16: lp },
                },
            });
        }
        if let Some(rp) = remote_port {
            conds.push(FwpmFilterCondition0 {
                field_key: FWPM_CONDITION_IP_REMOTE_PORT,
                match_type: FWP_MATCH_EQUAL,
                condition_value: FwpConditionValue0 {
                    value_type: FWP_UINT16,
                    value: FwpValueUnion { uint16: rp },
                },
            });
        }
    }

    fn push_cidr_cond(
        conds: &mut Vec<FwpmFilterCondition0>,
        field_key: Guid,
        cidr_str: &str,
        v4_holder: &mut FwpV4AddrAndMask,
        v6_holder: &mut FwpV6AddrAndMask,
    ) -> Result<(), FirewallError> {
        let parsed = parse_ip_or_cidr(cidr_str)?;
        match parsed.network_addr() {
            IpAddr::V4(v4) => {
                v4_holder.addr = u32::from(v4);
                v4_holder.mask = u32::from(parsed.ipv4_mask().unwrap_or_else(|| v4));
                conds.push(FwpmFilterCondition0 {
                    field_key,
                    match_type: FWP_MATCH_EQUAL,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_V4_ADDR_MASK,
                        value: FwpValueUnion {
                            v4_addr_mask: v4_holder,
                        },
                    },
                });
            }
            IpAddr::V6(v6) => {
                v6_holder.addr = v6.octets();
                v6_holder.prefix_length = parsed.prefix_len;
                conds.push(FwpmFilterCondition0 {
                    field_key,
                    match_type: FWP_MATCH_EQUAL,
                    condition_value: FwpConditionValue0 {
                        value_type: FWP_V6_ADDR_MASK,
                        value: FwpValueUnion {
                            v6_addr_mask: v6_holder,
                        },
                    },
                });
            }
        }
        Ok(())
    }
}
