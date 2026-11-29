//! Pure-Rust offline multi-format configuration parser & normalizer.
//!
//! Mirrors `hiddify-core/v2/config/parser.go`:
//! 1. JSONC (with `//` and `/* ... */` comments) or YAML structured detection
//! 2. Sing-box / Hiddify config (full config, single outbound, or array of outbounds)
//!    with legacy WireGuard outbound -> endpoint migration, AmneziaWG field migration,
//!    duplicate tag numbering, and deprecated `dns` outbound removal
//! 3. Clash YAML (`proxies` + `proxy-groups`, duplicate numbering, `amnezia-wg-option`,
//!    `allowed-ips`, `persistent-keepalive`)
//! 4. Xray JSON (object or array of configs) -> share links -> `hiddify-ray2sing`
//! 5. Share links / `.ovpn` / `[Interface]` WireGuard text -> `hiddify-ray2sing`

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::clash::{parse_clash_content, ClashParseOutcome};
use crate::duplicate_names::number_singbox_duplicates;
use crate::xray_json::xray_json_share_links;
use hiddify_ray2sing::{
    move_amnezia_wireguard_fields, move_legacy_wireguard_outbounds, ray2singbox_value,
};

const KNOWN_SINGBOX_OUTBOUND_TYPES: &[&str] = &[
    "direct",
    "block",
    "dns",
    "selector",
    "urltest",
    "roundrobin",
    "custom",
    "socks",
    "http",
    "shadowsocks",
    "vmess",
    "trojan",
    "naive",
    "wireguard",
    "hysteria",
    "shadowtls",
    "vless",
    "tuic",
    "hysteria2",
    "tor",
    "ssh",
    "anytls",
    "snell",
    "mieru",
    "psiphon",
    "dnstt",
    "masterdns",
    "soar",
    "masque",
    "aether",
    "xray",
    "trusttunnel",
    "sudoku",
    "bond",
    "call",
];

const KNOWN_SINGBOX_ENDPOINT_TYPES: &[&str] = &[
    "wireguard",
    "awg",
    "warp",
    "tailscale",
    "openvpn-client",
    "openvpn-server",
    "openconnect",
    "masque-client",
];

/// Request parameters for offline config parsing.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ParseOfflineRequest {
    pub content: String,
    #[serde(default)]
    pub full_config: bool,
    #[serde(default)]
    pub use_xray_when_possible: bool,
}

