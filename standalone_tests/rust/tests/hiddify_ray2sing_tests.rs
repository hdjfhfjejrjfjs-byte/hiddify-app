#![allow(unused_imports)]

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_ray2sing::*;

    #[test]
    fn smoke_vless_link() {
        let link = "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls&sni=example.com&type=ws&path=%2Fws#MyNode";
        let val = ray2singbox_value(link, false).expect("should parse vless");
        let outs = val["outbounds"].as_array().unwrap();
        assert_eq!(outs.len(), 1);
        assert_eq!(outs[0]["type"], "vless");
        assert_eq!(outs[0]["tag"], "MyNode § 0");
        assert_eq!(outs[0]["server"], "example.com");
        assert_eq!(outs[0]["server_port"], 443);
        assert_eq!(outs[0]["transport"]["type"], "ws");
    }

    #[test]
    fn smoke_chain_link() {
        let link = "vless://11111111-1111-1111-1111-111111111111@exit.example.com:443?security=tls#Exit -> socks://entry.example.com:1080#Entry";
        let val = ray2singbox_value(link, false).expect("should parse chain");
        let outs = val["outbounds"].as_array().unwrap();
        assert_eq!(outs.len(), 2);
        assert_eq!(outs[0]["tag"], "Entry § 0");
        assert_eq!(outs[1]["tag"], "Exit § 1");
        assert_eq!(outs[1]["detour"], "Entry § 0");
    }

    #[test]
    fn smoke_subscription_info_skipped() {
        let link = "vless://11111111-1111-1111-1111-111111111111@1.1.1.1:443?sni=fake_ip_for_sub_link#Usage\nvless://22222222-2222-2222-2222-222222222222@real.example.com:443?security=tls#Real";
        let val = ray2singbox_value(link, false).expect("should parse");
        let outs = val["outbounds"].as_array().unwrap();
        assert_eq!(outs.len(), 1);
        assert_eq!(outs[0]["tag"], "Real § 0");
    }
}

