use std::collections::BTreeMap;

use serde_json::{json, Map, Value};

use crate::common::{get_tls_server_name, is_reality};
use crate::protocols::decode_vmess;
use crate::util::{get_one_of, parse_url, to_int, to_int16};

fn get_tls_options_xray(decoded: &BTreeMap<String, String>) -> Option<Value> {
    let tls = decoded.get("tls").map(|s| s.as_str()).unwrap_or("");
    let sec = decoded.get("security").map(|s| s.as_str()).unwrap_or("");
    if !(tls == "tls" || sec == "tls") {
        return None;
    }
    let server_name = get_tls_server_name(decoded);
    let alpn: Vec<String> = match decoded.get("alpn") {
        Some(alpn_link) if !alpn_link.is_empty() => {
            alpn_link.split(',').map(|s| s.to_string()).collect()
        }
        _ => vec!["h2".to_string(), "http/1.1".to_string()],
    };
    let fp = decoded.get("fp").cloned().unwrap_or_default();
    let allow_insecure = get_one_of(decoded, &["insecure", "allowinsecure"])
        .is_some_and(|v| v == "true" || v == "1");
    Some(json!({
        "serverName": server_name,
        "rejectUnknownSni": false,
        "allowInsecure": allow_insecure,
        "alpn": alpn,
        "fingerprint": fp,
    }))
}

fn get_reality_options_xray(decoded: &BTreeMap<String, String>) -> Option<Value> {
    if !is_reality(decoded) {
        return None;
    }
    let server_name = get_tls_server_name(decoded);
    let fp = decoded.get("fp").cloned().unwrap_or_default();
    let sid = decoded.get("sid").cloned().unwrap_or_default();
    let spx = decoded.get("spx").cloned().unwrap_or_default();
    let pbk = decoded.get("pbk").cloned().unwrap_or_default();
    Some(json!({
        "serverName": server_name,
        "fingerprint": fp,
        "shortId": sid,
        "spiderX": spx,
        "publicKey": pbk,
    }))
}

fn get_mux_options_xray(decoded: &BTreeMap<String, String>) -> Option<Value> {
    let mux = decoded.get("mux").map(|s| s.as_str()).unwrap_or("");
    if mux.is_empty() {
        return None;
    }
    Some(json!({
        "enabled": true,
        "concurrency": to_int(mux),
    }))
}

fn get_splithttp(decoded: &BTreeMap<String, String>) -> Value {
    let path = decoded
        .get("path")
        .filter(|s| !s.is_empty())
        .map(|s| s.as_str())
        .unwrap_or("/");
    let host = decoded.get("host").cloned().unwrap_or_default();
    let mut res = Map::new();
    res.insert("path".into(), Value::String(path.into()));
    res.insert("host".into(), Value::String(host));
    if let Some(mode) = decoded.get("mode").filter(|s| !s.is_empty()) {
        res.insert("mode".into(), Value::String(mode.clone()));
    }
    if let Some(extra) = decoded.get("extra") {
        match serde_json::from_str::<Map<String, Value>>(extra) {
            Ok(extra_cfg) => {
                res.insert("extra".into(), Value::Object(extra_cfg));
            }
            Err(_) => {
                return Value::Object(Map::new());
            }
        }
    }
    Value::Object(res)
}

fn get_httpupgrade(decoded: &BTreeMap<String, String>) -> Value {
    let path = decoded
        .get("path")
        .filter(|s| !s.is_empty())
        .map(|s| s.as_str())
        .unwrap_or("/");
    let host = decoded.get("host").cloned().unwrap_or_default();
    json!({
        "path": path,
        "host": host,
    })
}

fn get_websocket(decoded: &BTreeMap<String, String>) -> Value {
    let path = decoded
        .get("path")
        .filter(|s| !s.is_empty())
        .map(|s| s.as_str())
        .unwrap_or("/");
    let host = decoded.get("host").cloned().unwrap_or_default();
    json!({
        "path": path,
        "host": host,
    })
}

fn get_h2(decoded: &BTreeMap<String, String>) -> Value {
    let path = decoded
        .get("path")
        .filter(|s| !s.is_empty())
        .map(|s| s.as_str())
        .unwrap_or("/");
    let host: Vec<String> = decoded
        .get("host")
        .map(|s| s.as_str())
        .unwrap_or("")
        .split(',')
        .map(|s| s.to_string())
        .collect();
    json!({
        "path": path,
        "host": host,
    })
}

fn get_quic(decoded: &BTreeMap<String, String>) -> Value {
    json!({
        "security": decoded.get("quicSecurity").cloned().unwrap_or_default(),
        "key": decoded.get("key").cloned().unwrap_or_default(),
        "header": {
            "type": decoded.get("headertype").cloned().unwrap_or_default(),
        },
    })
}

fn get_grpc(decoded: &BTreeMap<String, String>) -> Value {
    json!({
        "authority": decoded.get("authority").cloned().unwrap_or_default(),
        "serviceName": decoded.get("servicename").cloned().unwrap_or_default(),
        "mode": decoded.get("mode").cloned().unwrap_or_default(),
    })
}

