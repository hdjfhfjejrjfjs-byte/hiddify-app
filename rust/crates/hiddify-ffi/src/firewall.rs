//! `hiddify-firewall` panic-safe C-ABI exports exposed through `libhiddify_rust`.

use std::ffi::c_char;

use hiddify_firewall::{
    DisableFirewallRequest, FirewallBackendKind, FirewallPolicy, FirewallStatus,
    ReconcileStartupRequest, RulePreview,
};
use serde_json::Value;

use crate::{cstr_to_str, ffi_string};

fn parse_backend_override(raw: Option<&str>) -> Option<FirewallBackendKind> {
    match raw?.trim().to_ascii_lowercase().as_str() {
        "macos_pf" => Some(FirewallBackendKind::MacosPf),
        "macos_network_extension" => Some(FirewallBackendKind::MacosNetworkExtension),
        "linux_nftables" => Some(FirewallBackendKind::LinuxNftables),
        "linux_iptables" => Some(FirewallBackendKind::LinuxIptables),
        "windows_wfp" => Some(FirewallBackendKind::WindowsWfp),
        "ios_network_extension" => Some(FirewallBackendKind::IosNetworkExtension),
        "android_vpn_lockdown" => Some(FirewallBackendKind::AndroidVpnLockdown),
        _ => None,
    }
}

fn json_error_status(err: impl ToString) -> Option<String> {
    let st = FirewallStatus {
        ok: false,
        last_error: Some(err.to_string()),
        ..FirewallStatus::default()
    };
    serde_json::to_string(&st).ok()
}

/// Queries live firewall / KillSwitch status.
/// Accepts either `{"workingDir": "...", "useAppleNetworkExtension": bool}` or a plain directory path.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_status_json(request_json: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let input = cstr_to_str(request_json)?.trim();
        let (working_dir, use_ne) = if input.starts_with('{') {
            match serde_json::from_str::<Value>(input) {
                Ok(v) => (
                    v.get("workingDir")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    v.get("useAppleNetworkExtension")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                ),
                Err(e) => return json_error_status(e),
            }
        } else {
            (input.to_string(), false)
        };
        let st = hiddify_firewall::status(&working_dir, use_ne);
        serde_json::to_string(&st).ok()
    })
}

/// Applies or updates a declarative `FirewallPolicy` JSON object, returning `FirewallStatus` JSON.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_apply_policy_json(
    policy_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(policy_json)?;
        let policy: FirewallPolicy = match serde_json::from_str(raw) {
            Ok(p) => p,
            Err(e) => return json_error_status(e),
        };
        let st = hiddify_firewall::apply_policy(&policy);
        serde_json::to_string(&st).ok()
    })
}

/// Disables active firewall rules for `DisableFirewallRequest` JSON (or plain `working_dir` path).
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_disable_json(request_json: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(request_json)?.trim();
        let req = if raw.starts_with('{') {
            match serde_json::from_str::<DisableFirewallRequest>(raw) {
                Ok(r) => r,
                Err(e) => return json_error_status(e),
            }
        } else {
            DisableFirewallRequest {
                working_dir: raw.to_string(),
                elevate_if_needed: false,
                helper_binary_path: None,
            }
        };
        let st = hiddify_firewall::disable(&req);
        serde_json::to_string(&st).ok()
    })
}

/// Flushes all Hiddify firewall anchors/tables/sublayers unconditionally and resets persisted state.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_emergency_reset_json(
    request_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(request_json)?.trim();
        let (wd, elevate, helper) = if raw.starts_with('{') {
            match serde_json::from_str::<DisableFirewallRequest>(raw) {
                Ok(r) => (r.working_dir, r.elevate_if_needed, r.helper_binary_path),
                Err(e) => return json_error_status(e),
            }
        } else {
            (raw.to_string(), false, None)
        };
        let st = hiddify_firewall::emergency_reset(&wd, elevate, helper.as_deref());
        serde_json::to_string(&st).ok()
    })
}

/// Reconciles startup firewall state (cleans orphaned `Soft` crash rules or re-asserts `Strict` lockdown).
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_reconcile_startup_json(
    request_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(request_json)?;
        let req: ReconcileStartupRequest = match serde_json::from_str(raw) {
            Ok(r) => r,
            Err(e) => return json_error_status(e),
        };
        let st = hiddify_firewall::reconcile_startup(&req);
        serde_json::to_string(&st).ok()
    })
}

/// Renders a human- and test-inspectable `RulePreview` JSON for `policy_json`.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_preview_rules_json(
    policy_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(policy_json)?;
        let val: Value = match serde_json::from_str(raw) {
            Ok(v) => v,
            Err(e) => {
                let err_preview = RulePreview {
                    ok: false,
                    backend: FirewallBackendKind::Unsupported,
                    should_activate: false,
                    anchors: Vec::new(),
                    rendered_script: String::new(),
                    mobile_policy: Default::default(),
                    error: Some(e.to_string()),
                };
                return serde_json::to_string(&err_preview).ok();
            }
        };
        let override_backend =
            parse_backend_override(val.get("overrideBackend").and_then(Value::as_str));
        let policy: FirewallPolicy = match serde_json::from_value(val) {
            Ok(p) => p,
            Err(e) => {
                let err_preview = RulePreview {
                    ok: false,
                    backend: FirewallBackendKind::Unsupported,
                    should_activate: false,
                    anchors: Vec::new(),
                    rendered_script: String::new(),
                    mobile_policy: Default::default(),
                    error: Some(e.to_string()),
                };
                return serde_json::to_string(&err_preview).ok();
            }
        };
        let preview = hiddify_firewall::preview_rules(&policy, override_backend);
        serde_json::to_string(&preview).ok()
    })
}

/// Extracts remote server endpoint IP literals from a sing-box JSON configuration document.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_extract_endpoints_json(
    config_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(config_json)?;
        let endpoints = hiddify_firewall::extract_endpoints_from_config_json(raw);
        serde_json::to_string(&endpoints).ok()
    })
}

/// Extracts remote server endpoint IPs AND resolves remote proxy hostnames (bounded by `timeout_ms`)
/// from a sing-box JSON configuration document.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_resolve_endpoints_json(
    config_json: *const c_char,
    timeout_ms: u64,
) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(config_json)?;
        let endpoints = hiddify_firewall::resolve_endpoints_from_config_json(raw, timeout_ms);
        serde_json::to_string(&endpoints).ok()
    })
}

/// Gracefully shuts down any privileged session firewall daemon associated with `working_dir`.
#[no_mangle]
pub unsafe extern "C" fn hiddify_firewall_stop_daemon_json(
    working_dir: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let wd = cstr_to_str(working_dir)?.trim();
        if !wd.is_empty() {
            hiddify_firewall::daemon::stop_session_daemon(std::path::Path::new(wd));
        }
        Some(r#"{"ok":true}"#.to_string())
    })
}
