//! Apple `NEPacketTunnelProvider` (iOS & signed macOS SystemExtension) and Android `VpnService`
//! lockdown policy backend.
//!
//! On sandboxed iOS, Android, and non-root signed macOS builds, packet filtering is enforced inside
//! the OS tunnel provider (`includeAllNetworks`, `excludeLocalNetworks`, `enforceRoutes`, and Android
//! Always-on VPN lockdown) rather than raw root `pfctl`/`nft`.

use std::path::Path;

use crate::backends::{build_rule_preview, BackendApplyOutcome, FirewallBackend};
use crate::model::{
    FirewallBackendKind, FirewallError, FirewallPolicy, RuleAnchorPreview, RulePreview,
};

#[derive(Debug, Clone)]
pub struct MobileNeBackend {
    kind: FirewallBackendKind,
}

impl MobileNeBackend {
    pub const fn new(kind: FirewallBackendKind) -> Self {
        Self { kind }
    }
}

impl FirewallBackend for MobileNeBackend {
    fn kind(&self) -> FirewallBackendKind {
        self.kind
    }

    fn is_supported(&self) -> bool {
        self.kind != FirewallBackendKind::Unsupported
    }

    fn render_preview(&self, policy: &FirewallPolicy) -> Result<RulePreview, FirewallError> {
        let mp = policy.compute_mobile_policy();
        let anchors = vec![
            RuleAnchorPreview {
                name: "includeAllNetworks".to_string(),
                description: "Force all system traffic into tunnel provider".to_string(),
                enabled: mp.include_all_networks,
                content: format!("includeAllNetworks = {}", mp.include_all_networks),
            },
            RuleAnchorPreview {
                name: "excludeLocalNetworks".to_string(),
                description: "Exempt RFC1918/Bonjour local LAN traffic when Allow LAN is on"
                    .to_string(),
                enabled: mp.exclude_local_networks,
                content: format!("excludeLocalNetworks = {}", mp.exclude_local_networks),
            },
            RuleAnchorPreview {
                name: "enforceRoutes".to_string(),
                description: "Enforce tunnel DNS & route precedence (prevent split-DNS leaks)"
                    .to_string(),
                enabled: mp.enforce_routes,
                content: format!("enforceRoutes = {}", mp.enforce_routes),
            },
        ];
        let script = serde_json::to_string_pretty(&mp)?;
        Ok(build_rule_preview(self.kind, policy, anchors, script))
    }

    fn is_installed(&self, working_dir: &Path) -> bool {
        crate::state::load_state(working_dir)
            .map(|s| s.active && s.backend == self.kind)
            .unwrap_or(false)
    }

    fn apply(
        &self,
        policy: &FirewallPolicy,
        _working_dir: &Path,
    ) -> Result<BackendApplyOutcome, FirewallError> {
        let mp = policy.compute_mobile_policy();
        let count = usize::from(mp.include_all_networks)
            + usize::from(mp.exclude_local_networks)
            + usize::from(mp.enforce_routes);
        Ok(BackendApplyOutcome {
            active_rule_count: count,
            pf_token: None,
            wfp_filter_ids: Vec::new(),
        })
    }

    fn remove(&self, _working_dir: &Path) -> Result<(), FirewallError> {
        Ok(())
    }
}
