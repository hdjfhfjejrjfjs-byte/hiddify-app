//! `hiddify-net` C-ABI exports used by the Hiddify app.

use std::ffi::c_char;
use std::panic::catch_unwind;
use std::path::Path;
use std::slice;

use serde_json::{json, Value};

use crate::{cstr_to_str, ffi_bool, ffi_string};

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_url(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_url(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_port(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_port(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_port_or_port_range(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_port_or_port_range(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_process_name(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_process_name(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_process_path(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_process_path(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_ip_cidr(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_ip_cidr(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_domain(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_domain(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_domain_suffix(input: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_net::is_domain_suffix(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_obscure_ip(ip: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_net::obscure_ip(cstr_to_str(ip)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_sanitize_tag(tag: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_net::sanitize_tag(cstr_to_str(tag)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_strip_status_mark(proxy_type: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_net::strip_status_mark(cstr_to_str(proxy_type)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_invalid_proxy_type(
    type_without_status: *const c_char,
) -> i32 {
    ffi_bool(|| {
        Some(hiddify_net::is_invalid_proxy_type(cstr_to_str(
            type_without_status,
        )?))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_split_scanner_endpoint_json(
    proxy_type: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let parts = hiddify_net::split_scanner_endpoint(cstr_to_str(proxy_type)?)?;
        serde_json::to_string(&parts).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_local_network_bytes(
    raw_ip_ptr: *const u8,
    raw_ip_len: usize,
) -> i32 {
    ffi_bool(|| {
        if raw_ip_ptr.is_null() || raw_ip_len == 0 {
            return Some(false);
        }
        let raw = slice::from_raw_parts(raw_ip_ptr, raw_ip_len);
        Some(hiddify_net::is_local_network_bytes(raw))
    })
}

/// Downloads a URL using Chrome-like TLS + system & Mozilla roots (`v2/hcore/fetch_url.go`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_net_fetch_url_json(
    request_json: *const c_char,
) -> *mut c_char {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    use hiddify_net::fetch_url::{fetch_url, FetchUrlRequest};

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = serde_json::from_str(req_str).ok()?;
        let url = req.get("url").and_then(Value::as_str).unwrap_or("").to_string();
        let user_agent = req
            .get("userAgent")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let timeout_ms = req
            .get("timeoutMs")
            .and_then(Value::as_i64)
            .unwrap_or(0) as i32;

        match fetch_url(&FetchUrlRequest {
            url,
            user_agent,
            timeout_ms,
        }) {
            Ok(outcome) => Some(
                json!({
                    "ok": true,
                    "statusCode": outcome.status_code,
                    "headers": outcome.headers,
                    "bodyB64": STANDARD.encode(&outcome.body),
                    "error": outcome.error.as_i32(),
                    "errorDetail": outcome.error_detail,
                })
                .to_string(),
            ),
            Err(err) => Some(
                json!({
                    "ok": false,
                    "invalidArgument": true,
                    "errorDetail": err,
                })
                .to_string(),
            ),
        }
    })
}

/// Reports whether the current process runs with administrator (Windows) or root (Unix) privileges.
#[no_mangle]
pub extern "C" fn hiddify_net_is_admin() -> i32 {
    ffi_bool(|| Some(hiddify_net::admin_service::is_admin()))
}

/// Evaluates whether the elevated `admin_bgservice` is needed (`v2/hcore/admin_bgservice.go:NeedAdminBgService`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_net_need_admin_bg_service_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::admin_service::{need_admin_bg_service, NeedAdminBgServiceRequest};

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = serde_json::from_str(req_str).ok()?;
        let outcome = need_admin_bg_service(&NeedAdminBgServiceRequest {
            service_mode: req
                .get("serviceMode")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            hiddify_settings_json: req
                .get("hiddifySettingsJson")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            admin_preference: req
                .get("adminPreference")
                .and_then(Value::as_i64)
                .unwrap_or(0) as i32,
            privilege_error_remembered: req
                .get("privilegeErrorRemembered")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            cli_path: req
                .get("cliPath")
                .and_then(Value::as_str)
                .map(str::to_string),
            build_id: req
                .get("buildId")
                .and_then(Value::as_str)
                .map(str::to_string),
        });
        Some(
            json!({
                "decision": outcome.decision,
                "adminNeededProxies": outcome.admin_needed_proxies,
            })
            .to_string(),
        )
    })
}

/// Installs/starts `admin_bgservice` with UAC / PolicyKit / sudo elevation and connects it (`EnsureAdminBgService`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_net_ensure_admin_bg_service_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::admin_service::{ensure_admin_bg_service, EnsureAdminBgServiceRequest};
    use std::collections::BTreeMap;

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = serde_json::from_str(req_str).ok()?;
        let mut resources_b64 = BTreeMap::new();
        if let Some(obj) = req.get("resourcesB64").and_then(Value::as_object) {
            for (k, v) in obj {
                if let Some(b64) = v.as_str() {
                    resources_b64.insert(k.clone(), b64.to_string());
                }
            }
        }
        let events = ensure_admin_bg_service(&EnsureAdminBgServiceRequest {
            config_content: req
                .get("configContent")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            config_path: req
                .get("configPath")
                .and_then(Value::as_str)
                .map(str::to_string),
            working_dir: req
                .get("workingDir")
                .and_then(Value::as_str)
                .map(str::to_string),
            config_name: req
                .get("configName")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            settings_json: req
                .get("settingsJson")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            resources_b64,
            disable_memory_limit: req
                .get("disableMemoryLimit")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            owner_pid: req
                .get("ownerPid")
                .and_then(Value::as_i64)
                .unwrap_or(0) as i32,
            cli_path: req
                .get("cliPath")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            owner_user: req
                .get("ownerUser")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            proxy_only: req
                .get("proxyOnly")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            build_id: req
                .get("buildId")
                .and_then(Value::as_str)
                .map(str::to_string),
        });
        serde_json::to_string(&events).ok()
    })
}

/// Enables or disables the user-session system proxy and cleans up `data/system-proxy.on` leftovers.
#[no_mangle]
pub unsafe extern "C" fn hiddify_net_set_system_proxy_enabled_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::system_proxy::set_system_proxy_enabled;

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = serde_json::from_str(req_str).ok()?;
        let working_dir = req
            .get("workingDir")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(Path::new);
        let is_enabled = req
            .get("isEnabled")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let address = req
            .get("address")
            .and_then(Value::as_str)
            .unwrap_or("");
        let support_socks = req
            .get("supportSocks")
            .and_then(Value::as_bool)
            .unwrap_or(false);

        match set_system_proxy_enabled(working_dir, is_enabled, address, support_socks) {
            Ok(()) => Some(json!({ "ok": true, "message": "" }).to_string()),
            Err(msg) => Some(json!({ "ok": false, "message": msg }).to_string()),
        }
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_create_task() -> u64 {
    catch_unwind(hiddify_net::cancel::create_task).unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn hiddify_net_cancel_task(task_id: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::cancel::cancel_task(task_id)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_remove_task(task_id: u64) {
    let _ = catch_unwind(|| hiddify_net::cancel::remove_task(task_id));
}

#[no_mangle]
pub extern "C" fn hiddify_net_task_progress_json(task_id: u64) -> *mut c_char {
    ffi_string(|| {
        let snap = hiddify_net::cancel::task_progress(task_id)?;
        serde_json::to_string(&snap).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_download_update_verified_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::update_download::{download_and_verify_update, UpdateDownloadRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: UpdateDownloadRequest = serde_json::from_str(req_str).ok()?;
        let res = download_and_verify_update(&req);
        serde_json::to_string(&res).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_phone_import_server_start_json(
    bind_ip: *const c_char,
    page_text_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::lan_server::{phone_import_server_start, PhoneImportPageText};
    ffi_string(|| {
        let ip = cstr_to_str(bind_ip)?;
        let text_str = cstr_to_str(page_text_json)?;
        let text: PhoneImportPageText = serde_json::from_str(text_str).ok()?;
        match phone_import_server_start(ip, text) {
            Ok(info) => Some(json!({ "ok": true, "info": info }).to_string()),
            Err(err) => Some(json!({ "ok": false, "error": err }).to_string()),
        }
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_phone_import_server_poll_json(handle: u64) -> *mut c_char {
    ffi_string(|| {
        let snap = hiddify_net::lan_server::phone_import_server_poll(handle)?;
        serde_json::to_string(&snap).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_phone_import_server_is_locked(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::lan_server::phone_import_server_is_locked(handle)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_phone_import_server_handled(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::lan_server::phone_import_server_handled(handle)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_phone_import_server_close(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::lan_server::phone_import_server_close(handle)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_lan_file_server_start_json(
    bind_ip: *const c_char,
    file_path: *const c_char,
) -> *mut c_char {
    use hiddify_net::lan_server::lan_file_server_start;
    ffi_string(|| {
        let ip = cstr_to_str(bind_ip)?;
        let path = cstr_to_str(file_path)?;
        match lan_file_server_start(ip, path) {
            Ok(info) => Some(json!({ "ok": true, "info": info }).to_string()),
            Err(err) => Some(json!({ "ok": false, "error": err }).to_string()),
        }
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_lan_file_server_poll_json(handle: u64) -> *mut c_char {
    ffi_string(|| {
        let list = hiddify_net::lan_server::lan_file_server_poll_downloads(handle)?;
        serde_json::to_string(&list).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_lan_file_server_close(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::lan_server::lan_file_server_close(handle)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_parse_tv_import_code(scanned: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let raw = cstr_to_str(scanned)?;
        let target = hiddify_net::lan_server::parse_tv_import_code(raw)?;
        Some(target.normalized_url)
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_send_link_to_tv(
    scanned: *const c_char,
    link: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let s = cstr_to_str(scanned)?;
        let l = cstr_to_str(link)?;
        let outcome = hiddify_net::lan_server::send_link_to_tv(s, l);
        Some(outcome.as_str().to_string())
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_appimage_service_start_json(
    appimage_path: *const c_char,
    owner_pid: i32,
) -> *mut c_char {
    ffi_string(|| {
        let path = cstr_to_str(appimage_path)?;
        let out = hiddify_net::admin_service::appimage_service_start(path, owner_pid);
        serde_json::to_string(&out).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_appimage_service_is_running(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::admin_service::appimage_service_is_running(handle)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_appimage_service_stop(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::admin_service::appimage_service_stop(handle)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_core_process_executable_path(
    resolved_exe: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let exe = cstr_to_str(resolved_exe)?;
        hiddify_net::core_process::resolve_core_executable_path(exe)
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_core_process_start_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::core_process::{core_process_start, CoreProcessStartRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: CoreProcessStartRequest = serde_json::from_str(req_str).ok()?;
        let out = core_process_start(&req);
        serde_json::to_string(&out).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_core_process_on_exit(
    handle: u64,
    callback: Option<unsafe extern "C" fn(i32)>,
) -> i32 {
    ffi_bool(|| {
        let cb = callback?;
        Some(hiddify_net::core_process::core_process_on_exit(handle, cb))
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_core_process_is_stopping(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::core_process::core_process_is_stopping(handle)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_core_process_crash_reason(handle: u64) -> *mut c_char {
    ffi_string(|| hiddify_net::core_process::core_process_crash_reason(handle))
}

#[no_mangle]
pub extern "C" fn hiddify_net_core_process_stop(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::core_process::core_process_stop(handle)))
}

#[no_mangle]
pub extern "C" fn hiddify_net_core_process_forget(handle: u64) -> i32 {
    ffi_bool(|| Some(hiddify_net::core_process::core_process_forget(handle)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_send_sentry_envelope_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::sentry_upload::{send_diagnostics_to_sentry, SentryUploadRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: SentryUploadRequest = serde_json::from_str(req_str).ok()?;
        let outcome = send_diagnostics_to_sentry(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_parse_ip_info_json(
    source: *const c_char,
    payload_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let src = cstr_to_str(source)?;
        let payload = cstr_to_str(payload_json)?;
        match hiddify_net::ip_info::parse_ip_info_str(src, payload) {
            Ok(info) => Some(json!({ "ok": true, "info": info }).to_string()),
            Err(err) => Some(json!({ "ok": false, "error": err }).to_string()),
        }
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_lookup_ip_info_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::ip_info::{lookup_ip_info, IpInfoLookupRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: IpInfoLookupRequest = serde_json::from_str(req_str).ok()?;
        let outcome = lookup_ip_info(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_fetch_latest_release_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::http_helpers::{fetch_latest_release, FetchLatestReleaseRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: FetchLatestReleaseRequest = serde_json::from_str(req_str).ok()?;
        let outcome = fetch_latest_release(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_fetch_auto_selection_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::http_helpers::{fetch_auto_selection, FetchAutoSelectionRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: FetchAutoSelectionRequest = serde_json::from_str(req_str).ok()?;
        let outcome = fetch_auto_selection(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_net_process_cpu_time_us() -> i64 {
    catch_unwind(|| hiddify_net::sys_util::process_cpu_time_us().unwrap_or(-1)).unwrap_or(-1)
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_register_url_protocol_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_net::sys_util::{register_url_protocol, RegisterUrlProtocolRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: RegisterUrlProtocolRequest = serde_json::from_str(req_str).ok()?;
        let outcome = register_url_protocol(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_unregister_url_protocol_json(
    scheme: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let s = cstr_to_str(scheme)?;
        let outcome = hiddify_net::sys_util::unregister_url_protocol(s);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_is_port_open(
    host: *const c_char,
    port: u16,
    timeout_ms: i32,
) -> i32 {
    ffi_bool(|| {
        let h = cstr_to_str(host)?;
        Some(hiddify_net::http_client::is_port_open(h, port, timeout_ms))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_http_get_json(request_json: *const c_char) -> *mut c_char {
    use hiddify_net::http_client::{http_get, HttpClientGetRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: HttpClientGetRequest = serde_json::from_str(req_str).ok()?;
        let outcome = http_get(&req);
        serde_json::to_string(&outcome).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_net_http_download_json(request_json: *const c_char) -> *mut c_char {
    use hiddify_net::http_client::{http_download, HttpClientDownloadRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: HttpClientDownloadRequest = serde_json::from_str(req_str).ok()?;
        let outcome = http_download(&req);
        serde_json::to_string(&outcome).ok()
    })
}

/// Returns the first non-virtual RFC1918 LAN IPv4 address (or `"127.0.0.1"` fallback).
#[no_mangle]
pub extern "C" fn hiddify_net_get_lan_ip() -> *mut c_char {
    ffi_string(|| Some(hiddify_net::lan_ip::get_lan_ip()))
}
