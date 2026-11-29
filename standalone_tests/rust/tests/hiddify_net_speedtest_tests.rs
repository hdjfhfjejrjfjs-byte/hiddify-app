#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::speedtest::*;
use std::net::TcpListener;

#[test]
fn haversine_rate_formatting_welford_and_end_to_end_speedtest_match_go() {
    assert_eq!(format_speedtest_rate(0.0), "0.00Mbps");
    assert_eq!(format_speedtest_rate(-1.0), "N/A");
    assert_eq!(format_speedtest_rate(12_500_000.0), "100.00Mbps");
    assert_eq!(format_speedtest_rate(250_000_000.0), "2000.00Mbps");
    assert_eq!(format_speedtest_rate(123_123_123.123), "984.98Mbps");
    assert_eq!(format_speedtest_rate(1_231_231_231.123), "9.85Gbps");
    assert_eq!(format_speedtest_rate(123_123.123), "984.98Kbps");
    assert_eq!(format_speedtest_rate(123.1), "984.80bps");

    // Tokyo (35.6895, 139.6917) -> Seoul (37.5665, 126.9780) ~ 1150-1160 km
    let d_km = haversine_km(35.6895, 139.6917, 37.5665, 126.9780);
    assert!((1140.0..1170.0).contains(&d_km), "d_km={d_km}");

    // End-to-end loopback speedtest server (config XML + servers JSON + latency.txt + jpg + upload.php)
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    thread::spawn(move || {
        let jpg_body = vec![0x55u8; 64 * 1024];
        for stream in listener.incoming().flatten() {
            let jpg = jpg_body.clone();
            thread::spawn(move || {
                let mut s = stream;
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut req_line = String::new();
                if r.read_line(&mut req_line).unwrap_or(0) == 0 {
                    return;
                }
                let mut content_len = 0usize;
                loop {
                    let mut h = String::new();
                    if r.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                        break;
                    }
                    if let Some((k, v)) = h.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                }
                if content_len > 0 {
                    let _ = io::copy(&mut r.take(content_len as u64), &mut io::sink());
                }
                let path = req_line.split_whitespace().nth(1).unwrap_or("/");
                match path {
                    "/speedtest-config.php" => {
                        let xml = r#"<?xml version="1.0"?><settings><client ip="1.2.3.4" lat="35.6895" lon="139.6917" isp="TestISP"/></settings>"#;
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{xml}",
                            xml.len()
                        );
                        let _ = s.write_all(resp.as_bytes());
                    }
                    "/api/js/servers" => {
                        let json = format!(
                            r#"[{{"url":"http://{addr}/speedtest/upload.php","lat":"37.5665","lon":"126.9780","name":"Seoul","country":"KR","sponsor":"TestTel","id":"101","host":"{addr}"}}]"#
                        );
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{json}",
                            json.len()
                        );
                        let _ = s.write_all(resp.as_bytes());
                    }
                    "/speedtest/latency.txt" => {
                        let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\ntest=test\n");
                    }
                    "/speedtest/random1000x1000.jpg" => {
                        let hdr = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
                            jpg.len()
                        );
                        let _ = s.write_all(hdr.as_bytes());
                        let _ = s.write_all(&jpg);
                    }
                    "/speedtest/upload.php" => {
                        let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok");
                    }
                    _ => {
                        let _ = s.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
                    }
                }
            });
        }
    });

    let report = run_speedtest_with_roots(
        &SpeedtestOptions {
            proxy_addr: String::new(),
            target_distance_km: 1200.0,
            no_download: false,
            no_upload: false,
            no_ping: false,
            no_jitter: false,
            verbose: 0,
            endpoint_override: Some((
                format!("http://{addr}/speedtest-config.php"),
                format!("http://{addr}/api/js/servers"),
            )),
        },
        None,
        Duration::from_millis(250),
    );

    assert!(report.ok, "speedtest failed: {report:?}");
    assert_eq!(report.steps.len(), 3);
    assert_eq!(report.steps[0].name, "ping");
    assert!(report.steps[0].value.contains('±'));
    assert_eq!(report.steps[1].name, "download");
    assert_eq!(report.steps[2].name, "upload");
    assert!(report.download_bps_bytes.unwrap() > 0.0);
    assert!(report.upload_bps_bytes.unwrap() > 0.0);
}
