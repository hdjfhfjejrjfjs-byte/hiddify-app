//! Domain models, errors, state-machine predicates, and JSON DTOs for `hiddify-firewall`.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Firewall / KillSwitch operating mode (modeled after Amnezia's Auto/Soft vs Always-On/Strict).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum KillSwitchMode {
    /// Disabled: no host firewall rules or strict tunnel flags are enforced.
    #[default]
    Off,
    /// Soft (Session-bound): active while connecting, connected, reconnecting, or after an
    /// unexpected drop; automatically removed on user-initiated disconnect or clean app exit.
    Soft,
    /// Strict (Always-On Lockdown): blocks all non-tunnel traffic even when disconnected
    /// (`disableAllTraffic`) on desktop host firewalls; enables On-Demand / lockdown on mobile/NE.
    Strict,
}

impl KillSwitchMode {
    pub fn from_str_lossy(value: &str) -> Self {
        match value.trim().to_ascii_lowercase().as_str() {
            "soft" | "auto" | "session" => Self::Soft,
            "strict" | "always" | "always_on" | "lockdown" => Self::Strict,
            _ => Self::Off,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Soft => "soft",
            Self::Strict => "strict",
        }
    }
}

/// Active Hiddify connection lifecycle phase as observed by the firewall controller.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FirewallConnectionPhase {
    #[default]
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
}

impl FirewallConnectionPhase {
    pub fn from_str_lossy(value: &str) -> Self {
        match value.trim().to_ascii_lowercase().as_str() {
            "connecting" | "starting" => Self::Connecting,
            "connected" | "started" => Self::Connected,
            "reconnecting" | "waiting" => Self::Reconnecting,
            _ => Self::Disconnected,
        }
    }
}

/// Hiddify inbound routing mode (`ServiceMode` in Dart).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FirewallServiceMode {
    /// Full Layer-3 TUN / Router capture (`utun*` / `tun*` / Wintun).
    #[default]
    Tun,
    /// OS system HTTP/SOCKS proxy pointing to Hiddify core's local mixed inbound.
    SystemProxy,
    /// Local mixed inbound port only (no OS proxy or TUN device).
    ProxyOnly,
}

impl FirewallServiceMode {
    pub fn from_hiddify_key(value: &str) -> Self {
        match value.trim().to_ascii_lowercase().as_str() {
            "vpn" | "tun" | "router" => Self::Tun,
            "system-proxy" | "system_proxy" | "systemproxy" => Self::SystemProxy,
            "proxy" | "proxy-only" | "proxy_only" | "proxyonly" => Self::ProxyOnly,
            _ => Self::Tun,
        }
    }

    pub const fn uses_tun(self) -> bool {
        matches!(self, Self::Tun)
    }
}

/// Concrete OS enforcement backend selected for the current host/runtime.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FirewallBackendKind {
    MacosPf,
    MacosNetworkExtension,
    LinuxNftables,
    LinuxIptables,
    WindowsWfp,
    IosNetworkExtension,
    AndroidVpnLockdown,
    #[default]
    Unsupported,
}

impl FirewallBackendKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::MacosPf => "macos_pf",
            Self::MacosNetworkExtension => "macos_network_extension",
            Self::LinuxNftables => "linux_nftables",
            Self::LinuxIptables => "linux_iptables",
            Self::WindowsWfp => "windows_wfp",
            Self::IosNetworkExtension => "ios_network_extension",
            Self::AndroidVpnLockdown => "android_vpn_lockdown",
            Self::Unsupported => "unsupported",
        }
    }

    pub const fn is_desktop_host_firewall(self) -> bool {
        matches!(
            self,
            Self::MacosPf | Self::LinuxNftables | Self::LinuxIptables | Self::WindowsWfp
        )
    }
}

/// Platform tunnel lockdown flags mapped for Apple `NEPacketTunnelProvider` and Android `VpnService`.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileTunnelPolicy {
    pub include_all_networks: bool,
    pub exclude_local_networks: bool,
    pub enforce_routes: bool,
    pub android_always_on_recommended: bool,
    pub strict_lockdown_notice: bool,
}

