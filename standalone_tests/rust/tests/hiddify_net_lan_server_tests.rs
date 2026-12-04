#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::lan_server::*;

fn sample_text() -> PhoneImportPageText {
    PhoneImportPageText {
        lang: "en".to_string(),
        rtl: false,
        title: "Send <to> TV".to_string(),
        intro: "Four steps".to_string(),
        network: PhoneImportStepText {
            title: "Same Wi-Fi".to_string(),
            body: "Join it".to_string(),
        },
        copy: PhoneImportStepText {
            title: "Copy".to_string(),
            body: "Copy the link".to_string(),
        },
        paste: PhoneImportStepText {
            title: "Paste".to_string(),
            body: "Paste it".to_string(),
        },
        confirm: PhoneImportStepText {
            title: "Confirm".to_string(),
            body: "Press Import".to_string(),
        },
        label: "Link".to_string(),
        hint: "Paste".to_string(),
        send: "Send".to_string(),
        sent_title: "Sent to TV".to_string(),
        sent: "Press Import on the TV".to_string(),
        empty: "Paste a link first".to_string(),
        footer: "Local only".to_string(),
    }
}

fn raw_http(port: u16, raw_req: &str) -> (u16, String, Vec<u8>) {
    let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
    s.write_all(raw_req.as_bytes()).unwrap();
    s.flush().unwrap();
    let mut resp = Vec::new();
    s.read_to_end(&mut resp).unwrap();
    let split = resp
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .expect("header end");
    let head = String::from_utf8_lossy(&resp[..split]).into_owned();
    let code: u16 = head
        .lines()
        .next()
        .unwrap()
        .split_whitespace()
        .nth(1)
        .unwrap()
        .parse()
        .unwrap();
    (code, head, resp[split + 4..].to_vec())
}

