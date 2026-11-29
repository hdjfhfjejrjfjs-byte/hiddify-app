#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::sentry_upload::*;
use std::fs;
use std::net::TcpListener;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::Mutex;
use std::thread;

#[test]
fn sentry_dsn_privacy_scrubbing_streaming_attachment_and_rate_limit_match_dart() {
    let parsed = parse_sentry_dsn("https://pub123:sec456@o1.ingest.sentry.io/sub/42").unwrap();
    assert_eq!(parsed.public_key, "pub123");
    assert_eq!(parsed.secret_key.as_deref(), Some("sec456"));
    assert_eq!(parsed.envelope_path(), "/sub/api/42/envelope/");

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let reply_code = Arc::new(AtomicU16::new(200));
    let received: Arc<Mutex<Vec<(String, String, Vec<u8>)>>> = Arc::new(Mutex::new(Vec::new()));

    let code_bg = reply_code.clone();
    let rec_bg = received.clone();
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let status = code_bg.load(Ordering::Acquire);
            let rec = rec_bg.clone();
            thread::spawn(move || {
                let mut s = stream;
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut req_line = String::new();
                if r.read_line(&mut req_line).unwrap_or(0) == 0 {
                    return;
                }
                let mut auth = String::new();
                let mut content_len = 0usize;
                loop {
                    let mut h = String::new();
                    if r.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                        break;
                    }
                    if let Some((k, v)) = h.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("x-sentry-auth") {
                            auth = v.trim().to_string();
                        } else if k.trim().eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                }
                let mut body = vec![0u8; content_len];
                r.read_exact(&mut body).unwrap();
                rec.lock().unwrap().push((req_line, auth, body));
                let resp = format!("HTTP/1.1 {status} OK\r\nContent-Length: 15\r\n\r\n{{\"id\":\"accepted\"}}");
                let _ = s.write_all(resp.as_bytes());
            });
        }
    });

    let dir = tempfile::tempdir().unwrap();
    let zip_path = dir.path().join("report-1.zip");
    let zip_payload: Vec<u8> = (0..150_000).map(|i| ((i * 7) % 251) as u8).collect();
    fs::write(&zip_path, &zip_payload).unwrap();

    let dsn = format!("http://mykey@{addr}/99");

    // 1. Encrypted crash report: description & crash_text MUST NOT appear in Envelope JSON!
    let enc_out = send_diagnostics_to_sentry(&SentryUploadRequest {
        dsn: dsn.clone(),
        zip_path: zip_path.to_string_lossy().into_owned(),
        encrypted: true,
        crash_name: Some("2026-11-29-go".to_string()),
        description: Some("TOP_SECRET_USER_NOTE".to_string()),
        crash_text: Some("TOP_SECRET_PANIC_TRACE".to_string()),
        app_info: Some(SentryUploadAppInfo {
            version: "5.4.0".to_string(),
            build_number: "540".to_string(),
            release_name: "general".to_string(),
            environment_name: "prod".to_string(),
            operating_system: "macos".to_string(),
            operating_system_version: "15.1".to_string(),
        }),
        timeout_ms: 10_000,
    });
    assert!(enc_out.ok);
    assert_eq!(enc_out.status, "sent");
    assert_eq!(enc_out.event_id.len(), 32);

    {
        let guard = received.lock().unwrap();
        let (req_line, auth, raw_body) = &guard[0];
        assert!(req_line.starts_with("POST /api/99/envelope/ HTTP/1.1"));
        assert!(auth.contains("sentry_key=mykey"));
        let text_lossy = String::from_utf8_lossy(raw_body);
        assert!(!text_lossy.contains("TOP_SECRET_USER_NOTE"));
        assert!(!text_lossy.contains("TOP_SECRET_PANIC_TRACE"));
        assert!(text_lossy.contains(r#""described":"true""#));
        assert!(text_lossy.contains(r#""encrypted":"true""#));
        assert!(text_lossy.contains(r#""release":"hiddify@5.4.0+540""#));
        // Verify trailing binary attachment matches zip_payload byte-for-byte + '\n'
        let tail = &raw_body[raw_body.len() - zip_payload.len() - 1..raw_body.len() - 1];
        assert_eq!(tail, zip_payload.as_slice());
        assert_eq!(raw_body.last(), Some(&b'\n'));
    }

    // 2. HTTP 429 rate-limit is rejected (`ok == false`)
    reply_code.store(429, Ordering::Release);
    let limited = send_diagnostics_to_sentry(&SentryUploadRequest {
        dsn: dsn.clone(),
        zip_path: zip_path.to_string_lossy().into_owned(),
        encrypted: false,
        crash_name: None,
        description: Some("visible note".to_string()),
        crash_text: None,
        app_info: None,
        timeout_ms: 10_000,
    });
    assert!(!limited.ok);
    assert_eq!(limited.status, "rejected");

    // 3. File over 20 MiB is rejected before connecting
    let oversize_path = dir.path().join("oversize.zip");
    let f = File::create(&oversize_path).unwrap();
    f.set_len(MAX_SENTRY_ATTACHMENT_BYTES + 1).unwrap();
    let over = send_diagnostics_to_sentry(&SentryUploadRequest {
        dsn,
        zip_path: oversize_path.to_string_lossy().into_owned(),
        encrypted: false,
        crash_name: None,
        description: None,
        crash_text: None,
        app_info: None,
        timeout_ms: 5_000,
    });
    assert!(!over.ok);
    assert_eq!(over.status, "too_large");
}
