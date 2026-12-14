//! `hiddify-firewall`: Modular cross-platform VPN KillSwitch & leak-protection engine.
//!
//! Migrates Amnezia VPN's KillSwitch architecture (`Soft` session-bound vs `Strict` always-on
//! lockdown, ordered anchor hierarchy, anti-DNS-leak precedence, LAN toggle, IPv6 leak block,
//! remote endpoint whitelist, and crash leftover recovery) into safe, zero-shell-injection Rust.

pub mod backends;
pub mod daemon;
pub mod endpoint_resolver;
pub mod model;
pub mod privilege;
pub mod state;
pub mod validate;

use std::path::Path;
use std::sync::{Mutex, MutexGuard};

pub use backends::{backend_by_kind, select_host_backend, FirewallBackend};
use daemon::{try_send_daemon_rpc, DaemonCommand};
pub use endpoint_resolver::{
    extract_endpoint_domains_from_config_json, extract_endpoints_from_config_json,
    parse_endpoint_host_ip, parse_endpoint_hostname, resolve_endpoints_from_config_json,
};
pub use model::{
    DisableFirewallRequest, FirewallBackendKind, FirewallConnectionPhase, FirewallError,
    FirewallPolicy, FirewallServiceMode, FirewallStatus, KillSwitchMode, MobileTunnelPolicy,
    ReconcileStartupRequest, RuleAnchorPreview, RulePreview,
};
pub use privilege::{elevation_available, has_firewall_privilege, quote_windows_argv};
use state::{
    clear_state, load_state, macos_dns_backup_path, now_unix_ms, save_state,
    PersistedFirewallState,
};

/// Process-wide serialization lock preventing concurrent Dart isolates or threads from interleaving
/// kernel firewall updates (`pfctl`, `nft`, `iptables-restore`, Win32 WFP) or `firewall_state.json`.
static FIREWALL_OP_LOCK: Mutex<()> = Mutex::new(());

fn lock_firewall_op() -> MutexGuard<'static, ()> {
    FIREWALL_OP_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Queries the current firewall / KillSwitch status for `working_dir`.
pub fn status(working_dir: &str, use_apple_network_extension: bool) -> FirewallStatus {
    let _guard = lock_firewall_op();
    status_unlocked(working_dir, use_apple_network_extension, false)
}

pub(crate) fn status_in_daemon(working_dir: &str) -> FirewallStatus {
    let _guard = lock_firewall_op();
    let use_ne = load_state(Path::new(working_dir))
        .and_then(|s| s.last_policy)
        .map(|p| p.use_apple_network_extension)
        .unwrap_or(false);
    status_unlocked(working_dir, use_ne, true)
}

