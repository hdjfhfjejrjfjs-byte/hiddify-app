//! Direct streaming Sentry Envelope diagnostics uploader
//! (`lib/features/crash_report/data/diagnostics_sender.dart`).
//!
//! Uploads a diagnostics `.zip` archive directly to Sentry's `/api/<project_id>/envelope/` HTTP
//! endpoint with its own isolated TLS/TCP connection (bypassing native SDK queues so rate limits
//! `429`, offline errors, and attachment drops are reported truthfully even when analytics is off).
//!
//! Memory & privacy guarantees:
//! - Enforces Sentry's `20 MiB` single-attachment limit via `fs::metadata` before opening a socket.
//! - Streams the `.zip` payload directly from disk in fixed `64 KiB` chunks (never loading 20 MiB
//!   into Dart or Rust heap memory).
//! - When `encrypted == true`, strips `description` and `crash_text` from the Sentry event JSON so
//!   user notes and exceptions remain exclusively inside the `age`-encrypted archive.

use std::fs::File;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use rand::rngs::OsRng;
use rand::Rng;
use rustls::pki_types::ServerName;
use rustls::{ClientConnection, StreamOwned};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use url::Url;

use crate::fetch_url::build_tls_config;

/// Sentry's hard attachment limit (`20 MiB`, `DiagnosticsSender.maxSize`).
pub const MAX_SENTRY_ATTACHMENT_BYTES: u64 = 20 * 1024 * 1024;

