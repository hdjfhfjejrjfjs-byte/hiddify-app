//! Common TLS, Reality, ECH, Dialer, Multiplex, V2Ray Transport (HTTP, HTTPUpgrade, WS, gRPC,
//! QUIC, XHTTP, XDrive), and IPv6 hint helpers matching `common.go`, `xhttp_extra.go`,
//! `xdrive.go`, and `h_ipv6_hint.go`.

use std::collections::BTreeMap;

use base64::Engine as _;
use serde_json::{json, Map, Value};

use crate::util::{
    encode_go_query, format_go_duration_ns, get_one_of, get_one_of_n, hex_decode, http_header_json,
    legacy_listable_json, listable_json, parse_go_query, split_host_port, to_bool, to_int,
    GoUrl,
};

/// Exact list of Go `crypto/tls.CipherSuites()` (secure suites accepted by sing-box).
const GO_SECURE_CIPHER_SUITES: &[&str] = &[
    "TLS_RSA_WITH_AES_128_CBC_SHA",
    "TLS_RSA_WITH_AES_256_CBC_SHA",
    "TLS_RSA_WITH_AES_128_GCM_SHA256",
    "TLS_RSA_WITH_AES_256_GCM_SHA384",
    "TLS_AES_128_GCM_SHA256",
    "TLS_AES_256_GCM_SHA384",
    "TLS_CHACHA20_POLY1305_SHA256",
    "TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA",
    "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA",
    "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA",
    "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA",
    "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256",
    "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
    "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
    "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
    "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256",
    "TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256",
];

pub fn is_reality(decoded: &BTreeMap<String, String>) -> bool {
    decoded.get("security").map(String::as_str) == Some("reality")
        || decoded.get("tls").map(String::as_str) == Some("reality")
}

pub fn get_reality_key_share(decoded: &BTreeMap<String, String>) -> String {
    let mut ks = get_one_of_n(decoded, "", &["keyshare"]).to_string();
    if ks.is_empty() {
        if let Some(v) = decoded.get("key_share") {
            ks.push_str(v);
        }
        if let Some(v) = decoded.get("keyShare") {
            ks.push_str(v);
        }
    }
    ks.to_ascii_lowercase()
}

pub fn get_reality_options(decoded: &BTreeMap<String, String>) -> Value {
    let mut map = Map::new();
    map.insert("enabled".to_string(), Value::Bool(true));
    if let Some(pbk) = decoded.get("pbk").filter(|s| !s.is_empty()) {
        map.insert("public_key".to_string(), Value::String(pbk.clone()));
    }
    if let Some(sid) = decoded.get("sid").filter(|s| !s.is_empty()) {
        map.insert("short_id".to_string(), Value::String(sid.clone()));
    }
    let ks = get_reality_key_share(decoded);
    if !ks.is_empty() {
        map.insert("key_share".to_string(), Value::String(ks));
    }
    Value::Object(map)
}