/// Strips `//` line comments and `/* ... */` block comments from JSONC while respecting string
/// literals and escape sequences (matching `sing/common/json.NewCommentFilter`).
pub fn strip_json_comments(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0usize;
    let mut in_string = false;

    while i < bytes.len() {
        let b = bytes[i];
        if in_string {
            if b == b'\\' && i + 1 < bytes.len() {
                // Copy escape sequence verbatim (ASCII backslash + next byte/char)
                let start = i;
                i += 1;
                let ch_len = input[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
                i += ch_len;
                out.push_str(&input[start..i]);
                continue;
            }
            if b == b'"' {
                in_string = false;
            }
            let ch_len = input[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
            out.push_str(&input[i..i + ch_len]);
            i += ch_len;
            continue;
        }

        if b == b'"' {
            in_string = true;
            out.push('"');
            i += 1;
            continue;
        }

        if b == b'/' && i + 1 < bytes.len() && bytes[i + 1] == b'/' {
            i += 2;
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            continue;
        }

        if b == b'/' && i + 1 < bytes.len() && bytes[i + 1] == b'*' {
            i += 2;
            while i + 1 < bytes.len() && !(bytes[i] == b'*' && bytes[i + 1] == b'/') {
                if bytes[i] == b'\n' {
                    out.push('\n');
                }
                i += 1;
            }
            if i + 1 < bytes.len() {
                i += 2;
            } else {
                i = bytes.len();
            }
            continue;
        }

        let ch_len = input[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
        out.push_str(&input[i..i + ch_len]);
        i += ch_len;
    }

    out
}

/// Reports whether a YAML-decoded JSON value can be a structured config (an object, or a non-empty
/// array of objects). A WireGuard conf starting with `[Interface]` decodes as an array of one
/// string, so this returns `false`.
fn is_yaml_config(val: &Value) -> bool {
    match val {
        Value::Object(_) => true,
        Value::Array(arr) => !arr.is_empty() && arr.iter().all(|item| item.is_object()),
        _ => false,
    }
}

/// Parses and normalizes any supported subscription/config input into a sing-box JSON `Value`.
pub fn parse_config_offline(req: &ParseOfflineRequest) -> Result<Value, String> {
    let content = req.content.as_str();
    let stripped = strip_json_comments(content);

    let structured: Option<Value> = if let Ok(v) = serde_json::from_str::<Value>(&stripped) {
        Some(v)
    } else if let Ok(yaml_val) = serde_yaml::from_str::<serde_yaml::Value>(content) {
        if let Ok(json_val) = serde_json::to_value(yaml_val) {
            if is_yaml_config(&json_val) {
                Some(json_val)
            } else {
                None
            }
        } else {
            None
        }
    } else {
        None
    };

    let Some(structured) = structured else {
        return parse_share_links(content, req.use_xray_when_possible);
    };

    match parse_singbox_content(&structured, req.full_config) {
        Ok(val) => return Ok(val),
        Err(singbox_err) => {
            match parse_clash_content(content) {
                ClashParseOutcome::Parsed(mut clash_val) => {
                    strip_dns_outbounds(&mut clash_val);
                    return Ok(clash_val);
                }
                ClashParseOutcome::Error(err) => return Err(err),
                ClashParseOutcome::NotClash => {}
            }

            if let Some(links) = xray_json_share_links(&structured) {
                let mut v2ray = ray2singbox_value(&links, req.use_xray_when_possible)
                    .map_err(|e| format!("[XrayJsonParser] {e}"))?;
                strip_dns_outbounds(&mut v2ray);
                return Ok(v2ray);
            }

            if let Ok(val) = parse_share_links(content, req.use_xray_when_possible) {
                return Ok(val);
            }

            Err(singbox_err)
        }
    }
}

/// Parses offline config from a JSON-encoded `ParseOfflineRequest` and returns normalized sing-box
/// JSON string.
pub fn parse_config_offline_json(request_json: &str) -> Result<String, String> {
    let req: ParseOfflineRequest =
        serde_json::from_str(request_json).map_err(|e| format!("invalid request json: {e}"))?;
    let val = parse_config_offline(&req)?;
    serde_json::to_string(&val).map_err(|e| format!("json marshal error: {e}"))
}

fn parse_share_links(content: &str, use_xray_when_possible: bool) -> Result<Value, String> {
    let mut v2ray = ray2singbox_value(content, use_xray_when_possible)
        .map_err(|_| "unable to determine config format".to_string())?;
    strip_dns_outbounds(&mut v2ray);
    Ok(v2ray)
}

fn parse_singbox_content(structured: &Value, full_config: bool) -> Result<Value, String> {
    let mut json_obj: Map<String, Value> = Map::new();

    match structured {
        Value::Object(tmp) => {
            let has_outbounds = tmp.get("outbounds").is_some_and(|v| !v.is_null());
            let has_endpoints = tmp.get("endpoints").is_some_and(|v| !v.is_null());
            if !has_outbounds && !has_endpoints {
                // Single outbound object
                json_obj.insert("outbounds".into(), Value::Array(vec![Value::Object(tmp.clone())]));
            } else if full_config {
                json_obj = tmp.clone();
            } else {
                if has_outbounds {
                    json_obj.insert("outbounds".into(), tmp["outbounds"].clone());
                }
                if has_endpoints {
                    json_obj.insert("endpoints".into(), tmp["endpoints"].clone());
                }
            }
        }
        Value::Array(arr) => {
            if arr.is_empty() {
                return Err("[SingboxParser] no outbounds found".into());
            }
            let mut outbounds = Vec::with_capacity(arr.len());
            for (i, item) in arr.iter().enumerate() {
                if !item.is_object() {
                    return Err(format!(
                        "[SingboxParser] outbound at index {i} is not a json object"
                    ));
                }
                outbounds.push(item.clone());
            }
            json_obj.insert("outbounds".into(), Value::Array(outbounds));
        }
        _ => {
            return Err(
                "[SingboxParser] incorrect json format: expected a json object or an array of outbound objects"
                    .into(),
            );
        }
    }

    let outbounds_raw: Vec<Value> = match json_obj.get("outbounds") {
        None | Some(Value::Null) => Vec::new(),
        Some(Value::Array(arr)) => arr.clone(),
        Some(_) => return Err("[SingboxParser] outbounds must be an array".into()),
    };
    let endpoints_raw: Vec<Value> = match json_obj.get("endpoints") {
        None | Some(Value::Null) => Vec::new(),
        Some(Value::Array(arr)) => arr.clone(),
        Some(_) => return Err("[SingboxParser] endpoints must be an array".into()),
    };

    // Validate that every outbound and endpoint has a valid sing-box "type" so Clash YAML
    // (`proxies: [...]`) and Xray JSON (`outbounds: [{"protocol": ...}]`) are cleanly rejected
    // and fall through to Clash/Xray parsers.
    for (i, item) in outbounds_raw.iter().enumerate() {
        let obj = item
            .as_object()
            .ok_or_else(|| format!("[SingboxParser] outbound[{i}] is not an object"))?;
        let ty = obj
            .get("type")
            .and_then(|v| v.as_str())
            .ok_or_else(|| format!("[SingboxParser] outbound[{i}] missing type"))?;
        if !KNOWN_SINGBOX_OUTBOUND_TYPES.contains(&ty) {
            return Err(format!("[SingboxParser] unknown outbound type: {ty}"));
        }
    }
    for (i, item) in endpoints_raw.iter().enumerate() {
        let obj = item
            .as_object()
            .ok_or_else(|| format!("[SingboxParser] endpoint[{i}] is not an object"))?;
        let ty = obj
            .get("type")
            .and_then(|v| v.as_str())
            .ok_or_else(|| format!("[SingboxParser] endpoint[{i}] missing type"))?;
        if !KNOWN_SINGBOX_ENDPOINT_TYPES.contains(&ty) {
            return Err(format!("[SingboxParser] unknown endpoint type: {ty}"));
        }
    }

    let (mut outbounds, mut endpoints) =
        move_legacy_wireguard_outbounds(outbounds_raw, endpoints_raw);
    if !endpoints.is_empty() {
        endpoints = move_amnezia_wireguard_fields(endpoints);
    }

    number_singbox_duplicates(&mut endpoints, &mut outbounds);

    // Drop deprecated sing-box 1.13 `dns` outbounds
    outbounds.retain(|o| {
        o.as_object()
            .and_then(|m| m.get("type"))
            .and_then(|v| v.as_str())
            != Some("dns")
    });

    if !outbounds.is_empty() {
        json_obj.insert("outbounds".into(), Value::Array(outbounds));
    } else {
        json_obj.shift_remove("outbounds");
    }
    if !endpoints.is_empty() {
        json_obj.insert("endpoints".into(), Value::Array(endpoints));
    } else {
        json_obj.shift_remove("endpoints");
    }

    Ok(Value::Object(json_obj))
}

fn strip_dns_outbounds(val: &mut Value) {
    let Some(obj) = val.as_object_mut() else {
        return;
    };
    if let Some(Value::Array(outbounds)) = obj.get_mut("outbounds") {
        outbounds.retain(|o| {
            o.as_object()
                .and_then(|m| m.get("type"))
                .and_then(|v| v.as_str())
                != Some("dns")
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
        assert_eq!(ep["peers"][0]["allowed_ips"], "0.0.0.0/0");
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
}