fn status_unlocked(
    working_dir: &str,
    use_apple_network_extension: bool,
    in_daemon: bool,
) -> FirewallStatus {
    let probe_policy = FirewallPolicy {
        working_dir: working_dir.to_string(),
        use_apple_network_extension,
        ..FirewallPolicy::default()
    };
    let backend = select_host_backend(&probe_policy);
    let wd_path = Path::new(working_dir);

    // If an elevated session daemon is active on desktop, query live kernel status directly from it
    if !in_daemon && backend.kind().is_desktop_host_firewall() && !has_firewall_privilege() {
        if let Some(Ok(daemon_st)) = try_send_daemon_rpc(wd_path, DaemonCommand::Status) {
            return daemon_st;
        }
    }

    let persisted = load_state(wd_path);
    let installed = backend.is_installed(wd_path);
    let has_priv = has_firewall_privilege();
    let elev_avail = elevation_available(None);

    if let Some(st) = persisted {
        let effective_policy = st.last_policy.clone().unwrap_or(FirewallPolicy {
            mode: st.mode,
            phase: st.phase,
            use_apple_network_extension,
            ..FirewallPolicy::default()
        });
        let active = if backend.kind().is_desktop_host_firewall() {
            st.active && (installed || !has_priv)
        } else {
            st.active
        };
        FirewallStatus {
            ok: true,
            supported: backend.is_supported(),
            active,
            installed_in_kernel: installed || (backend.kind().is_desktop_host_firewall() && st.active && !has_priv),
            has_privilege: has_priv,
            elevation_available: elev_avail,
            backend: backend.kind(),
            mode: st.mode,
            phase: st.phase,
            strict_lockdown: effective_policy.is_enforced_strict_lockdown(backend.kind(), active),
            leftover_recovered: false,
            active_rule_count: if active { st.active_rule_count } else { 0 },
            allowed_endpoints: st.allowed_endpoints,
            mobile_policy: effective_policy.compute_mobile_policy(),
            updated_at_unix_ms: st.updated_at_unix_ms,
            last_error: None,
        }
    } else {
        FirewallStatus {
            ok: true,
            supported: backend.is_supported(),
            active: installed,
            installed_in_kernel: installed,
            has_privilege: has_priv,
            elevation_available: elev_avail,
            backend: backend.kind(),
            mode: KillSwitchMode::Off,
            phase: FirewallConnectionPhase::Disconnected,
            strict_lockdown: false,
            leftover_recovered: false,
            active_rule_count: 0,
            allowed_endpoints: Vec::new(),
            mobile_policy: probe_policy.compute_mobile_policy(),
            updated_at_unix_ms: now_unix_ms(),
            last_error: None,
        }
    }
}

/// Applies or updates a declarative `FirewallPolicy` according to its `mode` and `phase`.
pub fn apply_policy(policy: &FirewallPolicy) -> FirewallStatus {
    let _guard = lock_firewall_op();
    apply_policy_unlocked(policy)
}