/// Default upload timeout (`3 minutes`, `DiagnosticsSender._timeout`).
pub const DEFAULT_SENTRY_TIMEOUT_MS: u64 = 180_000;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const STREAM_CHUNK_SIZE: usize = 65_536;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SentryUploadAppInfo {
    pub version: String,
    pub build_number: String,
    pub release_name: String,
    pub environment_name: String,
    pub operating_system: String,
    pub operating_system_version: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SentryUploadRequest {
    pub dsn: String,
    pub zip_path: String,
    pub encrypted: bool,
    #[serde(default)]
    pub crash_name: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub crash_text: Option<String>,
    #[serde(default)]
    pub app_info: Option<SentryUploadAppInfo>,
    #[serde(default)]
    pub timeout_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SentryUploadOutcome {
    pub ok: bool,
    /// `"sent"`, `"no_dsn"`, `"too_large"`, `"prepare_failed"`, `"rejected"`, `"timeout"`, or `"send_failed"`.
    pub status: String,
    pub event_id: String,
    pub file_size: u64,
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSentryDsn {
    pub scheme: String,
    pub host: String,
    pub port: u16,
    pub base_path: String,
    pub project_id: String,
    pub public_key: String,
    pub secret_key: Option<String>,
}

impl ParsedSentryDsn {
    pub fn envelope_path(&self) -> String {
        if self.base_path.is_empty() {
            format!("/api/{}/envelope/", self.project_id)
        } else {
            format!("/{}/api/{}/envelope/", self.base_path, self.project_id)
        }
    }

    pub fn host_header(&self) -> String {
        let is_default_port = (self.scheme == "https" && self.port == 443)
            || (self.scheme == "http" && self.port == 80);
        let formatted_host = if self.host.contains(':') && !self.host.starts_with('[') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        };
        if is_default_port {
            formatted_host
        } else {
            format!("{formatted_host}:{}", self.port)
        }
    }

    pub fn x_sentry_auth(&self) -> String {
        match &self.secret_key {
            Some(sec) if !sec.is_empty() => format!(
                "Sentry sentry_version=7, sentry_client=hiddify-rust/1.0, sentry_key={}, sentry_secret={sec}",
                self.public_key
            ),
            _ => format!(
                "Sentry sentry_version=7, sentry_client=hiddify-rust/1.0, sentry_key={}",
                self.public_key
            ),
        }
    }
}

/// Parses a Sentry DSN (`https://<public_key>[:<secret>]@<host>[:<port>]/[path/]<project_id>`).
pub fn parse_sentry_dsn(raw_dsn: &str) -> Result<ParsedSentryDsn, String> {
    let url = Url::parse(raw_dsn.trim()).map_err(|e| format!("invalid Sentry DSN: {e}"))?;
    let scheme = url.scheme().to_ascii_lowercase();
    if scheme != "https" && scheme != "http" {
        return Err(format!("unsupported Sentry DSN scheme: {scheme}"));
    }
    let public_key = url.username().trim().to_string();
    if public_key.is_empty() {
        return Err("Sentry DSN missing public key".to_string());
    }
    let secret_key = url.password().map(str::to_string).filter(|s| !s.is_empty());
    let host = url
        .host_str()
        .ok_or_else(|| "Sentry DSN missing host".to_string())?
        .to_string();
    let port = url
        .port_or_known_default()
        .ok_or_else(|| "Sentry DSN missing port".to_string())?;

    let segments: Vec<&str> = url
        .path()
        .split('/')
        .filter(|seg| !seg.is_empty())
        .collect();
    let Some((&project_id, prefix)) = segments.split_last() else {
        return Err("Sentry DSN missing project id".to_string());
    };

    Ok(ParsedSentryDsn {
        scheme,
        host,
        port,
        base_path: prefix.join("/"),
        project_id: project_id.to_string(),
        public_key,
        secret_key,
    })
}

/// Builds the JSON payload of the Sentry event item inside the Envelope, enforcing the exact
/// `encrypted` scrubbing and tag rules of `DiagnosticsSender.send`.
pub fn build_sentry_event_json(
    req: &SentryUploadRequest,
    event_id: &str,
    timestamp_rfc3339: &str,
) -> Value {
    let desc_trimmed = req
        .description
        .as_deref()
        .map(str::trim)
        .unwrap_or("");
    let visible_text = if req.encrypted { "" } else { desc_trimmed };

    let mut report_ctx = Map::new();
    if !visible_text.is_empty() {
        report_ctx.insert("description".to_string(), Value::String(visible_text.to_string()));
    }
    if !req.encrypted {
        if let Some(crash) = &req.crash_text {
            report_ctx.insert("crash".to_string(), Value::String(crash.clone()));
        }
    }

    let mut tags = Map::new();
    tags.insert(
        "report".to_string(),
        Value::String(
            if req.crash_name.is_some() {
                "crash"
            } else {
                "problem"
            }
            .to_string(),
        ),
    );
    tags.insert(
        "described".to_string(),
        Value::String((!desc_trimmed.is_empty()).to_string()),
    );
    tags.insert(
        "encrypted".to_string(),
        Value::String(req.encrypted.to_string()),
    );

    if let Some(info) = &req.app_info {
        tags.insert("os".to_string(), Value::String(info.operating_system.clone()));
        tags.insert(
            "os.version".to_string(),
            Value::String(info.operating_system_version.clone()),
        );
        tags.insert(
            "app.release".to_string(),
            Value::String(info.release_name.clone()),
        );
        tags.insert(
            "app.environment".to_string(),
            Value::String(info.environment_name.clone()),
        );
    }

    let message = match &req.crash_name {
        Some(name) => format!("crash report {name}"),
        None => "problem report".to_string(),
    };
    let level = if req.crash_name.is_some() {
        "fatal"
    } else {
        "info"
    };

    let mut ev = Map::new();
    ev.insert("event_id".to_string(), Value::String(event_id.to_string()));
    ev.insert(
        "timestamp".to_string(),
        Value::String(timestamp_rfc3339.to_string()),
    );
    ev.insert("platform".to_string(), Value::String("other".to_string()));
    ev.insert("level".to_string(), Value::String(level.to_string()));
    ev.insert("server_name".to_string(), Value::String(String::new()));
    ev.insert(
        "message".to_string(),
        json!({ "formatted": message }),
    );
    if !report_ctx.is_empty() {
        ev.insert(
            "contexts".to_string(),
            json!({ "report": Value::Object(report_ctx) }),
        );
    }
    ev.insert("tags".to_string(), Value::Object(tags));

    if let Some(info) = &req.app_info {
        ev.insert(
            "release".to_string(),
            Value::String(format!("hiddify@{}+{}", info.version, info.build_number)),
        );
        ev.insert("dist".to_string(), Value::String(info.build_number.clone()));
    }

    Value::Object(ev)
}

/// Streams a diagnostics `.zip` report to Sentry via the Envelope HTTP API.
pub fn send_diagnostics_to_sentry(req: &SentryUploadRequest) -> SentryUploadOutcome {
    if req.dsn.trim().is_empty() {
        return SentryUploadOutcome {
            ok: false,
            status: "no_dsn".to_string(),
            event_id: String::new(),
            file_size: 0,
            error: Some("no Sentry DSN in this build".to_string()),
        };
    }

    let dsn = match parse_sentry_dsn(&req.dsn) {
        Ok(d) => d,
        Err(err) => {
            return SentryUploadOutcome {
                ok: false,
                status: "prepare_failed".to_string(),
                event_id: String::new(),
                file_size: 0,
                error: Some(err),
            };
        }
    };

    let zip_path = Path::new(&req.zip_path);
    let mut zip_file = match File::open(zip_path) {
        Ok(f) => f,
        Err(err) => {
            return SentryUploadOutcome {
                ok: false,
                status: "prepare_failed".to_string(),
                event_id: String::new(),
                file_size: 0,
                error: Some(err.to_string()),
            };
        }
    };

    let file_size = match zip_file.metadata() {
        Ok(m) => m.len(),
        Err(err) => {
            return SentryUploadOutcome {
                ok: false,
                status: "prepare_failed".to_string(),
                event_id: String::new(),
                file_size: 0,
                error: Some(err.to_string()),
            };
        }
    };

    if file_size > MAX_SENTRY_ATTACHMENT_BYTES {
        return SentryUploadOutcome {
            ok: false,
            status: "too_large".to_string(),
            event_id: String::new(),
            file_size,
            error: Some(format!(
                "report is {file_size} bytes, over the {MAX_SENTRY_ATTACHMENT_BYTES} Sentry takes"
            )),
        };
    }

    let filename = zip_path
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| "diagnostics.zip".to_string());

    let event_id = generate_event_id_hex();
    let now_rfc3339 = format_utc_rfc3339_now();
    let event_val = build_sentry_event_json(req, &event_id, &now_rfc3339);
    let event_bytes = match serde_json::to_vec(&event_val) {
        Ok(b) => b,
        Err(err) => {
            return SentryUploadOutcome {
                ok: false,
                status: "prepare_failed".to_string(),
                event_id,
                file_size,
                error: Some(err.to_string()),
            };
        }
    };

    let env_header = json!({
        "event_id": event_id,
        "dsn": req.dsn.trim(),
        "sent_at": now_rfc3339,
    })
    .to_string();
    let event_item_header = json!({
        "type": "event",
        "length": event_bytes.len(),
        "content_type": "application/json",
    })
    .to_string();
    let attachment_item_header = json!({
        "type": "attachment",
        "length": file_size,
        "filename": filename,
        "content_type": "application/zip",
        "attachment_type": "event.attachment",
    })
    .to_string();

    let mut prefix = Vec::with_capacity(
        env_header.len() + event_item_header.len() + event_bytes.len() + attachment_item_header.len() + 8,
    );
    prefix.extend_from_slice(env_header.as_bytes());
    prefix.push(b'\n');
    prefix.extend_from_slice(event_item_header.as_bytes());
    prefix.push(b'\n');
    prefix.extend_from_slice(&event_bytes);
    prefix.push(b'\n');
    prefix.extend_from_slice(attachment_item_header.as_bytes());
    prefix.push(b'\n');

    let content_length = (prefix.len() as u64) + file_size + 1;
    let total_timeout = Duration::from_millis(if req.timeout_ms > 0 {
        req.timeout_ms
    } else {
        DEFAULT_SENTRY_TIMEOUT_MS
    });
    let deadline = Instant::now() + total_timeout;

    match stream_envelope_http(&dsn, &prefix, &mut zip_file, file_size, content_length, deadline) {
        Ok(200) => SentryUploadOutcome {
            ok: true,
            status: "sent".to_string(),
            event_id,
            file_size,
            error: None,
        },
        Ok(status_code) => SentryUploadOutcome {
            ok: false,
            status: "rejected".to_string(),
            event_id,
            file_size,
            error: Some(format!("Sentry HTTP status {status_code}")),
        },
        Err(UploadErr::Timeout) => SentryUploadOutcome {
            ok: false,
            status: "timeout".to_string(),
            event_id,
            file_size,
            error: Some("sending report to Sentry timed out".to_string()),
        },
        Err(UploadErr::Other(msg)) => SentryUploadOutcome {
            ok: false,
            status: "send_failed".to_string(),
            event_id,
            file_size,
            error: Some(msg),
        },
    }
}

enum UploadErr {
    Timeout,
    Other(String),
}

fn map_io_upload_err(err: std::io::Error) -> UploadErr {
    if matches!(
        err.kind(),
        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
    ) {
        UploadErr::Timeout
    } else {
        UploadErr::Other(err.to_string())
    }
}

fn stream_envelope_http(
    dsn: &ParsedSentryDsn,
    prefix: &[u8],
    zip_file: &mut File,
    expected_zip_len: u64,
    content_length: u64,
    deadline: Instant,
) -> Result<u16, UploadErr> {
    let addr = resolve_addr(&dsn.host, dsn.port)?;
    let rem = deadline
        .checked_duration_since(Instant::now())
        .ok_or(UploadErr::Timeout)?;
    let tcp = TcpStream::connect_timeout(&addr, rem.min(CONNECT_TIMEOUT))
        .map_err(map_io_upload_err)?;

    let rem_rw = deadline
        .checked_duration_since(Instant::now())
        .ok_or(UploadErr::Timeout)?;
    let _ = tcp.set_read_timeout(Some(rem_rw));
    let _ = tcp.set_write_timeout(Some(rem_rw));

    let http_head = format!(
        "POST {} HTTP/1.1\r\n\
         Host: {}\r\n\
         User-Agent: hiddify-rust/1.0\r\n\
         Content-Type: application/x-sentry-envelope\r\n\
         X-Sentry-Auth: {}\r\n\
         Content-Length: {content_length}\r\n\
         Connection: close\r\n\r\n",
        dsn.envelope_path(),
        dsn.host_header(),
        dsn.x_sentry_auth()
    );

    if dsn.scheme == "https" {
        let mut tls_cfg = (*build_tls_config(None).map_err(UploadErr::Other)?).clone();
        tls_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
        let clean_host = dsn.host.trim_start_matches('[').trim_end_matches(']');
        let sni = ServerName::try_from(clean_host.to_string())
            .map_err(|e| UploadErr::Other(format!("invalid SNI {}: {e}", dsn.host)))?;
        let conn = ClientConnection::new(Arc::new(tls_cfg), sni)
            .map_err(|e| UploadErr::Other(format!("tls init: {e}")))?;
        let mut stream = StreamOwned::new(conn, tcp);
        write_body_and_read_status(&mut stream, &http_head, prefix, zip_file, expected_zip_len, deadline)
    } else {
        let mut stream = tcp;
        write_body_and_read_status(&mut stream, &http_head, prefix, zip_file, expected_zip_len, deadline)
    }
}

fn write_body_and_read_status<S: Read + Write>(
    stream: &mut S,
    http_head: &str,
    prefix: &[u8],
    zip_file: &mut File,
    expected_zip_len: u64,
    deadline: Instant,
) -> Result<u16, UploadErr> {
    stream
        .write_all(http_head.as_bytes())
        .map_err(map_io_upload_err)?;
    stream.write_all(prefix).map_err(map_io_upload_err)?;

    let mut buf = [0u8; STREAM_CHUNK_SIZE];
    let mut sent_zip: u64 = 0;
    while sent_zip < expected_zip_len {
        if Instant::now() >= deadline {
            return Err(UploadErr::Timeout);
        }
        let to_read = ((expected_zip_len - sent_zip) as usize).min(STREAM_CHUNK_SIZE);
        let n = zip_file
            .read(&mut buf[..to_read])
            .map_err(|e| UploadErr::Other(format!("read zip: {e}")))?;
        if n == 0 {
            return Err(UploadErr::Other("zip file truncated while uploading".to_string()));
        }
        stream.write_all(&buf[..n]).map_err(map_io_upload_err)?;
        sent_zip += n as u64;
    }

    stream.write_all(b"\n").map_err(map_io_upload_err)?;
    stream.flush().map_err(map_io_upload_err)?;

    let mut reader = BufReader::new(stream);
    let mut status_line = String::new();
    let n = reader
        .read_line(&mut status_line)
        .map_err(map_io_upload_err)?;
    if n == 0 {
        return Err(UploadErr::Other("empty response from Sentry".to_string()));
    }
    status_line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| UploadErr::Other(format!("malformed HTTP status: {}", status_line.trim())))
}

fn resolve_addr(host: &str, port: u16) -> Result<SocketAddr, UploadErr> {
    let clean_host = host.trim_start_matches('[').trim_end_matches(']');
    (clean_host, port)
        .to_socket_addrs()
        .map_err(|e| UploadErr::Other(format!("dns {host}: {e}")))?
        .next()
        .ok_or_else(|| UploadErr::Other(format!("dns {host}: no addresses")))
}

fn generate_event_id_hex() -> String {
    let mut bytes = [0u8; 16];
    OsRng.fill(&mut bytes);
    // RFC 4122 UUID v4 version/variant bits (32 hex chars without hyphens)
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let mut out = String::with_capacity(32);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn format_utc_rfc3339_now() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO)
        .as_secs() as i64;
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let hh = rem / 3600;
    let mm = (rem % 3600) / 60;
    let ss = rem % 60;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    format!("{year:04}-{m:02}-{d:02}T{hh:02}:{mm:02}:{ss:02}Z")
}
