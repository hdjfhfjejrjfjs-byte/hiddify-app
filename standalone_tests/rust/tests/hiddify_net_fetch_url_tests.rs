#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::fetch_url::*;
use flate2::write::GzEncoder;
use flate2::Compression;
use hiddify_crypto::{pem_body, pem_to_der, MtlsIdentity};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use rustls::{ServerConfig, ServerConnection};
use std::net::TcpListener;
use std::thread;

fn test_tls_identity() -> (CertificateDer<'static>, PrivateKeyDer<'static>) {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;

    let id = MtlsIdentity::generate_with_options(
        "127.0.0.1",
        365,
        true,
        &["127.0.0.1", "::1", "localhost"],
    )
    .expect("generate test server identity");
    let cert_der = pem_to_der(&id.certificate_pem).expect("cert pem_to_der");
    let key_body: String = id
        .private_key_pem
        .replace("-----BEGIN PRIVATE KEY-----", "")
        .replace("-----END PRIVATE KEY-----", "")
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect();
    let _ = pem_body(&id.certificate_pem);
    let key_der = STANDARD.decode(key_body.as_bytes()).expect("key base64");
    (
        CertificateDer::from(cert_der),
        PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_der)),
    )
}

fn spawn_test_https_server(enable_h2: bool) -> (String, Arc<RootCertStore>) {
    let (cert, key) = test_tls_identity();
    let mut root_store = RootCertStore::empty();
    root_store.add(cert.clone()).expect("add test root cert");

    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut server_cfg = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .unwrap();
    server_cfg.alpn_protocols = if enable_h2 {
        vec![b"h2".to_vec(), b"http/1.1".to_vec()]
    } else {
        vec![b"http/1.1".to_vec()]
    };
    let server_cfg = Arc::new(server_cfg);

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();

    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let cfg = server_cfg.clone();
            thread::spawn(move || {
                let conn = ServerConnection::new(cfg).unwrap();
                let mut tls = StreamOwned::new(conn, stream);
                if enable_h2 {
                    handle_test_h2_conn(&mut tls);
                } else {
                    handle_test_http1_conn(&mut tls);
                }
            });
        }
    });

    (format!("https://127.0.0.1:{}", addr.port()), Arc::new(root_store))
}

fn handle_test_http1_conn<S: Read + Write>(tls: &mut S) {
    let mut reader = BufReader::new(tls);
    let mut req_line = String::new();
    if reader.read_line(&mut req_line).unwrap_or(0) == 0 {
        return;
    }
    let path = req_line.split_whitespace().nth(1).unwrap_or("/");
    let mut ua = String::new();
    let mut gzip_ok = false;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().eq_ignore_ascii_case("user-agent") {
                ua = v.trim().to_string();
            } else if k.trim().eq_ignore_ascii_case("accept-encoding")
                && v.to_ascii_lowercase().contains("gzip")
            {
                gzip_ok = true;
            }
        }
    }
    let stream = reader.into_inner();
    match path {
        "/redirect" => {
            let resp = "HTTP/1.1 302 Found\r\nLocation: /sub\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(resp.as_bytes());
        }
        "/sub" => {
            let body = if gzip_ok {
                let mut enc = GzEncoder::new(Vec::new(), Compression::default());
                enc.write_all(b"vless://a").unwrap();
                enc.finish().unwrap()
            } else {
                b"vless://a".to_vec()
            };
            let ce = if gzip_ok {
                "Content-Encoding: gzip\r\n"
            } else {
                ""
            };
            let head = format!(
                "HTTP/1.1 200 OK\r\nSubscription-Userinfo: upload=1; download=2\r\nX-Proto: HTTP/1.1\r\nX-Ua: {ua}\r\n{ce}Content-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&body);
        }
        _ => {
            let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(resp.as_bytes());
        }
    }
    let _ = stream.flush();
}

