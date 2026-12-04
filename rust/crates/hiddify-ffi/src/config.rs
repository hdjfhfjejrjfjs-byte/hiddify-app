//! `hiddify-config` C-ABI exports used by the Hiddify app.

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

use hiddify_config::{OptionalRange, UserOverrideSpec};
use serde_json::{json, Map, Value};

use crate::{cstr_to_str, ffi_string};

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_profile_proxies_json(
    config_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let proxies = hiddify_config::profile_proxies(cstr_to_str(config_json)?).ok()?;
        serde_json::to_string(&proxies).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_count_proxies(config_json: *const c_char) -> i64 {
    match catch_unwind(AssertUnwindSafe(|| {
        let cfg = cstr_to_str(config_json)?;
        Some(hiddify_config::count_proxies(cfg) as i64)
    })) {
        Ok(Some(n)) => n,
        _ => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_country_of(tag: *const c_char) -> *mut c_char {
    ffi_string(|| hiddify_config::country_of(cstr_to_str(tag)?))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_flag_of(code: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_config::flag_of(cstr_to_str(code)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_protocol_name(proxy_type: *const c_char) -> *mut c_char {
    ffi_string(|| Some(hiddify_config::protocol_name(cstr_to_str(proxy_type)?)))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_editable_config_json(
    content: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let res = hiddify_config::editable_config(cstr_to_str(content)?);
        serde_json::to_string(&res).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_single_proxy_config(
    tag: *const c_char,
    host: *const c_char,
    port: i64,
    raw_config: *const c_char,
    generated_config: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let tag_s = cstr_to_str(tag)?;
        let host_s = cstr_to_str(host).unwrap_or("");
        let raw_opt = cstr_to_str(raw_config);
        let gen_opt = cstr_to_str(generated_config);
        hiddify_config::single_proxy_config(tag_s, host_s, port, raw_opt, gen_opt)
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_profile_override(
    populated_headers_json: *const c_char,
    user_override_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let headers: Option<Map<String, Value>> = match cstr_to_str(populated_headers_json) {
            Some(s) if !s.is_empty() => serde_json::from_str(s).ok(),
            _ => None,
        };
        let uo: Option<UserOverrideSpec> = match cstr_to_str(user_override_json) {
            Some(s) if !s.is_empty() => serde_json::from_str(s).ok(),
            _ => None,
        };
        Some(hiddify_config::profile_override(
            headers.as_ref(),
            uo.as_ref(),
        ))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_apply_profile_override(
    main_config_json: *const c_char,
    profile_override_str: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let main_map: Map<String, Value> = serde_json::from_str(cstr_to_str(main_config_json)?)
            .ok()?;
        let override_opt = cstr_to_str(profile_override_str);
        let merged = hiddify_config::apply_profile_override(&main_map, override_opt).ok()?;
        serde_json::to_string(&merged).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_parse_optional_range_json(
    input: *const c_char,
    allow_empty: bool,
) -> *mut c_char {
    ffi_string(|| {
        let range = OptionalRange::try_parse(cstr_to_str(input)?, allow_empty)?;
        serde_json::to_string(&range).ok()
    })
}

#[no_mangle]
pub extern "C" fn hiddify_config_format_optional_range(
    has_min: bool,
    min_val: i64,
    has_max: bool,
    max_val: i64,
) -> *mut c_char {
    ffi_string(|| {
        let range = OptionalRange {
            min: has_min.then_some(min_val),
            max: has_max.then_some(max_val),
        };
        Some(range.format())
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_extra_security_mode(value: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let v = cstr_to_str(value)?;
        hiddify_config::extra_security_mode(Some(v)).map(str::to_string)
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_keep_top_header(value: *const c_char) -> i64 {
    match catch_unwind(AssertUnwindSafe(|| {
        let v = cstr_to_str(value)?;
        hiddify_config::keep_top_header(Some(v))
    })) {
        Ok(Some(n)) => n,
        _ => -9999,
    }
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_fragment_tricks_json(value: *const c_char) -> *mut c_char {
    ffi_string(|| {
        let v = cstr_to_str(value)?;
        let tricks = hiddify_config::fragment_tricks(Some(v))?;
        serde_json::to_string(&tricks).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_keep_own_dns_json(
    own_json: *const c_char,
    merged_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let own: Map<String, Value> = serde_json::from_str(cstr_to_str(own_json)?).ok()?;
        let merged: Map<String, Value> = serde_json::from_str(cstr_to_str(merged_json)?).ok()?;
        let guarded = hiddify_config::keep_own_dns_behind_extra_security(&own, &merged);
        serde_json::to_string(&guarded).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_merge_options_with_override_json(
    own_json: *const c_char,
    profile_override_str: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let own: Map<String, Value> = serde_json::from_str(cstr_to_str(own_json)?).ok()?;
        let override_opt = cstr_to_str(profile_override_str);
        let merged = hiddify_config::merge_options_with_profile_override(&own, override_opt).ok()?;
        serde_json::to_string(&merged).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_builtin_rule_pb_json(
    short_name: *const c_char,
    platform: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_config::route_rules::builtin_rule_pb_json(
            cstr_to_str(short_name)?,
            cstr_to_str(platform)?,
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_builtin_of_rule_name(
    rule_name: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_config::route_rules::builtin_of_rule_name(cstr_to_str(rule_name)?)
            .map(str::to_string)
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_with_builtins_pb_json(
    saved_pb_json: *const c_char,
    region: *const c_char,
    platform: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_config::route_rules::with_builtins_pb_json(
            cstr_to_str(saved_pb_json)?,
            cstr_to_str(region)?,
            cstr_to_str(platform)?,
        )
        .ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_duplicate_rule_pb_json(
    current_pb_json: *const c_char,
    list_order: i64,
) -> *mut c_char {
    ffi_string(|| {
        let (rules_json, new_order) = hiddify_config::route_rules::duplicate_rule_pb_json(
            cstr_to_str(current_pb_json)?,
            list_order,
        )
        .ok()?;
        Some(json!({"pb_json": rules_json, "order": new_order}).to_string())
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_config_snapshot_vpn_json(
    config_path: *const c_char,
    working_dir: *const c_char,
) -> *mut c_char {
    use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
    use base64::Engine;
    ffi_string(|| {
        let cp = cstr_to_str(config_path)?;
        let wd = cstr_to_str(working_dir)?;
        match hiddify_config::vpn_snapshot::snapshot_vpn_configuration(
            Path::new(cp),
            Path::new(wd),
        ) {
            Ok(snap) => {
                let mut res_b64 = Map::new();
                for (k, v) in snap.resources {
                    res_b64.insert(k, Value::String(BASE64_STANDARD.encode(&v)));
                }
                Some(
                    json!({
                        "ok": true,
                        "configJson": snap.config_json,
                        "resourcesB64": res_b64,
                    })
                    .to_string(),
                )
            }
            Err(err) => Some(
                json!({
                    "ok": false,
                    "kind": err.kind_str(),
                    "message": err.message(),
                })
                .to_string(),
            ),
        }
    })
}

/// Parses and normalizes JSONC sing-box, Clash YAML, Xray JSON, or share-link configs offline
/// (`{"ok": true, "content": "..."}` or `{"ok": false, "error": "..."}`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_config_parse_offline_json(
    request_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        match hiddify_config::parse_config_offline_json(req_str) {
            Ok(content) => Some(json!({ "ok": true, "content": content }).to_string()),
            Err(err) => Some(json!({ "ok": false, "error": err }).to_string()),
        }
    })
}

/// Preserves stable proxy tags across profile updates using SHA-256 fingerprints over canonical
/// options (excluding `tag` and `detour`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_config_stable_proxy_tags_json(
    config_json: *const c_char,
    previous_config_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let curr = cstr_to_str(config_json)?;
        let prev = cstr_to_str(previous_config_json);
        match hiddify_config::stable_proxy_tags_json(curr, prev) {
            Ok(res) => {
                let content = serde_json::to_string(&res.config).ok()?;
                Some(
                    json!({
                        "ok": true,
                        "content": content,
                        "renamedCount": res.renamed_count,
                        "items": res.items,
                    })
                    .to_string(),
                )
            }
            Err(err) => Some(json!({ "ok": false, "error": err }).to_string()),
        }
    })
}
