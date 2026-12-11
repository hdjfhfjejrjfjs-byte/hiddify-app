//! Zero-dependency cross-platform privileged firewall session daemon (`hiddify-firewall-ctl daemon`).
//!
//! Security & Reliability Invariants:
//! 1. Listens exclusively on `127.0.0.1:0` (ephemeral loopback TCP port — always permitted by
//!    `000.allowLoopback` across PF, nftables, iptables, and WFP).
//! 2. Authenticates requests and responses with mutual 256-bit CSPRNG hex secrets compared in
//!    constant time, stored in `<working_dir>/ipc/daemon-endpoint.json` (`0600`, `O_NOFOLLOW`,
//!    `fchown`ed to the unprivileged owner UID on Unix).
//! 3. Pins all operations strictly to the `working_dir` established at daemon launch.
//! 4. Runs a `500ms` parent-PID liveness watchdog: if the parent Hiddify process crashes or receives
//!    `SIGKILL` while `Soft` KillSwitch is active, the daemon automatically strips `Soft` kernel
//!    rules (and closes any Windows WFP dynamic session) before exiting.

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};

use crate::model::{FirewallError, FirewallPolicy, FirewallStatus, KillSwitchMode};
use crate::state::{atomic_write_private_file, ipc_dir_path, load_state};

