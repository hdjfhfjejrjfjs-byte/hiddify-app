#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::http_helpers::*;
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
