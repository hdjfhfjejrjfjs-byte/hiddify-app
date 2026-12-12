#![allow(unused_imports)]

mod duplicate_names_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::duplicate_names::*;
    use serde_json::json;

    #[test]
    fn duplicate_detour_and_group_members() {
        let mut endpoints: Vec<Value> = vec![];
        let mut outbounds: Vec<Value> = vec![
            json!({"type": "vless", "tag": "X"}),
            json!({"type": "vless", "tag": "X", "detour": "X"}),
            json!({"type": "selector", "tag": "G", "outbounds": ["X"]}),
            json!({"type": "selector", "tag": "G", "outbounds": ["X"]}),
        ];
        number_singbox_duplicates(&mut endpoints, &mut outbounds);
        assert_eq!(outbounds[0]["tag"], "X");
        assert_eq!(outbounds[1]["tag"], "X § 2");
        assert_eq!(outbounds[1]["detour"], "X");
        assert_eq!(outbounds[2]["tag"], "G");
        assert_eq!(outbounds[2]["outbounds"][0], "X");
        assert_eq!(outbounds[3]["tag"], "G § 2");
        assert_eq!(outbounds[3]["outbounds"][0], "X § 2");
    }
}

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::*;
    use serde_json::json;

    #[test]
    fn count_proxies_and_country_flags() {
        let cfg = json!({
            "outbounds": [
                {"type": "vless", "tag": "🇩🇪 a § 0"},
                {"type": "trojan", "tag": "b § 1"},
                {"type": "direct", "tag": "own direct"},
                {"type": "socks", "tag": "hidden §hide§"},
                {"type": "selector", "tag": "group"},
                {"type": "urltest", "tag": "auto"},
                {"type": "direct", "tag": "direct"},
                {"type": "block", "tag": "block"},
                {"type": "dns", "tag": "dns-out"}
            ],
            "endpoints": [
                {"type": "wireguard", "tag": "wg § 2"}
            ]
        })
        .to_string();

        assert_eq!(count_proxies(&cfg), 4);
        assert_eq!(country_of("🇩🇪 a § 0").as_deref(), Some("DE"));
        assert_eq!(flag_of("DE"), "🇩🇪");
    }

    #[test]
    fn single_proxy_config_preserves_detour_and_strips_hidden() {
        let generated = json!({
            "outbounds": [
                {"type": "selector", "tag": "select", "outbounds": ["a § 0", "b § 1"]},
                {"type": "vless", "tag": "a § 0", "server": "1.2.3.4", "detour": "direct-fragment §hide§", "domain_resolver": "dns-direct"},
                {"type": "trojan", "tag": "b § 1", "server": "5.6.7.8", "detour": "a § 0"},
                {"type": "direct", "tag": "direct-fragment §hide§"}
            ],
            "endpoints": [
                {"type": "wireguard", "tag": "wg § 2", "detour": "a § 0"}
            ]
        })
        .to_string();

        let a_only: Value = serde_json::from_str(
            &single_proxy_config("a § 0", "", 0, None, Some(&generated)).unwrap(),
        )
        .unwrap();
        assert_eq!(
            a_only,
            json!({"outbounds": [{"type": "vless", "tag": "a", "server": "1.2.3.4"}]})
        );

        let wg_chain: Value = serde_json::from_str(
            &single_proxy_config("wg § 2", "", 0, None, Some(&generated)).unwrap(),
        )
        .unwrap();
        assert_eq!(
            wg_chain["endpoints"][0],
            json!({"type": "wireguard", "tag": "wg", "detour": "a § 0"})
        );
        assert_eq!(wg_chain["outbounds"][0]["tag"], "a § 0");
    }

    #[test]
    fn profile_override_matches_dart_rules() {
        let mut headers = Map::new();
        headers.insert("extra-security".to_string(), json!("warp"));
        headers.insert("fragment".to_string(), json!("tlshello,2-4,10-20"));
        headers.insert("keep-top".to_string(), json!("10"));
        headers.insert("keep-top-countries".to_string(), json!("DE"));

        let out: Value =
            serde_json::from_str(&profile_override(Some(&headers), None)).expect("override json");
        assert_eq!(out["chain-status"], "extra_security");
        assert_eq!(out["extra-security"]["mode"], "warp_auto");
        assert_eq!(out["tls-tricks"]["fragment-size"], "2-4");
        assert_eq!(out["tls-tricks"]["fragment-sleep"], "10-20");
        assert_eq!(out["keep-top"], 10);
        assert_eq!(out["keep-top-quick"], true);
        assert!(out.get("keep-top-countries").is_none());
    }

    #[test]
    fn extra_security_dns_guard_and_builtin_rules() {
        let own: Map<String, Value> = serde_json::from_value(json!({
            "remote-dns-address": "udp://9.9.9.9",
            "direct-dns-address": "udp://1.1.1.1",
            "chain-status": "off"
        }))
        .unwrap();
        let ov = json!({
            "remote-dns-address": "https://dns.provider/dns-query",
            "chain-status": "extra_security"
        })
        .to_string();
        let merged = merge_options_with_profile_override(&own, Some(&ov)).unwrap();
        assert_eq!(merged["remote-dns-address"], "udp://9.9.9.9");
        assert_eq!(merged["chain-status"], "extra_security");

        let rules_ir: Value = serde_json::from_str(
            &route_rules::with_builtins_pb_json("", "ir", "ios").unwrap(),
        )
        .unwrap();
        assert_eq!(rules_ir["1"].as_array().unwrap().len(), 5);

        let rules_other: Value = serde_json::from_str(
            &route_rules::with_builtins_pb_json("", "other", "ios").unwrap(),
        )
        .unwrap();
        assert_eq!(rules_other["1"].as_array().unwrap().len(), 4);
    }
}