fn apply_policy_unlocked(policy: &FirewallPolicy) -> FirewallStatus {
    let backend = select_host_backend(policy);
    let wd_path = Path::new(&policy.working_dir);
    let has_priv = has_firewall_privilege();
    let elev_avail = elevation_available(policy.helper_binary_path.as_deref());

    // Validate all CIDRs, endpoints, and interface names upfront before touching OS state
    if let Err(err) = backend.render_preview(policy) {
        return error_status(
            backend.as_ref(),
            policy,
            has_priv,
            elev_avail,
            err.to_string(),
        );
    }

    let non_tun_connected_conflict = policy.mode == KillSwitchMode::Strict
        && policy.phase != FirewallConnectionPhase::Disconnected
        && !policy.supports_service_mode(backend.kind());
    if non_tun_connected_conflict {
        return error_status(
            backend.as_ref(),
            policy,
            has_priv,
            elev_avail,
            "Strict host firewall requires VPN (TUN) mode while connected".to_string(),
        );
    }

    if !policy.should_activate() || (policy.mode == KillSwitchMode::Soft && !policy.supports_service_mode(backend.kind())) {
        let mut st = disable_unlocked(
            &DisableFirewallRequest {
                working_dir: policy.working_dir.clone(),
                elevate_if_needed: policy.elevate_if_needed,
                helper_binary_path: policy.helper_binary_path.clone(),
            },
            policy.in_helper_process || policy.in_daemon_process,
        );
        st.mode = policy.mode;
        st.phase = policy.phase;
        st.mobile_policy = policy.compute_mobile_policy();
        // CRITICAL (`AUDIT-05`): Never overwrite `firewall_state.json` if `disable` failed to remove kernel rules!
        if st.ok {
            let _ = save_state(
                wd_path,
                &PersistedFirewallState {
                    active: false,
                    mode: policy.mode,
                    phase: policy.phase,
                    backend: backend.kind(),
                    pf_token: None,
                    wfp_filter_ids: Vec::new(),
                    active_rule_count: 0,
                    allowed_endpoints: policy.allowed_endpoints.clone(),
                    last_policy: Some(policy.clone()),
                    updated_at_unix_ms: now_unix_ms(),
                },
            );
        }
        return st;
    }

    // Desktop host firewall when main app is unprivileged: route through session daemon (or elevate once)
    if !policy.in_helper_process
        && !policy.in_daemon_process
        && backend.kind().is_desktop_host_firewall()
        && !has_priv
    {
        let mut inner = policy.clone();
        inner.elevate_if_needed = false;
        inner.in_helper_process = false;
        inner.in_daemon_process = false;
        match privilege::dispatch_privileged_command(
            wd_path,
            DaemonCommand::Apply(Box::new(inner)),
            policy.elevate_if_needed,
            policy.helper_binary_path.as_deref(),
        ) {
            Ok(daemon_status) => return daemon_status,
            Err(FirewallError::PrivilegeRequired(_)) if !policy.elevate_if_needed => {
                // Preserve any existing active kernel state in `firewall_state.json`!
                let prev = load_state(wd_path);
                if prev.as_ref().map(|s| !s.active).unwrap_or(true) {
                    let _ = save_state(
                        wd_path,
                        &PersistedFirewallState {
                            active: false,
                            mode: policy.mode,
                            phase: policy.phase,
                            backend: backend.kind(),
                            pf_token: None,
                            wfp_filter_ids: Vec::new(),
                            active_rule_count: 0,
                            allowed_endpoints: policy.allowed_endpoints.clone(),
                            last_policy: Some(policy.clone()),
                            updated_at_unix_ms: now_unix_ms(),
                        },
                    );
                }
                return error_status(
                    backend.as_ref(),
                    policy,
                    has_priv,
                    elev_avail,
                    FirewallError::PrivilegeRequired(backend.kind().as_str().to_string())
                        .to_string(),
                );
            }
            Err(err) => {
                return error_status(
                    backend.as_ref(),
                    policy,
                    has_priv,
                    elev_avail,
                    err.to_string(),
                );
            }
        }
    }

    match backend.apply(policy, wd_path) {
        Ok(outcome) => {
            let now = now_unix_ms();
            let persisted = PersistedFirewallState {
                active: true,
                mode: policy.mode,
                phase: policy.phase,
                backend: backend.kind(),
                pf_token: outcome.pf_token,
                wfp_filter_ids: outcome.wfp_filter_ids,
                active_rule_count: outcome.active_rule_count,
                allowed_endpoints: policy.allowed_endpoints.clone(),
                last_policy: Some(policy.clone()),
                updated_at_unix_ms: now,
            };
            let _ = save_state(wd_path, &persisted);
            FirewallStatus {
                ok: true,
                supported: backend.is_supported(),
                active: true,
                installed_in_kernel: backend.is_installed(wd_path),
                has_privilege: has_priv,
                elevation_available: elev_avail,
                backend: backend.kind(),
                mode: policy.mode,
                phase: policy.phase,
                strict_lockdown: policy.is_enforced_strict_lockdown(backend.kind(), true),
                leftover_recovered: false,
                active_rule_count: outcome.active_rule_count,
                allowed_endpoints: policy.allowed_endpoints.clone(),
                mobile_policy: policy.compute_mobile_policy(),
                updated_at_unix_ms: now,
                last_error: None,
            }
        }
        Err(err) => error_status(
            backend.as_ref(),
            policy,
            has_priv,
            elev_avail,
            err.to_string(),
        ),
    }
}

/// Removes active firewall rules and marks the firewall inactive.
pub fn disable(req: &DisableFirewallRequest) -> FirewallStatus {
    let _guard = lock_firewall_op();
    disable_unlocked(req, false)
}

pub(crate) fn disable_in_daemon(working_dir: &str) -> FirewallStatus {
    let _guard = lock_firewall_op();
    disable_unlocked(
        &DisableFirewallRequest {
            working_dir: working_dir.to_string(),
            elevate_if_needed: false,
            helper_binary_path: None,
        },
        true,
    )
}

