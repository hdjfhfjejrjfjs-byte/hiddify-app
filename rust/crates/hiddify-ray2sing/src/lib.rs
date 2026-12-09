//! Pure-Rust port of `github.com/hiddify/ray2sing`.
//!
//! Converts 30+ proxy share-link schemes (VLESS, VMess, Trojan, Shadowsocks, Hysteria/2, TUIC,
//! AnyTLS, Naive, Snell, Mieru, SSH, SOCKS, HTTP/S, Direct, Psiphon, Tor, BeePass, WireGuard,
//! AmneziaWG, WARP, MASQUE, Aether, OpenVPN, DNSTT, MasterDNS, SOAR, SlipNet, DNST, Xray links)
//! into sing-box JSON (`outbounds` / `endpoints` / `experimental.monitoring.ipv6_declared`).

pub mod common;
pub mod dns_tunnels;
pub mod finalmask;
pub mod openvpn;
pub mod protocols;
pub mod spliter;
pub mod util;
pub mod warp_masque;
pub mod wireguard;
pub mod xray;

use std::collections::BTreeMap;

use serde_json::{Map, Value};

pub use wireguard::{move_amnezia_wireguard_fields, move_legacy_wireguard_outbounds};

struct OutEnd {
    outbound: Option<Value>,
    endpoint: Option<Value>,
}

/// Expands links that stand for a chain of outbounds into the `" -> "` chain form.
pub fn expand_links(config: &str) -> String {
    let s1 = warp_masque::expand_aether_link(config);
    let s2 = warp_masque::expand_inner_links(&s1);
    let s3 = dns_tunnels::expand_slipnet_link(&s2);
    dns_tunnels::expand_dnst_link(&s3)
}

/// Reports Hiddify panel entries that only show the subscription's usage and expiry in their name
/// (`sni=fake_ip_for_sub_link`); they are not servers.
pub fn is_subscription_info_entry(config: &str) -> bool {
    let Ok(u) = util::GoUrl::parse(config) else {
        return false;
    };
    u.query_get("sni") == "fake_ip_for_sub_link"
}

fn process_single_config(config: &str, _use_xray_when_possible: bool) -> Result<OutEnd, String> {
    let mut outend = OutEnd {
        outbound: None,
        endpoint: None,
    };

    if config.starts_with("masque://") {
        let (out, ep) = warp_masque::masque_link_singbox(config)?;
        outend.outbound = out;
        outend.endpoint = ep;
    } else {
        if let Some(out) = parse_outbound_link(config)? {
            outend.outbound = Some(out);
        }
        if let Some(ep) = parse_endpoint_link(config)? {
            outend.endpoint = Some(ep);
        }
    }

    if outend.endpoint.is_none() && outend.outbound.is_none() {
        return Err("Not supported config type".to_string());
    }

    if let Some(Value::Object(obj)) = outend.outbound.as_mut() {
        finalmask::apply_final_mask(config, obj)?;
        ensure_nonempty_tag(obj);
    }
    if let Some(Value::Object(obj)) = outend.endpoint.as_mut() {
        finalmask::apply_final_mask(config, obj)?;
        ensure_nonempty_tag(obj);
    }

    Ok(outend)
}

fn ensure_nonempty_tag(obj: &mut Map<String, Value>) {
    let is_empty = obj
        .get("tag")
        .and_then(|v| v.as_str())
        .map(|s| s.is_empty())
        .unwrap_or(true);
    if is_empty {
        if let Some(ty) = obj.get("type").and_then(|v| v.as_str()).map(|s| s.to_string()) {
            obj.insert("tag".into(), Value::String(ty));
        }
    }
}

