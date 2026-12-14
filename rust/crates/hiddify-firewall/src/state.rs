//! Symlink-safe, ownership-preserving atomic state persistence (`firewall_state.json`).

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use rand::rngs::OsRng;
use rand::Rng;
use serde::{Deserialize, Serialize};

use crate::model::{
    FirewallBackendKind, FirewallConnectionPhase, FirewallError, FirewallPolicy, KillSwitchMode,
};

const STATE_FILENAME: &str = "firewall_state.json";
static SAVE_SEQ: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistedFirewallState {
    pub active: bool,
    pub mode: KillSwitchMode,
    pub phase: FirewallConnectionPhase,
    pub backend: FirewallBackendKind,
    #[serde(default)]
    pub pf_token: Option<String>,
    #[serde(default)]
    pub wfp_filter_ids: Vec<u64>,
    #[serde(default)]
    pub active_rule_count: usize,
    #[serde(default)]
    pub allowed_endpoints: Vec<String>,
    #[serde(default)]
    pub last_policy: Option<FirewallPolicy>,
    pub updated_at_unix_ms: u64,
}

pub fn now_unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn state_file_path(working_dir: &Path) -> PathBuf {
    working_dir.join(STATE_FILENAME)
}

pub fn pf_token_file_path(working_dir: &Path) -> PathBuf {
    working_dir.join("pf.token")
}

pub fn macos_dns_backup_path(working_dir: &Path) -> PathBuf {
    working_dir.join("macos_dns_backup.json")
}

pub fn ipc_dir_path(working_dir: &Path) -> PathBuf {
    working_dir.join("ipc")
}

pub fn load_state(working_dir: &Path) -> Option<PersistedFirewallState> {
    let path = state_file_path(working_dir);
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str(&raw).ok()
}

/// Writes `bytes` atomically to `dest` via a unique `0600` `O_CREAT | O_EXCL | O_NOFOLLOW` temp file,
/// preserving non-root directory ownership `(uid, gid)` when executed as `root` on Unix so the
/// unprivileged Hiddify UI never hits `EACCES`.
pub fn atomic_write_private_file(
    working_dir: &Path,
    dest: &Path,
    bytes: &[u8],
) -> Result<(), FirewallError> {
    ensure_private_dir(working_dir)?;
    if let Some(parent) = dest.parent() {
        if parent != working_dir {
            ensure_private_dir(parent)?;
        }
    }

    let seq = SAVE_SEQ.fetch_add(1, Ordering::Relaxed);
    let nonce: u64 = OsRng.gen();
    let base_name = dest
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("state");
    let parent_dir = dest.parent().unwrap_or(working_dir);
    let tmp = parent_dir.join(format!(
        ".{base_name}.{}.{}.{seq}.{nonce:016x}.tmp",
        std::process::id(),
        now_unix_ms()
    ));

    let write_res = (|| -> std::io::Result<()> {
        let mut opts = fs::OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
            opts.mode(0o600);
            opts.custom_flags(libc::O_NOFOLLOW);
            let mut file = opts.open(&tmp)?;
            let _ = file.set_permissions(fs::Permissions::from_mode(0o600));
            file.write_all(bytes)?;
            let _ = file.sync_all();
            chown_to_dir_owner(&file, working_dir);
        }
        #[cfg(not(unix))]
        {
            let mut file = opts.open(&tmp)?;
            file.write_all(bytes)?;
            let _ = file.sync_all();
        }
        fs::rename(&tmp, dest)?;
        Ok(())
    })();

    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(FirewallError::Io(e));
    }
    Ok(())
}

pub fn ensure_private_dir(dir: &Path) -> std::io::Result<()> {
    if !dir.exists() {
        let mut builder = fs::DirBuilder::new();
        builder.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.create(dir)?;
    }
    Ok(())
}

#[cfg(unix)]
pub fn chown_to_dir_owner(file: &fs::File, reference_dir: &Path) {
    use std::os::unix::fs::MetadataExt;
    use std::os::unix::io::AsRawFd;
    if unsafe { libc::geteuid() } != 0 {
        return;
    }
    if let Ok(meta) = fs::metadata(reference_dir) {
        let uid = meta.uid();
        let gid = meta.gid();
        if uid != 0 {
            let _ = unsafe { libc::fchown(file.as_raw_fd(), uid, gid) };
        }
    }
}

pub fn save_state(working_dir: &Path, state: &PersistedFirewallState) -> Result<(), FirewallError> {
    let payload = serde_json::to_vec_pretty(state)?;
    let dest = state_file_path(working_dir);
    atomic_write_private_file(working_dir, &dest, &payload)
}

pub fn clear_state(working_dir: &Path) -> Result<(), FirewallError> {
    let path = state_file_path(working_dir);
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    Ok(())
}
