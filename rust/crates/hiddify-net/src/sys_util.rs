//! Cross-platform OS utility FFI replacing manual Dart `dart:ffi` / `win32` calls:
//! - Process CPU time (`lib/core/utils/process_cpu_time.dart`)
//! - Windows custom URL protocol registration (`lib/core/router/deep_linking/url_protocol/windows_protocol.dart`)

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegisterUrlProtocolRequest {
    pub scheme: String,
    #[serde(default)]
    pub executable: Option<String>,
    #[serde(default)]
    pub arguments: Option<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UrlProtocolOutcome {
    pub ok: bool,
    #[serde(default)]
    pub skipped: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// Returns total process CPU time (user + kernel) in microseconds, or `None` when unsupported.
pub fn process_cpu_time_us() -> Option<i64> {
    #[cfg(unix)]
    {
        let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
        let rc = unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) };
        if rc != 0 {
            return None;
        }
        let user_us = (usage.ru_utime.tv_sec as i64)
            .checked_mul(1_000_000)?
            .checked_add(usage.ru_utime.tv_usec as i64)?;
        let sys_us = (usage.ru_stime.tv_sec as i64)
            .checked_mul(1_000_000)?
            .checked_add(usage.ru_stime.tv_usec as i64)?;
        user_us.checked_add(sys_us)
    }

    #[cfg(windows)]
    {
        #[repr(C)]
        #[derive(Default)]
        struct FileTime {
            dw_low_date_time: u32,
            dw_high_date_time: u32,
        }

        #[link(name = "kernel32")]
        extern "system" {
            fn GetCurrentProcess() -> isize;
            fn GetProcessTimes(
                h_process: isize,
                lp_creation_time: *mut FileTime,
                lp_exit_time: *mut FileTime,
                lp_kernel_time: *mut FileTime,
                lp_user_time: *mut FileTime,
            ) -> i32;
        }

        let mut creation = FileTime::default();
        let mut exit = FileTime::default();
        let mut kernel = FileTime::default();
        let mut user = FileTime::default();

        let ok = unsafe {
            GetProcessTimes(
                GetCurrentProcess(),
                &mut creation,
                &mut exit,
                &mut kernel,
                &mut user,
            )
        };
        if ok == 0 {
            return None;
        }
        let ticks = |ft: &FileTime| ((ft.dw_high_date_time as u64) << 32) | (ft.dw_low_date_time as u64);
        let total_us = (ticks(&kernel).saturating_add(ticks(&user))) / 10;
        i64::try_from(total_us).ok()
    }

    #[cfg(not(any(unix, windows)))]
    {
        None
    }
}

/// Registry subkey path under `HKEY_CURRENT_USER` for [scheme].
pub fn protocol_registry_key(scheme: &str) -> String {
    format!(r"SOFTWARE\Classes\{scheme}")
}

/// Sanitizes a single command-line argument matching `WindowsProtocolHandler._sanitize`.
pub fn sanitize_protocol_arg(arg: &str) -> String {
    let escaped = arg.replace("%s", "%1").replace('"', "\\\"");
    format!("\"{escaped}\"")
}

/// Builds the full Windows `shell\open\command` value matching `WindowsProtocolHandler.register`.
pub fn build_protocol_command(exe: &str, arguments: Option<&[String]>) -> String {
    let args: Vec<String> = match arguments {
        Some(list) if !list.is_empty() => list.iter().map(|a| sanitize_protocol_arg(a)).collect(),
        _ => vec![sanitize_protocol_arg("%s")],
    };
    format!("{exe} {}", args.join(" "))
}

/// Returns `true` when [exe_path] resides under any temp folder (matches `_isInTempDir`).
pub fn is_in_temp_dir(exe_path: &str, temp_dirs: &[&str]) -> bool {
    let exe = exe_path.to_ascii_lowercase();
    if exe.contains(r"\appdata\local\temp\") {
        return true;
    }
    temp_dirs.iter().any(|dir| {
        let trimmed = dir.trim().trim_end_matches(['\\', '/']);
        if trimmed.is_empty() {
            return false;
        }
        let prefix = format!("{}\\", trimmed.to_ascii_lowercase());
        exe.starts_with(&prefix)
    })
}

fn capitalize_scheme(scheme: &str) -> String {
    let mut chars = scheme.chars();
    match chars.next() {
        None => String::new(),
        Some(first) => format!("{}{}", first.to_uppercase(), chars.as_str()),
    }
}