mod offline_parser_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::offline_parser::*;

    #[test]
    fn strips_jsonc_comments_without_corrupting_urls() {
        let input = r#"{
            // line comment
            "url": "https://example.com//path/*not a comment*/",
            /* block
               comment */
            "outbounds": [
                {"type": "vless", "tag": "test", "server": "1.2.3.4", "server_port": 443, "uuid": "11111111-1111-1111-1111-111111111111"}
            ]
        }"#;
        let stripped = strip_json_comments(input);
        let parsed: Value = serde_json::from_str(&stripped).expect("valid json");
        assert_eq!(parsed["url"], "https://example.com//path/*not a comment*/");
    }

    #[test]
    fn parses_clash_yaml_with_wireguard_amnezia_fields() {
        let yaml = r#"
proxies:
  - name: wg-node
    type: wireguard
    server: 1.2.3.4
    port: 51820
    ip: 10.0.0.2
    private-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    public-key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
    allowed-ips:
      - 0.0.0.0/0
    persistent-keepalive: 25
    amnezia-wg-option:
      jc: 4
      jmin: 40
      jmax: 70
"#;
        let out = parse_config_offline(&ParseOfflineRequest {
            content: yaml.to_string(),
            full_config: false,
            use_xray_when_possible: false,
        })
        .expect("should parse clash yaml");
        let ep = &out["endpoints"][0];
        assert_eq!(ep["type"], "awg");
        assert_eq!(ep["tag"], "wg-node");
        assert_eq!(ep["awg"]["jc"], 4);
        assert_eq!(ep["peers"][0]["persistent_keepalive_interval"], 25);
        assert_eq!(ep["peers"][0]["allowed_ips"], serde_json::json!(["0.0.0.0/0"]));
    }

    #[test]
    fn parses_xray_json_vless_config() {
        let xray = r#"{
            "outbounds": [
                {
                    "tag": "xray-node",
                    "protocol": "vless",
                    "settings": {
                        "vnext": [{
                            "address": "example.com",
                            "port": 443,
                            "users": [{"id": "11111111-1111-1111-1111-111111111111", "encryption": "none"}]
                        }]
                    },
                    "streamSettings": {
                        "network": "ws",
                        "security": "tls",
                        "tlsSettings": {"serverName": "cdn.example.com"},
                        "wsSettings": {"path": "/ws", "headers": {"Host": "cdn.example.com"}}
                    }
                }
            ]
        }"#;
        let out = parse_config_offline(&ParseOfflineRequest {
            content: xray.to_string(),
            full_config: false,
            use_xray_when_possible: false,
        })
        .expect("should parse xray json");
        let o = &out["outbounds"][0];
        assert_eq!(o["type"], "vless");
        assert_eq!(o["tag"], "xray-node § 0");
        assert_eq!(o["server"], "example.com");
        assert_eq!(o["transport"]["type"], "ws");
    }

    #[test]
    fn preserves_field_encrypted_header_and_supports_new_singbox_protocols() {
        let encrypted_cfg = r#"{
            "_hiddify_enc_header": {"v": 1, "alg": "x25519"},
            "outbounds": [
                {"type": "shadowquic", "tag": "SQ-1", "server": "203.0.113.10", "server_port": 443},
                {"type": "gooserelay", "tag": "GR-1", "tunnel_key": "0011"},
                {"type": "balancer", "tag": "balance", "outbounds": ["SQ-1", "GR-1"]}
            ]
        }"#;
        let out = parse_config_offline(&ParseOfflineRequest {
            content: encrypted_cfg.to_string(),
            full_config: false,
            use_xray_when_possible: false,
        })
        .expect("should parse encrypted + new protocol singbox config");
        assert_eq!(out["_hiddify_enc_header"]["v"], 1);
        assert_eq!(out["outbounds"].as_array().unwrap().len(), 3);

        let serialized = serde_json::to_string(&out).unwrap();
        assert_eq!(hiddify_config::count_proxies(&serialized), 2);
        let editable = hiddify_config::editable_config(&serialized);
        assert!(editable.is_json);
        let ed_val: Value = serde_json::from_str(&editable.text).unwrap();
        assert_eq!(ed_val["outbounds"].as_array().unwrap().len(), 2);
    }
}

