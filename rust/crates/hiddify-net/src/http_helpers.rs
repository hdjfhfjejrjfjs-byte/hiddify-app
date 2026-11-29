//! Remaining application HTTP data helpers migrated from Dart `DioHttpClient`:
//! - GitHub Releases latest version query (`lib/features/app_update/data/app_update_repository.dart`)
//! - Auto-selection per-app GFW list query (`lib/features/app_based_routing/data/auto_selection_repository.dart`)

use std::cmp::Ordering;
use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::cancel::is_cancelled;
use crate::fetch_url::{fetch_url_ext, FetchUrlError, FetchUrlRequest};
use crate::ip_info::resolve_local_proxy;

pub const DEFAULT_AUTO_SELECTION_BASE_URL: &str =
    "https://raw.githubusercontent.com/hiddify/Android-GFW-Apps/refs/heads/master/";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReleaseAssetInfo {
    pub name: String,
    pub url: String,
    pub size: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub digest: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedReleaseInfo {
    pub version: String,
    pub build_number: String,
    pub release_tag: String,
    pub pre_release: bool,
    pub url: String,
    pub published_at: String,
    pub flavor: String,
    pub assets: Vec<ReleaseAssetInfo>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub changelog: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FetchLatestReleaseRequest {
    pub url: String,
    #[serde(default)]
    pub include_pre_releases: bool,
    #[serde(default)]
    pub user_agent: String,
    #[serde(default)]
    pub proxy_port: u16,
    #[serde(default)]
    pub proxy_secret: String,
    #[serde(default = "default_http_timeout_ms")]
    pub timeout_ms: i32,
    #[serde(default)]
    pub cancel_task_id: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FetchLatestReleaseOutcome {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub release: Option<ParsedReleaseInfo>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FetchAutoSelectionRequest {
    pub mode: String, // "include" | "exclude"
    pub region: String,
    #[serde(default)]
    pub base_url: Option<String>,
    #[serde(default)]
    pub user_agent: String,
    #[serde(default)]
    pub proxy_port: u16,
    #[serde(default)]
    pub proxy_secret: String,
    #[serde(default = "default_http_timeout_ms")]
    pub timeout_ms: i32,
    #[serde(default)]
    pub cancel_task_id: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FetchAutoSelectionOutcome {
    /// `"success"`, `"not_found"`, or `"failure"`.
    pub status: String,
    pub packages: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

fn default_http_timeout_ms() -> i32 {
    15_000
}

fn parse_semver_tuple(version: &str) -> Option<(u64, u64, u64)> {
    let mut parts = version.split('.');
    let major = parts.next()?.parse::<u64>().ok()?;
    let minor = parts.next()?.parse::<u64>().ok()?;
    let patch = parts.next()?.parse::<u64>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some((major, minor, patch))
}

fn compare_release_version(a: &ParsedReleaseInfo, b: &ParsedReleaseInfo) -> Ordering {
    match (parse_semver_tuple(&a.version), parse_semver_tuple(&b.version)) {
        (Some(va), Some(vb)) => va.cmp(&vb),
        _ => a.version.cmp(&b.version),
    }
}

/// Parses a single GitHub release JSON object matching `GithubReleaseParser.parse`.
pub fn parse_github_release_value(val: &Value) -> Option<ParsedReleaseInfo> {
    let obj = val.as_object()?;
    if obj.get("draft") == Some(&Value::Bool(true)) {
        return None;
    }
    let full_tag = obj.get("tag_name").and_then(|v| v.as_str()).unwrap_or("").trim();
    let parsed_tag = hiddify_diagnostics::parse_release_tag(full_tag)?;
    let url = obj.get("html_url").and_then(|v| v.as_str())?.to_string();
    let published_at = obj.get("published_at").and_then(|v| v.as_str())?.to_string();
    let flavor = if parsed_tag.suffix == "dev" {
        "dev".to_string()
    } else {
        "prod".to_string()
    };

    let mut assets = Vec::new();
    if let Some(arr) = obj.get("assets").and_then(|v| v.as_array()) {
        for item in arr {
            if let Some(a) = item.as_object() {
                let Some(name) = a.get("name").and_then(|v| v.as_str()) else {
                    continue;
                };
                let Some(download_url) = a.get("browser_download_url").and_then(|v| v.as_str()) else {
                    continue;
                };
                let size = a
                    .get("size")
                    .and_then(|v| v.as_i64().or_else(|| v.as_u64().map(|u| u as i64)))
                    .unwrap_or(0);
                let digest = a.get("digest").and_then(|v| v.as_str()).map(|s| s.to_string());
                assets.push(ReleaseAssetInfo {
                    name: name.to_string(),
                    url: download_url.to_string(),
                    size,
                    digest,
                });
            }
        }
    }

    let body = obj.get("body").and_then(|v| v.as_str()).unwrap_or("");
    let changelog = hiddify_diagnostics::extract_changelog(body);
    let pre_release = !parsed_tag.suffix.is_empty()
        || obj.get("prerelease") == Some(&Value::Bool(true));

    Some(ParsedReleaseInfo {
        version: parsed_tag.version,
        build_number: parsed_tag.build_number,
        release_tag: full_tag.to_string(),
        pre_release,
        url,
        published_at,
        flavor,
        assets,
        changelog,
    })
}

/// Parses a GitHub Releases JSON array and picks the newest eligible release by semantic version.
pub fn select_latest_release_from_json(
    body: &str,
    include_pre_releases: bool,
) -> Result<ParsedReleaseInfo, String> {
    let val: Value = serde_json::from_str(body).map_err(|e| format!("invalid releases json: {e}"))?;
    let arr = val
        .as_array()
        .ok_or_else(|| "expected JSON array of releases".to_string())?;

    let mut best: Option<ParsedReleaseInfo> = None;
    for item in arr {
        let Some(parsed) = parse_github_release_value(item) else {
            continue;
        };
        if !include_pre_releases && parsed.pre_release {
            continue;
        }
        match &best {
            None => best = Some(parsed),
            Some(current) => {
                if compare_release_version(&parsed, current) == Ordering::Greater {
                    best = Some(parsed);
                }
            }
        }
    }

    best.ok_or_else(|| "no eligible release found".to_string())
}

/// Fetches the GitHub Releases API and selects the newest eligible release.
pub fn fetch_latest_release(req: &FetchLatestReleaseRequest) -> FetchLatestReleaseOutcome {
    if is_cancelled(req.cancel_task_id) {
        return FetchLatestReleaseOutcome {
            ok: false,
            release: None,
            error: Some("cancelled".to_string()),
        };
    }

    let (proxy_spec, fallback_direct) =
        resolve_local_proxy(req.proxy_port, &req.proxy_secret, false);
    let fetch_req = FetchUrlRequest {
        url: req.url.clone(),
        user_agent: req.user_agent.clone(),
        timeout_ms: if req.timeout_ms > 0 {
            req.timeout_ms
        } else {
            15_000
        },
    };

    match fetch_url_ext(
        &fetch_req,
        proxy_spec.as_ref(),
        fallback_direct,
        req.cancel_task_id,
        None,
    ) {
        Ok(outcome) if outcome.error == FetchUrlError::None && outcome.status_code == 200 => {
            match std::str::from_utf8(&outcome.body)
                .map_err(|e| format!("invalid utf-8: {e}"))
                .and_then(|s| select_latest_release_from_json(s, req.include_pre_releases))
            {
                Ok(release) => FetchLatestReleaseOutcome {
                    ok: true,
                    release: Some(release),
                    error: None,
                },
                Err(err) => FetchLatestReleaseOutcome {
                    ok: false,
                    release: None,
                    error: Some(err),
                },
            }
        }
        Ok(outcome) => FetchLatestReleaseOutcome {
            ok: false,
            release: None,
            error: Some(if outcome.error != FetchUrlError::None {
                outcome.error_detail
            } else {
                format!("HTTP {}", outcome.status_code)
            }),
        },
        Err(err) => FetchLatestReleaseOutcome {
            ok: false,
            release: None,
            error: Some(err),
        },
    }
}

/// Parses newline-delimited package names into a trimmed, deduplicated list.
pub fn parse_auto_selection_list(body: &str) -> Vec<String> {
    let mut set = BTreeSet::new();
    for line in body.split('\n') {
        let trimmed = line.trim();
        if !trimmed.is_empty() {
            set.insert(trimmed.to_string());
        }
    }
    set.into_iter().collect()
}

/// Fetches the per-app proxy auto-selection list for a given mode (`include`/`exclude`) and region.
pub fn fetch_auto_selection(req: &FetchAutoSelectionRequest) -> FetchAutoSelectionOutcome {
    if is_cancelled(req.cancel_task_id) {
        return FetchAutoSelectionOutcome {
            status: "failure".to_string(),
            packages: Vec::new(),
            error: Some("cancelled".to_string()),
        };
    }

    let prefix = match req.mode.trim().to_ascii_lowercase().as_str() {
        "include" => "proxy_",
        "exclude" => "direct_",
        other => {
            return FetchAutoSelectionOutcome {
                status: "failure".to_string(),
                packages: Vec::new(),
                error: Some(format!("unknown app proxy mode: {other}")),
            };
        }
    };

    let base = req
        .base_url
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(DEFAULT_AUTO_SELECTION_BASE_URL);
    let url = format!("{base}{prefix}{}", req.region.trim());

    let (proxy_spec, fallback_direct) =
        resolve_local_proxy(req.proxy_port, &req.proxy_secret, false);
    let fetch_req = FetchUrlRequest {
        url,
        user_agent: req.user_agent.clone(),
        timeout_ms: if req.timeout_ms > 0 {
            req.timeout_ms
        } else {
            15_000
        },
    };

    match fetch_url_ext(
        &fetch_req,
        proxy_spec.as_ref(),
        fallback_direct,
        req.cancel_task_id,
        None,
    ) {
        Ok(outcome) if outcome.error == FetchUrlError::None => match outcome.status_code {
            200 => match std::str::from_utf8(&outcome.body) {
                Ok(text) => {
                    let packages = parse_auto_selection_list(text);
                    if packages.is_empty() {
                        FetchAutoSelectionOutcome {
                            status: "not_found".to_string(),
                            packages: Vec::new(),
                            error: None,
                        }
                    } else {
                        FetchAutoSelectionOutcome {
                            status: "success".to_string(),
                            packages,
                            error: None,
                        }
                    }
                }
                Err(err) => FetchAutoSelectionOutcome {
                    status: "failure".to_string(),
                    packages: Vec::new(),
                    error: Some(format!("invalid utf-8: {err}")),
                },
            },
            404 => FetchAutoSelectionOutcome {
                status: "not_found".to_string(),
                packages: Vec::new(),
                error: None,
            },
            code => FetchAutoSelectionOutcome {
                status: "failure".to_string(),
                packages: Vec::new(),
                error: Some(format!("HTTP {code}")),
            },
        },
        Ok(outcome) => FetchAutoSelectionOutcome {
            status: "failure".to_string(),
            packages: Vec::new(),
            error: Some(outcome.error_detail),
        },
        Err(err) => FetchAutoSelectionOutcome {
            status: "failure".to_string(),
            packages: Vec::new(),
            error: Some(err),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;

    #[test]
    fn selects_highest_version_respecting_draft_and_prerelease_flags() {
        let payload = r###"[
            {"tag_name":"v5.9.0","draft":true,"prerelease":false,"html_url":"https://x/1","published_at":"2026-11-01T00:00:00Z","assets":[]},
            {"tag_name":"v5.8.0-beta.1","draft":false,"prerelease":false,"html_url":"https://x/2","published_at":"2026-11-02T00:00:00Z","assets":[]},
            {"tag_name":"v5.7.2","draft":false,"prerelease":false,"html_url":"https://x/3","published_at":"2026-11-03T00:00:00Z","body":"## Changelog\n- fix","assets":[{"name":"app.dmg","browser_download_url":"https://x/app.dmg","size":123,"digest":"sha256:abc"}]},
            {"tag_name":"v5.6.9","draft":false,"prerelease":false,"html_url":"https://x/4","published_at":"2026-11-04T00:00:00Z","assets":[]}
        ]"###;

        let stable = select_latest_release_from_json(payload, false).unwrap();
        assert_eq!(stable.version, "5.7.2");
        assert_eq!(stable.assets.len(), 1);
        assert_eq!(stable.assets[0].digest.as_deref(), Some("sha256:abc"));
        assert_eq!(stable.changelog.as_deref(), Some("- fix"));

        let with_pre = select_latest_release_from_json(payload, true).unwrap();
        assert_eq!(with_pre.version, "5.8.0");
        assert!(with_pre.pre_release);
    }

    #[test]
    fn auto_selection_handles_200_empty_and_404() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            for _ in 0..3 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut buf = [0u8; 2048];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let resp = if req.starts_with("GET /proxy_cn ") {
                    let body = "com.example.b\n\n  com.example.a \ncom.example.b\n";
                    format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body)
                } else if req.starts_with("GET /direct_cn ") {
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n\n\n".to_string()
                } else {
                    "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_string()
                };
                let _ = stream.write_all(resp.as_bytes());
            }
        });

        let base = Some(format!("http://{addr}/"));
        let ok = fetch_auto_selection(&FetchAutoSelectionRequest {
            mode: "include".to_string(),
            region: "cn".to_string(),
            base_url: base.clone(),
            user_agent: "HiddifyTest/1.0".to_string(),
            proxy_port: 0,
            proxy_secret: String::new(),
            timeout_ms: 5_000,
            cancel_task_id: 0,
        });
        assert_eq!(ok.status, "success");
        assert_eq!(ok.packages, vec!["com.example.a", "com.example.b"]);

        let empty = fetch_auto_selection(&FetchAutoSelectionRequest {
            mode: "exclude".to_string(),
            region: "cn".to_string(),
            base_url: base.clone(),
            user_agent: "HiddifyTest/1.0".to_string(),
            proxy_port: 0,
            proxy_secret: String::new(),
            timeout_ms: 5_000,
            cancel_task_id: 0,
        });
        assert_eq!(empty.status, "not_found");

        let missing = fetch_auto_selection(&FetchAutoSelectionRequest {
            mode: "include".to_string(),
            region: "xx".to_string(),
            base_url: base,
            user_agent: "HiddifyTest/1.0".to_string(),
            proxy_port: 0,
            proxy_secret: String::new(),
            timeout_ms: 5_000,
            cancel_task_id: 0,
        });
        assert_eq!(missing.status, "not_found");

        server.join().unwrap();
    }
}
