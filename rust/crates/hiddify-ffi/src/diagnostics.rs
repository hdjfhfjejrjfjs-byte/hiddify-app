//! `hiddify-diagnostics` C-ABI exports used by the Hiddify app.

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

use hiddify_diagnostics::TelegramReportInput;
use serde_json::{json, Map, Value};

use crate::{cstr_to_str, ffi_bool, ffi_string};

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_telegram_payload(
    os: *const c_char,
    ov: *const c_char,
    v: *const c_char,
    t: *const c_char,
    pm: *const c_char,
    l: *const c_char,
    a: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let input = TelegramReportInput {
            os: cstr_to_str(os)?,
            ov: cstr_to_str(ov)?,
            v: cstr_to_str(v)?,
            t: cstr_to_str(t)?,
            pm: cstr_to_str(pm),
            l: cstr_to_str(l),
            a: cstr_to_str(a),
        };
        Some(hiddify_diagnostics::telegram_report_payload(&input))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_windows_version(
    os_version: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        Some(hiddify_diagnostics::windows_version(cstr_to_str(
            os_version,
        )?))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_linux_distro_json(
    os_release: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let (code, version) = hiddify_diagnostics::linux_distro(cstr_to_str(os_release)?);
        Some(json!({"code": code, "version": version}).to_string())
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_crash_excerpt_json(
    content: *const c_char,
    find_go_marker: bool,
) -> *mut c_char {
    ffi_string(|| {
        let ex =
            hiddify_diagnostics::extract_crash_excerpt(cstr_to_str(content)?, find_go_marker)?;
        serde_json::to_string(&ex).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_open_log_file(path: *const c_char) -> i32 {
    ffi_bool(|| {
        Some(hiddify_diagnostics::log_crash_store::open_log_file(
            cstr_to_str(path)?,
        ))
    })
}

#[no_mangle]
pub extern "C" fn hiddify_diagnostics_is_log_file_open() -> i32 {
    ffi_bool(|| Some(hiddify_diagnostics::log_crash_store::is_log_file_open()))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_write_log_line(line: *const c_char) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(s) = cstr_to_str(line) {
            hiddify_diagnostics::log_crash_store::write_log_line(s);
        }
    }));
}

#[no_mangle]
pub extern "C" fn hiddify_diagnostics_close_log_file() {
    let _ = catch_unwind(|| {
        hiddify_diagnostics::log_crash_store::close_log_file();
    });
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_write_text_to_file(
    path: *const c_char,
    content: *const c_char,
) -> i32 {
    ffi_bool(|| {
        Some(hiddify_diagnostics::log_crash_store::write_text_to_file(
            cstr_to_str(path)?,
            cstr_to_str(content)?,
        ))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_origin_of_stack(
    stack: *const c_char,
    own_prefix: *const c_char,
    logger_internals: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_diagnostics::log_crash_store::origin_of_stack(
            cstr_to_str(stack)?,
            cstr_to_str(own_prefix)?,
            cstr_to_str(logger_internals)?,
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_own_stack_frames(
    stack: *const c_char,
    own_prefix: *const c_char,
    logger_internals: *const c_char,
    max_frames: usize,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_diagnostics::log_crash_store::own_stack_frames(
            cstr_to_str(stack)?,
            cstr_to_str(own_prefix)?,
            cstr_to_str(logger_internals)?,
            max_frames,
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_open_app_crash_store(
    working_dir: *const c_char,
) -> i32 {
    ffi_bool(|| {
        Some(hiddify_diagnostics::log_crash_store::open_app_crash_store(
            cstr_to_str(working_dir)?,
        ))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_record_app_crash(
    kind: *const c_char,
    text: *const c_char,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let (Some(k), Some(t)) = (cstr_to_str(kind), cstr_to_str(text)) {
            hiddify_diagnostics::log_crash_store::record_app_crash(k, t);
        }
    }));
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_list_app_crash_files_json(
    working_dir: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let files = hiddify_diagnostics::log_crash_store::list_app_crash_files(cstr_to_str(
            working_dir,
        )?);
        serde_json::to_string(&files).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_list_fatal_app_crash_reports_json(
    working_dir: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let reports = hiddify_diagnostics::log_crash_store::list_fatal_app_crash_reports(
            cstr_to_str(working_dir)?,
        );
        serde_json::to_string(&reports).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_scrub_preferences_json(
    prefs_json: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let prefs: Map<String, Value> = serde_json::from_str(cstr_to_str(prefs_json)?).ok()?;
        let scrubbed = hiddify_diagnostics::log_crash_store::scrub_preferences_map(&prefs);
        serde_json::to_string(&scrubbed).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_assemble_payload_json(
    description: *const c_char,
    app_info_json: *const c_char,
    ring_logs_text: *const c_char,
    app_log_file_path: *const c_char,
    working_dir: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let payload = hiddify_diagnostics::log_crash_store::assemble_diagnostics_payload(
            cstr_to_str(description),
            cstr_to_str(app_info_json),
            cstr_to_str(ring_logs_text)?,
            cstr_to_str(app_log_file_path),
            cstr_to_str(working_dir)?,
        );
        serde_json::to_string(&payload).ok()
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_core_crash_headline(
    output: *const c_char,
) -> *mut c_char {
    ffi_string(|| hiddify_diagnostics::core_guard::core_crash_headline(cstr_to_str(output)?))
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_core_crash_reason_of(
    crash_file_path: *const c_char,
    stderr_tail: *const c_char,
    started_at_ms: i64,
) -> *mut c_char {
    ffi_string(|| {
        hiddify_diagnostics::core_guard::core_crash_reason_of(
            cstr_to_str(crash_file_path)?,
            cstr_to_str(stderr_tail)?,
            started_at_ms,
        )
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_is_core_gone_grpc_error(
    grpc_code: i32,
    message: *const c_char,
) -> i32 {
    ffi_bool(|| {
        Some(hiddify_diagnostics::core_guard::is_core_gone_grpc_error(
            grpc_code,
            cstr_to_str(message),
        ))
    })
}

#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_classify_core_start_failure(
    message: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        Some(
            hiddify_diagnostics::core_guard::classify_core_start_failure(cstr_to_str(message)?)
                .to_string(),
        )
    })
}

/// Scans `crash_reports`, `oom_reports`, and live `stderr` files in `working_dir` (`listCrashReports`).
#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_list_core_crash_reports_json(
    working_dir: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let dir = cstr_to_str(working_dir)?;
        let reports = hiddify_diagnostics::report_export::list_core_crash_reports(Path::new(dir));
        serde_json::to_string(&reports).ok()
    })
}

/// Assembles, scrubs, zips, and optionally X25519 `age`-encrypts a full diagnostics report.
/// Returns JSON `{"ok": true, "path": "...", "encrypted": bool}` or `{"ok": false, "error": "..."}`.
#[no_mangle]
pub unsafe extern "C" fn hiddify_diagnostics_export_report_json(
    request_json: *const c_char,
) -> *mut c_char {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    use hiddify_diagnostics::report_export::{export_diagnostics_report, ExportDiagnosticsOptions};
    use std::collections::BTreeMap;

    ffi_string(|| {
        let req_str = cstr_to_str(request_json)?;
        let req: Value = match serde_json::from_str(req_str) {
            Ok(v) => v,
            Err(e) => {
                return Some(json!({ "ok": false, "error": e.to_string() }).to_string());
            }
        };
        let working_dir = req.get("workingDir").and_then(Value::as_str).unwrap_or("");
        let temp_dir = req.get("tempDir").and_then(Value::as_str).unwrap_or("");
        if working_dir.is_empty() || temp_dir.is_empty() {
            return Some(
                json!({ "ok": false, "error": "workingDir and tempDir are required" }).to_string(),
            );
        }

        let decode_map = |field: &str| -> BTreeMap<String, Vec<u8>> {
            let mut out = BTreeMap::new();
            if let Some(obj) = req.get(field).and_then(Value::as_object) {
                for (k, v) in obj {
                    if let Some(b64) = v.as_str() {
                        if let Ok(bytes) = STANDARD.decode(b64.as_bytes()) {
                            out.insert(k.clone(), bytes);
                        }
                    }
                }
            }
            out
        };

        let dest_str = req
            .get("destinationPath")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty());
        let opts = ExportDiagnosticsOptions {
            working_dir: Path::new(working_dir),
            temp_dir: Path::new(temp_dir),
            destination_path: dest_str.map(Path::new),
            unencrypted: req
                .get("unencrypted")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            inline: req.get("inline").and_then(Value::as_bool).unwrap_or(false),
            public_key_override: req
                .get("publicKey")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty()),
            extra_files: decode_map("extraFilesB64"),
            generic_files: decode_map("genericFilesB64"),
            mode: req.get("mode").and_then(Value::as_str),
            core_version: req.get("coreVersion").and_then(Value::as_str),
            core_commit: req.get("coreCommit").and_then(Value::as_str),
            core_state: req.get("coreState").and_then(Value::as_str),
        };

        match export_diagnostics_report(&opts) {
            Ok(outcome) => Some(
                json!({
                    "ok": true,
                    "path": outcome.path,
                    "encrypted": outcome.encrypted,
                })
                .to_string(),
            ),
            Err(err) => Some(
                json!({
                    "ok": false,
                    "error": err,
                })
                .to_string(),
            ),
        }
    })
}
