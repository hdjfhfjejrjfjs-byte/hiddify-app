//! Remaining application HTTP data helpers migrated from Dart `DioHttpClient`:
//! - GitHub Releases latest version query (`lib/features/app_update/data/app_update_repository.dart`)
//! - Auto-selection per-app GFW list query (`lib/features/app_based_routing/data/auto_selection_repository.dart`)

use std::cmp::Ordering;
use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::sync::Arc;
use std::time::{Duration, Instant};

use flate2::read::GzDecoder;
use rustls::pki_types::ServerName;
use rustls::{ClientConfig, ClientConnection, StreamOwned};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use url::Url;

use crate::cancel::is_cancelled;
use crate::fetch_url::{fetch_url_ext, system_and_bundled_roots, FetchUrlError, FetchUrlRequest};
use crate::ip_info::resolve_local_proxy;
use crate::proxy_dial::{connect_tcp_with_deadline, dial_socks5_tcp, Socks5Spec};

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

// ============================================================================
// Core `v2/hcommon/request/url_request.go` Direct & SOCKS5 GET/HEAD Client
// ============================================================================

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UrlRequestSpec {
    #[serde(default, alias = "Method")]
    pub method: String,
    #[serde(default, alias = "Url")]
    pub url: String,
    #[serde(default, alias = "SocksPort")]
    pub socks_port: u16,
    #[serde(default, alias = "TimeoutMs")]
    pub timeout_ms: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UrlRequestResponse {
    pub status_code: u16,
    pub status: String,
    pub body: String,
    pub header: BTreeMap<String, Vec<String>>,
}

fn canonical_http_header_key(name: &str) -> String {
    name.split('-')
        .map(|seg| {
            let mut chars = seg.chars();
            match chars.next() {
                None => String::new(),
                Some(first) => {
                    let mut out = String::new();
                    out.extend(first.to_uppercase());
                    out.push_str(&chars.as_str().to_ascii_lowercase());
                    out
                }
            }
        })
        .collect::<Vec<_>>()
        .join("-")
}

fn read_chunked_body_h1<R: BufRead>(reader: &mut R) -> io::Result<Vec<u8>> {
    let mut out = Vec::new();
    loop {
        let mut size_line = String::new();
        if reader.read_line(&mut size_line)? == 0 {
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                "unexpected EOF reading chunk size",
            ));
        }
        let hex_part = size_line
            .trim()
            .split(';')
            .next()
            .unwrap_or("")
            .trim();
        let chunk_size = usize::from_str_radix(hex_part, 16).map_err(|e| {
            io::Error::new(io::ErrorKind::InvalidData, format!("invalid chunk size: {e}"))
        })?;
        if chunk_size == 0 {
            loop {
                let mut trailer = String::new();
                let n = reader.read_line(&mut trailer)?;
                if n == 0 || trailer == "\r\n" || trailer == "\n" {
                    break;
                }
            }
            break;
        }
        let mut buf = vec![0u8; chunk_size];
        reader.read_exact(&mut buf)?;
        out.extend_from_slice(&buf);
        let mut crlf = String::new();
        let _ = reader.read_line(&mut crlf)?;
    }
    Ok(out)
}