fn disable_unlocked(req: &DisableFirewallRequest, in_daemon: bool) -> FirewallStatus {
    let wd_path = Path::new(&req.working_dir);
    let prev = load_state(wd_path);
    let use_ne = prev
        .as_ref()
        .and_then(|s| s.last_policy.as_ref())
        .map(|p| p.use_apple_network_extension)
        .unwrap_or(false);
    let probe = FirewallPolicy {
        working_dir: req.working_dir.clone(),
        use_apple_network_extension: use_ne,
        ..FirewallPolicy::default()
    };
    let backend = select_host_backend(&probe);
    let has_priv = has_firewall_privilege();
    let elev_avail = elevation_available(req.helper_binary_path.as_deref());
    let installed = backend.is_installed(wd_path);
    let prev_active = prev.as_ref().map(|s| s.active).unwrap_or(false);

    if !in_daemon && backend.kind().is_desktop_host_firewall() && !has_priv && (installed || prev_active) {
        match privilege::dispatch_privileged_command(
            wd_path,
            DaemonCommand::Disable,
            req.elevate_if_needed,
            req.helper_binary_path.as_deref(),
        ) {
            Ok(st) => return st,
            Err(err) => {
                // CRITICAL (`AUDIT-05`): Do NOT wipe `firewall_state.json` or return `ok: true`
                // when kernel rules remain installed and we lacked privileges to remove them!
                let mut err_st = error_status(
                    backend.as_ref(),
                    &probe,
                    has_priv,
                    elev_avail,
                    err.to_string(),
                );
                err_st.active = prev_active || installed;
                err_st.installed_in_kernel = prev_active || installed;
                if let Some(ref p) = prev {
                    err_st.mode = p.mode;
                    err_st.phase = p.phase;
                    err_st.strict_lockdown = p.mode == KillSwitchMode::Strict
                        && p.phase == FirewallConnectionPhase::Disconnected;
                }
                return err_st;
            }
        }
    } else if has_priv || !backend.kind().is_desktop_host_firewall() {
        if let Err(err) = backend.remove(wd_path) {
            return error_status(
                backend.as_ref(),
                &probe,
                has_priv,
                elev_avail,
                err.to_string(),
            );
        }
    }

    let now = now_unix_ms();
    let _ = save_state(
        wd_path,
        &PersistedFirewallState {
            active: false,
            mode: KillSwitchMode::Off,
            phase: FirewallConnectionPhase::Disconnected,
            backend: backend.kind(),
            pf_token: None,
            wfp_filter_ids: Vec::new(),
            active_rule_count: 0,
            allowed_endpoints: Vec::new(),
            last_policy: None,
            updated_at_unix_ms: now,
        },
    );

    FirewallStatus {
        ok: true,
        supported: backend.is_supported(),
        active: false,
        installed_in_kernel: backend.is_installed(wd_path),
        has_privilege: has_priv,
        elevation_available: elev_avail,
        backend: backend.kind(),
        mode: KillSwitchMode::Off,
        phase: FirewallConnectionPhase::Disconnected,
        strict_lockdown: false,
        leftover_recovered: false,
        active_rule_count: 0,
        allowed_endpoints: Vec::new(),
        mobile_policy: MobileTunnelPolicy::default(),
        updated_at_unix_ms: now,
        last_error: None,
    }
}

/// Unconditionally flushes all Hiddify firewall anchors/tables/sublayers and clears persisted state.
pub fn emergency_reset(
    working_dir: &str,
    elevate_if_needed: bool,
    helper_binary_path: Option<&str>,
) -> FirewallStatus {
    let _guard = lock_firewall_op();
    emergency_reset_unlocked(working_dir, elevate_if_needed, helper_binary_path, false)
}

pub(crate) fn emergency_reset_in_daemon(working_dir: &str) -> FirewallStatus {
    let _guard = lock_firewall_op();
    emergency_reset_unlocked(working_dir, false, None, true)
}

