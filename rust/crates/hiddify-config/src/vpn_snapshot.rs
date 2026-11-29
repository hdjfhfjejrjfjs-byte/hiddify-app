//! Privileged VPN configuration local-file resource snapshotter
//! (`lib/hiddifycore/core_interface/vpn_config_snapshot.dart`).
//!
//! Walks a Sing-box / Hiddify JSON profile in insertion order (`serde_json` `preserve_order`),
//! reads referenced local certificates, keys, and local `geoip`/`geosite`/rule-set files up to the
//! 32 MiB total cap, and rewrites their JSON paths to `resources/<index>-<sanitized_basename>` so
//! privileged root / system-extension VPN services can load them without reading user home folders.

use std::fs;
use std::path::{Path, PathBuf};

use indexmap::IndexMap;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Maximum combined byte size of all snapshotted local VPN resources (`32 MiB`).
pub const MAX_VPN_SNAPSHOT_BYTES: usize = 32 * 1024 * 1024;

/// Exact error message thrown by `snapshotVpnConfiguration` when local resources exceed 32 MiB.
pub const ERR_VPN_SNAPSHOT_LIMIT_EXCEEDED: &str =
    "Local VPN resources exceed the 32 MB snapshot limit. Use remote rule sets for large files.";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VpnSnapshotError {
    Io { path: String, message: String },
    InvalidJson(String),
    LimitExceeded,
}

