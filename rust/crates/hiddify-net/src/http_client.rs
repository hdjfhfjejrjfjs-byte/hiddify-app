//! General-purpose Rust HTTP client replacing Dart's `DioHttpClient` (`dio` + `dio_smart_retry`).
//!
//! Preserves exact behavioral equivalence with `lib/core/http_client/dio_http_client.dart`:
//! - User-Agent sanitization: rejects empty, whitespace-only, or `"Dart..."` values and substitutes
//!   the app default User-Agent across initial requests and all HTTP redirects.
//! - Local proxy routing: `"proxy"` (`proxyOnly`), `"both"` (`PROXY 127.0.0.1:<port>; DIRECT`),
//!   or `"direct"` when the local mixed port is closed (e.g., VPN mode).
//! - HTTP Basic Auth from explicit credentials or URL `userInfo` (preserved on same-origin redirects).
//! - Retry policy matching `dio_smart_retry` (`[1s]` for proxy-only, `[1s, 2s, 3s]` otherwise)
//!   with cooperative cancellation via `cancel::wait_or_cancelled`.
//! - Structured error types (`timeout`, `badCertificate`, `badResponse`, `connectionError`,
//!   `cancelled`, `unexpected`) matching `DioExceptionPresenter` & analytics/Sentry filters.

use std::fs::{self, File};
use std::io::Write;
use std::net::{TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use serde::{Deserialize, Serialize};
use url::Url;

use crate::cancel::{ensure_task, finish_task, is_cancelled, update_progress, wait_or_cancelled};
use crate::fetch_url::{fetch_url_with_auth, FetchHttpHeader, FetchUrlError, FetchUrlRequest};
use crate::ip_info::{is_local_port_open, resolve_local_proxy};
use crate::proxy_dial::LocalHttpProxySpec;

const DEFAULT_TIMEOUT_MS: i32 = 15_000;

/// Checks whether a TCP endpoint accepts connections within `timeout_ms`.
pub fn is_port_open(host: &str, port: u16, timeout_ms: i32) -> bool {
    if port == 0 || host.trim().is_empty() {
        return false;
    }
    let timeout = Duration::from_millis(if timeout_ms > 0 {
        timeout_ms as u64
    } else {
        5_000
    });
    let Ok(addrs) = (host.trim(), port).to_socket_addrs() else {
        return false;
    };
    for addr in addrs {
        if TcpStream::connect_timeout(&addr, timeout).is_ok() {
            return true;
        }
    }
    false
}

/// Enforces `DioHttpClient`'s User-Agent invariant: never send an empty/blank or `Dart...` UA.
pub fn sanitize_user_agent(requested: Option<&str>, default_user_agent: &str) -> String {
    match requested {
        Some(ua) if !ua.trim().is_empty() && !ua.starts_with("Dart") => ua.to_string(),
        _ => default_user_agent.to_string(),
    }
}

/// Computes `Basic <base64>` header from explicit credentials or URL `userInfo`.
pub fn resolve_basic_auth(
    url: &str,
    username: Option<&str>,
    password: Option<&str>,
) -> Option<String> {
    let user_info = match (username, password) {
        (Some(u), Some(p)) => Some(format!("{u}:{p}")),
        (Some(u), None) if !u.is_empty() => Some(format!("{u}:")),
        _ => Url::parse(url).ok().and_then(|parsed| {
            let u = parsed.username();
            let p = parsed.password();
            if u.is_empty() && p.is_none() {
                None
            } else if let Some(pass) = p {
                Some(format!("{u}:{pass}"))
            } else {
                Some(u.to_string())
            }
        }),
    }?;
    Some(format!("Basic {}", BASE64_STANDARD.encode(user_info.as_bytes())))
}

fn is_retryable_status(status: i32) -> bool {
    matches!(
        status,
        408 | 429 | 440 | 460 | 499 | 500 | 502 | 503 | 504 | 520 | 521 | 522 | 523 | 524 | 525 | 527 | 598 | 599
    )
}

fn is_retryable_error(error: FetchUrlError) -> bool {
    matches!(
        error,
        FetchUrlError::Timeout
            | FetchUrlError::Dns
            | FetchUrlError::Refused
            | FetchUrlError::Reset
            | FetchUrlError::Unreachable
            | FetchUrlError::Tls
            | FetchUrlError::Other
    )
}

fn map_fetch_error_type(error: FetchUrlError) -> &'static str {
    match error {
        FetchUrlError::Timeout => "timeout",
        FetchUrlError::Certificate => "badCertificate",
        FetchUrlError::Dns
        | FetchUrlError::Refused
        | FetchUrlError::Reset
        | FetchUrlError::Unreachable
        | FetchUrlError::Tls => "connectionError",
        FetchUrlError::TooLarge | FetchUrlError::Other | FetchUrlError::None => "unexpected",
    }
}