fn handle_test_h2_conn<S: Read + Write>(tls: &mut S) {
    let mut preface = [0u8; 24];
    if tls.read_exact(&mut preface).is_err() || preface != H2_PREFACE {
        return;
    }
    // Send empty server SETTINGS
    let _ = tls.write_all(&[0, 0, 0, H2_FRAME_SETTINGS, 0, 0, 0, 0, 0]);
    let _ = tls.flush();

    loop {
        let mut fh = [0u8; 9];
        if tls.read_exact(&mut fh).is_err() {
            return;
        }
        let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
        let ftype = fh[3];
        let flags = fh[4];
        let stream_id = u32::from_be_bytes([fh[5] & 0x7F, fh[6], fh[7], fh[8]]);
        let mut payload = vec![0u8; len];
        if len > 0 && tls.read_exact(&mut payload).is_err() {
            return;
        }
        if ftype == H2_FRAME_SETTINGS && (flags & H2_FLAG_ACK) == 0 {
            let _ = tls.write_all(&[0, 0, 0, H2_FRAME_SETTINGS, H2_FLAG_ACK, 0, 0, 0, 0]);
            let _ = tls.flush();
        } else if ftype == H2_FRAME_HEADERS && stream_id == 1 {
            // Parse request headers using our HPACK decoder
            let mut pos = 0usize;
            let mut path = String::from("/");
            let mut ua = String::new();
            let mut gzip_ok = false;
            while pos < payload.len() {
                let _ = decode_hpack_int(&payload, &mut pos, 4);
                let name = decode_hpack_str(&payload, &mut pos).unwrap_or_default();
                let val = decode_hpack_str(&payload, &mut pos).unwrap_or_default();
                if name == ":path" {
                    path = val;
                } else if name == "user-agent" {
                    ua = val;
                } else if name == "accept-encoding" && val.contains("gzip") {
                    gzip_ok = true;
                }
            }
            let mut hpack = Vec::new();
            let mut data = Vec::new();
            match path.as_str() {
                "/redirect" => {
                    encode_hpack_literal(&mut hpack, ":status", "302");
                    encode_hpack_literal(&mut hpack, "location", "/sub");
                }
                "/sub" => {
                    encode_hpack_literal(&mut hpack, ":status", "200");
                    encode_hpack_literal(
                        &mut hpack,
                        "subscription-userinfo",
                        "upload=1; download=2",
                    );
                    encode_hpack_literal(&mut hpack, "x-proto", "HTTP/2.0");
                    encode_hpack_literal(&mut hpack, "x-ua", &ua);
                    if gzip_ok {
                        encode_hpack_literal(&mut hpack, "content-encoding", "gzip");
                        let mut enc = GzEncoder::new(Vec::new(), Compression::default());
                        enc.write_all(b"vless://a").unwrap();
                        data = enc.finish().unwrap();
                    } else {
                        data = b"vless://a".to_vec();
                    }
                }
                _ => {
                    encode_hpack_literal(&mut hpack, ":status", "404");
                }
            }
            let hlen = hpack.len();
            let hflags = if data.is_empty() {
                H2_FLAG_END_HEADERS | H2_FLAG_END_STREAM
            } else {
                H2_FLAG_END_HEADERS
            };
            let mut out = vec![
                ((hlen >> 16) & 0xFF) as u8,
                ((hlen >> 8) & 0xFF) as u8,
                (hlen & 0xFF) as u8,
                H2_FRAME_HEADERS,
                hflags,
                0,
                0,
                0,
                1,
            ];
            out.extend_from_slice(&hpack);
            if !data.is_empty() {
                let dlen = data.len();
                out.extend_from_slice(&[
                    ((dlen >> 16) & 0xFF) as u8,
                    ((dlen >> 8) & 0xFF) as u8,
                    (dlen & 0xFF) as u8,
                    H2_FRAME_DATA,
                    H2_FLAG_END_STREAM,
                    0,
                    0,
                    0,
                    1,
                ]);
                out.extend_from_slice(&data);
            }
            let _ = tls.write_all(&out);
            let _ = tls.flush();
            return;
        }
    }
}

#[test]
fn fetch_url_http1_and_http2_redirects_and_gzip_match_go_tests() {
    for (enable_h2, expected_proto) in [(true, "HTTP/2.0"), (false, "HTTP/1.1")] {
        let (base_url, roots) = spawn_test_https_server(enable_h2);
        let outcome = fetch_url_with_roots(
            &FetchUrlRequest {
                url: format!("{base_url}/redirect"),
                user_agent: "HiddifyNext/1".to_string(),
                timeout_ms: 5000,
            },
            Some(roots.clone()),
        )
        .expect("valid request");
        assert_eq!(outcome.error, FetchUrlError::None);
        assert_eq!(outcome.status_code, 200);
        assert_eq!(outcome.body, b"vless://a");

        let hdrs: std::collections::HashMap<String, String> = outcome
            .headers
            .into_iter()
            .map(|h| (h.name, h.value))
            .collect();
        assert_eq!(hdrs.get("x-proto").map(String::as_str), Some(expected_proto));
        assert_eq!(hdrs.get("x-ua").map(String::as_str), Some("HiddifyNext/1"));
        assert_eq!(
            hdrs.get("subscription-userinfo").map(String::as_str),
            Some("upload=1; download=2")
        );
        assert!(!hdrs.contains_key("content-encoding"));

        // 404 test
        let missing = fetch_url_with_roots(
            &FetchUrlRequest {
                url: format!("{base_url}/missing"),
                user_agent: String::new(),
                timeout_ms: 5000,
            },
            Some(roots),
        )
        .expect("valid 404 request");
        assert_eq!(missing.error, FetchUrlError::None);
        assert_eq!(missing.status_code, 404);
    }
}

