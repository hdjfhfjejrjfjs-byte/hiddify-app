//! `hiddify-profile` C-ABI exports used by the Hiddify app.

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::slice;

use hiddify_profile::download::DownloadProblemKind;
use serde_json::{json, Map, Value};

use crate::{cstr_to_str, ffi_string};

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_safe_decode_base64(input: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_profile::safe_decode_base64(cstr_to_str(input)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_decode_base64_title(value: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_profile::decode_base64_title(cstr_to_str(value)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_filename_from_content_disposition(
    header: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        Some(hiddify_profile::filename_from_content_disposition(
            cstr_to_str(header)?,
        ))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_populate_headers_json(
    content: *const c_char,
    remote_headers_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let content_s = cstr_to_str(content)?;
        let remote: Option<Map<String, Value>> = match cstr_to_str(remote_headers_json) {
            Some(s) if !s.is_empty() => serde_json::from_str(s).ok(),
            _ => None,
        };
        let populated = hiddify_profile::populate_headers(content_s, remote.as_ref());
        serde_json::to_string(&populated).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_parse_subscription_info_json(
    sub_info_str: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let info = hiddify_profile::parse_subscription_info(cstr_to_str(sub_info_str)?)?;
        serde_json::to_string(&info).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_detect_protocol(content: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_profile::detect_protocol(cstr_to_str(content)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_parse_link_json(link: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let parsed = hiddify_profile::parse_link(cstr_to_str(link)?)?;
        serde_json::to_string(&parsed).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_parse_simple_link_json(
    link: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let parsed = hiddify_profile::parse_simple_link(cstr_to_str(link)?)?;
        serde_json::to_string(&parsed).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_parse_deep_link_json(link: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let parsed = hiddify_profile::parse_deep_link(cstr_to_str(link)?)?;
        serde_json::to_string(&parsed).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_generate_sub_share_link(
    url_str: *const c_char,
    name: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let u = cstr_to_str(url_str)?;
        let n = cstr_to_str(name);
        Some(hiddify_profile::generate_sub_share_link(u, n))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_decode_text_bytes(
    bytes_ptr: *const u8,
    bytes_len: usize,
) -> *mut c_char {
    ffi_string(|| {
        let bytes = if bytes_ptr.is_null() || bytes_len == 0 {
            &[]
        } else {
            slice::from_raw_parts(bytes_ptr, bytes_len)
        };
        Some(hiddify_profile::decode_text_bytes(bytes))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_read_zip_text(
    bytes_ptr: *const u8,
    bytes_len: usize,
) -> *mut c_char {
    ffi_string(|| {
        if bytes_ptr.is_null() || bytes_len == 0 {
            return Some(String::new());
        }
        let bytes = slice::from_raw_parts(bytes_ptr, bytes_len);
        Some(hiddify_profile::read_zip_text(bytes))
    })
}

#[no_mangle]
pub extern "C" fn hiddify_profile_download_problem_of_status(code: i32) -> i32 {
    catch_unwind(|| DownloadProblemKind::of_status(code).index())
        .unwrap_or_else(|_| DownloadProblemKind::Unknown.index())
}

#[no_mangle]
pub extern "C" fn hiddify_profile_download_problem_of_core(
    fetch_error: i32,
    status_code: i32,
) -> i32 {
    catch_unwind(|| match DownloadProblemKind::of_core(fetch_error, status_code) {
        Some(p) => p.index(),
        None => -1,
    })
    .unwrap_or(-1)
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_download_problem_most_telling(
    indices_ptr: *const i32,
    len: usize,
) -> i32 {
    match catch_unwind(AssertUnwindSafe(|| {
        if indices_ptr.is_null() || len == 0 {
            return DownloadProblemKind::Unknown.index();
        }
        let raw = slice::from_raw_parts(indices_ptr, len);
        let kinds: Vec<DownloadProblemKind> = raw
            .iter()
            .copied()
            .map(DownloadProblemKind::from_index)
            .collect();
        DownloadProblemKind::most_telling(&kinds).index()
    })) {
        Ok(idx) => idx,
        Err(_) => DownloadProblemKind::Unknown.index(),
    }
}

#[no_mangle]
pub extern "C" fn hiddify_profile_download_problem_meta_json(
    problem_idx: i32,
    status_code: i32,
) -> *mut c_char {
    ffi_string(|| {
        let kind = DownloadProblemKind::from_index(problem_idx);
        let sc = (status_code >= 0).then_some(status_code);
        Some(
            json!({
                "may_pass": kind.may_pass(),
                "code": kind.code_str(sc),
                "failed_stop": kind.failed_stop(),
                "side": kind.side_index(),
            })
            .to_string(),
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_resolve_profile_name(
    override_name: *const c_char,
    profile_title_header: *const c_char,
    content_disposition_header: *const c_char,
    remote_url: *const c_char,
    existing_local_name: *const c_char,
    temp_file_path: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_profile::resolve_profile_name_from_path(
            cstr_to_str(override_name),
            cstr_to_str(profile_title_header),
            cstr_to_str(content_disposition_header),
            cstr_to_str(remote_url),
            cstr_to_str(existing_local_name),
            cstr_to_str(temp_file_path)?,
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_parse_update_interval_hours(
    header_value: *const c_char,
    has_override: bool,
    override_hours: i64,
    is_auto_update_disable: bool,
) -> i64 {
    match catch_unwind(AssertUnwindSafe(|| {
        hiddify_profile::parse_update_interval_hours(
            cstr_to_str(header_value),
            has_override.then_some(override_hours),
            is_auto_update_disable,
        )
    })) {
        Ok(Some(hours)) => hours,
        _ => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_fetch_and_prepare_remote_attempt_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_profile::pipeline::{
        fetch_and_prepare_remote_attempt, RemoteProfileAttemptRequest,
    };
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: RemoteProfileAttemptRequest = serde_json::from_str(req_str).ok()?;
        let res = fetch_and_prepare_remote_attempt(&req);
        serde_json::to_string(&res).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_finalize_downloaded_remote_json(
    request_json: *const c_char,
) -> *mut c_char {
    use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
    use base64::Engine;
    use hiddify_net::fetch_url::FetchHttpHeader;
    use hiddify_profile::pipeline::{finalize_downloaded_remote_bytes, ProfileMetadataInput};

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = serde_json::from_str(req_str).ok()?;
        let body_b64 = req.get("bodyB64").and_then(Value::as_str).unwrap_or("");
        let raw_bytes = BASE64_STANDARD.decode(body_b64.as_bytes()).ok()?;
        let headers: Vec<FetchHttpHeader> = req
            .get("headers")
            .and_then(|v| serde_json::from_value(v.clone()).ok())
            .unwrap_or_default();
        let metadata: ProfileMetadataInput = req
            .get("metadata")
            .and_then(|v| serde_json::from_value(v.clone()).ok())
            .unwrap_or_default();
        let res = finalize_downloaded_remote_bytes(
            &raw_bytes,
            &headers,
            req.get("tempFilePath").and_then(Value::as_str).unwrap_or(""),
            req.get("userAgent").and_then(Value::as_str).unwrap_or(""),
            req.get("hwidBase").and_then(Value::as_str),
            req.get("hwidPerHost").and_then(Value::as_bool).unwrap_or(true),
            req.get("proxyPort").and_then(Value::as_u64).unwrap_or(0) as u16,
            req.get("proxySecret").and_then(Value::as_str).unwrap_or(""),
            req.get("timeoutMs").and_then(Value::as_i64).unwrap_or(15_000) as i32,
            req.get("cancelTaskId").and_then(Value::as_u64).unwrap_or(0),
            &metadata,
        );
        serde_json::to_string(&res).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_prepare_local_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_profile::pipeline::{prepare_local_profile, LocalProfilePrepareRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: LocalProfilePrepareRequest = serde_json::from_str(req_str).ok()?;
        let res = prepare_local_profile(&req);
        serde_json::to_string(&res).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_profile_expand_links_native_json(
    request_json: *const c_char,
) -> *mut c_char {
    use hiddify_profile::pipeline::{expand_links_native, ExpandLinksRequest};
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: ExpandLinksRequest = serde_json::from_str(req_str).ok()?;
        match expand_links_native(&req) {
            Ok(text) => Some(json!({ "status": "ok", "text": text }).to_string()),
            Err(msg) if msg == "cancelled" => Some(json!({ "status": "cancelled" }).to_string()),
            Err(err) => Some(json!({ "status": "error", "error": err }).to_string()),
        }
    })
}
