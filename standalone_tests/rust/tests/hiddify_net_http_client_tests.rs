#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::http_client::*;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::thread;

use hiddify_net::cancel::{cancel_task, create_task, remove_task, task_progress};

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
