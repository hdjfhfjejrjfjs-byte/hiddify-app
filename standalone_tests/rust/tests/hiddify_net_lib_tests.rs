#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::*;

#[test]
fn domain_suffix_matches_dart_tests() {
    for valid in [
        ".com",
        ".ir",
        "ir",
        "noon.com",
        ".noon.com",
        "mtalk.google.com",
        "xn--mgba3a4f16a.ir",
    ] {
        assert!(is_domain_suffix(valid), "expected valid: {valid}");
    }
    for invalid in [
        "",
        ".",
        "..com",
        "noon..com",
        "noon.com.",
        ".c",
        "noon com",
        "http://noon.com",
        "*.noon.com",
    ] {
        assert!(!is_domain_suffix(invalid), "expected invalid: {invalid}");
    }
}

#[test]
fn ip_cidr_and_obscure_ip() {
    assert!(is_ip_cidr("192.168.1.1/24"));
    assert!(is_ip_cidr("01.2.3.4/32"));
    assert!(is_ip_cidr("2001:db8::1/128"));
    assert!(!is_ip_cidr("192.168.1.1/33"));
    assert!(!is_ip_cidr("2001:db8::1/129"));
    assert!(!is_ip_cidr("192.168.1.1/01"));

    assert_eq!(obscure_ip("1.1.1.1"), "1.*.*.1");
    assert_eq!(
        obscure_ip("FEDC:BA98:7654:3210:FEDC:BA98:7654:3210"),
        "FEDC:****:****:****:****:****:****:****"
    );
    assert_eq!(obscure_ip("::1"), "::*");
    assert_eq!(obscure_ip("invalid"), "*.*.*.*");
}

#[test]
fn process_and_port_validators() {
    assert!(is_port("443"));
    assert!(is_port("65535"));
    assert!(!is_port("0"));
    assert!(!is_port("65536"));

    assert!(is_port_or_port_range("80:443"));
    assert!(is_port_or_port_range("65000"));
    assert!(!is_port_or_port_range("65001"));

    assert!(is_windows_process_path(r"C:\Program Files\App\app.exe"));
    assert!(!is_windows_process_path(r"C:\\Program Files\app.exe"));
    assert!(!is_windows_process_path(r"C:\Program Files\app .exe"));
    assert!(is_linux_process_path("/usr/bin/curl"));
    assert!(!is_linux_process_path("/usr//bin/curl"));
    assert!(!is_linux_process_path("/"));
}

#[test]
fn tag_and_scanner_endpoint_helpers() {
    assert_eq!(sanitize_tag("Germany § 2"), "Germany");
    assert_eq!(
        split_scanner_endpoint("WARP · 🔍 [2606:4700::1]:443 ⏳ Connecting"),
        Some(ScannerEndpointParts {
            before: "WARP".to_string(),
            endpoint: "[2606:4700::1]:443".to_string(),
            after: " ⏳ Connecting".to_string(),
        })
    );
}

#[test]
fn lan_security_and_form_parsing() {
    for local in [
        "10.1.2.3",
        "172.16.0.1",
        "172.31.255.1",
        "192.168.1.20",
        "169.254.1.1",
        "127.0.0.1",
        "fe80::1",
        "fd12:3456::1",
        "::ffff:192.168.1.20",
    ] {
        assert!(is_local_network_ip(local), "expected local: {local}");
    }
    for public in [
        "8.8.8.8",
        "172.32.0.1",
        "100.64.0.1",
        "2001:4860::8888",
        "::ffff:8.8.8.8",
    ] {
        assert!(!is_local_network_ip(public), "expected non-local: {public}");
    }

    assert!(is_allowed_host_header(Some("127.0.0.1:8080"), "127.0.0.1:8080"));
    assert!(!is_allowed_host_header(Some("evil.example"), "127.0.0.1:8080"));

    assert_eq!(
        parse_phone_import_form(b"link=+https%3A%2F%2Fexample.com%2Fsub%3Fa%3D1%26b%3D2+", 65536),
        PhoneImportFormResult::Ok("https://example.com/sub?a=1&b=2".to_string())
    );
    assert_eq!(
        parse_phone_import_form(b"link=+++", 65536),
        PhoneImportFormResult::Empty
    );
    assert_eq!(
        parse_phone_import_form(b"link=abcdef", 3),
        PhoneImportFormResult::TooLarge
    );
    assert_eq!(
        parse_phone_import_form(b"link=%zz", 65536),
        PhoneImportFormResult::BadRequest
    );
}
