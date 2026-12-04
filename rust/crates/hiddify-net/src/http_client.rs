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

type RetryOutcome = Result<(i32, Vec<FetchHttpHeader>, Vec<u8>), (i32, &'static str, String)>;

#[allow(clippy::too_many_arguments)]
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
) -> RetryOutcome {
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