fn default_true() -> bool {
    true
}

/// Complete declarative firewall policy passed from Flutter / CLI to the Rust engine.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FirewallPolicy {
    pub working_dir: String,
    #[serde(default)]
    pub mode: KillSwitchMode,
    #[serde(default)]
    pub phase: FirewallConnectionPhase,
    /// True when transitioning to `Disconnected` due to explicit user action or clean app exit.
    /// When false in `Soft` mode, rules remain active to prevent leaks after an unexpected tunnel drop.
    #[serde(default = "default_true")]
    pub user_initiated_disconnect: bool,
    #[serde(default)]
    pub service_mode: FirewallServiceMode,
    #[serde(default = "default_true")]
    pub allow_lan: bool,
    #[serde(default = "default_true")]
    pub block_ipv6: bool,
    #[serde(default = "default_true")]
    pub dns_leak_protection: bool,
    /// Optional TUN device name or wildcard (e.g. `"utun+"`, `"tun+"`, `"tun0"`).
    #[serde(default)]
    pub tun_interface: Option<String>,
    /// Optional Windows network adapter LUID when known.
    #[serde(default)]
    pub tun_adapter_luid: Option<u64>,
    /// Remote VPN / proxy / multi-hop server IPs allowed outbound outside the tunnel (`110.allowNets`).
    #[serde(default)]
    pub allowed_endpoints: Vec<String>,
    /// User-configured split-tunnel bypass IPs or CIDRs (`110.allowNets`).
    #[serde(default)]
    pub allowed_cidrs: Vec<String>,
    /// Explicit destination IPs or CIDRs to reject (`120.blockNets`).
    #[serde(default)]
    pub blocked_cidrs: Vec<String>,
    /// Allowed DNS server IPs (`320.allowDNS`), e.g. sing-box TUN hijack DNS `172.19.0.2`.
    #[serde(default)]
    pub allowed_dns: Vec<String>,
    /// Legacy single core executable path (merged with `core_executable_paths`).
    #[serde(default)]
    pub core_executable_path: Option<String>,
    /// Absolute paths to Hiddify core engine binaries (`HiddifyCore.exe`, `HiddifyCli.exe`, `HiddifyCoreEngine.exe`).
    #[serde(default)]
    pub core_executable_paths: Vec<String>,
    /// Optional local mixed proxy port (`127.0.0.1:<port>`) used in `SystemProxy` / `ProxyOnly` modes.
    #[serde(default)]
    pub local_proxy_port: Option<u16>,
    /// True when running under signed Apple NetworkExtension (`SystemExtension` on macOS or iOS).
    #[serde(default)]
    pub use_apple_network_extension: bool,
    /// Whether the engine may spawn an OS elevation prompt (`pkexec`/`osascript`/UAC) if unprivileged.
    #[serde(default)]
    pub elevate_if_needed: bool,
    /// Optional path to `hiddify-firewall-ctl` helper binary for privileged daemon/CLI execution.
    #[serde(default)]
    pub helper_binary_path: Option<String>,
    /// True when invoked from a short-lived one-shot CLI process (disables WFP `DYNAMIC` session flag
    /// so filters are not immediately reaped when the CLI process exits).
    #[serde(default)]
    pub in_helper_process: bool,
    /// True when invoked inside the long-lived privileged firewall session daemon (prevents recursive
    /// daemon dispatch while keeping WFP `DYNAMIC` session semantics alive for `Soft` mode).
    #[serde(default)]
    pub in_daemon_process: bool,
}

impl Default for FirewallPolicy {
    fn default() -> Self {
        Self {
            working_dir: String::new(),
            mode: KillSwitchMode::Off,
            phase: FirewallConnectionPhase::Disconnected,
            user_initiated_disconnect: true,
            service_mode: FirewallServiceMode::Tun,
            allow_lan: true,
            block_ipv6: true,
            dns_leak_protection: true,
            tun_interface: None,
            tun_adapter_luid: None,
            allowed_endpoints: Vec::new(),
            allowed_cidrs: Vec::new(),
            blocked_cidrs: Vec::new(),
            allowed_dns: Vec::new(),
            core_executable_path: None,
            core_executable_paths: Vec::new(),
            local_proxy_port: None,
            use_apple_network_extension: false,
            elevate_if_needed: false,
            helper_binary_path: None,
            in_helper_process: false,
            in_daemon_process: false,
        }
    }
}