fn parse_outbound_link(config: &str) -> Result<Option<Value>, String> {
    let res = if config.starts_with("vmess://") || config.starts_with("svmess://") {
        Some(protocols::vmess_singbox(config)?)
    } else if config.starts_with("vless://") || config.starts_with("svless://") {
        Some(protocols::vless_singbox(config)?)
    } else if config.starts_with("trojan://") || config.starts_with("strojan://") {
        Some(protocols::trojan_singbox(config)?)
    } else if config.starts_with("ss://") {
        Some(protocols::shadowsocks_singbox(config)?)
    } else if config.starts_with("tuic://") {
        Some(protocols::tuic_singbox(config)?)
    } else if config.starts_with("juicity://") {
        Some(protocols::juicity_singbox(config)?)
    } else if config.starts_with("gooserelay://") {
        Some(protocols::gooserelay_singbox(config)?)
    } else if config.starts_with("sq://") || config.starts_with("shadowquic://") {
        Some(protocols::shadowquic_singbox(config)?)
    } else if config.starts_with("hysteria://") {
        Some(protocols::hysteria_singbox(config)?)
    } else if config.starts_with("hysteria2://") || config.starts_with("hy2://") {
        Some(protocols::hysteria2_singbox(config)?)
    } else if config.starts_with("ssh://") {
        Some(protocols::ssh_singbox(config)?)
    } else if config.starts_with("naive://")
        || config.starts_with("naive+https://")
        || config.starts_with("naive+quic://")
    {
        Some(protocols::naive_singbox(config)?)
    } else if config.starts_with("anytls://") {
        Some(protocols::anytls_singbox(config)?)
    } else if config.starts_with("snell://") {
        Some(protocols::snell_singbox(config)?)
    } else if config.starts_with("ssconf://") {
        Some(protocols::beepass_singbox(config)?)
    } else if config.starts_with("direct://") {
        Some(protocols::direct_singbox(config)?)
    } else if config.starts_with("socks://") {
        Some(protocols::socks_singbox(config)?)
    } else if config.starts_with("phttp://") || config.starts_with("http://") {
        Some(protocols::http_singbox(config, false)?)
    } else if config.starts_with("phttps://") || config.starts_with("https://") {
        Some(protocols::http_singbox(config, true)?)
    } else if config.starts_with("xvmess://") {
        Some(xray::vmess_xray(config)?)
    } else if config.starts_with("xvless://") {
        Some(xray::vless_xray(config)?)
    } else if config.starts_with("xtrojan://") {
        Some(xray::trojan_xray(config)?)
    } else if config.starts_with("xdirect://") {
        Some(xray::direct_xray(config)?)
    } else if config.starts_with("mieru://") || config.starts_with("mierus://") {
        Some(protocols::mieru_singbox(config)?)
    } else if config.starts_with("psiphon://") {
        Some(protocols::psiphon_singbox(config)?)
    } else if config.starts_with("dnstt://") {
        Some(dns_tunnels::dnstt_singbox(config)?)
    } else if config.starts_with("masterdns://") {
        Some(dns_tunnels::masterdns_singbox(config)?)
    } else if config.starts_with("soar://") {
        Some(dns_tunnels::soar_singbox(config)?)
    } else if config.starts_with("slipnet://") || config.starts_with("slipnet-enc://") {
        Some(dns_tunnels::slipnet_singbox(config)?)
    } else if config.starts_with("dnst://") {
        Some(dns_tunnels::dnst_singbox(config)?)
    } else if config.starts_with("aether://") {
        Some(warp_masque::aether_singbox(config)?)
    } else if config.starts_with("tor://") {
        Some(protocols::tor_singbox(config)?)
    } else {
        None
    };
    Ok(res)
}

fn parse_endpoint_link(config: &str) -> Result<Option<Value>, String> {
    let res = if config.starts_with("wg://")
        || config.starts_with("wireguard://")
        || config.starts_with("awg://")
    {
        Some(wireguard::awg_singbox(config)?)
    } else if config.starts_with("warp://") {
        Some(warp_masque::warp_singbox(config)?)
    } else if config.starts_with("[Interface]") {
        Some(wireguard::awg_singbox_txt(config)?)
    } else if config.starts_with("ovpn://") {
        Some(openvpn::openvpn_singbox(config)?)
    } else {
        None
    };
    Ok(res)
}