fn send_single_http1_exchange<S: Read + Write>(
    mut stream: S,
    method: &str,
    parsed: &Url,
) -> Result<(u16, String, BTreeMap<String, Vec<String>>, Vec<u8>), String> {
    let host = parsed
        .host_str()
        .ok_or_else(|| "missing host in url".to_string())?;
    let host_header = match parsed.port() {
        Some(port) => {
            if host.contains(':') && !host.starts_with('[') {
                format!("[{host}]:{port}")
            } else {
                format!("{host}:{port}")
            }
        }
        None => {
            if host.contains(':') && !host.starts_with('[') {
                format!("[{host}]")
            } else {
                host.to_string()
            }
        }
    };
    let mut path_and_query = parsed.path().to_string();
    if path_and_query.is_empty() {
        path_and_query.push('/');
    }
    if let Some(q) = parsed.query() {
        path_and_query.push('?');
        path_and_query.push_str(q);
    }

    let is_head = method.eq_ignore_ascii_case("HEAD");
    let mut req_text = format!(
        "{method} {path_and_query} HTTP/1.1\r\nHost: {host_header}\r\nUser-Agent: Go-http-client/1.1\r\nConnection: close\r\n"
    );
    if !is_head {
        req_text.push_str("Accept-Encoding: gzip\r\n");
    }
    req_text.push_str("\r\n");

    stream
        .write_all(req_text.as_bytes())
        .and_then(|_| stream.flush())
        .map_err(|e| e.to_string())?;

    let mut reader = BufReader::new(stream);
    let mut status_line = String::new();
    if reader
        .read_line(&mut status_line)
        .map_err(|e| e.to_string())?
        == 0
    {
        return Err("EOF".to_string());
    }
    let trimmed_status = status_line.trim_end_matches(&['\r', '\n'][..]);
    let mut parts = trimmed_status.splitn(2, char::is_whitespace);
    let _http_ver = parts.next().unwrap_or("");
    let status = parts.next().unwrap_or("").trim().to_string();
    let status_code = status
        .split_whitespace()
        .next()
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| format!("malformed HTTP status line: {trimmed_status}"))?;

    let mut headers: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut content_length: Option<usize> = None;
    let mut chunked = false;
    let mut gzipped = false;

    loop {
        let mut line = String::new();
        let n = reader.read_line(&mut line).map_err(|e| e.to_string())?;
        if n == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((raw_name, raw_val)) = line.split_once(':') {
            let name_trim = raw_name.trim();
            let val_trim = raw_val.trim_end_matches(&['\r', '\n'][..]).trim().to_string();
            if name_trim.eq_ignore_ascii_case("content-length") {
                content_length = val_trim.parse::<usize>().ok();
            } else if name_trim.eq_ignore_ascii_case("transfer-encoding")
                && val_trim.to_ascii_lowercase().contains("chunked")
            {
                chunked = true;
            } else if name_trim.eq_ignore_ascii_case("content-encoding")
                && val_trim.eq_ignore_ascii_case("gzip")
            {
                gzipped = true;
            }
            headers
                .entry(canonical_http_header_key(name_trim))
                .or_default()
                .push(val_trim);
        }
    }

    // RFC 9112 §6.3: HEAD, 1xx, 204, and 304 responses NEVER contain a message body,
    // regardless of header fields such as Content-Length or Transfer-Encoding.
    if is_head || (100..200).contains(&status_code) || status_code == 204 || status_code == 304 {
        return Ok((status_code, status, headers, Vec::new()));
    }

    let raw_body = if chunked {
        read_chunked_body_h1(&mut reader).map_err(|e| e.to_string())?
    } else if let Some(len) = content_length {
        let mut buf = vec![0u8; len];
        reader.read_exact(&mut buf).map_err(|e| e.to_string())?;
        buf
    } else {
        let mut buf = Vec::new();
        reader.read_to_end(&mut buf).map_err(|e| e.to_string())?;
        buf
    };

    let decoded_body = if gzipped && !raw_body.is_empty() {
        let mut gz = GzDecoder::new(&raw_body[..]);
        let mut out = Vec::new();
        gz.read_to_end(&mut out).map_err(|e| e.to_string())?;
        headers.remove("Content-Encoding");
        headers.remove("Content-Length");
        out
    } else {
        raw_body
    };

    Ok((status_code, status, headers, decoded_body))
}