impl VpnSnapshotError {
    pub fn kind_str(&self) -> &'static str {
        match self {
            Self::Io { .. } => "io_error",
            Self::InvalidJson(_) => "invalid_json",
            Self::LimitExceeded => "limit_exceeded",
        }
    }

    pub fn message(&self) -> String {
        match self {
            Self::Io { path, message } => format!("{path}: {message}"),
            Self::InvalidJson(msg) => msg.clone(),
            Self::LimitExceeded => ERR_VPN_SNAPSHOT_LIMIT_EXCEEDED.to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VpnConfigSnapshot {
    pub config_json: String,
    pub resources: IndexMap<String, Vec<u8>>,
}

/// Reads `config_path`, snapshots all referenced local files relative to `working_dir`, and returns
/// the rewritten JSON string plus ordered resource byte map.
pub fn snapshot_vpn_configuration(
    config_path: &Path,
    working_dir: &Path,
) -> Result<VpnConfigSnapshot, VpnSnapshotError> {
    let content = fs::read_to_string(config_path).map_err(|e| VpnSnapshotError::Io {
        path: config_path.to_string_lossy().into_owned(),
        message: e.to_string(),
    })?;
    snapshot_vpn_configuration_str(&content, working_dir)
}

/// In-memory variant of `snapshot_vpn_configuration` accepting raw JSON text.
pub fn snapshot_vpn_configuration_str(
    content: &str,
    working_dir: &Path,
) -> Result<VpnConfigSnapshot, VpnSnapshotError> {
    let mut doc: Value =
        serde_json::from_str(content).map_err(|e| VpnSnapshotError::InvalidJson(e.to_string()))?;
    let mut resources: IndexMap<String, Vec<u8>> = IndexMap::new();
    let mut total_bytes: usize = 0;

    collect_resources(&mut doc, None, working_dir, &mut resources, &mut total_bytes)?;

    let config_json =
        serde_json::to_string(&doc).map_err(|e| VpnSnapshotError::InvalidJson(e.to_string()))?;
    Ok(VpnConfigSnapshot {
        config_json,
        resources,
    })
}

fn collect_resources(
    value: &mut Value,
    parent_key: Option<&str>,
    working_dir: &Path,
    resources: &mut IndexMap<String, Vec<u8>>,
    total_bytes: &mut usize,
) -> Result<(), VpnSnapshotError> {
    match value {
        Value::Array(items) => {
            for item in items {
                collect_resources(item, parent_key, working_dir, resources, total_bytes)?;
            }
        }
        Value::Object(map) => {
            let is_local_type = map.get("type").and_then(Value::as_str) == Some("local");
            let keys: Vec<String> = map.keys().cloned().collect();
            for key in keys {
                let is_file_key = matches!(
                    key.as_str(),
                    "certificate_path"
                        | "key_path"
                        | "client_certificate_path"
                        | "client_key_path"
                        | "private_key_path"
                ) || (key == "path"
                    && (is_local_type || matches!(parent_key, Some("geoip" | "geosite"))));

                if is_file_key {
                    if let Some(raw_path) = map
                        .get(&key)
                        .and_then(Value::as_str)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string)
                    {
                        let source = resolve_resource_path(&raw_path, working_dir);
                        let bytes = fs::read(&source).map_err(|e| VpnSnapshotError::Io {
                            path: source.to_string_lossy().into_owned(),
                            message: e.to_string(),
                        })?;
                        *total_bytes = total_bytes.saturating_add(bytes.len());
                        if *total_bytes > MAX_VPN_SNAPSHOT_BYTES {
                            return Err(VpnSnapshotError::LimitExceeded);
                        }
                        let sanitized = sanitize_resource_basename(&raw_path);
                        let name = format!("{}-{sanitized}", resources.len());
                        resources.insert(name.clone(), bytes);
                        map.insert(key, Value::String(format!("resources/{name}")));
                        continue;
                    }
                }

                if let Some(child) = map.get_mut(&key) {
                    collect_resources(child, Some(&key), working_dir, resources, total_bytes)?;
                }
            }
        }
        _ => {}
    }
    Ok(())
}

fn is_cross_platform_absolute(p: &str) -> bool {
    if Path::new(p).is_absolute() || p.starts_with('/') || p.starts_with("\\\\") {
        return true;
    }
    let b = p.as_bytes();
    b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && matches!(b[2], b'\\' | b'/')
}

fn resolve_resource_path(item: &str, working_dir: &Path) -> PathBuf {
    if is_cross_platform_absolute(item) {
        PathBuf::from(item)
    } else {
        working_dir.join(item)
    }
}

fn sanitize_resource_basename(item: &str) -> String {
    let base = item
        .rsplit(['/', '\\'])
        .find(|seg| !seg.is_empty())
        .unwrap_or(item);
    base.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-') {
                c
            } else {
                '_'
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rewrites_cert_local_ruleset_and_geo_paths_and_enforces_32mb_cap() {
        let dir = tempfile::tempdir().unwrap();
        let certs_dir = dir.path().join("certs");
        fs::create_dir_all(&certs_dir).unwrap();

        let cert_rel = "certs/my cert (1).pem";
        fs::write(dir.path().join(cert_rel), b"CERTDATA").unwrap();

        let key_abs = dir.path().join("client.key");
        fs::write(&key_abs, b"KEYDATA").unwrap();

        let ruleset_rel = "rules.srs";
        fs::write(dir.path().join(ruleset_rel), b"SRSDATA").unwrap();

        let geoip_rel = "geoip.db";
        fs::write(dir.path().join(geoip_rel), b"GEODATA").unwrap();

        let cfg_path = dir.path().join("profile.json");
        let raw_cfg = serde_json::json!({
            "outbounds": [{
                "type": "trojan",
                "tls": {
                    "certificate_path": cert_rel,
                    "client_key_path": key_abs.to_string_lossy(),
                    "path": "should-not-be-touched"
                }
            }],
            "route": {
                "geoip": { "path": geoip_rel },
                "rule_set": [
                    { "type": "local", "tag": "ads", "path": ruleset_rel },
                    { "type": "remote", "tag": "remote-ads", "path": "keep/me.srs" }
                ]
            }
        });
        fs::write(&cfg_path, serde_json::to_string(&raw_cfg).unwrap()).unwrap();

        let snap = snapshot_vpn_configuration(&cfg_path, dir.path()).unwrap();
        assert_eq!(snap.resources.len(), 4);
        assert_eq!(
            snap.resources.get("0-my_cert__1_.pem").map(Vec::as_slice),
            Some(&b"CERTDATA"[..])
        );
        assert_eq!(
            snap.resources.get("1-client.key").map(Vec::as_slice),
            Some(&b"KEYDATA"[..])
        );
        assert_eq!(
            snap.resources.get("2-geoip.db").map(Vec::as_slice),
            Some(&b"GEODATA"[..])
        );
        assert_eq!(
            snap.resources.get("3-rules.srs").map(Vec::as_slice),
            Some(&b"SRSDATA"[..])
        );

        let parsed: Value = serde_json::from_str(&snap.config_json).unwrap();
        assert_eq!(
            parsed["outbounds"][0]["tls"]["certificate_path"],
            "resources/0-my_cert__1_.pem"
        );
        assert_eq!(
            parsed["outbounds"][0]["tls"]["client_key_path"],
            "resources/1-client.key"
        );
        assert_eq!(parsed["outbounds"][0]["tls"]["path"], "should-not-be-touched");
        assert_eq!(parsed["route"]["geoip"]["path"], "resources/2-geoip.db");
        assert_eq!(
            parsed["route"]["rule_set"][0]["path"],
            "resources/3-rules.srs"
        );
        assert_eq!(parsed["route"]["rule_set"][1]["path"], "keep/me.srs");

        // Exceeding 32 MiB triggers LimitExceeded
        let big_file = dir.path().join("huge.srs");
        fs::write(&big_file, vec![0u8; MAX_VPN_SNAPSHOT_BYTES + 1]).unwrap();
        let big_cfg = serde_json::json!({
            "route": { "rule_set": [{ "type": "local", "path": "huge.srs" }] }
        });
        let err =
            snapshot_vpn_configuration_str(&big_cfg.to_string(), dir.path()).unwrap_err();
        assert_eq!(err, VpnSnapshotError::LimitExceeded);
        assert_eq!(err.message(), ERR_VPN_SNAPSHOT_LIMIT_EXCEEDED);
    }
}