mod sanitize_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::sanitize::*;

    #[test]
    fn sanitize_config_json_matches_go_rules() {
        let raw = r#"{"outbounds":[{"type":"vless","tag":"p","server":"my.server.example","server_port":443,"listen":"127.0.0.1","listen_port":1080,"uuid":"0a1b2c3d-1111-2222-3333-444455556666","tls":{"server_name":"sni.example","utls":{"enabled":true}},"transport":{"path":"/secret"}}]}"#;
        let out = sanitize_config_json(raw).expect("valid json");
        assert!(!out.contains("my.server.example"));
        assert!(!out.contains("0a1b2c3d"));
        assert!(!out.contains("/secret"));
        assert!(out.contains(r#""type": "vless""#));
        assert!(out.contains(r#""server": "<redacted>""#));
        assert!(out.contains(r#""server_port": 443"#));
        assert!(out.contains(r#""listen": "127.0.0.1""#));
        assert!(out.contains(r#""listen_port": 1080"#));
        assert!(out.contains(r#""uuid": "<redacted>""#));
        assert!(out.contains(r#""path": "<redacted>""#));
        assert!(!out.contains(r"\u003c"));

        assert!(sanitize_config_json("{not valid json").is_none());
    }
}

mod stable_tags_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::stable_tags::*;
    use serde_json::json;

    #[test]
    fn keeps_tags_when_reordered_and_assigns_free_number_for_new() {
        let prev = json!({
            "outbounds": [
                {"type": "vless", "tag": "A § 0", "server": "a.example", "server_port": 443},
                {"type": "vless", "tag": "B § 1", "server": "b.example", "server_port": 443}
            ]
        });
        let prev_items = proxy_items(prev.as_object().unwrap());

        let next = json!({
            "outbounds": [
                {"type": "vless", "tag": "New § 0", "server": "new.example", "server_port": 443},
                {"type": "vless", "tag": "A § 1", "server": "a.example", "server_port": 443},
                {"type": "vless", "tag": "B § 2", "server": "b.example", "server_port": 443},
                {"type": "selector", "tag": "select", "outbounds": ["New § 0", "A § 1", "B § 2"]}
            ]
        });

        let res = stable_proxy_tags(next, &prev_items).unwrap();
        let outs = res.config["outbounds"].as_array().unwrap();
        // A keeps "A § 0", B keeps "B § 1", New (whose tag wasn't taken since "New § 0" != "A § 0") keeps "New § 0"
        assert_eq!(outs[0]["tag"], "New § 0");
        assert_eq!(outs[1]["tag"], "A § 0");
        assert_eq!(outs[2]["tag"], "B § 1");
        assert_eq!(outs[3]["outbounds"], json!(["New § 0", "A § 0", "B § 1"]));
    }
}

mod vpn_snapshot_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_config::vpn_snapshot::*;

    #[test]
    fn rewrites_cert_local_ruleset_and_geo_paths_and_enforces_32mb_cap() {
        let dir = tempfile::tempdir().unwrap();
        let certs_dir = dir.path().join("certs");
        fs::create_dir_all(&certs_dir).unwrap();

        let cert_rel = "certs/my cert (1).pem";
        fs::write(dir.path().join(cert_rel), b"CERTDATA").unwrap();

        let key_abs = dir.path().join("client.key");
        fs::write(&key_abs, b"KEYDATA").unwrap();

        let ruleset_rel = "rules.srs";
        fs::write(dir.path().join(ruleset_rel), b"SRSDATA").unwrap();

        let geoip_rel = "geoip.db";
        fs::write(dir.path().join(geoip_rel), b"GEODATA").unwrap();

        let cfg_path = dir.path().join("profile.json");
        let raw_cfg = serde_json::json!({
            "outbounds": [{
                "type": "trojan",
                "tls": {
                    "certificate_path": cert_rel,
                    "client_key_path": key_abs.to_string_lossy(),
                    "path": "should-not-be-touched"
                }
            }],
            "route": {
                "geoip": { "path": geoip_rel },
                "rule_set": [
                    { "type": "local", "tag": "ads", "path": ruleset_rel },
                    { "type": "remote", "tag": "remote-ads", "path": "keep/me.srs" }
                ]
            }
        });
        fs::write(&cfg_path, serde_json::to_string(&raw_cfg).unwrap()).unwrap();

        let snap = snapshot_vpn_configuration(&cfg_path, dir.path()).unwrap();
        assert_eq!(snap.resources.len(), 4);
        assert_eq!(
            snap.resources.get("0-my_cert__1_.pem").map(Vec::as_slice),
            Some(&b"CERTDATA"[..])
        );
        assert_eq!(
            snap.resources.get("1-client.key").map(Vec::as_slice),
            Some(&b"KEYDATA"[..])
        );
        assert_eq!(
            snap.resources.get("2-geoip.db").map(Vec::as_slice),
            Some(&b"GEODATA"[..])
        );
        assert_eq!(
            snap.resources.get("3-rules.srs").map(Vec::as_slice),
            Some(&b"SRSDATA"[..])
        );

        let parsed: Value = serde_json::from_str(&snap.config_json).unwrap();
        assert_eq!(
            parsed["outbounds"][0]["tls"]["certificate_path"],
            "resources/0-my_cert__1_.pem"
        );
        assert_eq!(
            parsed["outbounds"][0]["tls"]["client_key_path"],
            "resources/1-client.key"
        );
        assert_eq!(parsed["outbounds"][0]["tls"]["path"], "should-not-be-touched");
        assert_eq!(parsed["route"]["geoip"]["path"], "resources/2-geoip.db");
        assert_eq!(
            parsed["route"]["rule_set"][0]["path"],
            "resources/3-rules.srs"
        );
        assert_eq!(parsed["route"]["rule_set"][1]["path"], "keep/me.srs");

        // Exceeding 32 MiB triggers LimitExceeded
        let big_file = dir.path().join("huge.srs");
        fs::write(&big_file, vec![0u8; MAX_VPN_SNAPSHOT_BYTES + 1]).unwrap();
        let big_cfg = serde_json::json!({
            "route": { "rule_set": [{ "type": "local", "path": "huge.srs" }] }
        });
        let err =
            snapshot_vpn_configuration_str(&big_cfg.to_string(), dir.path()).unwrap_err();
        assert_eq!(err, VpnSnapshotError::LimitExceeded);
        assert_eq!(err.message(), ERR_VPN_SNAPSHOT_LIMIT_EXCEEDED);
    }
}