/// Registers a custom URL protocol under `HKEY_CURRENT_USER\SOFTWARE\Classes\<scheme>` on Windows.
/// Safely no-ops on non-Windows platforms.
pub fn register_url_protocol(req: &RegisterUrlProtocolRequest) -> UrlProtocolOutcome {
    let scheme = req.scheme.trim();
    if scheme.is_empty() {
        return UrlProtocolOutcome {
            ok: false,
            skipped: false,
            error: Some("scheme must not be empty".to_string()),
        };
    }

    #[cfg(not(windows))]
    {
        let _ = (capitalize_scheme(scheme), &req.executable, &req.arguments);
        UrlProtocolOutcome {
            ok: true,
            skipped: true,
            error: None,
        }
    }

    #[cfg(windows)]
    {
        let exe = match req.executable.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(path) => path.to_string(),
            None => match std::env::current_exe() {
                Ok(p) => p.to_string_lossy().to_string(),
                Err(e) => {
                    return UrlProtocolOutcome {
                        ok: false,
                        skipped: false,
                        error: Some(format!("resolve current exe: {e}")),
                    };
                }
            },
        };

        let sys_temp = std::env::temp_dir().to_string_lossy().to_string();
        let env_temp = std::env::var("TEMP").unwrap_or_default();
        let env_tmp = std::env::var("TMP").unwrap_or_default();
        if is_in_temp_dir(&exe, &[&sys_temp, &env_temp, &env_tmp]) {
            return UrlProtocolOutcome {
                ok: true,
                skipped: true,
                error: None,
            };
        }

        let prefix = protocol_registry_key(scheme);
        let cmd_key = format!(r"{prefix}\shell\open\command");
        let cmd = build_protocol_command(&exe, req.arguments.as_deref());

        if win_reg::get_hkcu_string(&cmd_key, "").as_deref() == Some(cmd.as_str()) {
            return UrlProtocolOutcome {
                ok: true,
                skipped: false,
                error: None,
            };
        }

        let desc = format!("URL:{}", capitalize_scheme(scheme));
        if let Err(err) = win_reg::set_hkcu_string(&prefix, "", &desc)
            .and_then(|_| win_reg::set_hkcu_string(&prefix, "URL Protocol", ""))
            .and_then(|_| win_reg::set_hkcu_string(&cmd_key, "", &cmd))
        {
            return UrlProtocolOutcome {
                ok: false,
                skipped: false,
                error: Some(err),
            };
        }

        UrlProtocolOutcome {
            ok: true,
            skipped: false,
            error: None,
        }
    }
}

/// Removes `HKEY_CURRENT_USER\SOFTWARE\Classes\<scheme>` on Windows; no-ops on other platforms.
pub fn unregister_url_protocol(scheme: &str) -> UrlProtocolOutcome {
    let scheme = scheme.trim();
    if scheme.is_empty() {
        return UrlProtocolOutcome {
            ok: false,
            skipped: false,
            error: Some("scheme must not be empty".to_string()),
        };
    }

    #[cfg(not(windows))]
    {
        UrlProtocolOutcome {
            ok: true,
            skipped: true,
            error: None,
        }
    }

    #[cfg(windows)]
    {
        let key = protocol_registry_key(scheme);
        match win_reg::delete_hkcu_tree(&key) {
            Ok(()) => UrlProtocolOutcome {
                ok: true,
                skipped: false,
                error: None,
            },
            Err(err) => UrlProtocolOutcome {
                ok: false,
                skipped: false,
                error: Some(err),
            },
        }
    }
}

#[cfg(windows)]
mod win_reg {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::ptr;

    const HKEY_CURRENT_USER: isize = 0x80000001u32 as isize;
    const REG_SZ: u32 = 1;
    const RRF_RT_REG_SZ: u32 = 0x00000002;
    const ERROR_SUCCESS: i32 = 0;
    const ERROR_FILE_NOT_FOUND: i32 = 2;