const ENDPOINT_FILENAME: &str = "daemon-endpoint.json";
const MAX_RPC_LINE_BYTES: usize = 65_536;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DaemonHandshakeRequest {
    pub working_dir: String,
    pub owner_pid: u32,
    pub client_secret: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DaemonEndpointInfo {
    pub port: u16,
    pub daemon_pid: u32,
    pub owner_pid: u32,
    pub client_secret: String,
    pub server_secret: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op", content = "payload", rename_all = "snake_case")]
pub enum DaemonCommand {
    Apply(Box<FirewallPolicy>),
    Disable,
    EmergencyReset,
    Status,
    Shutdown,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DaemonRpcRequest {
    client_secret: String,
    command: DaemonCommand,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DaemonRpcResponse {
    server_secret: String,
    status: FirewallStatus,
}

pub fn endpoint_file_path(working_dir: &Path) -> PathBuf {
    ipc_dir_path(working_dir).join(ENDPOINT_FILENAME)
}

pub fn generate_hex_secret() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    let mut out = String::with_capacity(64);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

pub fn constant_time_eq(a: &str, b: &str) -> bool {
    let ab = a.as_bytes();
    let bb = b.as_bytes();
    if ab.len() != bb.len() || ab.is_empty() {
        return false;
    }
    let diff = ab.iter().zip(bb.iter()).fold(0u8, |acc, (&x, &y)| acc | (x ^ y));
    diff == 0
}

/// Attempts to send `command` to an already-running session daemon for `working_dir`.
/// Returns `None` if no live daemon endpoint exists for the current process.
pub fn try_send_daemon_rpc(
    working_dir: &Path,
    command: DaemonCommand,
) -> Option<Result<FirewallStatus, FirewallError>> {
    let ep_path = endpoint_file_path(working_dir);
    let raw = fs::read_to_string(&ep_path).ok()?;
    let info: DaemonEndpointInfo = match serde_json::from_str(&raw) {
        Ok(i) => i,
        Err(_) => {
            let _ = fs::remove_file(&ep_path);
            return None;
        }
    };

    if info.owner_pid != std::process::id() {
        return None;
    }

    let addr = SocketAddr::from(([127, 0, 0, 1], info.port));
    let mut stream = match TcpStream::connect_timeout(&addr, Duration::from_millis(400)) {
        Ok(s) => s,
        Err(_) => {
            let _ = fs::remove_file(&ep_path);
            return None;
        }
    };

    let _ = stream.set_read_timeout(Some(Duration::from_secs(8)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(3)));

    let req = DaemonRpcRequest {
        client_secret: info.client_secret.clone(),
        command,
    };
    let mut line = match serde_json::to_vec(&req) {
        Ok(v) => v,
        Err(e) => return Some(Err(FirewallError::Json(e))),
    };
    line.push(b'\n');

    if let Err(e) = stream.write_all(&line).and_then(|_| stream.flush()) {
        let _ = fs::remove_file(&ep_path);
        return Some(Err(FirewallError::Io(e)));
    }

    let mut reader = BufReader::new(stream);
    let mut resp_line = String::new();
    if let Err(e) = reader.read_line(&mut resp_line) {
        return Some(Err(FirewallError::Io(e)));
    }
    if resp_line.trim().is_empty() {
        return None;
    }

    let resp: DaemonRpcResponse = match serde_json::from_str(resp_line.trim()) {
        Ok(r) => r,
        Err(e) => return Some(Err(FirewallError::Json(e))),
    };
    if !constant_time_eq(&resp.server_secret, &info.server_secret) {
        return Some(Err(FirewallError::BackendFailure {
            backend: "daemon_ipc".to_string(),
            message: "daemon server_secret verification failed".to_string(),
        }));
    }

    Some(Ok(resp.status))
}

/// Requests graceful shutdown of any running session daemon for `working_dir`.
pub fn stop_session_daemon(working_dir: &Path) {
    let _ = try_send_daemon_rpc(working_dir, DaemonCommand::Shutdown);
    let _ = fs::remove_file(endpoint_file_path(working_dir));
}

/// Entry point executed by `hiddify-firewall-ctl daemon <init_req_json_path>`.
pub fn run_daemon_from_file(init_req_path: &Path, detach_background: bool) -> Result<(), String> {
    let raw = fs::read_to_string(init_req_path)
        .map_err(|e| format!("failed reading daemon handshake {}: {e}", init_req_path.display()))?;
    let _ = fs::remove_file(init_req_path);
    let req: DaemonHandshakeRequest =
        serde_json::from_str(&raw).map_err(|e| format!("invalid daemon handshake JSON: {e}"))?;

    if req.client_secret.len() < 32 {
        return Err("client_secret too short".to_string());
    }

    let wd = PathBuf::from(&req.working_dir);
    let listener = TcpListener::bind(("127.0.0.1", 0))
        .map_err(|e| format!("failed binding loopback daemon socket: {e}"))?;
    let port = listener
        .local_addr()
        .map_err(|e| format!("failed reading local daemon port: {e}"))?
        .port();

    #[cfg(unix)]
    if detach_background {
        // Fork in single-threaded startup BEFORE spawning threads so `osascript` / `pkexec`
        // receives immediate exit(0) and closed stdio descriptors while child serves in background.
        unsafe {
            let pid = libc::fork();
            if pid < 0 {
                return Err(format!("fork failed: {}", std::io::Error::last_os_error()));
            }
            if pid > 0 {
                std::process::exit(0);
            }
            let _ = libc::setsid();
            let _ = libc::chdir(c"/".as_ptr());
            let devnull = libc::open(c"/dev/null".as_ptr(), libc::O_RDWR);
            if devnull >= 0 {
                let _ = libc::dup2(devnull, 0);
                let _ = libc::dup2(devnull, 1);
                let _ = libc::dup2(devnull, 2);
                if devnull > 2 {
                    let _ = libc::close(devnull);
                }
            }
        }
    }
    #[cfg(not(unix))]
    let _ = detach_background;

    let server_secret = generate_hex_secret();
    let ep_info = DaemonEndpointInfo {
        port,
        daemon_pid: std::process::id(),
        owner_pid: req.owner_pid,
        client_secret: req.client_secret.clone(),
        server_secret: server_secret.clone(),
    };
    let ep_bytes = serde_json::to_vec_pretty(&ep_info).map_err(|e| e.to_string())?;
    let ep_path = endpoint_file_path(&wd);
    atomic_write_private_file(&wd, &ep_path, &ep_bytes).map_err(|e| e.to_string())?;

    serve_daemon_loop(
        listener,
        wd,
        req.owner_pid,
        req.client_secret,
        server_secret,
    );
    Ok(())
}

pub fn serve_daemon_loop(
    listener: TcpListener,
    working_dir: PathBuf,
    owner_pid: u32,
    expected_client_secret: String,
    server_secret: String,
) {
    let _ = listener.set_nonblocking(true);
    let stop_flag = Arc::new(AtomicBool::new(false));
    let active_conns = Arc::new(AtomicUsize::new(0));

    // Parent-PID liveness watchdog (500ms tick)
    {
        let stop_wd = Arc::clone(&stop_flag);
        let wd_dir = working_dir.clone();
        thread::spawn(move || {
            while !stop_wd.load(Ordering::Relaxed) {
                thread::sleep(Duration::from_millis(500));
                if stop_wd.load(Ordering::Relaxed) {
                    break;
                }
                if !is_process_alive(owner_pid) {
                    // Parent UI crashed or exited abruptly: clean up Soft rules automatically!
                    if let Some(st) = load_state(&wd_dir) {
                        if st.active && st.mode == KillSwitchMode::Soft {
                            let _ = crate::disable(&crate::model::DisableFirewallRequest {
                                working_dir: wd_dir.to_string_lossy().into_owned(),
                                elevate_if_needed: false,
                                helper_binary_path: None,
                            });
                        }
                    }
                    let _ = fs::remove_file(endpoint_file_path(&wd_dir));
                    stop_wd.store(true, Ordering::SeqCst);
                    break;
                }
            }
        });
    }

    while !stop_flag.load(Ordering::Relaxed) {
        match listener.accept() {
            Ok((stream, _peer)) => {
                if active_conns.load(Ordering::Relaxed) >= 4 {
                    drop(stream);
                    continue;
                }
                active_conns.fetch_add(1, Ordering::Relaxed);
                let wd_clone = working_dir.clone();
                let client_sec = expected_client_secret.clone();
                let server_sec = server_secret.clone();
                let stop_conn = Arc::clone(&stop_flag);
                let counter = Arc::clone(&active_conns);
                thread::spawn(move || {
                    let _ = stream.set_nonblocking(false);
                    handle_single_client(stream, &wd_clone, &client_sec, &server_sec, &stop_conn);
                    counter.fetch_sub(1, Ordering::Relaxed);
                });
            }
            Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(25));
            }
            Err(_) => {
                thread::sleep(Duration::from_millis(50));
            }
        }
    }

    let _ = fs::remove_file(endpoint_file_path(&working_dir));
}

fn handle_single_client(
    mut stream: TcpStream,
    working_dir: &Path,
    expected_client_secret: &str,
    server_secret: &str,
    stop_flag: &AtomicBool,
) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));

    let mut line = String::new();
    {
        let mut reader = BufReader::new(&stream);
        use std::io::Read as _;
        if reader
            .by_ref()
            .take(MAX_RPC_LINE_BYTES as u64)
            .read_line(&mut line)
            .is_err()
        {
            return;
        }
    }

    let Ok(req) = serde_json::from_str::<DaemonRpcRequest>(line.trim()) else {
        return;
    };
    if !constant_time_eq(&req.client_secret, expected_client_secret) {
        return;
    }

    let wd_str = working_dir.to_string_lossy().into_owned();
    let mut should_shutdown = false;
    let status = match req.command {
        DaemonCommand::Apply(mut policy) => {
            policy.working_dir = wd_str;
            policy.elevate_if_needed = false;
            policy.in_helper_process = false;
            policy.in_daemon_process = true;
            crate::apply_policy(&policy)
        }
        DaemonCommand::Disable => crate::disable_in_daemon(&wd_str),
        DaemonCommand::EmergencyReset => crate::emergency_reset_in_daemon(&wd_str),
        DaemonCommand::Status => crate::status_in_daemon(&wd_str),
        DaemonCommand::Shutdown => {
            should_shutdown = true;
            crate::status_in_daemon(&wd_str)
        }
    };

    let resp = DaemonRpcResponse {
        server_secret: server_secret.to_string(),
        status,
    };
    if let Ok(mut out) = serde_json::to_vec(&resp) {
        out.push(b'\n');
        let _ = stream.write_all(&out);
        let _ = stream.flush();
    }

    if should_shutdown {
        stop_flag.store(true, Ordering::SeqCst);
    }
}