/// Converts a single or multi-line link subscription (or `.ovpn` / `[Interface]` text) into a
/// sing-box `Options` JSON value (`outbounds`, `endpoints`, and optional
/// `experimental.monitoring.ipv6_declared`).
pub fn generate_config_lite(input: &str, use_xray_when_possible: bool) -> Result<Value, String> {
    if openvpn::is_openvpn_profile(input) {
        let mut endpoint = openvpn::parse_ovpn(input, "", "", "")?;
        if let Value::Object(obj) = &mut endpoint {
            let tag = obj
                .get("tag")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            obj.insert("tag".into(), Value::String(format!("{tag} § 0")));
        }
        let mut root = Map::new();
        root.insert("endpoints".into(), Value::Array(vec![endpoint]));
        return Ok(Value::Object(root));
    }

    let config_array = spliter::expand_decoded_config(input);

    let mut outbounds: Vec<Value> = Vec::new();
    let mut endpoints: Vec<Value> = Vec::new();
    let mut declared_ipv6: BTreeMap<String, bool> = BTreeMap::new();
    let mut counter: usize = 0;

    for config in config_array {
        if config.len() < 5 || config.starts_with('#') || config.starts_with('/') {
            continue;
        }
        let mut detour_tag = String::new();
        let config = util::unescape_html_ampersand(&config);
        let expanded = expand_links(&config);
        let chains: Vec<&str> = expanded.split(" -> ").collect();

        for i in (0..chains.len()).rev() {
            let chain1 = chains[i];
            let (chain, _) = util::decode_base64_if_needed(chain1);
            if is_subscription_info_entry(&chain) {
                continue;
            }
            let outend = match process_single_config(&chain, use_xray_when_possible) {
                Ok(oe) => oe,
                Err(_) => continue,
            };

            if let Some(carried) = common::ipv6_hint(&chain) {
                if let Some(Value::Object(obj)) = outend.outbound.as_ref() {
                    let base_tag = obj.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                    declared_ipv6.insert(format!("{base_tag} § {counter}"), carried);
                } else if let Some(Value::Object(obj)) = outend.endpoint.as_ref() {
                    let base_tag = obj.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                    declared_ipv6.insert(format!("{base_tag} § {counter}"), carried);
                }
            }

            if let Some(mut outbound) = outend.outbound {
                if let Value::Object(obj) = &mut outbound {
                    let base_tag = obj
                        .get("tag")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let final_tag = format!("{base_tag} § {counter}");
                    obj.insert("tag".into(), Value::String(final_tag.clone()));
                    if !detour_tag.is_empty() {
                        obj.insert("detour".into(), Value::String(detour_tag.clone()));
                        warp_masque::disable_masque_scanner(obj);
                    }
                    detour_tag = final_tag;
                }
                outbounds.push(outbound);
            } else if let Some(mut endpoint) = outend.endpoint {
                if let Value::Object(obj) = &mut endpoint {
                    let base_tag = obj
                        .get("tag")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let final_tag = format!("{base_tag} § {counter}");
                    obj.insert("tag".into(), Value::String(final_tag.clone()));
                    if !detour_tag.is_empty() {
                        obj.insert("detour".into(), Value::String(detour_tag.clone()));
                        warp_masque::warp_behind_detour(obj);
                    }
                    detour_tag = final_tag;
                }
                endpoints.push(endpoint);
            }

            counter += 1;
        }
    }

    if outbounds.is_empty() && endpoints.is_empty() {
        return Err("No outbounds found".to_string());
    }

    let mut root = Map::new();
    if !outbounds.is_empty() {
        root.insert("outbounds".into(), Value::Array(outbounds));
    }
    if !endpoints.is_empty() {
        root.insert("endpoints".into(), Value::Array(endpoints));
    }
    if !declared_ipv6.is_empty() {
        let mut ipv6_map = Map::new();
        for (k, v) in declared_ipv6 {
            ipv6_map.insert(k, Value::Bool(v));
        }
        let mut mon = Map::new();
        mon.insert("ipv6_declared".into(), Value::Object(ipv6_map));
        let mut exp = Map::new();
        exp.insert("monitoring".into(), Value::Object(mon));
        root.insert("experimental".into(), Value::Object(exp));
    }

    Ok(Value::Object(root))
}