#[test]
fn fetch_url_bad_scheme_and_error_classification_match_go_tests() {
    assert!(fetch_url(&FetchUrlRequest {
        url: "ftp://x/y".to_string(),
        user_agent: String::new(),
        timeout_ms: 1000,
    })
    .is_err());

    // 1. Refused (closed port)
    let closed_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let closed_addr = closed_listener.local_addr().unwrap();
    drop(closed_listener);

    // 2. Resetter (accepts, reads ClientHello, closes immediately)
    let reset_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let reset_addr = reset_listener.local_addr().unwrap();
    thread::spawn(move || {
        for mut conn in reset_listener.incoming().flatten() {
            let mut buf = [0u8; 512];
            let _ = conn.read(&mut buf);
            drop(conn);
        }
    });

    // 3. Silent (accepts and holds connection past timeout)
    let silent_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let silent_addr = silent_listener.local_addr().unwrap();
    thread::spawn(move || {
        let mut held = Vec::new();
        for conn in silent_listener.incoming().flatten() {
            held.push(conn);
            thread::sleep(Duration::from_secs(2));
        }
    });

    // 4. Untrusted TLS server
    let (untrusted_url, _untrusted_roots) = spawn_test_https_server(true);

    let cases = [
        (
            "refused",
            format!("https://{closed_addr}/sub?token=secret"),
            FetchUrlError::Refused,
        ),
        (
            "dns",
            "https://no-such-host.invalid/sub?token=secret".to_string(),
            FetchUrlError::Dns,
        ),
        (
            "reset",
            format!("https://{reset_addr}/sub?token=secret"),
            FetchUrlError::Reset,
        ),
        (
            "timeout",
            format!("https://{silent_addr}/sub?token=secret"),
            FetchUrlError::Timeout,
        ),
        (
            "certificate",
            format!("{untrusted_url}/sub?token=secret"),
            FetchUrlError::Certificate,
        ),
    ];

    for (name, url, want) in cases {
        let outcome = fetch_url(&FetchUrlRequest {
            url,
            user_agent: String::new(),
            timeout_ms: 500,
        })
        .expect("classified error outcome");
        assert_eq!(
            outcome.error, want,
            "case {name}: got {:?} ({})",
            outcome.error, outcome.error_detail
        );
        assert!(
            !outcome.error_detail.contains("secret"),
            "case {name} leaked secret URL token: {}",
            outcome.error_detail
        );
    }
}

#[test]
fn fetch_url_strips_authorization_on_https_to_http_downgrade_redirect() {
    let http_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let http_addr = http_listener.local_addr().unwrap();
    thread::spawn(move || {
        for stream in http_listener.incoming().flatten() {
            let mut reader = BufReader::new(stream);
            let mut seen_auth = String::from("none");
            loop {
                let mut line = String::new();
                if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                    break;
                }
                if let Some((k, v)) = line.split_once(':') {
                    if k.trim().eq_ignore_ascii_case("authorization") {
                        seen_auth = v.trim().to_string();
                    }
                }
            }
            let mut stream = reader.into_inner();
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{seen_auth}",
                seen_auth.len()
            );
            let _ = stream.write_all(resp.as_bytes());
            let _ = stream.flush();
        }
    });

    // HTTPS server that redirects to plain HTTP on the same host (127.0.0.1)
    let (cert, key) = test_tls_identity();
    let mut root_store = RootCertStore::empty();
    root_store.add(cert.clone()).unwrap();
    let roots = Arc::new(root_store);
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut server_cfg = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .unwrap();
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let server_cfg = Arc::new(server_cfg);

    let https_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let https_addr = https_listener.local_addr().unwrap();
    thread::spawn(move || {
        for stream in https_listener.incoming().flatten() {
            let cfg = server_cfg.clone();
            thread::spawn(move || {
                let conn = ServerConnection::new(cfg).unwrap();
                let mut tls = StreamOwned::new(conn, stream);
                let mut reader = BufReader::new(&mut tls);
                let mut req_line = String::new();
                if reader.read_line(&mut req_line).unwrap_or(0) == 0 {
                    return;
                }
                let path = req_line.split_whitespace().nth(1).unwrap_or("/");
                let mut seen_auth = String::from("none");
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some((k, v)) = line.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("authorization") {
                            seen_auth = v.trim().to_string();
                        }
                    }
                }
                let tls = reader.into_inner();
                let resp = match path {
                    "/same-https" => {
                        "HTTP/1.1 302 Found\r\nLocation: /echo\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_string()
                    }
                    "/downgrade-http" => format!(
                        "HTTP/1.1 302 Found\r\nLocation: http://{http_addr}/echo\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    ),
                    _ => format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{seen_auth}",
                        seen_auth.len()
                    ),
                };
                let _ = tls.write_all(resp.as_bytes());
                let _ = tls.flush();
            });
        }
    });

    // 1. Same-origin HTTPS -> HTTPS preserves Authorization
    let same = fetch_url_with_auth(
        &FetchUrlRequest {
            url: format!("https://{https_addr}/same-https"),
            user_agent: String::new(),
            timeout_ms: 5000,
        },
        None,
        false,
        0,
        Some(roots.clone()),
        Some("Bearer topsecret"),
    )
    .unwrap();
    assert_eq!(same.body, b"Bearer topsecret");

    // 2. HTTPS -> HTTP downgrade MUST strip Authorization
    let downgraded = fetch_url_with_auth(
        &FetchUrlRequest {
            url: format!("https://{https_addr}/downgrade-http"),
            user_agent: String::new(),
            timeout_ms: 5000,
        },
        None,
        false,
        0,
        Some(roots),
        Some("Bearer topsecret"),
    )
    .unwrap();
    assert_eq!(downgraded.body, b"none");
}
