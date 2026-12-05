#![allow(unused_imports)]

mod lib_tests {
    use hiddify_rust::*;
    use hiddify_standalone_tests::prelude::*;
    use std::ffi::CString;

    #[test]
    fn ffi_roundtrip_and_memory_release() {
        assert_eq!(hiddify_rust_abi_version(), 11);

        let ip = CString::new("1.2.3.4").unwrap();
        let masked_ptr = unsafe { hiddify_net_obscure_ip(ip.as_ptr()) };
        assert!(!masked_ptr.is_null());
        let masked = unsafe { CStr::from_ptr(masked_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(masked_ptr) };
        assert_eq!(masked, "1.*.*.4");

        let domain = CString::new(".noon.com").unwrap();
        assert_eq!(unsafe { hiddify_net_is_domain_suffix(domain.as_ptr()) }, 1);

        let sec_ptr = hiddify_crypto_generate_alphanumeric_secret(32);
        assert!(!sec_ptr.is_null());
        let sec_str = unsafe { CStr::from_ptr(sec_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(sec_ptr) };
        assert_eq!(sec_str.len(), 32);
        assert!(sec_str.bytes().all(|b| b.is_ascii_alphanumeric()));

        // CLI-extras direct Rust crate checks (pruned from default app C-ABI)
        let vless = hiddify_crypto::generate_vless_encryption_pair();
        assert!(vless.decryption.contains("mlkem768x25519plus"));
        assert!(
            hiddify_net::http_helpers::send_url_request(&Default::default())
                .unwrap_err()
                .contains("empty method")
        );
        let gw_err = hiddify_net::grpcweb::start_grpcweb_handle(&hiddify_net::grpcweb::GrpcWebOptions {
            connect_only: true,
            ..Default::default()
        })
        .unwrap_err();
        assert!(gw_err.contains("--connect requires --grpc host:port"));

        let src = CString::new("ipinfo").unwrap();
        let body =
            CString::new(r#"{"ip":"8.8.8.8","country":"US","org":"AS15169 Google LLC"}"#).unwrap();
        let ip_ptr = unsafe { hiddify_net_parse_ip_info_json(src.as_ptr(), body.as_ptr()) };
        assert!(!ip_ptr.is_null());
        let ip_str = unsafe { CStr::from_ptr(ip_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(ip_ptr) };
        assert!(ip_str.contains("AS15169") && ip_str.contains("Google LLC"));

        assert!(hiddify_net_process_cpu_time_us() >= 0);
        assert!(hiddify_profile_download_problem_of_status(403) >= 0);
        assert_eq!(hiddify_profile_download_problem_of_core(0, 200), -1);

        // Phase 10 FFI roundtrips
        let lan_ptr = hiddify_net_get_lan_ip();
        assert!(!lan_ptr.is_null());
        let lan_str = unsafe { CStr::from_ptr(lan_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(lan_ptr) };
        assert!(lan_str.parse::<std::net::Ipv4Addr>().is_ok());

        let converted = hiddify_ray2sing::ray2singbox(
            "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#Node",
            false,
        )
        .unwrap();
        assert!(converted.contains("Node § 0"));

        let parse_req = CString::new(
            r#"{"content":"vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#Parsed"}"#,
        )
        .unwrap();
        let p_ptr = unsafe { hiddify_config_parse_offline_json(parse_req.as_ptr()) };
        assert!(!p_ptr.is_null());
        let p_str = unsafe { CStr::from_ptr(p_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(p_ptr) };
        assert!(p_str.contains(r#""ok":true"#) && p_str.contains("Parsed § 0"));

        let curr_cfg = CString::new(
            r#"{"outbounds":[{"type":"vless","tag":"A § 1","server":"a.example","server_port":443}]}"#,
        )
        .unwrap();
        let prev_cfg = CString::new(
            r#"{"outbounds":[{"type":"vless","tag":"A § 0","server":"a.example","server_port":443}]}"#,
        )
        .unwrap();
        let st_ptr =
            unsafe { hiddify_config_stable_proxy_tags_json(curr_cfg.as_ptr(), prev_cfg.as_ptr()) };
        assert!(!st_ptr.is_null());
        let st_str = unsafe { CStr::from_ptr(st_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(st_ptr) };
        assert!(st_str.contains(r#""renamedCount":1"#) && st_str.contains("A § 0"));
    }
}