fn emergency_reset_unlocked(
    working_dir: &str,
    elevate_if_needed: bool,
    helper_binary_path: Option<&str>,
    in_daemon: bool,
) -> FirewallStatus {
    let wd_path = Path::new(working_dir);
    let prev = load_state(wd_path);
    let use_ne = prev
        .as_ref()
        .map(|s| {
            !s.backend.is_desktop_host_firewall()
                || s.last_policy
                    .as_ref()
                    .map(|p| p.use_apple_network_extension)
                    .unwrap_or(false)
        })
        .unwrap_or(false);
    let probe = FirewallPolicy {
        working_dir: working_dir.to_string(),
        use_apple_network_extension: use_ne,
        ..FirewallPolicy::default()
    };
    let backend = select_host_backend(&probe);
    let has_priv = has_firewall_privilege();
    let elev_avail = elevation_available(helper_binary_path);

    if backend.kind().is_desktop_host_firewall() && !has_priv {
        let installed = backend.is_installed(wd_path);
        let prev_host_active = prev
            .as_ref()
            .map(|s| s.active && s.backend.is_desktop_host_firewall())
            .unwrap_or(false)
            || macos_dns_backup_path(wd_path).exists();
        if !in_daemon && (installed || prev_host_active || elevate_if_needed) {
            match privilege::dispatch_privileged_command(
                wd_path,
                DaemonCommand::EmergencyReset,
                elevate_if_needed,
                helper_binary_path,
            ) {
                Ok(st) => return st,
                Err(err) => {
                    return error_status(
                        backend.as_ref(),
                        &probe,
                        has_priv,
                        elev_avail,
                        err.to_string(),
                    );
                }
            }
        }
        if !installed && !prev_host_active {
            let _ = clear_state(wd_path);
            return FirewallStatus {
                ok: true,
                supported: backend.is_supported(),
                active: false,
                installed_in_kernel: false,
                has_privilege: has_priv,
                elevation_available: elev_avail,
                backend: backend.kind(),
                mode: KillSwitchMode::Off,
                phase: FirewallConnectionPhase::Disconnected,
                strict_lockdown: false,
                leftover_recovered: false,
                active_rule_count: 0,
                allowed_endpoints: Vec::new(),
                mobile_policy: MobileTunnelPolicy::default(),
                updated_at_unix_ms: now_unix_ms(),
                last_error: None,
            };
        }
    }

    let reset_res = backend.emergency_reset(wd_path);
    if reset_res.is_ok() {
        let _ = clear_state(wd_path);
    }
    let now = now_unix_ms();

    match reset_res {
        Ok(()) => FirewallStatus {
            ok: true,
            supported: backend.is_supported(),
            active: false,
            installed_in_kernel: backend.is_installed(wd_path),
            has_privilege: has_priv,
            elevation_available: elev_avail,
            backend: backend.kind(),
            mode: KillSwitchMode::Off,
            phase: FirewallConnectionPhase::Disconnected,
            strict_lockdown: false,
            leftover_recovered: false,
            active_rule_count: 0,
            allowed_endpoints: Vec::new(),
            mobile_policy: MobileTunnelPolicy::default(),
            updated_at_unix_ms: now,
            last_error: None,
        },
        Err(err) => error_status(
            backend.as_ref(),
            &probe,
            has_priv,
            elev_avail,
            err.to_string(),
        ),
    }
}

