//! Privilege probing (`root`, `CAP_NET_ADMIN`, Windows Administrator) and hardened privileged
//! session daemon launcher (`hiddify-firewall-ctl daemon`).
//!
//! Security hardening (`AUDIT-05` & `AUDIT-11`):
//! - Never searches untrusted `PATH` directories for `hiddify-firewall-ctl` (prevents local PATH LPE).
//! - Uses private `<working_dir>/ipc/` (`0700`) with `O_CREAT | O_EXCL | O_NOFOLLOW` `0600` handshake
//!   files instead of world-writable `/tmp`.
//! - Supports Linux `$APPIMAGE` FUSE elevation (`pkexec "$APPIMAGE" hiddify-firewall-ctl ...`).
//! - Implements proper `CommandLineToArgvW` backslash doubling (`2N` / `2N+1`) on Windows.

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
#[cfg(any(target_os = "macos", target_os = "linux"))]
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

use crate::daemon::{
    endpoint_file_path, generate_hex_secret, try_send_daemon_rpc, DaemonCommand,
    DaemonHandshakeRequest,
};
use crate::model::{FirewallError, FirewallStatus};
use crate::state::{atomic_write_private_file, ensure_private_dir, ipc_dir_path};

/// Reports whether the current process has sufficient kernel privileges to program host firewall rules
/// directly in-process (`root` on macOS/Linux, `CAP_NET_ADMIN` on Linux, Administrator on Windows).
pub fn has_firewall_privilege() -> bool {
    #[cfg(target_os = "windows")]
    {
        windows_is_admin()
    }
    #[cfg(target_os = "linux")]
    {
        linux_has_net_admin()
    }
    #[cfg(all(unix, not(target_os = "linux")))]
    {
        unsafe { libc::geteuid() == 0 || libc::getuid() == 0 }
    }
    #[cfg(not(any(target_os = "windows", unix)))]
    {
        false
    }
}

/// Reports whether an interactive privilege-elevation mechanism (`pkexec`, `osascript`, or UAC)
/// AND a trusted `hiddify-firewall-ctl` helper binary are available on this desktop system.
pub fn elevation_available(explicit_helper: Option<&str>) -> bool {
    if has_firewall_privilege() {
        return true;
    }
    let Some(helper) = resolve_helper_binary(explicit_helper) else {
        return false;
    };
    if !helper.exists() {
        return false;
    }
    #[cfg(target_os = "macos")]
    {
        Path::new("/usr/bin/osascript").exists()
    }
    #[cfg(target_os = "linux")]
    {
        find_in_path("pkexec").is_some()
    }
    #[cfg(target_os = "windows")]
    {
        true
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        false
    }
}

