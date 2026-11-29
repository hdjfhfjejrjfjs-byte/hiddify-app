#![allow(unused_imports)]

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_rust::*;
    use std::ffi::CString;

    #[test]
    fn ffi_roundtrip_and_memory_release() {
        assert_eq!(hiddify_rust_abi_version(), 10);

        let ip = CString::new("1.2.3.4").unwrap();
        let masked_ptr = unsafe { hiddify_net_obscure_ip(ip.as_ptr()) };
        assert!(!masked_ptr.is_null());
        let masked = unsafe { CStr::from_ptr(masked_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(masked_ptr) };
        assert_eq!(masked, "1.*.*.4");

        let domain = CString::new(".noon.com").unwrap();
        assert_eq!(unsafe { hiddify_net_is_domain_suffix(domain.as_ptr()) }, 1);

        let vless_ptr = hiddify_crypto_generate_vless_encryption_json();
        assert!(!vless_ptr.is_null());
        let vless_str = unsafe { CStr::from_ptr(vless_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(vless_ptr) };
        assert!(vless_str.contains("mlkem768x25519plus"));

        let src = CString::new("ipinfo").unwrap();
        let body = CString::new(r#"{"ip":"8.8.8.8","country":"US","org":"AS15169 Google LLC"}"#).unwrap();
        let ip_ptr = unsafe { hiddify_net_parse_ip_info_json(src.as_ptr(), body.as_ptr()) };
        assert!(!ip_ptr.is_null());
        let ip_str = unsafe { CStr::from_ptr(ip_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(ip_ptr) };
        assert!(ip_str.contains("AS15169") && ip_str.contains("Google LLC"));

        assert!(hiddify_net_process_cpu_time_us() >= 0);

        let bad_url_req = CString::new(r#"{"method":"","url":""}"#).unwrap();
        let ur_ptr = unsafe { hiddify_net_url_request_json(bad_url_req.as_ptr()) };
        assert!(!ur_ptr.is_null());
        let ur_str = unsafe { CStr::from_ptr(ur_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(ur_ptr) };
        assert!(ur_str.contains("empty method"));

        let bad_gw_req = CString::new(r#"{"connectOnly":true}"#).unwrap();
        let gw_ptr = unsafe { hiddify_net_grpcweb_start_json(bad_gw_req.as_ptr()) };
        assert!(!gw_ptr.is_null());
        let gw_str = unsafe { CStr::from_ptr(gw_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(gw_ptr) };
        assert!(gw_str.contains("--connect requires --grpc host:port"));

        // Phase 10 FFI roundtrips
        let lan_ptr = hiddify_net_get_lan_ip();
        assert!(!lan_ptr.is_null());
        let lan_str = unsafe { CStr::from_ptr(lan_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(lan_ptr) };
        assert!(lan_str.parse::<std::net::Ipv4Addr>().is_ok());

        let vless_link = CString::new(
            "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#Node",
        )
        .unwrap();
        let ray_ptr = unsafe { hiddify_ray2sing_convert_json(vless_link.as_ptr(), false) };
        assert!(!ray_ptr.is_null());
        let ray_str = unsafe { CStr::from_ptr(ray_ptr).to_str().unwrap().to_owned() };
        unsafe { hiddify_rust_free_string(ray_ptr) };
        assert!(ray_str.contains(r#""ok":true"#) && ray_str.contains("Node § 0"));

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