/// Reconciles persisted state and live kernel rules at app startup (`AUDIT-08` & `AUDIT-20`):
/// - If a VPN tunnel is ALREADY running (`current_phase != Disconnected`), syncs active `Soft`/`Strict`
///   rules with `current_phase` instead of tearing down active tunnel protection!
/// - When truly `Disconnected`, cleans up orphaned `Soft` rules left behind by a crash or enforces
///   `Strict` lockdown (including `blocked_cidrs`).
pub fn reconcile_startup(req: &ReconcileStartupRequest) -> FirewallStatus {
    let _guard = lock_firewall_op();
    let wd_path = Path::new(&req.working_dir);
    let prev = load_state(wd_path);

    let policy = FirewallPolicy {
        working_dir: req.working_dir.clone(),
        mode: req.configured_mode,
        phase: req.current_phase,
        user_initiated_disconnect: req.current_phase == FirewallConnectionPhase::Disconnected,
        service_mode: req.service_mode,
        allow_lan: req.allow_lan,
        block_ipv6: req.block_ipv6,
        dns_leak_protection: req.dns_leak_protection,
        allowed_endpoints: req.allowed_endpoints.clone(),
        allowed_cidrs: req.allowed_cidrs.clone(),
        blocked_cidrs: req.blocked_cidrs.clone(),
        allowed_dns: req.allowed_dns.clone(),
        core_executable_paths: req.core_executable_paths.clone(),
        local_proxy_port: req.local_proxy_port,
        use_apple_network_extension: req.use_apple_network_extension,
        elevate_if_needed: req.elevate_if_needed,
        helper_binary_path: req.helper_binary_path.clone(),
        ..FirewallPolicy::default()
    };

    // Case 1: Strict mode (any phase) OR Soft mode while a persistent VPN is already running!
    if policy.should_activate() {
        return apply_policy_unlocked(&policy);
    }

    // Case 2: Mode is Off, OR Mode is Soft while VPN is Disconnected -> check for crash leftovers
    let backend = select_host_backend(&policy);
    let installed = backend.is_installed(wd_path);
    let had_leftover = prev.as_ref().map(|s| s.active).unwrap_or(false)
        || installed
        || macos_dns_backup_path(wd_path).exists();

    if had_leftover {
        let mut st = disable_unlocked(
            &DisableFirewallRequest {
                working_dir: req.working_dir.clone(),
                elevate_if_needed: req.elevate_if_needed,
                helper_binary_path: req.helper_binary_path.clone(),
            },
            false,
        );
        st.mode = req.configured_mode;
        st.phase = req.current_phase;
        st.leftover_recovered = st.ok;
        st.mobile_policy = policy.compute_mobile_policy();
        return st;
    }

    let mut st = status_unlocked(&req.working_dir, req.use_apple_network_extension, false);
    st.mode = req.configured_mode;
    st.phase = req.current_phase;
    st.mobile_policy = policy.compute_mobile_policy();
    st
}

/// Generates an inspectable rule preview for `policy` (optionally targeting a specific `backend`).
pub fn preview_rules(
    policy: &FirewallPolicy,
    override_backend: Option<FirewallBackendKind>,
) -> RulePreview {
    let backend = match override_backend {
        Some(kind) => backend_by_kind(kind),
        None => select_host_backend(policy),
    };
    match backend.render_preview(policy) {
        Ok(preview) => preview,
        Err(err) => RulePreview {
            ok: false,
            backend: backend.kind(),
            should_activate: policy.should_activate(),
            anchors: Vec::new(),
            rendered_script: String::new(),
            mobile_policy: policy.compute_mobile_policy(),
            error: Some(err.to_string()),
        },
    }
}

fn error_status(
    backend: &dyn FirewallBackend,
    policy: &FirewallPolicy,
    has_priv: bool,
    elev_avail: bool,
    err_msg: String,
) -> FirewallStatus {
    let wd_path = Path::new(&policy.working_dir);
    FirewallStatus {
        ok: false,
        supported: backend.is_supported(),
        active: false,
        installed_in_kernel: backend.is_installed(wd_path),
        has_privilege: has_priv,
        elevation_available: elev_avail,
        backend: backend.kind(),
        mode: policy.mode,
        phase: policy.phase,
        strict_lockdown: false,
        leftover_recovered: false,
        active_rule_count: 0,
        allowed_endpoints: policy.allowed_endpoints.clone(),
        mobile_policy: policy.compute_mobile_policy(),
        updated_at_unix_ms: now_unix_ms(),
        last_error: Some(err_msg),
    }
}