fn retry_delays(retry: bool, proxy_only_mode: bool) -> &'static [u64] {
    if !retry {
        &[]
    } else if proxy_only_mode {
        &[1_000]
    } else {
        &[1_000, 2_000, 3_000]
    }
}

fn default_timeout_ms() -> i32 {
    DEFAULT_TIMEOUT_MS
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpClientGetRequest {
    pub url: String,
    #[serde(default)]
    pub default_user_agent: String,
    #[serde(default)]
    pub user_agent: Option<String>,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub proxy_port: u16,
    #[serde(default)]
    pub proxy_secret: String,
    #[serde(default)]
    pub proxy_only: bool,
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: i32,
    #[serde(default = "default_true")]
    pub retry: bool,
    /// `"plain"` (default) or `"bytes"`.
    #[serde(default)]
    pub response_type: Option<String>,
    #[serde(default)]
    pub cancel_task_id: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpClientGetOutcome {
    pub ok: bool,
    pub status_code: i32,
    pub headers: Vec<FetchHttpHeader>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body_text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body_b64: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl HttpClientGetOutcome {
    fn error(status_code: i32, error_type: &str, message: impl Into<String>) -> Self {
        Self {
            ok: false,
            status_code,
            headers: Vec::new(),
            body_text: None,
            body_b64: None,
            error_type: Some(error_type.to_string()),
            message: Some(message.into()),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpClientDownloadRequest {
    pub url: String,
    pub destination_path: String,
    #[serde(default)]
    pub default_user_agent: String,
    #[serde(default)]
    pub user_agent: Option<String>,
    #[serde(default)]
    pub username: Option<String>,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub proxy_port: u16,
    #[serde(default)]
    pub proxy_secret: String,
    #[serde(default)]
    pub proxy_only: bool,
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: i32,
    #[serde(default = "default_true")]
    pub retry: bool,
    #[serde(default)]
    pub cancel_task_id: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpClientDownloadOutcome {
    pub ok: bool,
    pub status_code: i32,
    pub headers: Vec<FetchHttpHeader>,
    pub bytes_written: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl HttpClientDownloadOutcome {
    fn error(status_code: i32, error_type: &str, message: impl Into<String>) -> Self {
        Self {
            ok: false,
            status_code,
            headers: Vec::new(),
            bytes_written: 0,
            error_type: Some(error_type.to_string()),
            message: Some(message.into()),
        }
    }
}

fn execute_with_retries(
    url: &str,
    user_agent: &str,
    authorization: Option<&str>,
    proxy_spec: Option<&LocalHttpProxySpec>,
    fallback_direct: bool,
    timeout_ms: i32,
    retry: bool,
    proxy_only_mode: bool,
    cancel_task_id: u64,
) -> Result<(i32, Vec<FetchHttpHeader>, Vec<u8>), (i32, &'static str, String)> {
    let delays = retry_delays(retry, proxy_only_mode);
    let fetch_req = FetchUrlRequest {
        url: url.to_string(),
        user_agent: user_agent.to_string(),
        timeout_ms: if timeout_ms > 0 {
            timeout_ms
        } else {
            DEFAULT_TIMEOUT_MS
        },
    };

    let mut attempt = 0usize;
    loop {
        if is_cancelled(cancel_task_id) {
            return Err((0, "cancelled", "Request cancelled".to_string()));
        }

        let res = fetch_url_with_auth(
            &fetch_req,
            proxy_spec,
            fallback_direct,
            cancel_task_id,
            None,
            authorization,
        );

        let failure = match res {
            Ok(outcome) if outcome.error == FetchUrlError::None => {
                if (200..300).contains(&outcome.status_code) {
                    return Ok((outcome.status_code, outcome.headers, outcome.body));
                }
                let can_retry = attempt < delays.len() && is_retryable_status(outcome.status_code);
                if !can_retry {
                    return Err((
                        outcome.status_code,
                        "badResponse",
                        format!("HTTP {}", outcome.status_code),
                    ));
                }
                (
                    outcome.status_code,
                    "badResponse",
                    format!("HTTP {}", outcome.status_code),
                )
            }
            Ok(outcome) => {
                let err_type = map_fetch_error_type(outcome.error);
                let can_retry = attempt < delays.len() && is_retryable_error(outcome.error);
                if !can_retry {
                    return Err((0, err_type, outcome.error_detail));
                }
                (0, err_type, outcome.error_detail)
            }
            Err(err) if err == "cancelled" || is_cancelled(cancel_task_id) => {
                return Err((0, "cancelled", "Request cancelled".to_string()));
            }
            Err(err) => {
                return Err((0, "unexpected", err));
            }
        };

        if attempt >= delays.len() {
            return Err(failure);
        }
        let delay = Duration::from_millis(delays[attempt]);
        attempt += 1;
        if wait_or_cancelled(cancel_task_id, delay) {
            return Err((0, "cancelled", "Request cancelled".to_string()));
        }
    }
}

/// Executes an HTTP GET matching `DioHttpClient.get`.
pub fn http_get(req: &HttpClientGetRequest) -> HttpClientGetOutcome {
    if is_cancelled(req.cancel_task_id) {
        return HttpClientGetOutcome::error(0, "cancelled", "Request cancelled");
    }

    let user_agent = sanitize_user_agent(req.user_agent.as_deref(), &req.default_user_agent);
    let authorization = resolve_basic_auth(
        &req.url,
        req.username.as_deref(),
        req.password.as_deref(),
    );
    let (proxy_spec, fallback_direct) =
        resolve_local_proxy(req.proxy_port, &req.proxy_secret, req.proxy_only);
    let proxy_only_mode = proxy_spec.is_some() && !fallback_direct;

    match execute_with_retries(
        &req.url,
        &user_agent,
        authorization.as_deref(),
        proxy_spec.as_ref(),
        fallback_direct,
        req.timeout_ms,
        req.retry,
        proxy_only_mode,
        req.cancel_task_id,
    ) {
        Ok((status_code, headers, body)) => {
            let wants_bytes = req
                .response_type
                .as_deref()
                .is_some_and(|t| t.eq_ignore_ascii_case("bytes"));
            if wants_bytes {
                HttpClientGetOutcome {
                    ok: true,
                    status_code,
                    headers,
                    body_text: None,
                    body_b64: Some(BASE64_STANDARD.encode(&body)),
                    error_type: None,
                    message: None,
                }
            } else {
                let text = String::from_utf8_lossy(&body).into_owned();
                HttpClientGetOutcome {
                    ok: true,
                    status_code,
                    headers,
                    body_text: Some(text),
                    body_b64: None,
                    error_type: None,
                    message: None,
                }
            }
        }
        Err((status_code, err_type, msg)) => HttpClientGetOutcome::error(status_code, err_type, msg),
    }
}

fn part_path_for(dest: &Path) -> PathBuf {
    let mut os = dest.as_os_str().to_os_string();
    os.push(".part");
    PathBuf::from(os)
}

/// Executes an HTTP file download matching `DioHttpClient.download`.
pub fn http_download(req: &HttpClientDownloadRequest) -> HttpClientDownloadOutcome {
    let task_id = req.cancel_task_id;
    ensure_task(task_id);
    let finish = |out: HttpClientDownloadOutcome| -> HttpClientDownloadOutcome {
        finish_task(task_id);
        out
    };

    if is_cancelled(task_id) {
        return finish(HttpClientDownloadOutcome::error(
            0,
            "cancelled",
            "Request cancelled",
        ));
    }

    let user_agent = sanitize_user_agent(req.user_agent.as_deref(), &req.default_user_agent);
    let authorization = resolve_basic_auth(
        &req.url,
        req.username.as_deref(),
        req.password.as_deref(),
    );

    // Match `DioHttpClient.download`: `proxyOnly` forces proxy mode when port > 0;
    // otherwise probe the local port and use "both" if open or "direct" if closed.
    let (proxy_spec, fallback_direct, proxy_only_mode) = if req.proxy_only && req.proxy_port > 0 {
        (
            Some(LocalHttpProxySpec {
                port: req.proxy_port,
                secret: req.proxy_secret.clone(),
            }),
            false,
            true,
        )
    } else if req.proxy_port > 0 && is_local_port_open(req.proxy_port) {
        (
            Some(LocalHttpProxySpec {
                port: req.proxy_port,
                secret: req.proxy_secret.clone(),
            }),
            true,
            false,
        )
    } else {
        (None, true, false)
    };

    let (status_code, headers, body) = match execute_with_retries(
        &req.url,
        &user_agent,
        authorization.as_deref(),
        proxy_spec.as_ref(),
        fallback_direct,
        req.timeout_ms,
        req.retry,
        proxy_only_mode,
        task_id,
    ) {
        Ok(ok) => ok,
        Err((code, err_type, msg)) => {
            return finish(HttpClientDownloadOutcome::error(code, err_type, msg));
        }
    };

    let dest = Path::new(&req.destination_path);
    if let Some(parent) = dest.parent() {
        if !parent.as_os_str().is_empty() {
            if let Err(err) = fs::create_dir_all(parent) {
                return finish(HttpClientDownloadOutcome::error(
                    0,
                    "unexpected",
                    format!("create parent directory failed: {err}"),
                ));
            }
        }
    }

    let total = body.len() as u64;
    let part = part_path_for(dest);
    let write_res = (|| -> std::io::Result<()> {
        let mut f = File::create(&part)?;
        f.write_all(&body)?;
        f.sync_all()?;
        Ok(())
    })();
    if let Err(err) = write_res {
        let _ = fs::remove_file(&part);
        return finish(HttpClientDownloadOutcome::error(
            0,
            "unexpected",
            format!("write download failed: {err}"),
        ));
    }
    if let Err(err) = fs::rename(&part, dest) {
        let _ = fs::remove_file(&part);
        return finish(HttpClientDownloadOutcome::error(
            0,
            "unexpected",
            format!("finalize download failed: {err}"),
        ));
    }

    update_progress(task_id, total, total);
    finish(HttpClientDownloadOutcome {
        ok: true,
        status_code,
        headers,
        bytes_written: total,
        error_type: None,
        message: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};
    use std::thread;

    use crate::cancel::{cancel_task, create_task, remove_task, task_progress};

    #[test]
    fn sanitizes_user_agent_matching_dio_interceptor() {
        let app = "HiddifyNext/9.9.9 (macos) like ClashMeta v2ray sing-box";
        assert_eq!(sanitize_user_agent(None, app), app);
        assert_eq!(sanitize_user_agent(Some(""), app), app);
        assert_eq!(sanitize_user_agent(Some("   "), app), app);
        assert_eq!(sanitize_user_agent(Some("Dart/3.10 (dart:io)"), app), app);
        assert_eq!(
            sanitize_user_agent(Some("HiddifyNextX/9.9.9"), app),
            "HiddifyNextX/9.9.9"
        );
    }

    #[test]
    fn resolves_basic_auth_from_credentials_or_url() {
        assert_eq!(
            resolve_basic_auth("https://example.com", Some("alice"), Some("secret")),
            Some(format!("Basic {}", BASE64_STANDARD.encode("alice:secret")))
        );
        assert_eq!(
            resolve_basic_auth("https://bob:pass@example.com/sub", None, None),
            Some(format!("Basic {}", BASE64_STANDARD.encode("bob:pass")))
        );
        assert_eq!(resolve_basic_auth("https://example.com/sub", None, None), None);
    }

    #[test]
    fn is_port_open_detects_bound_and_closed_ports() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let open_port = listener.local_addr().unwrap().port();
        assert!(is_port_open("127.0.0.1", open_port, 1_000));
        drop(listener);
        assert!(!is_port_open("127.0.0.1", 0, 500));
    }

    #[test]
    fn http_get_preserves_ua_across_redirects_and_blocks_dart_ua() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let seen = Arc::new(Mutex::new(Vec::<(String, Option<String>)>::new()));
        let seen_srv = seen.clone();

        let server = thread::spawn(move || {
            for _ in 0..5 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut buf = [0u8; 4096];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let mut ua = String::new();
                let mut auth = None;
                for line in req.lines() {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.eq_ignore_ascii_case("user-agent") {
                            ua = v.trim().to_string();
                        } else if k.eq_ignore_ascii_case("authorization") {
                            auth = Some(v.trim().to_string());
                        }
                    }
                }
                seen_srv.lock().unwrap().push((ua, auth));
                let resp = if req.starts_with("GET /redirect ") {
                    "HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                };
                let _ = stream.write_all(resp.as_bytes());
            }
        });

        let app_ua = "HiddifyNext/9.9.9 (test)".to_string();
        let base = format!("http://{addr}");

        let r1 = http_get(&HttpClientGetRequest {
            url: format!("{base}/redirect"),
            default_user_agent: app_ua.clone(),
            user_agent: None,
            username: Some("u".to_string()),
            password: Some("p".to_string()),
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: false,
            response_type: None,
            cancel_task_id: 0,
        });
        assert!(r1.ok);
        assert_eq!(r1.body_text.as_deref(), Some("ok"));

        let r2 = http_get(&HttpClientGetRequest {
            url: format!("{base}/plain"),
            default_user_agent: app_ua.clone(),
            user_agent: Some("Dart/3.10 (dart:io)".to_string()),
            username: None,
            password: None,
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: false,
            response_type: None,
            cancel_task_id: 0,
        });
        assert!(r2.ok);

        let r3 = http_get(&HttpClientGetRequest {
            url: format!("{base}/plain"),
            default_user_agent: app_ua.clone(),
            user_agent: Some("CustomUA/1.0".to_string()),
            username: None,
            password: None,
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: false,
            response_type: Some("bytes".to_string()),
            cancel_task_id: 0,
        });
        assert!(r3.ok);
        assert_eq!(r3.body_b64.as_deref(), Some("b2s="));

        let r4 = http_get(&HttpClientGetRequest {
            url: format!("{base}/plain"),
            default_user_agent: app_ua.clone(),
            user_agent: Some("".to_string()),
            username: None,
            password: None,
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: false,
            response_type: None,
            cancel_task_id: 0,
        });
        assert!(r4.ok);

        server.join().unwrap();
        let recorded = seen.lock().unwrap();
        let expected_auth = format!("Basic {}", BASE64_STANDARD.encode("u:p"));
        assert_eq!(recorded.len(), 5);
        assert_eq!(recorded[0], (app_ua.clone(), Some(expected_auth.clone())));
        assert_eq!(recorded[1], (app_ua.clone(), Some(expected_auth)));
        assert_eq!(recorded[2], (app_ua.clone(), None));
        assert_eq!(recorded[3], ("CustomUA/1.0".to_string(), None));
        assert_eq!(recorded[4], (app_ua, None));
    }

    #[test]
    fn http_download_writes_file_and_tracks_progress_and_cancellation() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let _ = stream.read(&mut buf);
            let payload = b"hello rust download";
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                payload.len()
            );
            let _ = stream.write_all(resp.as_bytes());
            let _ = stream.write_all(payload);
        });

        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("nested").join("file.bin");
        let task_id = create_task();
        let out = http_download(&HttpClientDownloadRequest {
            url: format!("http://{addr}/dl"),
            destination_path: dest.to_string_lossy().into_owned(),
            default_user_agent: "HiddifyTest/1.0".to_string(),
            user_agent: None,
            username: None,
            password: None,
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: false,
            cancel_task_id: task_id,
        });
        server.join().unwrap();

        assert!(out.ok);
        assert_eq!(out.status_code, 200);
        assert_eq!(out.bytes_written, 19);
        assert_eq!(fs::read(&dest).unwrap(), b"hello rust download");
        let snap = task_progress(task_id).unwrap();
        assert_eq!(snap.received_bytes, 19);
        assert_eq!(snap.total_bytes, 19);
        assert!(snap.finished);
        remove_task(task_id);

        // Pre-cancelled task aborts immediately
        let cancelled_id = create_task();
        cancel_task(cancelled_id);
        let cancelled = http_get(&HttpClientGetRequest {
            url: format!("http://{addr}/never"),
            default_user_agent: "HiddifyTest/1.0".to_string(),
            user_agent: None,
            username: None,
            password: None,
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            retry: true,
            response_type: None,
            cancel_task_id: cancelled_id,
        });
        assert!(!cancelled.ok);
        assert_eq!(cancelled.error_type.as_deref(), Some("cancelled"));
        remove_task(cancelled_id);
    }
}
