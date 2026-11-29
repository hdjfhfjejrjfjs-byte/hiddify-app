#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::update_download::*;
use std::net::TcpListener;
use std::thread;

#[test]
fn streaming_update_download_verifies_sha256_follows_redirects_and_reuses_cache() {
    let payload = b"trusted update payload for streaming sha256 verification!";
    let digest_hex = hex_encode_lower(&Sha256::digest(payload));
    let expected_digest = format!("sha256:{}", digest_hex.to_ascii_uppercase());

    let dir = tempfile::tempdir().unwrap();
    let dest = dir.path().join("Hiddify-Update.apk");

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let payload_vec = payload.to_vec();

    thread::spawn(move || {
        // Request 1: 302 redirect -> /cdn/file.apk
        if let Ok((mut s1, _)) = listener.accept() {
            let mut r = BufReader::new(&mut s1);
            loop {
                let mut l = String::new();
                if r.read_line(&mut l).unwrap_or(0) == 0 || l == "\r\n" {
                    break;
                }
            }
            let resp = format!(
                "HTTP/1.1 302 Found\r\nLocation: http://{addr}/cdn/file.apk\r\nContent-Length: 0\r\n\r\n"
            );
            let _ = s1.write_all(resp.as_bytes());
        }
        // Request 2: serve payload
        if let Ok((mut s2, _)) = listener.accept() {
            let mut r = BufReader::new(&mut s2);
            loop {
                let mut l = String::new();
                if r.read_line(&mut l).unwrap_or(0) == 0 || l == "\r\n" {
                    break;
                }
            }
            let hdr = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
                payload_vec.len()
            );
            let _ = s2.write_all(hdr.as_bytes());
            let _ = s2.write_all(&payload_vec);
        }
        // Request 3: tampered payload
        if let Ok((mut s3, _)) = listener.accept() {
            let mut r = BufReader::new(&mut s3);
            loop {
                let mut l = String::new();
                if r.read_line(&mut l).unwrap_or(0) == 0 || l == "\r\n" {
                    break;
                }
            }
            let mut bad = payload_vec.clone();
            bad[0] ^= 0xff;
            let hdr = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n", bad.len());
            let _ = s3.write_all(hdr.as_bytes());
            let _ = s3.write_all(&bad);
        }
    });

    let task_id = hiddify_net::cancel::create_task();
    let res = download_and_verify_update(&UpdateDownloadRequest {
        url: format!("http://{addr}/release/latest"),
        destination_path: dest.to_string_lossy().into_owned(),
        expected_size: payload.len() as u64,
        expected_sha256: expected_digest.clone(),
        user_agent: "HiddifyUpdateTest/1.0".to_string(),
        proxy_port: 0,
        proxy_secret: String::new(),
        cancel_task_id: task_id,
        timeout_ms: 5_000,
    });
    assert_eq!(res.status, "ok", "{res:?}");
    assert_eq!(fs::read(&dest).unwrap(), payload);
    hiddify_net::cancel::remove_task(task_id);

    // Calling again with existing verified file hits cache ("reused") without hitting socket!
    let reused = download_and_verify_update(&UpdateDownloadRequest {
        url: format!("http://{addr}/unused"),
        destination_path: dest.to_string_lossy().into_owned(),
        expected_size: payload.len() as u64,
        expected_sha256: expected_digest.clone(),
        user_agent: String::new(),
        proxy_port: 0,
        proxy_secret: String::new(),
        cancel_task_id: 0,
        timeout_ms: 5_000,
    });
    assert_eq!(reused.status, "reused");

    // Tampered payload on new destination is rejected and cleaned up!
    let bad_dest = dir.path().join("Tampered.apk");
    let bad_res = download_and_verify_update(&UpdateDownloadRequest {
        url: format!("http://{addr}/cdn/tampered"),
        destination_path: bad_dest.to_string_lossy().into_owned(),
        expected_size: payload.len() as u64,
        expected_sha256: expected_digest,
        user_agent: String::new(),
        proxy_port: 0,
        proxy_secret: String::new(),
        cancel_task_id: 0,
        timeout_ms: 5_000,
    });
    assert_eq!(bad_res.status, "sha256_mismatch");
    assert!(!bad_dest.exists());
}