#[test]
fn phone_import_and_lan_file_servers_enforce_all_security_rules() {
    let info = phone_import_server_start("127.0.0.1", sample_text()).unwrap();
    assert_eq!(info.token.len(), 6);
    let auth = format!("127.0.0.1:{}", info.port);

    // GET page at secret path -> 200 OK with escaped HTML and CSP
    let (code, head, body) = raw_http(
        info.port,
        &format!("GET /{} HTTP/1.1\r\nHost: {auth}\r\n\r\n", info.token),
    );
    assert_eq!(code, 200);
    assert!(head.to_ascii_lowercase().contains("content-security-policy:"));
    let html = String::from_utf8(body).unwrap();
    assert!(html.contains("Send &lt;to&gt; TV"));
    assert!(!html.contains("<script"));

    // POST chunked form -> 303 See Other + entry queued
    let chunk_payload = "link=+https%3A%2F%2Fexample.com%2Fsub+";
    let chunked_req = format!(
        "POST /{} HTTP/1.1\r\nHost: {auth}\r\nContent-Type: application/x-www-form-urlencoded\r\nTransfer-Encoding: chunked\r\n\r\n{:x}\r\n{chunk_payload}\r\n0\r\n\r\n",
        info.token,
        chunk_payload.len()
    );
    let (pcode, phead, _) = raw_http(info.port, &chunked_req);
    assert_eq!(pcode, 303);
    assert!(phead.contains(&format!("Location: /{}?sent", info.token)));
    let poll = phone_import_server_poll(info.handle).unwrap();
    assert_eq!(poll.entries.len(), 1);
    assert_eq!(poll.entries[0].text, "https://example.com/sub");
    assert!(phone_import_server_handled(info.handle));

    // 10 misses lock the server permanently (favicon.ico does not count)
    let _ = raw_http(
        info.port,
        &format!("GET /favicon.ico HTTP/1.1\r\nHost: {auth}\r\n\r\n"),
    );
    for i in 0..9 {
        let (c, _, _) = raw_http(
            info.port,
            &format!("GET /wrong{i} HTTP/1.1\r\nHost: {auth}\r\n\r\n"),
        );
        assert_eq!(c, 404);
    }
    assert!(!phone_import_server_is_locked(info.handle));
    // Wrong Host header counts as the 10th miss -> locks!
    let (c10, _, _) = raw_http(
        info.port,
        &format!("GET /{} HTTP/1.1\r\nHost: evil.example\r\n\r\n", info.token),
    );
    assert_eq!(c10, 404);
    assert!(phone_import_server_is_locked(info.handle));
    let (after_lock, _, _) = raw_http(
        info.port,
        &format!("GET /{} HTTP/1.1\r\nHost: {auth}\r\n\r\n", info.token),
    );
    assert_eq!(after_lock, 404);
    assert!(phone_import_server_close(info.handle));

    // LanFileServer test
    let dir = tempfile::tempdir().unwrap();
    let fpath = dir.path().join("diagnostics.zip");
    let expected: Vec<u8> = (0..100_000).map(|i| (i % 256) as u8).collect();
    std::fs::write(&fpath, &expected).unwrap();

    let finfo = lan_file_server_start("127.0.0.1", &fpath.to_string_lossy()).unwrap();
    let fauth = format!("127.0.0.1:{}", finfo.port);
    let (fc, fhead, fbody) = raw_http(
        finfo.port,
        &format!(
            "GET /{}/diagnostics.zip HTTP/1.1\r\nHost: {fauth}\r\n\r\n",
            finfo.token
        ),
    );
    assert_eq!(fc, 200);
    assert!(fhead.contains("Content-Disposition: attachment; filename=\"diagnostics.zip\""));
    assert_eq!(fbody, expected);
    let dl = lan_file_server_poll_downloads(finfo.handle).unwrap();
    assert_eq!(dl, vec!["127.0.0.1".to_string()]);
    assert!(lan_file_server_close(finfo.handle));

    // Phone-to-TV pairing client tests (`send_to_tv_test.dart` parity)
    assert!(parse_tv_import_code("http://192.168.1.20:41234/123456").is_some());
    assert!(parse_tv_import_code(" http://10.0.0.5:8080/000000\n").is_some());
    assert!(parse_tv_import_code("http://[fd00::1]:8080/123456").is_some());
    for bad in [
        "vless://uuid@1.2.3.4:443",
        "https://example.com/sub",
        "http://8.8.8.8:80/123456",
        "http://tv.local:8080/123456",
        "http://192.168.1.20/123456",
        "http://192.168.1.20:8080/12345",
        "http://192.168.1.20:8080/1234567",
        "http://192.168.1.20:8080/abcdef",
        "http://192.168.1.20:8080/123456?x=1",
        "http://u:p@192.168.1.20:8080/123456",
        "https://192.168.1.20:8080/123456",
    ] {
        assert!(parse_tv_import_code(bad).is_none(), "expected None for {bad}");
    }

    let tv = phone_import_server_start("127.0.0.1", sample_text()).unwrap();
    let link = "https://sub.example.com/abc?name=My Sub#Mine";
    assert_eq!(send_link_to_tv(&tv.url, link), SendToTvOutcome::Sent);
    let tv_poll = phone_import_server_poll(tv.handle).unwrap();
    assert_eq!(tv_poll.entries.len(), 1);
    assert_eq!(tv_poll.entries[0].text, link);
    assert_eq!(
        send_link_to_tv("https://example.com", "x"),
        SendToTvOutcome::NotTvCode
    );
    let stale_tok = if tv.token == "000000" { "111111" } else { "000000" };
    assert_eq!(
        send_link_to_tv(&format!("http://127.0.0.1:{}/{stale_tok}", tv.port), "x"),
        SendToTvOutcome::Expired
    );
    assert!(phone_import_server_close(tv.handle));

    // H8 regression: oversized unterminated request line (> 32 KiB without '\n') is rejected cleanly
    let flood_srv = phone_import_server_start("127.0.0.1", sample_text()).unwrap();
    let oversized_line = format!("GET /{}", "A".repeat(LAN_MAX_REQUEST_HEAD_BYTES + 4096));
    let mut s = TcpStream::connect(("127.0.0.1", flood_srv.port)).unwrap();
    let _ = s.write_all(oversized_line.as_bytes());
    let _ = s.flush();
    let mut resp = Vec::new();
    let _ = s.read_to_end(&mut resp);
    let head = String::from_utf8_lossy(&resp);
    assert!(head.starts_with("HTTP/1.1 400"), "unexpected response: {head}");
    assert!(phone_import_server_close(flood_srv.handle));
}