fn get_stream_settings_xray(decoded: &mut BTreeMap<String, String>) -> Result<Value, String> {
    let mut net = decoded.get("net").cloned().unwrap_or_default();
    if net.is_empty() {
        net = decoded.get("type").cloned().unwrap_or_default();
    }
    if net == "splithttp" {
        net = "xhttp".to_string();
    }
    if net == "tcp" {
        net = "raw".to_string();
    }

    let mut res = Map::new();
    res.insert("network".into(), Value::String(net.clone()));

    match net.as_str() {
        "raw" => {
            res.insert(format!("{net}Settings"), Value::Object(Map::new()));
            decoded.insert("alpn".into(), "http/1.1".into());
        }
        "httpupgrade" => {
            res.insert(format!("{net}Settings"), get_httpupgrade(decoded));
            decoded.insert("alpn".into(), "http/1.1".into());
        }
        "ws" => {
            res.insert(format!("{net}Settings"), get_websocket(decoded));
            decoded.insert("alpn".into(), "http/1.1".into());
        }
        "grpc" => {
            res.insert(format!("{net}Settings"), get_grpc(decoded));
            decoded.insert("alpn".into(), "h2".into());
        }
        "quic" => {
            res.insert(format!("{net}Settings"), get_quic(decoded));
            decoded.insert("alpn".into(), "h3".into());
        }
        "xhttp" => {
            res.insert(format!("{net}Settings"), get_splithttp(decoded));
            if !decoded.contains_key("alpn") {
                decoded.insert("alpn".into(), "h2".into());
            }
        }
        "h2" => {
            res.insert(format!("{net}Settings"), get_h2(decoded));
            decoded.insert("alpn".into(), "h2".into());
        }
        _ => {
            return Err(format!("unknown transport type: {net}"));
        }
    }

    if let Some(tls) = get_tls_options_xray(decoded) {
        res.insert("security".into(), Value::String("tls".into()));
        res.insert("tlsSettings".into(), tls);
    }
    if let Some(reality) = get_reality_options_xray(decoded) {
        res.insert("security".into(), Value::String("reality".into()));
        res.insert("realitySettings".into(), reality);
    }

    Ok(Value::Object(res))
}

fn make_xray_options(detour: Map<String, Value>) -> Value {
    let tag = detour
        .get("tag")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let mut obj = Map::new();
    obj.insert("type".into(), Value::String("xray".into()));
    if !tag.is_empty() {
        obj.insert("tag".into(), Value::String(tag));
    }
    obj.insert("udp_over_tcp".into(), Value::Bool(false));
    obj.insert("xconfig".into(), Value::Object(detour));
    Value::Object(obj)
}

pub fn vless_xray(vless_url: &str) -> Result<Value, String> {
    let mut u = parse_url(vless_url, 443)?;
    let stream_settings = get_stream_settings_xray(&mut u.params)?;
    let mut user = Map::new();
    user.insert("id".into(), Value::String(u.username));
    user.insert("encryption".into(), Value::String("none".into()));
    if let Some(flow) = u.params.get("flow").filter(|s| !s.is_empty()) {
        user.insert("flow".into(), Value::String(flow.clone()));
    }

    let mut res = Map::new();
    res.insert("protocol".into(), Value::String("vless".into()));
    res.insert(
        "settings".into(),
        json!({
            "vnext": [{
                "address": u.hostname,
                "port": u.port,
                "users": [Value::Object(user)],
            }]
        }),
    );
    res.insert("tag".into(), Value::String(u.name));
    res.insert("streamSettings".into(), stream_settings);
    if let Some(mux) = get_mux_options_xray(&u.params) {
        res.insert("mux".into(), mux);
    }
    Ok(make_xray_options(res))
}

pub fn vmess_xray(vmess_url: &str) -> Result<Value, String> {
    let mut decoded = decode_vmess(vmess_url)?;
    let port = to_int16(
        decoded.get("port").map(|s| s.as_str()).unwrap_or(""),
        443,
    );
    let stream_settings = get_stream_settings_xray(&mut decoded)?;
    let security = decoded
        .get("scy")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| "auto".to_string());

    let mut res = Map::new();
    res.insert("protocol".into(), Value::String("vmess".into()));
    res.insert(
        "settings".into(),
        json!({
            "vnext": [{
                "address": decoded.get("add").cloned().unwrap_or_default(),
                "port": port,
                "users": [{
                    "id": decoded.get("id").cloned().unwrap_or_default(),
                    "security": security,
                }]
            }]
        }),
    );
    res.insert(
        "tag".into(),
        Value::String(decoded.get("ps").cloned().unwrap_or_default()),
    );
    res.insert("streamSettings".into(), stream_settings);
    if let Some(mux) = get_mux_options_xray(&decoded) {
        res.insert("mux".into(), mux);
    }
    Ok(make_xray_options(res))
}

pub fn trojan_xray(trojan_url: &str) -> Result<Value, String> {
    let mut u = parse_url(trojan_url, 443)?;
    let stream_settings = get_stream_settings_xray(&mut u.params)?;

    let mut res = Map::new();
    res.insert("protocol".into(), Value::String("trojan".into()));
    res.insert(
        "settings".into(),
        json!({
            "servers": [{
                "address": u.hostname,
                "port": u.port,
                "password": u.username,
            }]
        }),
    );
    res.insert("tag".into(), Value::String(u.name));
    res.insert("streamSettings".into(), stream_settings);
    if let Some(mux) = get_mux_options_xray(&u.params) {
        res.insert("mux".into(), mux);
    }
    Ok(make_xray_options(res))
}

pub fn direct_xray(direct_url: &str) -> Result<Value, String> {
    let u = parse_url(direct_url, 443)?;
    // Note: original Go DirectXray checked `if err != nil && frag != ""` which is always false,
    // so `fragment` is always `{}`. Preserve exact equivalence.
    let mut res = Map::new();
    res.insert("protocol".into(), Value::String("freedom".into()));
    res.insert("domainStrategy".into(), Value::String("AsIs".into()));
    res.insert(
        "streamSettings".into(),
        json!({
            "sockopt": {
                "tcpNoDelay": true,
                "tcpKeepAliveIdle": 100,
            }
        }),
    );
    res.insert("tag".into(), Value::String(u.name));
    Ok(make_xray_options(res))
}
