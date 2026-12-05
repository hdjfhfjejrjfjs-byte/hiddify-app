#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::ip_info::*;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::thread;

#[test]
fn parses_all_five_ip_info_schemas_and_flexible_fallback() {
    let ipapi = parse_ip_info_str(
        "ipapi",
        r#"{"ip":"1.2.3.4","city":"Paris","region":"Ile-de-France","country_code":"fr","timezone":"Europe/Paris","asn":1234,"org":"cloudflare"}"#,
    )
    .unwrap();
    assert_eq!(ipapi.country_code, "FR");
    assert_eq!(ipapi.asn.as_deref(), Some("AS1234"));
    assert_eq!(ipapi.city.as_deref(), Some("Paris"));

    let ipwhois = parse_ip_info_str(
        "ipwhois",
        r#"{"success":true,"ip":"1.1.1.1","country_code":"AU","region":"Queensland","city":"South Brisbane","connection":{"asn":13335,"org":"Cloudflare, Inc."},"timezone":{"id":"Australia/Brisbane"}}"#,
    )
    .unwrap();
    assert_eq!(ipwhois.asn.as_deref(), Some("AS13335"));
    assert_eq!(ipwhois.org.as_deref(), Some("Cloudflare, Inc."));
    assert_eq!(ipwhois.timezone.as_deref(), Some("Australia/Brisbane"));

    assert!(parse_ip_info_str("ipwhois", r#"{"success":false,"message":"rate limit"}"#).is_err());

    let ipinfo = parse_ip_info_str(
        "ipinfo",
        r#"{"ip":"8.8.8.8","country":"US","loc":"37.3861,-122.0839","timezone":"America/Los_Angeles","org":"AS15169 Google LLC"}"#,
    )
    .unwrap();
    assert_eq!(ipinfo.asn.as_deref(), Some("AS15169"));
    assert_eq!(ipinfo.org.as_deref(), Some("Google LLC"));
    assert_eq!(ipinfo.latitude, Some(37.3861));
    assert_eq!(ipinfo.longitude, Some(-122.0839));

    let ipsb = parse_ip_info_str(
        "ipsb",
        r#"{"ip":"5.6.7.8","country_code":"JP","latitude":35.6895,"longitude":139.6917,"asn":2516,"asn_organization":"KDDI"}"#,
    )
    .unwrap();
    assert_eq!(ipsb.asn.as_deref(), Some("AS2516"));
    assert_eq!(ipsb.org.as_deref(), Some("KDDI"));
    assert_eq!(ipsb.latitude, Some(35.6895));
    assert_eq!(ipsb.longitude, Some(139.6917));

    let ifconfig = parse_ip_info_str(
        "flexible",
        r#"{"ip":"9.9.9.9","country_iso":"DE","time_zone":"Europe/Berlin","asn":"AS42","asn_org":"Test Org"}"#,
    )
    .unwrap();
    assert_eq!(ifconfig.country_code, "DE");
    assert_eq!(ifconfig.timezone.as_deref(), Some("Europe/Berlin"));
    assert_eq!(ifconfig.org.as_deref(), Some("Test Org"));
}

#[test]
fn lookup_falls_back_from_failing_first_source_to_working_second_source() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let server = thread::spawn(move || {
        for _ in 0..2 {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let n = stream.read(&mut buf).unwrap_or(0);
            let req = String::from_utf8_lossy(&buf[..n]);
            if req.starts_with("GET /bad ") {
                let body = r#"{"success":false,"message":"blocked"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(resp.as_bytes());
            } else {
                let body = r#"{"ip":"9.9.9.9","country_iso":"DE","time_zone":"Europe/Berlin","asn":"AS42","asn_org":"Quad9"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(resp.as_bytes());
            }
        }
    });

    let outcome = lookup_ip_info(&IpInfoLookupRequest {
        custom_url: Some(format!("http://{addr}/bad")),
        sources: Some(vec![IpInfoSourceSpec {
            url: format!("http://{addr}/good"),
            format: "ifconfig".to_string(),
        }]),
        user_agent: "HiddifyTest/1.0".to_string(),
        proxy_port: 0,
        proxy_secret: String::new(),
        proxy_only: false,
        timeout_ms: 5_000,
        cancel_task_id: 0,
    });
    server.join().unwrap();

    assert!(outcome.ok);
    let info = outcome.info.unwrap();
    assert_eq!(info.ip, "9.9.9.9");
    assert_eq!(info.country_code, "DE");
    assert_eq!(info.asn.as_deref(), Some("AS42"));
    assert_eq!(info.org.as_deref(), Some("Quad9"));
}