impl FirewallPolicy {
    /// True when host backend + service mode can safely isolate core/tunnel traffic without
    /// blackholing the proxy engine itself.
    /// - Mobile / Apple NE backends manage per-tunnel routing in OS sandbox.
    /// - Windows WFP supports exact `AppId` executable exemptions even in SystemProxy/Proxy modes.
    /// - macOS PF (root `user root`) and Linux netfilter (`tun*` / `0x2024` mark) require a TUN
    ///   interface or privileged tunnel engine in `Soft` mode; activating `100.blockAll` in plain
    ///   unprivileged Proxy/SystemProxy mode blocks the core's own upstream/direct sockets.
    pub fn supports_service_mode(&self, backend: FirewallBackendKind) -> bool {
        if !backend.is_desktop_host_firewall() || self.service_mode.uses_tun() {
            return true;
        }
        match backend {
            FirewallBackendKind::WindowsWfp => !self.effective_core_paths().is_empty(),
            _ => false,
        }
    }

    /// Determines whether the KillSwitch rule hierarchy should be enforced for this state.
    pub fn should_activate(&self) -> bool {
        match self.mode {
            KillSwitchMode::Off => false,
            KillSwitchMode::Strict => true,
            KillSwitchMode::Soft => match self.phase {
                FirewallConnectionPhase::Connecting
                | FirewallConnectionPhase::Connected
                | FirewallConnectionPhase::Reconnecting => true,
                FirewallConnectionPhase::Disconnected => !self.user_initiated_disconnect,
            },
        }
    }

    /// True when `Strict` mode intends to block traffic while disconnected.
    pub fn is_strict_lockdown(&self) -> bool {
        self.mode == KillSwitchMode::Strict && self.phase == FirewallConnectionPhase::Disconnected
    }

    /// True only when a desktop host firewall is actively enforcing disconnected `Strict` lockdown.
    /// Mobile / Apple NE sandboxes cannot block host traffic after manual disconnect unless OS-level
    /// Always-On Lockdown is separately active.
    pub fn is_enforced_strict_lockdown(&self, backend: FirewallBackendKind, active: bool) -> bool {
        active && backend.is_desktop_host_firewall() && self.is_strict_lockdown()
    }

    /// Deduplicated list of configured core engine binary paths.
    pub fn effective_core_paths(&self) -> Vec<String> {
        let mut set = BTreeSet::new();
        for p in &self.core_executable_paths {
            let trimmed = p.trim();
            if !trimmed.is_empty() {
                set.insert(trimmed.to_string());
            }
        }
        if let Some(single) = self.core_executable_path.as_deref() {
            let trimmed = single.trim();
            if !trimmed.is_empty() {
                set.insert(trimmed.to_string());
            }
        }
        set.into_iter().collect()
    }

    /// Computes Apple `NEPacketTunnelProvider` / Android `VpnService` lockdown flags.
    /// Both `Soft` and `Strict` enforce `include_all_networks` while the tunnel is active;
    /// `Strict` additionally enables Always-On / On-Demand lockdown across disconnects.
    pub fn compute_mobile_policy(&self) -> MobileTunnelPolicy {
        let active_mode = self.mode != KillSwitchMode::Off;
        let uses_tun = self.service_mode.uses_tun();
        let include_all = active_mode && uses_tun;
        MobileTunnelPolicy {
            include_all_networks: include_all,
            exclude_local_networks: include_all && self.allow_lan,
            enforce_routes: include_all && self.dns_leak_protection,
            android_always_on_recommended: self.mode == KillSwitchMode::Strict,
            strict_lockdown_notice: self.is_strict_lockdown(),
        }
    }
}

/// Request payload for `disable` FFI / CLI calls.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DisableFirewallRequest {
    pub working_dir: String,
    #[serde(default)]
    pub elevate_if_needed: bool,
    #[serde(default)]
    pub helper_binary_path: Option<String>,
}

