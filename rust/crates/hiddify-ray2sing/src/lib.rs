//! Unified `hiddify-ray2sing` facade delegating directly to `hiddify-config-conv::ray2sing`
//! as the single source of truth across both Rust workspaces.

use serde_json::Value;

pub use hiddify_config_conv::move_legacy_wireguard_outbounds;

pub fn move_amnezia_wireguard_fields(mut endpoints: Vec<Value>) -> Vec<Value> {
    hiddify_config_conv::move_amnezia_wireguard_fields(&mut endpoints);
    endpoints
}

pub fn ray2singbox(configs: &str, use_xray_when_possible: bool) -> Result<String, String> {
    let val = ray2singbox_value(configs, use_xray_when_possible)?;
    serde_json::to_string(&val).map_err(|e| format!("json marshal error: {e}"))
}

pub fn ray2singbox_value(configs: &str, use_xray_when_possible: bool) -> Result<Value, String> {
    let raw = hiddify_config_conv::ray_to_singbox_json(configs, use_xray_when_possible)?;
    serde_json::from_str(&raw).map_err(|e| format!("json unmarshal error: {e}"))
}

#[cfg(test)]
mod parity_tests {
    use super::*;

    #[test]
    fn test_shadowquic_gooserelay_and_snell_v5_parity() {
        let sq = "sq://user:p%40ss@203.0.113.10:8443?sni=www.example.com&zero_rtt=true&alpn=h3,h2#my%20server";
        let v = ray2singbox_value(sq, false).expect("sq link");
        let ob = &v["outbounds"][0];
        assert_eq!(ob["type"], "shadowquic");
        assert!(ob["tag"].as_str().unwrap().starts_with("my server"));
        assert_eq!(ob["server"], "203.0.113.10");
        assert_eq!(ob["server_port"], 8443);
        assert_eq!(ob["username"], "user");
        assert_eq!(ob["password"], "p@ss");
        assert_eq!(ob["server_name"], "www.example.com");
        assert_eq!(ob["udp_over_stream"], true);
        assert_eq!(ob["zero_rtt_handshake"], true);
        assert_eq!(ob["alpn"], serde_json::json!(["h3", "h2"]));

        let snell_v5 = "snell://psk1@203.0.113.10:8443?version=5&obfs=tls&obfs-host=example.com#s5";
        let sv = ray2singbox_value(snell_v5, false).expect("snell v5 link");
        let sob = &sv["outbounds"][0];
        assert_eq!(sob["type"], "snell");
        assert_eq!(sob["version"], 4);

        let key = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
        let goose1 = format!(
            "gooserelay://{key}@216.239.38.120:443?script=AKfyc1,AKfyc2&sni=www.google.com,mail.google.com#my%20goose"
        );
        let gv1 = ray2singbox_value(&goose1, false).expect("gooserelay full link");
        let gob1 = &gv1["outbounds"][0];
        assert_eq!(gob1["type"], "gooserelay");
        assert_eq!(gob1["tunnel_key"], key);
    }
}