pub fn is_process_alive(pid: u32) -> bool {
    if pid == 0 {
        return false;
    }
    #[cfg(unix)]
    {
        let rc = unsafe { libc::kill(pid as libc::pid_t, 0) };
        if rc == 0 {
            return !is_linux_zombie(pid);
        }
        std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
    }
    #[cfg(target_os = "windows")]
    {
        use std::ffi::c_void;
        const SYNCHRONIZE: u32 = 0x0010_0000;
        const WAIT_TIMEOUT: u32 = 0x0000_0102;
        extern "system" {
            fn OpenProcess(desired_access: u32, inherit_handle: i32, process_id: u32)
                -> *mut c_void;
            fn WaitForSingleObject(handle: *mut c_void, milliseconds: u32) -> u32;
            fn CloseHandle(handle: *mut c_void) -> i32;
        }
        unsafe {
            let h = OpenProcess(SYNCHRONIZE, 0, pid);
            if h.is_null() {
                return false;
            }
            let wait_rc = WaitForSingleObject(h, 0);
            let _ = CloseHandle(h);
            wait_rc == WAIT_TIMEOUT
        }
    }
    #[cfg(not(any(unix, target_os = "windows")))]
    {
        let _ = pid;
        false
    }
}

#[cfg(unix)]
fn is_linux_zombie(pid: u32) -> bool {
    #[cfg(target_os = "linux")]
    {
        if let Ok(stat) = fs::read_to_string(format!("/proc/{pid}/stat")) {
            if let Some(rparen) = stat.rfind(')') {
                let after = stat[rparen + 1..].trim_start();
                if after.starts_with('Z') {
                    return true;
                }
            }
        }
        false
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = pid;
        false
    }
}