/// Request payload for `reconcile_startup` FFI calls.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReconcileStartupRequest {
    pub working_dir: String,
    #[serde(default)]
    pub configured_mode: KillSwitchMode,
    #[serde(default)]
    pub current_phase: FirewallConnectionPhase,
    #[serde(default)]
    pub service_mode: FirewallServiceMode,
    #[serde(default = "default_true")]
    pub allow_lan: bool,
    #[serde(default = "default_true")]
    pub block_ipv6: bool,
    #[serde(default = "default_true")]
    pub dns_leak_protection: bool,
    #[serde(default)]
    pub allowed_endpoints: Vec<String>,
    #[serde(default)]
    pub allowed_cidrs: Vec<String>,
    #[serde(default)]
    pub blocked_cidrs: Vec<String>,
    #[serde(default)]
    pub allowed_dns: Vec<String>,
    #[serde(default)]
    pub core_executable_paths: Vec<String>,
    #[serde(default)]
    pub local_proxy_port: Option<u16>,
    #[serde(default)]
    pub use_apple_network_extension: bool,
    #[serde(default)]
    pub elevate_if_needed: bool,
    #[serde(default)]
    pub helper_binary_path: Option<String>,
}

impl Default for ReconcileStartupRequest {
    fn default() -> Self {
        Self {
            working_dir: String::new(),
            configured_mode: KillSwitchMode::Off,
            current_phase: FirewallConnectionPhase::Disconnected,
            service_mode: FirewallServiceMode::Tun,
            allow_lan: true,
            block_ipv6: true,
            dns_leak_protection: true,
            allowed_endpoints: Vec::new(),
            allowed_cidrs: Vec::new(),
            blocked_cidrs: Vec::new(),
            allowed_dns: Vec::new(),
            core_executable_paths: Vec::new(),
            local_proxy_port: None,
            use_apple_network_extension: false,
            elevate_if_needed: false,
            helper_binary_path: None,
        }
    }
}

/// Live snapshot returned by `status`, `apply_policy`, `disable`, `emergency_reset`, and `reconcile_startup`.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FirewallStatus {
    pub ok: bool,
    pub supported: bool,
    pub active: bool,
    pub installed_in_kernel: bool,
    pub has_privilege: bool,
    pub elevation_available: bool,
    pub backend: FirewallBackendKind,
    pub mode: KillSwitchMode,
    pub phase: FirewallConnectionPhase,
    pub strict_lockdown: bool,
    pub leftover_recovered: bool,
    pub active_rule_count: usize,
    pub allowed_endpoints: Vec<String>,
    pub mobile_policy: MobileTunnelPolicy,
    pub updated_at_unix_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_error: Option<String>,
}

/// Single anchor/sublayer block inside a `RulePreview`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RuleAnchorPreview {
    pub name: String,
    pub description: String,
    pub enabled: bool,
    pub content: String,
}

/// Human- and test-inspectable rule preview across any backend.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RulePreview {
    pub ok: bool,
    pub backend: FirewallBackendKind,
    pub should_activate: bool,
    pub anchors: Vec<RuleAnchorPreview>,
    pub rendered_script: String,
    pub mobile_policy: MobileTunnelPolicy,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// Errors produced by `hiddify-firewall`.
#[derive(Debug, Error)]
pub enum FirewallError {
    #[error("invalid IP or CIDR '{0}'")]
    InvalidIpOrCidr(String),
    #[error("refusing overly broad bypass network '{0}'")]
    UnsafeBroadNetwork(String),
    #[error("invalid network interface name '{0}'")]
    InvalidInterfaceName(String),
    #[error("invalid executable path '{0}'")]
    InvalidExecutablePath(String),
    #[error("administrator/root privileges required for firewall backend '{0}'")]
    PrivilegeRequired(String),
    #[error("privilege elevation cancelled or refused: {0}")]
    ElevationRefused(String),
    #[error("firewall backend '{backend}' failed: {message}")]
    BackendFailure { backend: String, message: String },
    #[error("state I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("serialization error: {0}")]
    Json(#[from] serde_json::Error),
}
