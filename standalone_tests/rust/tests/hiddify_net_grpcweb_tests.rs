#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::fetch_url::{decode_hpack_headers_stateful, encode_hpack_literal};
use hiddify_net::grpcweb::*;
use std::sync::atomic::AtomicUsize;

fn frame_grpc_msg(pb_payload: &[u8]) -> Vec<u8> {
    let mut f = Vec::with_capacity(5 + pb_payload.len());
    f.push(0);
    f.extend_from_slice(&(pb_payload.len() as u32).to_be_bytes());
    f.extend_from_slice(pb_payload);
    f
}

fn encode_core_info_pb(state_code: i32, msg_type: i32, msg: &str) -> Vec<u8> {
    let mut out = Vec::new();
    pb::encode_i32(1, state_code, &mut out);
    pb::encode_i32(2, msg_type, &mut out);
    pb::encode_string(3, msg, &mut out);
    out
}

fn spawn_mock_core_grpc_server(fail_hotreload: bool) -> (SocketAddr, Arc<AtomicBool>, Arc<AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let stop = Arc::new(AtomicBool::new(false));
    let restart_calls = Arc::new(AtomicUsize::new(0));
    let stop_clone = stop.clone();
    let restarts_clone = restart_calls.clone();

    let _ = listener.set_nonblocking(true);
    thread::spawn(move || {
        while !stop_clone.load(Ordering::Acquire) {
            let Ok((mut stream, _)) = listener.accept() else {
                thread::sleep(Duration::from_millis(15));
                continue;
            };
            let _ = stream.set_nonblocking(false);
            let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
            let stop_conn = stop_clone.clone();
            let rc = restarts_clone.clone();
            thread::spawn(move || {
                let mut pref = [0u8; 24];
                if stream.read_exact(&mut pref).is_err() || &pref != H2_CLIENT_PREFACE {
                    return;
                }
                let _ = write_h2_frame(&mut stream, H2_SETTINGS, 0, 0, &[]);
                let _ = stream.flush();

                let mut dyn_table: Vec<(String, String)> = Vec::new();
                let mut path = String::new();
                let mut req_data: Vec<u8> = Vec::new();

                while !stop_conn.load(Ordering::Acquire) {
                    let mut fh = [0u8; 9];
                    if stream.read_exact(&mut fh).is_err() {
                        break;
                    }
                    let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
                    let ftype = fh[3];
                    let flags = fh[4];
                    let sid = u32::from_be_bytes([fh[5] & 0x7f, fh[6], fh[7], fh[8]]);
                    let mut payload = vec![0u8; len];
                    if len > 0 && stream.read_exact(&mut payload).is_err() {
                        break;
                    }
                    match ftype {
                        H2_SETTINGS if (flags & FLAG_ACK) == 0 => {
                            let _ = write_h2_frame(&mut stream, H2_SETTINGS, FLAG_ACK, 0, &[]);
                            let _ = stream.flush();
                        }
                        H2_HEADERS if sid > 0 => {
                            if let Ok(hdrs) = decode_hpack_headers_stateful(&payload, &mut dyn_table) {
                                for (k, v) in hdrs {
                                    if k == ":path" {
                                        path = v;
                                    }
                                }
                            }
                        }
                        H2_DATA if sid > 0 => {
                            req_data.extend_from_slice(&payload);
                            if (flags & FLAG_END_STREAM) != 0 {
                                let mut hdr = vec![0x88];
                                encode_hpack_literal(&mut hdr, "content-type", "application/grpc");

                                if path == "/hcore.Core/HotReload" && fail_hotreload {
                                    encode_hpack_literal(&mut hdr, "grpc-status", "2");
                                    encode_hpack_literal(&mut hdr, "grpc-message", "TUN%20immutable");
                                    let _ = write_h2_frame(
                                        &mut stream,
                                        H2_HEADERS,
                                        FLAG_END_STREAM | FLAG_END_HEADERS,
                                        sid,
                                        &hdr,
                                    );
                                    let _ = stream.flush();
                                    let _ = stream.shutdown(std::net::Shutdown::Write);
                                    let mut drain = [0u8; 64];
                                    let _ = stream.read(&mut drain);
                                    break;
                                }

                                let resp_pb = match path.as_str() {
                                    "/hcore.Core/CoreInfoListener" => {
                                        let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                        let d = frame_grpc_msg(&encode_core_info_pb(2, 0, "ok"));
                                        let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &d);
                                        let _ = stream.flush();
                                        while !stop_conn.load(Ordering::Acquire) {
                                            thread::sleep(Duration::from_millis(100));
                                        }
                                        break;
                                    }
                                    "/hcore.Core/OutboundsInfo"
                                    | "/hcore.Core/MainOutboundsInfo"
                                    | "/hcore.Core/GetSystemInfoStream" => {
                                        let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                        let d = frame_grpc_msg(&[]);
                                        let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &d);
                                        let _ = stream.flush();
                                        while !stop_conn.load(Ordering::Acquire) {
                                            thread::sleep(Duration::from_millis(100));
                                        }
                                        break;
                                    }
                                    "/hcore.Core/Parse" => {
                                        let mut p = Vec::new();
                                        pb::encode_i32(1, 0, &mut p); // ResponseCode_OK
                                        pb::encode_string(2, r#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#, &mut p);
                                        p
                                    }
                                    "/hcore.Core/Restart" => {
                                        rc.fetch_add(1, Ordering::SeqCst);
                                        encode_core_info_pb(2, 0, "restarted")
                                    }
                                    "/hcore.Core/Start" | "/hcore.Core/ChangeHiddifySettings" | "/hcore.Core/Stop" => {
                                        encode_core_info_pb(2, 0, "")
                                    }
                                    "/hcore.Core/NeedAdminBgService" => Vec::new(), // decision = 0 (NO)
                                    "/hcore.Core/GetLANIP" => {
                                        let mut p = Vec::new();
                                        pb::encode_string(1, "192.168.1.50", &mut p);
                                        p
                                    }
                                    _ => Vec::new(),
                                };

                                let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                let framed = frame_grpc_msg(&resp_pb);
                                let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &framed);
                                let mut tr = Vec::new();
                                encode_hpack_literal(&mut tr, "grpc-status", "0");
                                let _ = write_h2_frame(
                                    &mut stream,
                                    H2_HEADERS,
                                    FLAG_END_STREAM | FLAG_END_HEADERS,
                                    sid,
                                    &tr,
                                );
                                let _ = stream.flush();
                                let _ = stream.shutdown(std::net::Shutdown::Write);
                                let mut drain = [0u8; 64];
                                let _ = stream.read(&mut drain);
                                break;
                            }
                        }
                        _ => {}
                    }
                }
            });
        }
    });

    (addr, stop, restart_calls)
}