pub fn get_tls_server_name(decoded: &BTreeMap<String, String>) -> String {
    if let Some(sni) = decoded.get("sni") {
        let trimmed = sni.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    if let Some(host_raw) = decoded.get("host") {
        let first = host_raw.split(',').next().unwrap_or("").trim();
        if !first.is_empty() {
            if let Ok((h, _)) = split_host_port(first) {
                return h;
            }
            return first.to_string();
        }
    }
    decoded.get("add").cloned().unwrap_or_default()
}

pub fn parse_cipher_suites(value: &str) -> Vec<String> {
    let mut out = Vec::new();
    for part in value.split([':', ',']) {
        let name = part.trim();
        if GO_SECURE_CIPHER_SUITES.contains(&name) {
            out.push(name.to_string());
        }
    }
    out
}

/// Parses comma-separated 32-byte hex SHA-256 hashes and encodes each as standard base64
/// (matching Go `json.Marshal` of `[]byte`).
pub fn parse_pinned_cert_sha256(pins: &str) -> Vec<String> {
    let mut hashes = Vec::new();
    for pin in pins.split(',') {
        let clean = pin.trim().replace(':', "");
        if let Ok(bytes) = hex_decode(&clean) {
            if bytes.len() == 32 {
                hashes.push(base64::engine::general_purpose::STANDARD.encode(bytes));
            }
        }
    }
    hashes
}

pub fn get_ech_options(value: &str) -> Value {
    let mut map = Map::new();
    map.insert("enabled".to_string(), Value::Bool(true));
    let val = value.trim();
    if let Some(scheme) = val.find("://") {
        if let Some(plus) = val[..scheme].rfind(['+', ' ']) {
            let qsn = val[..plus].trim();
            if !qsn.is_empty() {
                map.insert("query_server_name".to_string(), Value::String(qsn.to_string()));
            }
        }
        return Value::Object(map);
    }
    if val.len() > 5 {
        let pem = if !val.contains("-----BEGIN ECH CONFIGS-----") {
            format!(
                "-----BEGIN ECH CONFIGS-----\n{}\n-----END ECH CONFIGS-----",
                val.replace(' ', "+")
            )
        } else {
            val.to_string()
        };
        // OutboundECHOptions.Config is badoption.Listable[string] -> 1 element marshals as string
        map.insert("config".to_string(), Value::String(pem));
    }
    Value::Object(map)
}

pub fn get_alpn_version(alpn: &[String]) -> i32 {
    match alpn.first().map(String::as_str) {
        Some("h3") => 3,
        Some("h2") => 2,
        _ => 1,
    }
}

pub fn get_tls_options(decoded: &BTreeMap<String, String>) -> Option<Map<String, Value>> {
    let enabled = decoded.get("tls").map(String::as_str) == Some("tls")
        || decoded.get("security").map(String::as_str) == Some("tls")
        || is_reality(decoded);
    if !enabled {
        return None;
    }

    let server_name = get_tls_server_name(decoded);
    let ech_opts = decoded.get("ech").map(|v| get_ech_options(v));

    let mut fp = decoded.get("fp").cloned().unwrap_or_default();
    if fp.is_empty() && is_reality(decoded) {
        fp = "chrome".to_string();
    }
    let insecure_val = get_one_of(decoded, &["insecure", "allowinsecure"]).unwrap_or("false");
    let insecure = insecure_val == "true" || insecure_val == "1";
    let disable_sni = !get_one_of_n(decoded, "", &["nosni"]).is_empty();

    let mut map = Map::new();
    map.insert("enabled".to_string(), Value::Bool(true));
    if disable_sni {
        map.insert("disable_sni".to_string(), Value::Bool(true));
    }
    if !server_name.is_empty() {
        map.insert("server_name".to_string(), Value::String(server_name));
    }
    if insecure {
        map.insert("insecure".to_string(), Value::Bool(true));
    }

    let mut alpn_vec: Vec<String> = Vec::new();
    if let Some(alpn) = decoded.get("alpn").filter(|s| !s.is_empty()) {
        // Matches Go common.go:106 where `getOneOfN(decoded, "net")` passes "net" as the default
        // and no keys, so the net-override branch is never taken and `alpn` is always split by ",".
        alpn_vec = alpn.split(',').map(str::to_string).collect();
        if let Some(v) = listable_json(alpn_vec.clone()) {
            map.insert("alpn".to_string(), v);
        }
    }

    let cs_val = get_one_of_n(decoded, "", &["cipherSuites", "cipher_suites", "cs"]);
    let suites = parse_cipher_suites(cs_val);
    if let Some(v) = legacy_listable_json(suites) {
        map.insert("cipher_suites".to_string(), v);
    }

    if let Some(pcs) = decoded.get("pcs") {
        let hashes = parse_pinned_cert_sha256(pcs);
        if let Some(v) = listable_json(hashes) {
            map.insert("certificate_sha256".to_string(), v);
        }
    }

    if let Some(ech) = ech_opts {
        map.insert("ech".to_string(), ech);
    }

    let use_utls = !fp.is_empty() && !disable_sni && get_alpn_version(&alpn_vec) != 3;
    if use_utls {
        map.insert(
            "utls".to_string(),
            json!({
                "enabled": true,
                "fingerprint": fp,
            }),
        );
    }

    Some(map)
}

pub fn get_fragment_options(decoded: &BTreeMap<String, String>) -> Option<Value> {
    let mut size = String::new();
    let mut sleep = String::new();
    if let Some(fragment) = decoded.get("fragment").filter(|s| !s.is_empty()) {
        let splt: Vec<&str> = fragment.split(',').collect();
        if splt.len() > 2 {
            if splt[0] == "tlshello" {
                size = splt[1].to_string();
                sleep = splt[2].to_string();
            } else {
                size = splt[0].to_string();
                sleep = splt[1].to_string();
            }
        }
    } else {
        size = decoded.get("fgsize").cloned().unwrap_or_default();
        sleep = decoded.get("fgsleep").cloned().unwrap_or_default();
    }
    let enabled = !size.is_empty();
    if !enabled && size.is_empty() && sleep.is_empty() {
        return None;
    }
    let mut map = Map::new();
    if enabled {
        map.insert("enabled".to_string(), Value::Bool(true));
    }
    if !size.is_empty() {
        map.insert("size".to_string(), Value::String(size));
    }
    if !sleep.is_empty() {
        map.insert("sleep".to_string(), Value::String(sleep));
    }
    Some(Value::Object(map))
}

/// Inserts `dialer` fields directly into an outbound/endpoint JSON object.
pub fn insert_dialer_options(obj: &mut Map<String, Value>, decoded: &BTreeMap<String, String>) {
    let frag = get_fragment_options(decoded);
    let frag_enabled = frag
        .as_ref()
        .and_then(|v| v.get("enabled"))
        .and_then(Value::as_bool)
        .unwrap_or(false);
    if let Some(f) = frag {
        obj.insert("tls_fragment".to_string(), f);
    }
    let tfo = !frag_enabled && to_bool(get_one_of_n(decoded, "", &["tfo", "tcp_fast_open"]), false);
    if tfo {
        obj.insert("tcp_fast_open".to_string(), Value::Bool(true));
    }
}

pub fn get_mux_options(decoded: &BTreeMap<String, String>) -> Option<Value> {
    let protocol = decoded.get("muxtype").filter(|s| !s.is_empty())?;
    let mut map = Map::new();
    map.insert("enabled".to_string(), Value::Bool(true));
    map.insert("protocol".to_string(), Value::String(protocol.clone()));
    let max_c = decoded.get("muxmaxc").map(|s| to_int(s)).unwrap_or(0);
    if max_c != 0 {
        map.insert("max_connections".to_string(), json!(max_c));
    }
    let min_s = decoded.get("mux").map(|s| to_int(s)).unwrap_or(0);
    if min_s != 0 {
        map.insert("min_streams".to_string(), json!(min_s));
    }
    let max_s = decoded.get("muxsmax").map(|s| to_int(s)).unwrap_or(0);
    if max_s != 0 {
        map.insert("max_streams".to_string(), json!(max_s));
    }
    if decoded.get("muxpad").map(String::as_str) == Some("true") {
        map.insert("padding".to_string(), Value::Bool(true));
    }
    let up = decoded.get("muxup").filter(|s| !s.is_empty());
    let down = decoded.get("muxdown").filter(|s| !s.is_empty());
    if let (Some(u), Some(d)) = (up, down) {
        let mut brutal = Map::new();
        brutal.insert("enabled".to_string(), Value::Bool(true));
        let up_v = to_int(u);
        if up_v != 0 {
            brutal.insert("up_mbps".to_string(), json!(up_v));
        }
        let down_v = to_int(d);
        if down_v != 0 {
            brutal.insert("down_mbps".to_string(), json!(down_v));
        }
        map.insert("brutal".to_string(), Value::Object(brutal));
    }
    Some(Value::Object(map))
}

/// Exact port of `xhttp_extra.go:camelToSnake` and `snakeKeys`.
pub fn camel_to_snake(key: &str) -> String {
    let chars: Vec<char> = key.chars().collect();
    let mut out = String::with_capacity(key.len() + 4);
    for (i, &ch) in chars.iter().enumerate() {
        if ch.is_uppercase() {
            let prev_lower = i > 0 && (chars[i - 1].is_lowercase() || chars[i - 1].is_ascii_digit());
            let acronym_end = i > 0
                && chars[i - 1].is_uppercase()
                && i + 1 < chars.len()
                && chars[i + 1].is_lowercase();
            if (prev_lower || acronym_end) && chars[i - 1] != '_' {
                out.push('_');
            }
            for lc in ch.to_lowercase() {
                out.push(lc);
            }
        } else {
            out.push(ch);
        }
    }
    out
}

pub fn snake_keys(val: Value) -> Value {
    match val {
        Value::Object(map) => {
            let mut out = Map::new();
            for (k, v) in map {
                let sk = camel_to_snake(&k);
                if sk == "headers" {
                    out.insert(sk, v);
                } else {
                    out.insert(sk, snake_keys(v));
                }
            }
            Value::Object(out)
        }
        Value::Array(arr) => Value::Array(arr.into_iter().map(snake_keys).collect()),
        other => other,
    }
}

/// Parses an `Xbadoption.Range` value (`""`, `"100-200"`, `100`, `{"from":100,"to":200}`)
/// into Go's `MarshalJSON` representation (`""` or `"from-to"`).
fn parse_xray_range(v: Option<&Value>) -> Result<String, String> {
    let Some(val) = v else {
        return Ok(String::new());
    };
    let (from, to): (i32, i32) = match val {
        Value::Null => (0, 0),
        Value::String(s) => {
            if s.is_empty() {
                (0, 0)
            } else if let Some((a, b)) = s.split_once('-') {
                let f = a.parse::<i32>().map_err(|_| format!("invalid range {s:?}"))?;
                let t = b.parse::<i32>().map_err(|_| format!("invalid range {s:?}"))?;
                (f, t)
            } else {
                let f = s.parse::<i32>().map_err(|_| format!("invalid range {s:?}"))?;
                (f, f)
            }
        }
        Value::Number(n) => {
            let f = n
                .as_i64()
                .and_then(|x| i32::try_from(x).ok())
                .ok_or_else(|| "invalid range number".to_string())?;
            (f, f)
        }
        Value::Object(m) => {
            let f = m.get("from").and_then(Value::as_i64).unwrap_or(0) as i32;
            let t = m.get("to").and_then(Value::as_i64).unwrap_or(0) as i32;
            (f, t)
        }
        _ => return Err("invalid range type".to_string()),
    };
    if from > to {
        return Err("invalid range".to_string());
    }
    if from == 0 && to == 0 {
        Ok(String::new())
    } else {
        Ok(format!("{from}-{to}"))
    }
}

fn parse_xmux_object(v: &Value) -> Result<Value, String> {
    let Some(m) = v.as_object() else {
        return Err("invalid xmux".to_string());
    };
    let mut out = Map::new();
    out.insert(
        "max_concurrency".to_string(),
        Value::String(parse_xray_range(m.get("max_concurrency"))?),
    );
    out.insert(
        "max_connections".to_string(),
        Value::String(parse_xray_range(m.get("max_connections"))?),
    );
    out.insert(
        "c_max_reuse_times".to_string(),
        Value::String(parse_xray_range(m.get("c_max_reuse_times"))?),
    );
    out.insert(
        "h_max_request_times".to_string(),
        Value::String(parse_xray_range(m.get("h_max_request_times"))?),
    );
    out.insert(
        "h_max_reusable_secs".to_string(),
        Value::String(parse_xray_range(m.get("h_max_reusable_secs"))?),
    );
    let keep_alive = m.get("h_keep_alive_period").and_then(Value::as_i64).unwrap_or(0);
    out.insert("h_keep_alive_period".to_string(), json!(keep_alive));
    Ok(Value::Object(out))
}

fn serialize_xhttp_base(
    base_src: Option<&Map<String, Value>>,
    host_override: Option<&str>,
    path_override: Option<&str>,
    headers_override: Option<&Map<String, Value>>,
) -> Result<Map<String, Value>, String> {
    let mut out = Map::new();
    let get_str = |k: &str| -> String {
        base_src
            .and_then(|m| m.get(k))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    let get_bool = |k: &str| -> bool {
        base_src
            .and_then(|m| m.get(k))
            .and_then(Value::as_bool)
            .unwrap_or(false)
    };
    let get_i64 = |k: &str| -> i64 {
        base_src
            .and_then(|m| m.get(k))
            .and_then(Value::as_i64)
            .unwrap_or(0)
    };

    let mut host = get_str("host");
    if let Some(h) = host_override {
        if host.is_empty() {
            host = h.to_string();
        }
    }
    if !host.is_empty() {
        out.insert("host".to_string(), Value::String(host));
    }

    let mut path = get_str("path");
    if let Some(p) = path_override {
        if path.is_empty() {
            path = p.to_string();
        }
    }
    if !path.is_empty() {
        out.insert("path".to_string(), Value::String(path));
    }

    if let Some(hdrs) = headers_override.or_else(|| base_src.and_then(|m| m.get("headers")).and_then(Value::as_object)) {
        let mut hmap = Map::new();
        for (k, v) in hdrs {
            if let Some(s) = v.as_str() {
                hmap.insert(k.clone(), Value::String(s.to_string()));
            }
        }
        if !hmap.is_empty() {
            out.insert("headers".to_string(), Value::Object(hmap));
        }
    }

    let ds = get_str("domain_strategy");
    if !ds.is_empty() {
        out.insert("domain_strategy".to_string(), Value::String(ds));
    }

    out.insert(
        "x_padding_bytes".to_string(),
        Value::String(parse_xray_range(base_src.and_then(|m| m.get("x_padding_bytes")))?),
    );
    if get_bool("no_grpc_header") {
        out.insert("no_grpc_header".to_string(), Value::Bool(true));
    }
    if get_bool("no_sse_header") {
        out.insert("no_sse_header".to_string(), Value::Bool(true));
    }
    out.insert(
        "sc_max_each_post_bytes".to_string(),
        Value::String(parse_xray_range(
            base_src.and_then(|m| m.get("sc_max_each_post_bytes")),
        )?),
    );
    out.insert(
        "sc_min_posts_interval_ms".to_string(),
        Value::String(parse_xray_range(
            base_src.and_then(|m| m.get("sc_min_posts_interval_ms")),
        )?),
    );
    let max_buf = get_i64("sc_max_buffered_posts");
    if max_buf != 0 {
        out.insert("sc_max_buffered_posts".to_string(), json!(max_buf));
    }
    out.insert(
        "sc_stream_up_server_secs".to_string(),
        Value::String(parse_xray_range(
            base_src.and_then(|m| m.get("sc_stream_up_server_secs")),
        )?),
    );
    if let Some(xmux_v) = base_src.and_then(|m| m.get("xmux")).filter(|v| !v.is_null()) {
        out.insert("xmux".to_string(), parse_xmux_object(xmux_v)?);
    } else {
        out.insert("xmux".to_string(), Value::Null);
    }

    if get_bool("x_padding_obfs_mode") {
        out.insert("x_padding_obfs_mode".to_string(), Value::Bool(true));
    }
    for k in [
        "x_padding_key",
        "x_padding_header",
        "x_padding_placement",
        "x_padding_method",
        "uplink_http_method",
        "session_placement",
        "session_key",
        "seq_placement",
        "seq_key",
        "uplink_data_placement",
        "uplink_data_key",
    ] {
        let v = get_str(k);
        if !v.is_empty() {
            out.insert(k.to_string(), Value::String(v));
        }
    }
    let chunk = get_i64("uplink_chunk_size");
    if chunk > 0 {
        out.insert("uplink_chunk_size".to_string(), json!(chunk as u32));
    }

    Ok(out)
}

fn get_xdrive_transport(decoded: &BTreeMap<String, String>) -> Result<Value, String> {
    let content = decoded
        .get("xdrive")
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "xdrive: missing the xdrive parameter".to_string())?;
    let val: Value = serde_json::from_str(content)
        .map_err(|e| format!("xdrive: parse the xdrive parameter: {e}"))?;
    let obj = val
        .as_object()
        .ok_or_else(|| "xdrive: expected JSON object".to_string())?;

    let mut out = Map::new();
    out.insert("type".to_string(), Value::String("xdrive".to_string()));
    if let Some(v) = obj.get("service").and_then(Value::as_str).filter(|s| !s.is_empty()) {
        out.insert("service".to_string(), Value::String(v.to_string()));
    }
    if let Some(v) = obj.get("remoteFolder").and_then(Value::as_str).filter(|s| !s.is_empty()) {
        out.insert("remote_folder".to_string(), Value::String(v.to_string()));
    }
    if let Some(arr) = obj.get("secrets").and_then(Value::as_array) {
        let secs: Vec<String> = arr
            .iter()
            .filter_map(|x| x.as_str().map(str::to_string))
            .collect();
        if let Some(v) = listable_json(secs) {
            out.insert("secrets".to_string(), v);
        }
    }
    for (src, dst) in [
        ("segmentBytes", "segment_bytes"),
        ("flushIntervalMs", "flush_interval_ms"),
        ("pollIntervalMs", "poll_interval_ms"),
        ("maxPollIntervalMs", "max_poll_interval_ms"),
        ("sessionTtlSeconds", "session_ttl_seconds"),
        ("concurrency", "concurrency"),
        ("eagerWindowMs", "eager_window_ms"),
        ("holeTimeoutMs", "hole_timeout_ms"),
    ] {
        if let Some(n) = obj.get(src).and_then(Value::as_u64).filter(|&x| x > 0) {
            out.insert(dst.to_string(), json!(n as u32));
        }
    }
    if let Some(tpl) = obj.get("template").filter(|v| !v.is_null()) {
        out.insert("template".to_string(), tpl.clone());
    }
    if let Some(s3) = obj.get("s3").and_then(Value::as_object) {
        let mut s3_out = Map::new();
        for (src, dst) in [
            ("endpoint", "endpoint"),
            ("region", "region"),
            ("bucket", "bucket"),
        ] {
            if let Some(s) = s3.get(src).and_then(Value::as_str).filter(|x| !x.is_empty()) {
                s3_out.insert(dst.to_string(), Value::String(s.to_string()));
            }
        }
        if let Some(ps) = s3.get("pathStyle").and_then(Value::as_bool) {
            s3_out.insert("path_style".to_string(), Value::Bool(ps));
        }
        out.insert("s3".to_string(), Value::Object(s3_out));
    }
    if let Some(xmux) = obj.get("xmux").and_then(Value::as_object) {
        let snake_xmux = snake_keys(Value::Object(xmux.clone()));
        out.insert("xmux".to_string(), parse_xmux_object(&snake_xmux)?);
    }
    if let Some(addr) = obj.get("address").and_then(Value::as_str).filter(|s| !s.is_empty()) {
        out.insert("fronting_address".to_string(), Value::String(addr.to_string()));
    }
    if let Some(port) = obj.get("port").and_then(Value::as_u64).filter(|&p| p > 0) {
        out.insert("fronting_port".to_string(), json!(port as u16));
    }
    Ok(Value::Object(out))
}

/// Exact port of `common.go:getTransportOptions` (mutates `decoded["alpn"]` identically to Go!).
pub fn get_transport_options(
    decoded: &mut BTreeMap<String, String>,
) -> Result<Option<Value>, String> {
    let host = decoded.get("host").cloned().unwrap_or_default();
    let mut net = decoded.get("net").cloned().unwrap_or_default();
    let mut path = decoded.get("path").cloned().unwrap_or_default();
    if net.is_empty() {
        net = decoded.get("type").cloned().unwrap_or_default();
    }
    if path.is_empty() {
        path = decoded.get("servicename").cloned().unwrap_or_default();
    }
    if net == "raw" || net.is_empty() {
        net = "tcp".to_string();
    }

    let mut raw_http = false;
    if (decoded.get("type").map(String::as_str) == Some("http")
        || decoded.get("headertype").map(String::as_str) == Some("http"))
        && net == "tcp"
    {
        net = "http".to_string();
        raw_http = true;
    }

    match net.as_str() {
        "tcp" => Ok(None),
        "http" => {
            let mut map = Map::new();
            map.insert("type".to_string(), Value::String("http".to_string()));
            if !host.is_empty() {
                if let Some(v) = listable_json(vec![host]) {
                    map.insert("host".to_string(), v);
                }
            }
            let http_path = if path.is_empty() {
                "/".to_string()
            } else {
                path
            };
            map.insert("path".to_string(), Value::String(http_path));
            if decoded.get("security").map(String::as_str) != Some("tls") || raw_http {
                map.insert("method".to_string(), Value::String("GET".to_string()));
            }
            if raw_http {
                let mut hdrs = BTreeMap::new();
                hdrs.insert(
                    "Sec-CH-UA".to_string(),
                    vec![r#""Chromium";v="144", "Not:A-Brand";v="24", "Google Chrome";v="144""#
                        .to_string()],
                );
                hdrs.insert("Sec-CH-UA-Mobile".to_string(), vec!["?0".to_string()]);
                hdrs.insert(
                    "Sec-CH-UA-Platform".to_string(),
                    vec![r#""Windows""#.to_string()],
                );
                hdrs.insert("Sec-Fetch-Mode".to_string(), vec!["no-cors".to_string()]);
                hdrs.insert("Sec-Fetch-Dest".to_string(), vec!["empty".to_string()]);
                hdrs.insert("Sec-Fetch-Site".to_string(), vec!["none".to_string()]);
                hdrs.insert("Sec-Fetch-User".to_string(), vec!["?1".to_string()]);
                hdrs.insert(
                    "Accept-Encoding".to_string(),
                    vec!["gzip, deflate".to_string()],
                );
                hdrs.insert("Connection".to_string(), vec!["keep-alive".to_string()]);
                hdrs.insert("Pragma".to_string(), vec!["no-cache".to_string()]);
                if let Some(hv) = http_header_json(&hdrs) {
                    map.insert("headers".to_string(), hv);
                }
                map.insert("version".to_string(), json!(1));
            }
            Ok(Some(Value::Object(map)))
        }
        "httpupgrade" => {
            decoded.insert("alpn".to_string(), "http/1.1".to_string());
            let mut map = Map::new();
            map.insert("type".to_string(), Value::String("httpupgrade".to_string()));
            if !host.is_empty() {
                map.insert("host".to_string(), Value::String(host));
            }
            if !path.is_empty() {
                if !path.starts_with('/') {
                    path = format!("/{path}");
                }
                let parsed = GoUrl::parse(&path)?;
                let mut rebuilt = parsed.path;
                if !parsed.raw_query.is_empty() {
                    rebuilt.push('?');
                    rebuilt.push_str(&parsed.raw_query);
                }
                if !parsed.fragment.is_empty() {
                    rebuilt.push('#');
                    rebuilt.push_str(&parsed.fragment);
                }
                map.insert("path".to_string(), Value::String(rebuilt));
            }
            Ok(Some(Value::Object(map)))
        }
        "ws" => {
            decoded.insert("alpn".to_string(), "http/1.1".to_string());
            let mut map = Map::new();
            map.insert("type".to_string(), Value::String("ws".to_string()));
            if !path.is_empty() {
                if !path.starts_with('/') {
                    path = format!("/{path}");
                }
                let parsed = GoUrl::parse(&path)?;
                let mut max_early_data: u32 = 0;
                let mut new_raw_query = parsed.raw_query.clone();
                let mut ed_removed = false;
                if !parsed.raw_query.is_empty() {
                    let qlist = parse_go_query(&parsed.raw_query);
                    let mut qmap = BTreeMap::new();
                    for (k, vals) in qlist {
                        if k == "ed" {
                            if let Some(first) = vals.first() {
                                if let Ok(v) = first.parse::<u32>() {
                                    max_early_data = v;
                                    ed_removed = true;
                                    continue;
                                }
                            }
                        }
                        if let Some(first) = vals.first() {
                            qmap.insert(k, first.clone());
                        }
                    }
                    if ed_removed {
                        new_raw_query = encode_go_query(&qmap);
                    }
                }
                let mut rebuilt = parsed.path;
                if !new_raw_query.is_empty() {
                    rebuilt.push('?');
                    rebuilt.push_str(&new_raw_query);
                }
                if !parsed.fragment.is_empty() {
                    rebuilt.push('#');
                    rebuilt.push_str(&parsed.fragment);
                }
                if !rebuilt.is_empty() {
                    map.insert("path".to_string(), Value::String(rebuilt));
                }
                if !host.is_empty() {
                    let mut hdrs = BTreeMap::new();
                    hdrs.insert("Host".to_string(), vec![host.clone()]);
                    if let Some(hv) = http_header_json(&hdrs) {
                        map.insert("headers".to_string(), hv);
                    }
                }
                if max_early_data != 0 {
                    map.insert("max_early_data".to_string(), json!(max_early_data));
                }
                map.insert(
                    "early_data_header_name".to_string(),
                    Value::String("Sec-WebSocket-Protocol".to_string()),
                );
            } else if !host.is_empty() {
                let mut hdrs = BTreeMap::new();
                hdrs.insert("Host".to_string(), vec![host.clone()]);
                if let Some(hv) = http_header_json(&hdrs) {
                    map.insert("headers".to_string(), hv);
                }
            }
            Ok(Some(Value::Object(map)))
        }
        "grpc" => {
            decoded.insert("alpn".to_string(), "h2".to_string());
            let mut map = Map::new();
            map.insert("type".to_string(), Value::String("grpc".to_string()));
            if !path.is_empty() {
                map.insert("service_name".to_string(), Value::String(path));
            }
            map.insert(
                "idle_timeout".to_string(),
                Value::String(format_go_duration_ns(15_000_000_000)),
            );
            map.insert(
                "ping_timeout".to_string(),
                Value::String(format_go_duration_ns(15_000_000_000)),
            );
            Ok(Some(Value::Object(map)))
        }
        "quic" => {
            decoded.insert("alpn".to_string(), "h3".to_string());
            Ok(Some(json!({ "type": "quic" })))
        }
        "xdrive" => get_xdrive_transport(decoded).map(Some),
        "xhttp" => {
            let mode = get_one_of_n(decoded, "auto", &["mode"]).to_string();
            let mut map = Map::new();
            map.insert("type".to_string(), Value::String("xhttp".to_string()));

            if let Some(extra_raw) = decoded.get("extra") {
                let extra_val: Value =
                    serde_json::from_str(extra_raw).map_err(|e| format!("xhttp extra: {e}"))?;
                let snaked = snake_keys(extra_val);
                let snaked_obj = snaked.as_object();
                let base_fields = serialize_xhttp_base(
                    snaked_obj,
                    if host.is_empty() { None } else { Some(&host) },
                    if path.is_empty() { None } else { Some(&path) },
                    None,
                )?;
                for (k, v) in base_fields {
                    map.insert(k, v);
                }
                if !mode.is_empty() {
                    map.insert("mode".to_string(), Value::String(mode));
                }
                if let Some(dl_obj) = snaked_obj
                    .and_then(|m| m.get("download_settings"))
                    .and_then(Value::as_object)
                {
                    let mut merged_dl = dl_obj.clone();
                    if let Some(xs) = dl_obj.get("xhttp_settings").and_then(Value::as_object) {
                        if let Some(p) = xs.get("path").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                            merged_dl.insert("path".to_string(), Value::String(p.to_string()));
                        }
                        if let Some(h) = xs.get("host").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                            merged_dl.insert("host".to_string(), Value::String(h.to_string()));
                        }
                        if let Some(hdrs) = xs.get("headers").and_then(Value::as_object) {
                            if !hdrs.is_empty() {
                                merged_dl.insert("headers".to_string(), Value::Object(hdrs.clone()));
                            }
                        }
                    }
                    let mut dl_out = serialize_xhttp_base(
                        Some(&merged_dl),
                        None,
                        if path.is_empty() { None } else { Some(&path) },
                        None,
                    )?;
                    if let Some(addr) = dl_obj.get("address").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                        dl_out.insert("server".to_string(), Value::String(addr.to_string()));
                    }
                    if let Some(port) = dl_obj.get("port").and_then(Value::as_i64).filter(|&p| p > 0) {
                        dl_out.insert("server_port".to_string(), json!(port as u16));
                    }
                    let sec = dl_obj.get("security").and_then(Value::as_str).unwrap_or("");
                    if sec == "tls" {
                        if let Some(ts) = dl_obj.get("tls_settings").and_then(Value::as_object) {
                            let mut tls_m = Map::new();
                            tls_m.insert("enabled".to_string(), Value::Bool(true));
                            if let Some(sni) = ts.get("server_name").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                                tls_m.insert("server_name".to_string(), Value::String(sni.to_string()));
                            }
                            if ts.get("allow_insecure").and_then(Value::as_bool).unwrap_or(false) {
                                tls_m.insert("insecure".to_string(), Value::Bool(true));
                            }
                            let alpn_vec: Vec<String> = ts
                                .get("alpn")
                                .and_then(Value::as_array)
                                .map(|a| {
                                    a.iter()
                                        .filter_map(|v| v.as_str().map(str::to_string))
                                        .collect()
                                })
                                .unwrap_or_default();
                            if let Some(v) = listable_json(alpn_vec.clone()) {
                                tls_m.insert("alpn".to_string(), v);
                            }
                            if let Some(pins) = ts.get("pinned_peer_cert_sha256").and_then(Value::as_str) {
                                let hashes = parse_pinned_cert_sha256(pins);
                                if let Some(v) = listable_json(hashes) {
                                    tls_m.insert("certificate_sha256".to_string(), v);
                                }
                            }
                            let fp = ts.get("fingerprint").and_then(Value::as_str).unwrap_or("");
                            if !fp.is_empty() && get_alpn_version(&alpn_vec) != 3 {
                                tls_m.insert(
                                    "utls".to_string(),
                                    json!({ "enabled": true, "fingerprint": fp }),
                                );
                            }
                            dl_out.insert("tls".to_string(), Value::Object(tls_m));
                        }
                    } else if sec == "reality" {
                        if let Some(rs) = dl_obj.get("reality_settings").and_then(Value::as_object) {
                            let mut tls_m = Map::new();
                            tls_m.insert("enabled".to_string(), Value::Bool(true));
                            if let Some(sni) = rs.get("server_name").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                                tls_m.insert("server_name".to_string(), Value::String(sni.to_string()));
                            }
                            if let Some(fp) = rs.get("fingerprint").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                                tls_m.insert(
                                    "utls".to_string(),
                                    json!({ "enabled": true, "fingerprint": fp }),
                                );
                            }
                            let mut rm = Map::new();
                            rm.insert("enabled".to_string(), Value::Bool(true));
                            if let Some(pk) = rs.get("public_key").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                                rm.insert("public_key".to_string(), Value::String(pk.to_string()));
                            }
                            if let Some(sid) = rs.get("short_id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                                rm.insert("short_id".to_string(), Value::String(sid.to_string()));
                            }
                            let mut ks = rs
                                .get("key_share")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_ascii_lowercase();
                            if ks.is_empty() {
                                ks = get_reality_key_share(decoded);
                            }
                            if !ks.is_empty() {
                                rm.insert("key_share".to_string(), Value::String(ks));
                            }
                            tls_m.insert("reality".to_string(), Value::Object(rm));
                            dl_out.insert("tls".to_string(), Value::Object(tls_m));
                        }
                    }
                    map.insert("download".to_string(), Value::Object(dl_out));
                } else {
                    map.insert("download".to_string(), Value::Null);
                }
            } else {
                let base_fields = serialize_xhttp_base(
                    None,
                    if host.is_empty() { None } else { Some(&host) },
                    if path.is_empty() { None } else { Some(&path) },
                    None,
                )?;
                for (k, v) in base_fields {
                    map.insert(k, v);
                }
                if !mode.is_empty() {
                    map.insert("mode".to_string(), Value::String(mode));
                }
                map.insert("download".to_string(), Value::Null);
            }
            Ok(Some(Value::Object(map)))
        }
        other => Err(format!("unknown transport type: {other}")),
    }
}

/// Exact port of `h_ipv6_hint.go:ipv6Hint`.
pub fn ipv6_hint(link: &str) -> Option<bool> {
    let parsed = GoUrl::parse(link).ok()?;
    if parsed.scheme.is_empty() {
        return None;
    }
    match parsed.query_get("ipv6").to_ascii_lowercase().as_str() {
        "1" | "true" | "yes" | "on" => Some(true),
        "0" | "false" | "no" | "off" => Some(false),
        _ => None,
    }
}