/// Resolves `hiddify-firewall-ctl` strictly from trusted application-bundle locations or an explicit
/// verified absolute path (NEVER falling back to untrusted `PATH` directories).
pub fn resolve_helper_binary(explicit_path: Option<&str>) -> Option<PathBuf> {
    if let Some(p) = explicit_path.map(str::trim).filter(|s| !s.is_empty()) {
        let pb = PathBuf::from(p);
        if pb.is_absolute() && pb.is_file() {
            return Some(pb);
        }
    }
    #[cfg(target_os = "linux")]
    if let Ok(appimage) = env::var("APPIMAGE") {
        let ai_path = PathBuf::from(appimage.trim());
        if ai_path.is_absolute() && ai_path.is_file() {
            return Some(ai_path);
        }
    }
    let bin_name = if cfg!(target_os = "windows") {
        "hiddify-firewall-ctl.exe"
    } else {
        "hiddify-firewall-ctl"
    };
    if let Ok(exe) = env::current_exe() {
        if let Some(parent) = exe.parent() {
            for candidate in [
                parent.join(bin_name),
                parent.join("lib").join(bin_name),
            ] {
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
            if let Some(contents) = parent.parent() {
                for candidate in [
                    contents.join("Helpers").join(bin_name),
                    contents.join("MacOS").join(bin_name),
                    contents.join("Frameworks").join(bin_name),
                ] {
                    if candidate.is_file() {
                        return Some(candidate);
                    }
                }
            }
        }
    }
    None
}

pub fn find_in_path(binary: &str) -> Option<PathBuf> {
    let path_var = env::var_os("PATH")?;
    for dir in env::split_paths(&path_var) {
        let candidate = dir.join(binary);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

///Quotes a single argument according to Win32 `CommandLineToArgvW` rules (`2N` backslashes before
/// closing `"`, `2N+1` before embedded `"`).
pub fn quote_windows_argv(arg: &str) -> String {
    if !arg.is_empty() && !arg.contains([' ', '\t', '"']) {
        return arg.to_string();
    }
    let mut out = String::with_capacity(arg.len() + 4);
    out.push('"');
    let mut backslashes = 0usize;
    for ch in arg.chars() {
        if ch == '\\' {
            backslashes += 1;
        } else if ch == '"' {
            for _ in 0..(backslashes * 2 + 1) {
                out.push('\\');
            }
            out.push('"');
            backslashes = 0;
        } else {
            for _ in 0..backslashes {
                out.push('\\');
            }
            backslashes = 0;
            out.push(ch);
        }
    }
    for _ in 0..(backslashes * 2) {
        out.push('\\');
    }
    out.push('"');
    out
}

/// Executes `command` via an active privileged session daemon if running, or spawns a new privileged
/// session daemon when `elevate_if_needed` is true.
pub fn dispatch_privileged_command(
    working_dir: &Path,
    command: DaemonCommand,
    elevate_if_needed: bool,
    explicit_helper: Option<&str>,
) -> Result<FirewallStatus, FirewallError> {
    // Fast path: reuse existing authenticated session daemon (0ms, zero OS password prompt!)
    if let Some(res) = try_send_daemon_rpc(working_dir, command.clone()) {
        return res;
    }

    if !elevate_if_needed {
        return Err(FirewallError::PrivilegeRequired(
            "privileged firewall session is not active".to_string(),
        ));
    }

    ensure_daemon_started(working_dir, explicit_helper)?;

    match try_send_daemon_rpc(working_dir, command) {
        Some(res) => res,
        None => Err(FirewallError::BackendFailure {
            backend: "daemon_ipc".to_string(),
            message: "privileged firewall daemon started but did not accept RPC".to_string(),
        }),
    }
}

fn ensure_daemon_started(
    working_dir: &Path,
    explicit_helper: Option<&str>,
) -> Result<(), FirewallError> {
    let helper = resolve_helper_binary(explicit_helper).ok_or_else(|| {
        FirewallError::PrivilegeRequired(
            "hiddify-firewall-ctl helper binary not found in application bundle".to_string(),
        )
    })?;

    let ipc_dir = ipc_dir_path(working_dir);
    ensure_private_dir(&ipc_dir)?;
    let _ = fs::remove_file(endpoint_file_path(working_dir));

    let init_secret = generate_hex_secret();
    let req = DaemonHandshakeRequest {
        working_dir: working_dir.to_string_lossy().into_owned(),
        owner_pid: std::process::id(),
        client_secret: init_secret.clone(),
    };
    let req_bytes = serde_json::to_vec(&req)?;
    let req_path = ipc_dir.join(format!("daemon-init-{}.json", &init_secret[..16]));

    struct InitFileGuard(PathBuf);
    impl Drop for InitFileGuard {
        fn drop(&mut self) {
            let _ = fs::remove_file(&self.0);
        }
    }
    let _guard = InitFileGuard(req_path.clone());
    atomic_write_private_file(working_dir, &req_path, &req_bytes)?;

    spawn_elevated_daemon(&helper, &req_path)?;

    let ep_path = endpoint_file_path(working_dir);
    let deadline = Instant::now() + Duration::from_secs(12);
    while Instant::now() < deadline {
        if ep_path.is_file() {
            if let Some(Ok(_)) = try_send_daemon_rpc(working_dir, DaemonCommand::Status) {
                return Ok(());
            }
        }
        thread::sleep(Duration::from_millis(50));
    }

    Err(FirewallError::BackendFailure {
        backend: "daemon_ipc".to_string(),
        message: "timed out waiting for privileged firewall daemon handshake".to_string(),
    })
}

#[cfg(target_os = "macos")]
fn spawn_elevated_daemon(helper: &Path, req_path: &Path) -> Result<(), FirewallError> {
    fn posix_single_quote(s: &str) -> String {
        format!("'{}'", s.replace('\'', r"'\''"))
    }
    let shell_cmd = format!(
        "{} daemon {}",
        posix_single_quote(&helper.to_string_lossy()),
        posix_single_quote(&req_path.to_string_lossy()),
    );
    let applescript_escaped = shell_cmd.replace('\\', "\\\\").replace('"', "\\\"");
    let script = format!("do shell script \"{applescript_escaped}\" with administrator privileges");
    let output = Command::new("/usr/bin/osascript")
        .arg("-e")
        .arg(&script)
        .output()?;
    if output.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    if stderr.contains("-128") || stderr.to_ascii_lowercase().contains("canceled") {
        return Err(FirewallError::ElevationRefused(stderr));
    }
    Err(FirewallError::BackendFailure {
        backend: "osascript".to_string(),
        message: stderr,
    })
}

#[cfg(target_os = "linux")]
fn spawn_elevated_daemon(helper: &Path, req_path: &Path) -> Result<(), FirewallError> {
    let pkexec = find_in_path("pkexec").ok_or_else(|| {
        FirewallError::PrivilegeRequired("pkexec (polkit) is not installed".to_string())
    })?;
    let is_appimage = env::var("APPIMAGE")
        .ok()
        .filter(|s| !s.is_empty())
        .map(|ai| Path::new(&ai) == helper)
        .unwrap_or(false);

    let mut cmd = Command::new(pkexec);
    cmd.arg(helper);
    if is_appimage {
        cmd.arg("hiddify-firewall-ctl");
    }
    cmd.arg("daemon").arg(req_path);

    let output = cmd.output()?;
    if output.status.success() {
        return Ok(());
    }
    let code = output.status.code().unwrap_or(1);
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    if code == 126 || code == 127 {
        return Err(FirewallError::ElevationRefused(stderr));
    }
    Err(FirewallError::BackendFailure {
        backend: "pkexec".to_string(),
        message: stderr,
    })
}

#[cfg(target_os = "windows")]
fn spawn_elevated_daemon(helper: &Path, req_path: &Path) -> Result<(), FirewallError> {
    use std::ffi::{c_void, OsStr};
    use std::os::windows::ffi::OsStrExt;
    use std::ptr;

    const SEE_MASK_NOCLOSEPROCESS: u32 = 0x0000_0040;
    const SW_HIDE: i32 = 0;

    #[repr(C)]
    struct ShellExecuteInfoW {
        cb_size: u32,
        f_mask: u32,
        hwnd: *mut c_void,
        lp_verb: *const u16,
        lp_file: *const u16,
        lp_parameters: *const u16,
        lp_directory: *const u16,
        n_show: i32,
        h_inst_app: *mut c_void,
        lp_id_list: *mut c_void,
        lp_class: *const u16,
        hkey_class: *mut c_void,
        dw_hot_key: u32,
        h_icon: *mut c_void,
        h_process: *mut c_void,
    }

    #[link(name = "shell32")]
    extern "system" {
        fn ShellExecuteExW(exec_info: *mut ShellExecuteInfoW) -> i32;
    }
    extern "system" {
        fn CloseHandle(handle: *mut c_void) -> i32;
    }

    let params = format!("daemon {}", quote_windows_argv(&req_path.to_string_lossy()));
    let verb_w: Vec<u16> = OsStr::new("runas").encode_wide().chain(Some(0)).collect();
    let file_w: Vec<u16> = helper.as_os_str().encode_wide().chain(Some(0)).collect();
    let params_w: Vec<u16> = OsStr::new(&params).encode_wide().chain(Some(0)).collect();

    unsafe {
        let mut info = ShellExecuteInfoW {
            cb_size: std::mem::size_of::<ShellExecuteInfoW>() as u32,
            f_mask: SEE_MASK_NOCLOSEPROCESS,
            hwnd: ptr::null_mut(),
            lp_verb: verb_w.as_ptr(),
            lp_file: file_w.as_ptr(),
            lp_parameters: params_w.as_ptr(),
            lp_directory: ptr::null(),
            n_show: SW_HIDE,
            h_inst_app: ptr::null_mut(),
            lp_id_list: ptr::null_mut(),
            lp_class: ptr::null(),
            hkey_class: ptr::null_mut(),
            dw_hot_key: 0,
            h_icon: ptr::null_mut(),
            h_process: ptr::null_mut(),
        };
        if ShellExecuteExW(&mut info) == 0 {
            return Err(FirewallError::ElevationRefused(
                std::io::Error::last_os_error().to_string(),
            ));
        }
        if !info.h_process.is_null() {
            // Daemon runs in background until Shutdown RPC or parent-PID exit; release handle here
            let _ = CloseHandle(info.h_process);
        }
    }
    Ok(())
}

#[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
fn spawn_elevated_daemon(_helper: &Path, _req_path: &Path) -> Result<(), FirewallError> {
    Err(FirewallError::PrivilegeRequired(
        "elevation is not supported on this OS".to_string(),
    ))
}

#[cfg(target_os = "windows")]
fn windows_is_admin() -> bool {
    use std::ffi::c_void;
    use std::ptr;

    const WIN_BUILTIN_ADMINISTRATORS_SID: u32 = 26;
    extern "system" {
        fn CreateWellKnownSid(
            well_known_sid_type: u32,
            domain_sid: *mut c_void,
            sid: *mut u8,
            cb_sid: *mut u32,
        ) -> i32;
        fn CheckTokenMembership(
            token_handle: *mut c_void,
            sid_to_check: *mut u8,
            is_member: *mut i32,
        ) -> i32;
    }

    unsafe {
        let mut sid = [0u8; 68];
        let mut cb_sid = sid.len() as u32;
        if CreateWellKnownSid(
            WIN_BUILTIN_ADMINISTRATORS_SID,
            ptr::null_mut(),
            sid.as_mut_ptr(),
            &mut cb_sid,
        ) == 0
        {
            return false;
        }
        let mut is_member: i32 = 0;
        if CheckTokenMembership(ptr::null_mut(), sid.as_mut_ptr(), &mut is_member) == 0 {
            return false;
        }
        is_member != 0
    }
}

#[cfg(target_os = "linux")]
fn linux_has_net_admin() -> bool {
    if unsafe { libc::geteuid() == 0 || libc::getuid() == 0 } {
        return true;
    }
    #[repr(C)]
    #[derive(Default)]
    struct CapUserHeader {
        version: u32,
        pid: i32,
    }
    #[repr(C)]
    #[derive(Default, Clone, Copy)]
    struct CapUserData {
        effective: u32,
        permitted: u32,
        inheritable: u32,
    }
    const LINUX_CAPABILITY_VERSION_3: u32 = 0x2008_0522;
    const CAP_NET_ADMIN: u32 = 12;

    let mut hdr = CapUserHeader {
        version: LINUX_CAPABILITY_VERSION_3,
        pid: 0,
    };
    let mut data = [CapUserData::default(); 2];
    let rc = unsafe {
        libc::syscall(
            libc::SYS_capget,
            &mut hdr as *mut CapUserHeader,
            data.as_mut_ptr(),
        )
    };
    rc == 0 && (data[0].effective & (1u32 << CAP_NET_ADMIN)) != 0
}