/// 100% behavioral equivalent of `hiddify-core/v2/hcommon/request/url_request.go:Send`.
pub fn send_url_request(req: &UrlRequestSpec) -> Result<UrlRequestResponse, String> {
    if req.method.is_empty() {
        return Err("empty method".to_string());
    }
    if req.url.is_empty() {
        return Err("empty url".to_string());
    }
    let mut current_method = req.method.to_ascii_uppercase();
    if current_method != "GET" && current_method != "HEAD" {
        return Err(format!("unsupported method: {}", req.method));
    }

    let mut current_url = Url::parse(&req.url).map_err(|e| format!("parse url: {e}"))?;
    let timeout = if req.timeout_ms > 0 {
        Duration::from_millis(req.timeout_ms)
    } else {
        Duration::from_secs(30)
    };
    let deadline = Instant::now() + timeout;

    for _redirect_hop in 0..=10 {
        let scheme = current_url.scheme();
        if scheme != "http" && scheme != "https" {
            return Err(format!("unsupported protocol scheme {scheme:?}"));
        }
        let host = current_url
            .host_str()
            .ok_or_else(|| "missing host".to_string())?
            .trim_start_matches('[')
            .trim_end_matches(']')
            .to_string();
        let port = current_url
            .port_or_known_default()
            .ok_or_else(|| "missing port".to_string())?;

        let tcp = if req.socks_port > 0 {
            let socks = Socks5Spec {
                host: "127.0.0.1".to_string(),
                port: req.socks_port,
                username: None,
                password: None,
            };
            dial_socks5_tcp(&socks, &host, port, deadline).map_err(|e| e.to_string())?
        } else {
            connect_tcp_with_deadline(&host, port, deadline).map_err(|e| e.to_string())?
        };

        let (status_code, status, header, body_bytes) = if scheme == "https" {
            let provider = Arc::new(rustls_rustcrypto::provider());
            let mut tls_cfg = ClientConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .map_err(|e| e.to_string())?
                .with_root_certificates(system_and_bundled_roots())
                .with_no_client_auth();
            tls_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
            let server_name =
                ServerName::try_from(host.clone()).map_err(|e| format!("invalid server name: {e}"))?;
            let conn =
                ClientConnection::new(Arc::new(tls_cfg), server_name).map_err(|e| e.to_string())?;
            let tls_stream = StreamOwned::new(conn, tcp);
            send_single_http1_exchange(tls_stream, &current_method, &current_url)?
        } else {
            send_single_http1_exchange(tcp, &current_method, &current_url)?
        };

        if matches!(status_code, 301 | 302 | 303 | 307 | 308) {
            if let Some(loc) = header.get("Location").and_then(|v| v.first()) {
                current_url = current_url
                    .join(loc)
                    .map_err(|e| format!("invalid redirect location: {e}"))?;
                if status_code == 303 && current_method != "HEAD" {
                    current_method = "GET".to_string();
                }
                continue;
            }
        }

        return Ok(UrlRequestResponse {
            status_code,
            status,
            body: String::from_utf8_lossy(&body_bytes).into_owned(),
            header,
        });
    }

    Err("stopped after 10 redirects".to_string())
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

    #[test]
    fn url_request_validates_empty_and_supports_direct_and_socks5_get_head() {
        assert_eq!(
            send_url_request(&UrlRequestSpec::default()).unwrap_err(),
            "empty method"
        );
        assert_eq!(
            send_url_request(&UrlRequestSpec {
                method: "GET".to_string(),
                url: String::new(),
                socks_port: 0,
                timeout_ms: 1000,
            })
            .unwrap_err(),
            "empty url"
        );

        let http_listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let http_addr = http_listener.local_addr().unwrap();
        let http_server = thread::spawn(move || {
            for _ in 0..3 {
                let (mut stream, _) = http_listener.accept().unwrap();
                let mut buf = [0u8; 2048];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                if req.starts_with("HEAD /large ") {
                    // Non-zero Content-Length on HEAD with zero body bytes (RFC 9112).
                    let resp = "HTTP/1.1 200 OK\r\nContent-Length: 999999\r\nX-Test: head-ok\r\nConnection: close\r\n\r\n";
                    let _ = stream.write_all(resp.as_bytes());
                } else {
                    let body = "hello-via-url-request";
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nX-Via: origin\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes());
                }
            }
        });

        // 1. Direct HEAD with large Content-Length completes immediately with empty body.
        let head_res = send_url_request(&UrlRequestSpec {
            method: "HEAD".to_string(),
            url: format!("http://{http_addr}/large"),
            socks_port: 0,
            timeout_ms: 2_000,
        })
        .unwrap();
        assert_eq!(head_res.status_code, 200);
        assert_eq!(head_res.status, "200 OK");
        assert_eq!(head_res.body, "");
        assert_eq!(
            head_res.header.get("X-Test").and_then(|v| v.first()).map(String::as_str),
            Some("head-ok")
        );

        // 2. Direct GET.
        let get_res = send_url_request(&UrlRequestSpec {
            method: "GET".to_string(),
            url: format!("http://{http_addr}/get"),
            socks_port: 0,
            timeout_ms: 2_000,
        })
        .unwrap();
        assert_eq!(get_res.status_code, 200);
        assert_eq!(get_res.body, "hello-via-url-request");

        // 3. Minimal loopback SOCKS5 proxy forwarding to `http_addr`.
        let socks_listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let socks_port = socks_listener.local_addr().unwrap().port();
        let socks_server = thread::spawn(move || {
            let (mut client, _) = socks_listener.accept().unwrap();
            let mut greeting = [0u8; 3];
            client.read_exact(&mut greeting).unwrap();
            assert_eq!(greeting, [0x05, 0x01, 0x00]);
            client.write_all(&[0x05, 0x00]).unwrap();

            let mut hdr = [0u8; 4];
            client.read_exact(&mut hdr).unwrap();
            assert_eq!(hdr[0], 0x05);
            assert_eq!(hdr[1], 0x01); // CONNECT
            assert_eq!(hdr[3], 0x01); // IPv4
            let mut ip = [0u8; 4];
            client.read_exact(&mut ip).unwrap();
            let mut port_b = [0u8; 2];
            client.read_exact(&mut port_b).unwrap();
            let target_port = u16::from_be_bytes(port_b);

            let mut upstream = std::net::TcpStream::connect((std::net::Ipv4Addr::from(ip), target_port)).unwrap();
            client
                .write_all(&[0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0])
                .unwrap();

            let mut c2u = client.try_clone().unwrap();
            let mut u2c = upstream.try_clone().unwrap();
            let pump = thread::spawn(move || {
                let _ = std::io::copy(&mut c2u, &mut upstream);
            });
            let _ = std::io::copy(&mut u2c, &mut client);
            let _ = pump.join();
        });

        let socks_res = send_url_request(&UrlRequestSpec {
            method: "GET".to_string(),
            url: format!("http://{http_addr}/via-socks"),
            socks_port,
            timeout_ms: 3_000,
        })
        .unwrap();
        assert_eq!(socks_res.status_code, 200);
        assert_eq!(socks_res.body, "hello-via-url-request");
        assert_eq!(
            socks_res.header.get("X-Via").and_then(|v| v.first()).map(String::as_str),
            Some("origin")
        );

        socks_server.join().unwrap();
        http_server.join().unwrap();
    }
}
