//! Pluggable firewall backend trait and host/target backend selector.

pub mod linux_iptables;
pub mod linux_nft;
pub mod macos_pf;
pub mod mobile_ne;
pub mod windows_wfp;

use std::path::Path;

use crate::model::{
    FirewallBackendKind, FirewallError, FirewallPolicy, RuleAnchorPreview, RulePreview,
};

/// Result of applying a firewall ruleset in the kernel.
#[derive(Debug, Clone, Default)]
pub struct BackendApplyOutcome {
    pub active_rule_count: usize,
    pub pf_token: Option<String>,
    pub wfp_filter_ids: Vec<u64>,
}

/// Platform firewall backend contract.
/// Every backend supports deterministic `render_preview` on ANY host OS (enabling full cross-platform
/// unit testing of PF, nftables, iptables, WFP, and NetworkExtension rules), while `apply`, `remove`,
/// `emergency_reset`, and `is_installed` execute against the live host OS.
pub trait FirewallBackend: Send + Sync {
    fn kind(&self) -> FirewallBackendKind;

    fn is_supported(&self) -> bool;

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError>;

    fn is_installed(&self, working_dir: &Path) -> bool;

    fn apply(
        &self,
        policy: &FirewallPolicy,
        working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError>;

    fn remove(&self, working_dir: &Path) -> Result<(), FirewallError>;

    fn emergency_reset(&self, working_dir: &Path) -> Result<(), FirewallError> {
        self.remove(working_dir)
    }
}

/// Helper to assemble a `RulePreview` from ordered anchor descriptors.
pub fn build_rule_preview(
    backend: FirewallBackendKind,
    policy: &FirewallPolicy,
    anchors: Vec<RuleAnchorPreview>,
    rendered_script: String,
) -> RulePreview {
    RulePreview {
        ok: true,
        backend,
        should_activate: policy.should_activate(),
        anchors,
        rendered_script,
        mobile_policy: policy.compute_mobile_policy(),
        error: None,
    }
}

/// Selects the active host firewall backend for `policy`.
pub fn select_host_backend(policy: &FirewallPolicy) -> Box<dyn FirewallBackend> {
    #[cfg(target_os = "macos")]
    {
        if policy.use_apple_network_extension {
            return Box::new(mobile_ne::MobileNeBackend::new(
                FirewallBackendKind::MacosNetworkExtension,
            ));
        }
        return Box::new(macos_pf::MacosPfBackend::new());
    }
    #[cfg(target_os = "ios")]
    {
        let _ = policy;
        return Box::new(mobile_ne::MobileNeBackend::new(
            FirewallBackendKind::IosNetworkExtension,
        ));
    }
    #[cfg(target_os = "android")]
    {
        let _ = policy;
        return Box::new(mobile_ne::MobileNeBackend::new(
            FirewallBackendKind::AndroidVpnLockdown,
        ));
    }
    #[cfg(target_os = "linux")]
    {
        let _ = policy;
        if linux_nft::LinuxNftBackend::is_nft_binary_available() {
            return Box::new(linux_nft::LinuxNftBackend::new());
        }
        return Box::new(linux_iptables::LinuxIptablesBackend::new());
    }
    #[cfg(target_os = "windows")]
    {
        let _ = policy;
        return Box::new(windows_wfp::WindowsWfpBackend::new());
    }
    #[cfg(not(any(
        target_os = "macos",
        target_os = "ios",
        target_os = "android",
        target_os = "linux",
        target_os = "windows"
    )))]
    {
        let _ = policy;
        Box::new(mobile_ne::MobileNeBackend::new(
            FirewallBackendKind::Unsupported,
        ))
    }
}

/// Instantiates a specific backend by `FirewallBackendKind` (used for cross-platform rule preview & tests).
pub fn backend_by_kind(kind: FirewallBackendKind) -> Box<dyn FirewallBackend> {
    match kind {
        FirewallBackendKind::MacosPf => Box::new(macos_pf::MacosPfBackend::new()),
        FirewallBackendKind::LinuxNftables => Box::new(linux_nft::LinuxNftBackend::new()),
        FirewallBackendKind::LinuxIptables => Box::new(linux_iptables::LinuxIptablesBackend::new()),
        FirewallBackendKind::WindowsWfp => Box::new(windows_wfp::WindowsWfpBackend::new()),
        FirewallBackendKind::MacosNetworkExtension
        | FirewallBackendKind::IosNetworkExtension
        | FirewallBackendKind::AndroidVpnLockdown
        | FirewallBackendKind::Unsupported => Box::new(mobile_ne::MobileNeBackend::new(kind)),
    }
}