fn http_exchange(addr: SocketAddr, raw_req: &str) -> (String, String) {
    let mut s = TcpStream::connect(addr).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    s.write_all(raw_req.as_bytes()).unwrap();
    s.flush().unwrap();
    let mut out = Vec::new();
    let _ = s.read_to_end(&mut out);
    let text = String::from_utf8_lossy(&out).into_owned();
    let (hdr, body) = text.split_once("\r\n\r\n").unwrap_or((&text, ""));
    (hdr.to_string(), body.to_string())
}

#[test]
fn sha1_and_rfc6455_websocket_accept_match_spec_vectors() {
    let abc = sha1_digest(b"abc");
    assert_eq!(
        abc,
        [
            0xa9, 0x99, 0x3e, 0x36, 0x47, 0x06, 0x81, 0x6a, 0xba, 0x3e, 0x25, 0x71, 0x78, 0x50,
            0xc2, 0x6c, 0x9c, 0xd0, 0xd8, 0x9d
        ]
    );
    assert_eq!(
        websocket_accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
        "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    );
}

#[test]
fn connect_only_requires_grpc_flag() {
    let err = match start_grpcweb_server(&GrpcWebOptions {
        connect_only: true,
        grpc_addr: String::new(),
        ..Default::default()
    }) {
        Ok(_) => panic!("expected error when --grpc is omitted"),
        Err(e) => e,
    };
    assert_eq!(err, "--connect requires --grpc host:port");
}

#[test]
fn end_to_end_http_ws_h2c_passthrough_and_hotreload_fallback() {
    let (mock_grpc, mock_stop, restart_calls) = spawn_mock_core_grpc_server(true);
    let mut gw = start_grpcweb_server(&GrpcWebOptions {
        listen: "127.0.0.1:0".into(),
        grpc_addr: mock_grpc.to_string(),
        connect_only: true,
        config_path: "/tmp/demo.json".into(),
        mixed_port: 12334,
        ..Default::default()
    })
    .unwrap();

    // Wait briefly for CoreInfoListener watcher to populate `STARTED`.
    let wait_dl = Instant::now() + Duration::from_secs(3);
    while Instant::now() < wait_dl {
        let (_, body) = http_exchange(
            gw.listen_addr,
            "GET /api/status HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        if body.contains(r#""coreState":"STARTED""#) {
            break;
        }
        thread::sleep(Duration::from_millis(40));
    }

    // 1. Embedded HTML + Cache-Control: no-store + CORS preflight
    let (hdr, html) = http_exchange(gw.listen_addr, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
    assert!(hdr.contains("200 OK"));
    assert!(hdr.to_ascii_lowercase().contains("cache-control: no-store"));
    assert!(html.contains("<html") || html.contains("<!doctype html") || html.contains("<!DOCTYPE html"));

    let (opt_hdr, _) = http_exchange(
        gw.listen_addr,
        "OPTIONS /api/start HTTP/1.1\r\nHost: localhost\r\n\r\n",
    );
    assert!(opt_hdr.contains("204 No Content"));
    assert!(opt_hdr.to_ascii_lowercase().contains("access-control-allow-private-network: true"));

    // 2. Settings mode & chain normalization
    let settings_body = r#"{"mixedPort":15555,"serviceMode":"vpn","chain":"extra_security_warp_auto"}"#;
    let (_, st_resp) = http_exchange(
        gw.listen_addr,
        &format!(
            "POST /api/settings HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            settings_body.len(),
            settings_body
        ),
    );
    let st_json: Value = serde_json::from_str(&st_resp).unwrap();
    assert_eq!(st_json["enableTun"], json!(true));
    assert_eq!(st_json["mixedPort"], json!(15555));

    // 3. HotReload failure automatically falls back to Restart
    let hr_body = r#"{"config":"vless://example"}"#;
    let (_, hr_resp) = http_exchange(
        gw.listen_addr,
        &format!(
            "POST /api/hotreload HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
            hr_body.len(),
            hr_body
        ),
    );
    let hr_json: Value = serde_json::from_str(&hr_resp).unwrap();
    assert_eq!(hr_json["fallback"], json!("restart"));
    assert_eq!(hr_json["hotReloadError"], json!("TUN immutable"));
    assert_eq!(restart_calls.load(Ordering::SeqCst), 1);

    // 4. Single-port `h2c` gRPC passthrough on the SAME `gw.listen_addr`!
    let lan_pb = grpc_call_unary(
        &gw.listen_addr.to_string(),
        "/hcore.Core/GetLANIP",
        &[],
        Duration::from_secs(3),
    )
    .unwrap();
    assert_eq!(pb::decode_lan_ip(&lan_pb).unwrap()["ip"], json!("192.168.1.50"));

    // 5. WebSocket `/api/bus` handshake + `__hello` + `ping -> __pong`
    let mut ws = TcpStream::connect(gw.listen_addr).unwrap();
    ws.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
    ws.write_all(
        b"GET /api/bus HTTP/1.1\r\n\
          Host: localhost\r\n\
          Upgrade: websocket\r\n\
          Connection: Upgrade\r\n\
          Sec-WebSocket-Version: 13\r\n\
          Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
    )
    .unwrap();
    let mut br = BufReader::new(ws);
    let mut hs = String::new();
    loop {
        let mut l = String::new();
        br.read_line(&mut l).unwrap();
        hs.push_str(&l);
        if l == "\r\n" {
            break;
        }
    }
    assert!(hs.contains("101 Switching Protocols"));

    // Send masked client text frame: `{"op":"ping"}`
    let ping_json = br#"{"op":"ping"}"#;
    let mask = [0x12u8, 0x34, 0x56, 0x78];
    let mut client_frame = vec![0x81, 0x80 | (ping_json.len() as u8)];
    client_frame.extend_from_slice(&mask);
    for (i, b) in ping_json.iter().enumerate() {
        client_frame.push(b ^ mask[i & 3]);
    }
    br.get_mut().write_all(&client_frame).unwrap();
    br.get_mut().flush().unwrap();

    let mut saw_hello = false;
    let mut saw_pong = false;
    for _ in 0..8 {
        if let Ok(WsInbound::Text(msg)) = ws_read_message(&mut br) {
            if msg.contains(r#""method":"__hello""#) {
                saw_hello = true;
            }
            if msg.contains(r#""method":"__pong""#) {
                saw_pong = true;
            }
            if saw_hello && saw_pong {
                break;
            }
        }
    }
    assert!(saw_hello, "expected __hello on /api/bus");
    assert!(saw_pong, "expected __pong on /api/bus");

    gw.stop();
    mock_stop.store(true, Ordering::Release);
}