    #[link(name = "advapi32")]
    extern "system" {
        fn RegGetValueW(
            hkey: isize,
            lp_sub_key: *const u16,
            lp_value: *const u16,
            dw_flags: u32,
            pdw_type: *mut u32,
            pv_data: *mut u8,
            pcb_data: *mut u32,
        ) -> i32;

        fn RegSetKeyValueW(
            hkey: isize,
            lp_sub_key: *const u16,
            lp_value_name: *const u16,
            dw_type: u32,
            lp_data: *const u8,
            cb_data: u32,
        ) -> i32;

        fn RegDeleteTreeW(hkey: isize, lp_sub_key: *const u16) -> i32;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn get_hkcu_string(sub_key: &str, value_name: &str) -> Option<String> {
        let key_w = to_wide(sub_key);
        let val_w = to_wide(value_name);
        let mut size: u32 = 0;
        let rc = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                key_w.as_ptr(),
                val_w.as_ptr(),
                RRF_RT_REG_SZ,
                ptr::null_mut(),
                ptr::null_mut(),
                &mut size,
            )
        };
        if rc != ERROR_SUCCESS || size == 0 {
            return None;
        }
        let mut buf = vec![0u8; size as usize];
        let rc = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                key_w.as_ptr(),
                val_w.as_ptr(),
                RRF_RT_REG_SZ,
                ptr::null_mut(),
                buf.as_mut_ptr(),
                &mut size,
            )
        };
        if rc != ERROR_SUCCESS {
            return None;
        }
        let words: Vec<u16> = buf[..size as usize]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .take_while(|&w| w != 0)
            .collect();
        String::from_utf16(&words).ok()
    }

    pub fn set_hkcu_string(sub_key: &str, value_name: &str, data: &str) -> Result<(), String> {
        let key_w = to_wide(sub_key);
        let val_w = to_wide(value_name);
        let data_w = to_wide(data);
        let rc = unsafe {
            RegSetKeyValueW(
                HKEY_CURRENT_USER,
                key_w.as_ptr(),
                val_w.as_ptr(),
                REG_SZ,
                data_w.as_ptr() as *const u8,
                (data_w.len() * 2) as u32,
            )
        };
        if rc == ERROR_SUCCESS {
            Ok(())
        } else {
            Err(format!("RegSetKeyValueW failed with code {rc}"))
        }
    }

    pub fn delete_hkcu_tree(sub_key: &str) -> Result<(), String> {
        let key_w = to_wide(sub_key);
        let rc = unsafe { RegDeleteTreeW(HKEY_CURRENT_USER, key_w.as_ptr()) };
        if rc == ERROR_SUCCESS || rc == ERROR_FILE_NOT_FOUND {
            Ok(())
        } else {
            Err(format!("RegDeleteTreeW failed with code {rc}"))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cpu_time_is_non_negative_on_unix_and_windows() {
        let first = process_cpu_time_us().expect("cpu time available on host");
        assert!(first >= 0);
        // Perform a tiny bit of work and confirm monotonicity.
        let mut acc: u64 = 0;
        for i in 0..10_000u64 {
            acc = acc.wrapping_add(i.wrapping_mul(31));
        }
        std::hint::black_box(acc);
        let second = process_cpu_time_us().expect("cpu time available on host");
        assert!(second >= first);
    }

    #[test]
    fn protocol_helpers_match_windows_handler_semantics() {
        assert_eq!(protocol_registry_key("hiddify"), r"SOFTWARE\Classes\hiddify");
        assert_eq!(sanitize_protocol_arg("%s"), "\"%1\"");
        assert_eq!(sanitize_protocol_arg("a\"b"), "\"a\\\"b\"");
        assert_eq!(
            build_protocol_command(r"C:\App\Hiddify.exe", None),
            r#"C:\App\Hiddify.exe "%1""#
        );
        assert_eq!(
            build_protocol_command(
                r"C:\App\Hiddify.exe",
                Some(&["--url".to_string(), "%s".to_string()])
            ),
            r#"C:\App\Hiddify.exe "--url" "%1""#
        );

        assert!(is_in_temp_dir(
            r"C:\Users\Alice\AppData\Local\Temp\Hiddify.exe",
            &[r"C:\Windows\Temp"]
        ));
        assert!(is_in_temp_dir(
            r"D:\CustomTemp\Hiddify.exe",
            &[r"D:\CustomTemp\"]
        ));
        assert!(!is_in_temp_dir(
            r"C:\Program Files\Hiddify\Hiddify.exe",
            &[r"C:\Users\Alice\AppData\Local\Temp"]
        ));
    }

    #[cfg(not(windows))]
    #[test]
    fn url_protocol_registration_is_safe_noop_on_non_windows() {
        let reg = register_url_protocol(&RegisterUrlProtocolRequest {
            scheme: "hiddify".to_string(),
            executable: None,
            arguments: None,
        });
        assert!(reg.ok && reg.skipped);

        let unreg = unregister_url_protocol("hiddify");
        assert!(unreg.ok && unreg.skipped);
    }
}