/// Equivalent to `ray2sing.Ray2SingboxOptions`: base64-decodes the input if needed, then runs
/// `generate_config_lite`.
pub fn ray2singbox_value(configs: &str, use_xray_when_possible: bool) -> Result<Value, String> {
    let (decoded, _) = util::decode_base64_if_needed(configs);
    generate_config_lite(&decoded, use_xray_when_possible)
}

/// Equivalent to `ray2sing.Ray2Singbox`: returns compact sing-box JSON string.
pub fn ray2singbox(configs: &str, use_xray_when_possible: bool) -> Result<String, String> {
    let val = ray2singbox_value(configs, use_xray_when_possible)?;
    serde_json::to_string(&val).map_err(|e| format!("json marshal error: {e}"))
}

#[cfg(test)]
mod parity_tests {
    use super::*;

    #[test]
    fn test_shadowquic_gooserelay_and_snell_v5_parity() {
        let sq = "sq://user:p%40ss@203.0.113.10:8443?sni=www.example.com&zero_rtt=true&alpn=h3,h2#my%20server";
        let v = generate_config_lite(sq, false).expect("sq link");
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

        let sq2 = "shadowquic://user:pass@sq.example.com?sni=www.example.com&udp_mode=datagram&cc=BBR";
        let v2 = generate_config_lite(sq2, false).expect("shadowquic datagram link");
        let ob2 = &v2["outbounds"][0];
        assert_eq!(ob2["server_port"], 443);
        assert!(ob2.get("udp_over_stream").is_none());
        assert!(ob2.get("zero_rtt_handshake").is_none());
        assert_eq!(ob2["congestion_control"], "bbr");
        assert!(
            protocols::shadowquic_singbox("sq://user@sq.example.com:443?sni=www.example.com")
                .is_err()
        );

        let snell_v5 = "snell://psk1@203.0.113.10:8443?version=5&obfs=tls&obfs-host=example.com#s5";
        let sv = generate_config_lite(snell_v5, false).expect("snell v5 link");
        let sob = &sv["outbounds"][0];
        assert_eq!(sob["type"], "snell");
        assert_eq!(sob["version"], 4);
        assert_eq!(sob["psk"], "psk1");
        assert_eq!(sob["obfs_mode"], "tls");
        assert_eq!(sob["obfs_host"], "example.com");

        let key = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
        let goose1 = format!(
            "gooserelay://{key}@216.239.38.120:443?script=AKfyc1,AKfyc2&sni=www.google.com,mail.google.com#my%20goose"
        );
        let gv1 = generate_config_lite(&goose1, false).expect("gooserelay full link");
        let gob1 = &gv1["outbounds"][0];
        assert_eq!(gob1["type"], "gooserelay");
        assert_eq!(gob1["tunnel_key"], key);
        assert_eq!(gob1["google_host"], "216.239.38.120:443");
        assert_eq!(gob1["script_keys"], serde_json::json!(["AKfyc1", "AKfyc2"]));
        assert_eq!(
            gob1["sni"],
            serde_json::json!(["www.google.com", "mail.google.com"])
        );

        let goose_short = format!(
            "gooserelay://{key}@?script=https://script.google.com/macros/s/AKfyc1/exec#g1"
        );
        let gv2 = generate_config_lite(&goose_short, false).expect("gooserelay short link");
        let gob2 = &gv2["outbounds"][0];
        assert!(gob2.get("google_host").is_none());
        assert_eq!(gob2["tunnel_key"], key);
        assert_eq!(gob2["script_keys"], serde_json::json!(["AKfyc1"]));
    }
}
