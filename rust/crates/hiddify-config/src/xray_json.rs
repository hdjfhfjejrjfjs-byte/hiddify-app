//! Exact pure-Rust port of `hiddify-core/v2/config/xray_json.go` + `libxray/share/generate_share.go`.
//!
//! Detects Xray JSON configs (object or array of objects) and converts their proxy outbounds into
//! share links ready for `hiddify_ray2sing::ray2singbox_value`, without requiring Go `libxray`.

use std::collections::{BTreeMap, HashSet};

use base64::Engine;
use serde_json::{Map, Value};

use hiddify_ray2sing::util::{
    fragment_escape, join_host_port, parse_go_query, query_escape, userinfo_escape, GoUrl,
};

const XRAY_SHARE_PROTOCOLS: &[&str] = &[
    "vless",
    "vmess",
    "trojan",
    "shadowsocks",
    "socks",
    "hysteria",
];

/// Returns the share links extracted from an Xray JSON config (or array of configs), or `None` if
/// `parsed` is not an Xray JSON document with supported proxy outbounds.
pub fn xray_json_share_links(parsed: &Value) -> Option<String> {
    let configs: Vec<&Map<String, Value>> = match parsed {
        Value::Object(map) => vec![map],
        Value::Array(arr) => {
            let mut list = Vec::with_capacity(arr.len());
            for item in arr {
                let obj = item.as_object()?;
                list.push(obj);
            }
            list
        }
        _ => return None,
    };

    let mut links: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut is_xray = false;

    for cfg in configs {
        let Some(Value::Array(outbounds)) = cfg.get("outbounds") else {
            continue;
        };
        for item in outbounds {
            let Some(outbound) = item.as_object() else {
                continue;
            };
            let protocol = outbound
                .get("protocol")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            if protocol.is_empty() || outbound.get("type").is_some_and(|v| !v.is_null()) {
                continue;
            }
            is_xray = true;
            if !XRAY_SHARE_PROTOCOLS.contains(&protocol) {
                continue;
            }
            let link = xray_outbound_share_link(outbound);
            if !link.is_empty() && seen.insert(link.clone()) {
                links.push(link);
            }
        }
    }

    if is_xray && !links.is_empty() {
        Some(links.join("\n"))
    } else {
        None
    }
}

fn xray_outbound_share_link(outbound: &Map<String, Value>) -> String {
    let mut flattened = outbound.clone();
    if let Some(Value::Object(settings)) = outbound.get("settings") {
        flattened.insert("settings".into(), Value::Object(flatten_xray_settings(settings)));
    }
    let mut xdrive: Option<Map<String, Value>> = None;
    if let Some(Value::Object(stream)) = outbound.get("streamSettings") {
        let normalized = normalize_xray_stream(stream);
        let (clean_stream, xd) = split_xdrive(normalized);
        flattened.insert("streamSettings".into(), Value::Object(clean_stream));
        xdrive = xd;
    }

    let Some(base_link) = generate_share_link(&flattened) else {
        return String::new();
    };
    let link = with_xdrive(
        &with_dial_mode(&with_cipher_suites(base_link.trim(), outbound), outbound),
        xdrive.as_ref(),
    );
    if link.starts_with("vmess://") {
        return vmess_uri_to_v2rayn(&link);
    }
    link
}

fn with_cipher_suites(link: &str, outbound: &Map<String, Value>) -> String {
    let suites = outbound
        .get("streamSettings")
        .and_then(|v| v.as_object())
        .and_then(|s| s.get("tlsSettings"))
        .and_then(|v| v.as_object())
        .and_then(|t| t.get("cipherSuites"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    with_query(link, "cipherSuites", suites)
}

fn with_dial_mode(link: &str, outbound: &Map<String, Value>) -> String {
    let mode = outbound
        .get("streamSettings")
        .and_then(|v| v.as_object())
        .and_then(|s| s.get("sockopt"))
        .and_then(|v| v.as_object())
        .and_then(|o| o.get("dialMode"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    with_query(link, "dialMode", mode)
}

fn with_query(link: &str, key: &str, value: &str) -> String {
    if link.is_empty() || value.is_empty() {
        return link.to_string();
    }
    let (base, frag) = match link.split_once('#') {
        Some((b, f)) => (b, Some(f)),
        None => (link, None),
    };
    let sep = if base.contains('?') { '&' } else { '?' };
    let mut out = format!("{base}{sep}{key}={}", query_escape(value));
    if let Some(f) = frag {
        out.push('#');
        out.push_str(f);
    }
    out
}

fn split_xdrive(mut stream: Map<String, Value>) -> (Map<String, Value>, Option<Map<String, Value>>) {
    let is_xdrive = stream
        .get("network")
        .and_then(|v| v.as_str())
        .is_some_and(|n| n.eq_ignore_ascii_case("xdrive"));
    if !is_xdrive {
        return (stream, None);
    }
    let mut settings = Map::new();
    if let Some(Value::Object(xs)) = stream.get("xdriveSettings") {
        for (k, v) in xs {
            settings.insert(k.clone(), v.clone());
        }
    }
    for key in ["address", "port"] {
        if let Some(v) = stream.get(key) {
            settings.insert(key.to_string(), v.clone());
        }
    }
    stream.insert("network".into(), Value::String("raw".into()));
    stream.shift_remove("xdriveSettings");
    stream.shift_remove("address");
    stream.shift_remove("port");
    (stream, Some(settings))
}

fn with_xdrive(link: &str, settings: Option<&Map<String, Value>>) -> String {
    let Some(settings) = settings else {
        return link.to_string();
    };
    if !link.starts_with("vless://") {
        return link.to_string();
    }
    let Ok(u) = GoUrl::parse(link) else {
        return String::new();
    };
    let Ok(content) = serde_json::to_string(settings) else {
        return String::new();
    };
    let mut query: BTreeMap<String, String> = BTreeMap::new();
    for (k, vals) in parse_go_query(&u.raw_query) {
        if let Some(first) = vals.into_iter().next() {
            query.entry(k).or_insert(first);
        }
    }
    query.insert("type".into(), "xdrive".into());
    query.remove("headerType");
    query.insert("xdrive".into(), content);

    let encoded_query = encode_sorted_query(&query);
    let mut out = format!("{}://", u.scheme);
    if !u.username.is_empty() {
        out.push_str(&userinfo_escape(&u.username));
        if u.has_password {
            out.push(':');
            out.push_str(&userinfo_escape(&u.password));
        }
        out.push('@');
    }
    out.push_str(&u.host);
    out.push_str(&u.path);
    if !encoded_query.is_empty() {
        out.push('?');
        out.push_str(&encoded_query);
    }
    if !u.fragment.is_empty() {
        out.push('#');
        out.push_str(&fragment_escape(&u.fragment));
    }
    out
}

fn vmess_uri_to_v2rayn(link: &str) -> String {
    let Ok(u) = GoUrl::parse(link) else {
        return String::new();
    };
    let mut fields: BTreeMap<String, String> = BTreeMap::new();
    fields.insert("v".into(), "2".into());
    fields.insert("add".into(), u.hostname.clone());
    fields.insert("port".into(), u.port_str.clone());
    fields.insert("id".into(), u.username.clone());
    fields.insert("aid".into(), "0".into());
    fields.insert("ps".into(), u.fragment.clone());

    for (k, vals) in parse_go_query(&u.raw_query) {
        if let Some(first) = vals.into_iter().next() {
            fields.insert(k.to_lowercase(), first);
        }
    }

    let net = fields.get("type").cloned().unwrap_or_default();
    let header_type = fields.get("headertype").cloned().unwrap_or_default();
    fields.insert("net".into(), net.clone());
    fields.insert("type".into(), header_type);

    let sec = fields.get("security").cloned().unwrap_or_default();
    let enc = fields.get("encryption").cloned().unwrap_or_default();
    fields.insert("tls".into(), sec);
    fields.insert("scy".into(), enc);

    if net == "grpc" && fields.get("path").map(|s| s.is_empty()).unwrap_or(true) {
        let sn = fields.get("servicename").cloned().unwrap_or_default();
        fields.insert("path".into(), sn);
    }
    for k in ["headertype", "security", "encryption"] {
        fields.remove(k);
    }
    let Ok(raw) = serde_json::to_vec(&fields) else {
        return String::new();
    };
    format!(
        "vmess://{}",
        base64::engine::general_purpose::STANDARD.encode(raw)
    )
}

fn normalize_xray_stream(stream: &Map<String, Value>) -> Map<String, Value> {
    let mut copied = stream.clone();
    let network = stream
        .get("network")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if (network.is_empty() || network == "tcp")
        && stream.contains_key("tcpSettings")
        && !stream.get("rawSettings").is_some_and(|v| !v.is_null())
    {
        if let Some(raw) = stream.get("tcpSettings").cloned() {
            copied.insert("network".into(), Value::String("raw".into()));
            copied.insert("rawSettings".into(), raw);
            copied.shift_remove("tcpSettings");
        }
    }
    if let Some(Value::Object(reality)) = stream.get("realitySettings") {
        let has_pw = reality.get("password").is_some_and(|v| !v.is_null());
        if !has_pw {
            if let Some(pk) = reality.get("publicKey").filter(|v| !v.is_null()) {
                let mut fixed = reality.clone();
                fixed.insert("password".into(), pk.clone());
                copied.insert("realitySettings".into(), Value::Object(fixed));
            }
        }
    }
    for key in [
        "wsSettings",
        "httpupgradeSettings",
        "xhttpSettings",
        "splithttpSettings",
    ] {
        let Some(Value::Object(transport)) = stream.get(key) else {
            continue;
        };
        if transport.get("host").is_some_and(|v| !v.is_null()) {
            continue;
        }
        if let Some(Value::Object(headers)) = transport.get("headers") {
            let mut found_host = None;
            for (name, val) in headers {
                if name.eq_ignore_ascii_case("host") {
                    if let Some(h) = val.as_str() {
                        found_host = Some(h.to_string());
                    }
                }
            }
            if let Some(h) = found_host {
                let mut fixed = transport.clone();
                fixed.insert("host".into(), Value::String(h));
                copied.insert(key.into(), Value::Object(fixed));
            }
        }
    }
    copied
}

fn flatten_xray_settings(settings: &Map<String, Value>) -> Map<String, Value> {
    let mut flat = settings.clone();
    for key in ["vnext", "servers"] {
        let Some(Value::Array(list)) = settings.get(key) else {
            continue;
        };
        if list.is_empty() {
            continue;
        }
        let Some(server) = list[0].as_object() else {
            continue;
        };
        flat.shift_remove(key);
        for (field, val) in server {
            if field != "users" {
                flat.insert(field.clone(), val.clone());
            }
        }
        if let Some(Value::Array(users)) = server.get("users") {
            if let Some(user) = users.first().and_then(|v| v.as_object()) {
                for (field, val) in user {
                    if field == "user" || field == "pass" {
                        continue;
                    }
                    flat.insert(field.clone(), val.clone());
                }
                if let Some(name) = user.get("user") {
                    flat.insert("user".into(), name.clone());
                    if let Some(pass) = user.get("pass") {
                        flat.insert("pass".into(), pass.clone());
                    }
                }
            }
        }
    }
    flat
}

// =========================================================================
// Pure-Rust `libxray/share/generate_share.go` + `hysteria2.go` equivalent
// =========================================================================

fn get_str<'a>(obj: &'a Map<String, Value>, key: &str) -> &'a str {
    obj.get(key).and_then(|v| v.as_str()).unwrap_or("")
}

fn get_u16(obj: &Map<String, Value>, key: &str) -> Option<u16> {
    match obj.get(key)? {
        Value::Number(n) => n.as_u64().and_then(|v| u16::try_from(v).ok()),
        Value::String(s) => s.parse::<u16>().ok(),
        _ => None,
    }
}

fn get_i64(obj: &Map<String, Value>, key: &str) -> Option<i64> {
    match obj.get(key)? {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => s.parse::<i64>().ok(),
        _ => None,
    }
}

fn get_outbound_name(outbound: &Map<String, Value>) -> String {
    let tag = get_str(outbound, "tag");
    if !tag.is_empty() {
        return tag.to_string();
    }
    get_str(outbound, "protocol").to_string()
}

fn is_ss_aead2022(cipher: &str) -> bool {
    matches!(
        cipher.to_ascii_lowercase().as_str(),
        "2022-blake3-aes-128-gcm"
            | "2022-blake3-aes-256-gcm"
            | "2022-blake3-chacha20-poly1305"
    )
}

fn escape_ss_userinfo(value: &str) -> String {
    query_escape(value).replace('+', "%20")
}

fn canonical_share_network(network: &str) -> Option<&'static str> {
    match network.to_ascii_lowercase().as_str() {
        "" | "raw" | "tcp" => Some("raw"),
        "kcp" | "mkcp" => Some("kcp"),
        "ws" | "websocket" => Some("ws"),
        "grpc" => Some("grpc"),
        "httpupgrade" => Some("httpupgrade"),
        "xhttp" | "splithttp" => Some("xhttp"),
        "hysteria" => Some("hysteria"),
        _ => None,
    }
}

fn generate_share_link(outbound: &Map<String, Value>) -> Option<String> {
    let protocol = get_str(outbound, "protocol");
    let settings = outbound.get("settings")?.as_object()?;
    let stream = outbound.get("streamSettings").and_then(|v| v.as_object());
    let name = get_outbound_name(outbound);

    if protocol == "hysteria" {
        return generate_hysteria2_share_link(outbound, settings, stream, &name);
    }

    let address = get_str(settings, "address");
    let port = get_u16(settings, "port").unwrap_or(0);
    if address.is_empty() {
        return None;
    }
    let host_port = join_host_port(address, &port.to_string());

    let mut query: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let (scheme, authority) = match protocol {
        "shadowsocks" => {
            let method = get_str(settings, "method");
            let password = get_str(settings, "password");
            if is_ss_aead2022(method) {
                let ui = format!(
                    "{}:{}",
                    escape_ss_userinfo(method),
                    escape_ss_userinfo(password)
                );
                ("ss", format!("{ui}@{host_port}"))
            } else {
                let encoded = base64::engine::general_purpose::STANDARD
                    .encode(format!("{method}:{password}"));
                ("ss", format!("{}@{host_port}", userinfo_escape(&encoded)))
            }
        }
        "vmess" => {
            let id = get_str(settings, "id");
            let security = get_str(settings, "security");
            if !security.is_empty() {
                add_q(&mut query, "encryption", security);
            }
            ("vmess", format!("{}@{host_port}", userinfo_escape(id)))
        }
        "vless" => {
            let id = get_str(settings, "id");
            let flow = get_str(settings, "flow");
            let enc = get_str(settings, "encryption");
            if !flow.is_empty() {
                add_q(&mut query, "flow", flow);
            }
            if !enc.is_empty() {
                add_q(&mut query, "encryption", enc);
            }
            ("vless", format!("{}@{host_port}", userinfo_escape(id)))
        }
        "socks" => {
            let user = get_str(settings, "user");
            let pass = get_str(settings, "pass");
            let encoded =
                base64::engine::general_purpose::STANDARD.encode(format!("{user}:{pass}"));
            ("socks", format!("{}@{host_port}", userinfo_escape(&encoded)))
        }
        "trojan" => {
            let password = get_str(settings, "password");
            (
                "trojan",
                format!("{}@{host_port}", userinfo_escape(password)),
            )
        }
        _ => return None,
    };

    if let Some(stream) = stream {
        append_stream_query(stream, &mut query);
    }

    Some(format_share_url(scheme, &authority, &query, &name))
}

fn generate_hysteria2_share_link(
    _outbound: &Map<String, Value>,
    settings: &Map<String, Value>,
    stream: Option<&Map<String, Value>>,
    name: &str,
) -> Option<String> {
    let version = get_i64(settings, "version").unwrap_or(0);
    let address = get_str(settings, "address").trim_matches(['[', ']']);
    let port = get_u16(settings, "port").unwrap_or(0);
    let stream = stream?;
    let sec = get_str(stream, "security");
    let hy_settings = stream.get("hysteriaSettings")?.as_object()?;
    let hy_ver = get_i64(hy_settings, "version").unwrap_or(0);
    if version != 2 || address.is_empty() || port == 0 || sec != "tls" || hy_ver != 2 {
        return None;
    }
    let net = get_str(stream, "method");
    let net = if !net.is_empty() {
        net
    } else {
        get_str(stream, "network")
    };
    if net != "hysteria" {
        return None;
    }

    let auth = get_str(hy_settings, "auth");
    let mut host_port = join_host_port(address, &port.to_string());
    let mut query: BTreeMap<String, Vec<String>> = BTreeMap::new();
    append_stream_query(stream, &mut query);
    query.remove("type");
    query.remove("security");
    query.remove("fm");

    if let Some(mask) = stream.get("finalmask").and_then(|v| v.as_object()) {
        if let Some(Value::Array(tcp)) = mask.get("tcp") {
            if !tcp.is_empty() {
                return None;
            }
        }
        if let Some(Value::Array(udp)) = mask.get("udp") {
            for (idx, entry) in udp.iter().enumerate() {
                let entry_obj = entry.as_object()?;
                let ty = get_str(entry_obj, "type");
                let entry_settings = entry_obj.get("settings")?.as_object()?;
                match ty {
                    "salamander" => {
                        let pw = get_str(entry_settings, "password");
                        if idx != 0 || pw.len() < 4 {
                            return None;
                        }
                        set_q(&mut query, "obfs", "salamander");
                        set_q(&mut query, "obfs-password", pw);
                    }
                    "udphop" => {
                        if idx != udp.len() - 1 {
                            return None;
                        }
                        let ports = get_str(entry_settings, "ports");
                        if !ports.is_empty() {
                            host_port = join_host_port(address, ports);
                        }
                        if let Some(interval) = entry_settings.get("interval") {
                            let iv = match interval {
                                Value::Number(n) => n.as_i64(),
                                Value::String(s) => s.parse::<i64>().ok(),
                                _ => None,
                            };
                            if let Some(iv) = iv {
                                if iv >= 5 && iv != 30 {
                                    set_q(&mut query, "hop-interval", &iv.to_string());
                                }
                            }
                        }
                    }
                    _ => return None,
                }
            }
        }
    }

    let authority = if auth.is_empty() {
        host_port
    } else {
        format!("{}@{host_port}", userinfo_escape(auth))
    };
    Some(format_share_url("hysteria2", &authority, &query, name))
}

fn append_stream_query(stream: &Map<String, Value>, query: &mut BTreeMap<String, Vec<String>>) {
    let mut network = get_str(stream, "network");
    let method = get_str(stream, "method");
    if !method.is_empty() {
        network = method;
    }
    let network = canonical_share_network(network).unwrap_or(if network.is_empty() {
        "raw"
    } else {
        network
    });

    let share_network = if network == "raw" { "tcp" } else { network };
    add_q(query, "type", share_network);

    let security = get_str(stream, "security");
    let sec_val = if security.is_empty() { "none" } else { security };
    add_q(query, "security", sec_val);

    match network {
        "raw" => {
            let raw = stream
                .get("rawSettings")
                .or_else(|| stream.get("tcpSettings"))
                .and_then(|v| v.as_object());
            if let Some(raw) = raw {
                if let Some(header) = raw.get("header").and_then(|v| v.as_object()) {
                    let htype = get_str(header, "type");
                    if !htype.is_empty() {
                        add_q(query, "headerType", htype);
                        if let Some(req) = header.get("request").and_then(|v| v.as_object()) {
                            let paths = string_or_array(req.get("path"));
                            if !paths.is_empty() {
                                add_q(query, "path", &paths.join(","));
                            }
                            if let Some(hdrs) = req.get("headers").and_then(|v| v.as_object()) {
                                let hosts = hdrs
                                    .iter()
                                    .find(|(k, _)| k.eq_ignore_ascii_case("host"))
                                    .map(|(_, v)| string_or_array(Some(v)))
                                    .unwrap_or_default();
                                if !hosts.is_empty() {
                                    add_q(query, "host", &hosts.join(","));
                                }
                            }
                        }
                    }
                }
            }
        }
        "kcp" => {
            if let Some(kcp) = stream.get("kcpSettings").and_then(|v| v.as_object()) {
                if let Some(mtu) = get_i64(kcp, "mtu") {
                    add_q(query, "mtu", &mtu.to_string());
                }
                if let Some(tti) = get_i64(kcp, "tti") {
                    add_q(query, "tti", &tti.to_string());
                }
            }
        }
        "ws" => {
            if let Some(ws) = stream.get("wsSettings").and_then(|v| v.as_object()) {
                let path = get_str(ws, "path");
                if !path.is_empty() {
                    add_q(query, "path", path);
                }
                let host = get_str(ws, "host");
                if !host.is_empty() {
                    add_q(query, "host", host);
                }
            }
        }
        "grpc" => {
            if let Some(grpc) = stream.get("grpcSettings").and_then(|v| v.as_object()) {
                let multi = grpc
                    .get("multiMode")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false);
                add_q(query, "mode", if multi { "multi" } else { "gun" });
                let sn = get_str(grpc, "serviceName");
                if !sn.is_empty() {
                    add_q(query, "serviceName", sn);
                }
                let auth = get_str(grpc, "authority");
                if !auth.is_empty() {
                    add_q(query, "authority", auth);
                }
            }
        }
        "httpupgrade" => {
            if let Some(hu) = stream
                .get("httpupgradeSettings")
                .and_then(|v| v.as_object())
            {
                let host = get_str(hu, "host");
                if !host.is_empty() {
                    add_q(query, "host", host);
                }
                let path = get_str(hu, "path");
                if !path.is_empty() {
                    add_q(query, "path", path);
                }
            }
        }
        "xhttp" => {
            let xhttp = stream
                .get("xhttpSettings")
                .or_else(|| stream.get("splithttpSettings"))
                .and_then(|v| v.as_object());
            if let Some(xh) = xhttp {
                let host = get_str(xh, "host");
                if !host.is_empty() {
                    add_q(query, "host", host);
                }
                let path = get_str(xh, "path");
                if !path.is_empty() {
                    add_q(query, "path", path);
                }
                let mode = get_str(xh, "mode");
                if !mode.is_empty() {
                    add_q(query, "mode", mode);
                }
                if let Some(extra) = xh.get("extra").filter(|v| !v.is_null()) {
                    if let Ok(s) = serde_json::to_string(extra) {
                        add_q(query, "extra", &s);
                    }
                }
            }
        }
        _ => {}
    }

    match security {
        "tls" => {
            if let Some(tls) = stream.get("tlsSettings").and_then(|v| v.as_object()) {
                let fp = get_str(tls, "fingerprint");
                if !fp.is_empty() {
                    add_q(query, "fp", fp);
                }
                let sni = get_str(tls, "serverName");
                if !sni.is_empty() {
                    add_q(query, "sni", sni);
                }
                let alpn = string_or_array(tls.get("alpn"));
                if !alpn.is_empty() {
                    add_q(query, "alpn", &alpn.join(","));
                }
                let ech = get_str(tls, "echConfigList");
                if !ech.is_empty() {
                    add_q(query, "ech", ech);
                }
                let pcs = get_str(tls, "pinnedPeerCertSha256");
                if !pcs.is_empty() {
                    add_q(query, "pcs", pcs);
                }
                let vcn = get_str(tls, "verifyPeerCertByName");
                if !vcn.is_empty() {
                    add_q(query, "vcn", vcn);
                }
            }
        }
        "reality" => {
            if let Some(reality) = stream.get("realitySettings").and_then(|v| v.as_object()) {
                let fp = get_str(reality, "fingerprint");
                if !fp.is_empty() {
                    add_q(query, "fp", fp);
                }
                let sni = get_str(reality, "serverName");
                if !sni.is_empty() {
                    add_q(query, "sni", sni);
                }
                let pbk = {
                    let p = get_str(reality, "password");
                    if !p.is_empty() {
                        p
                    } else {
                        get_str(reality, "publicKey")
                    }
                };
                if !pbk.is_empty() {
                    add_q(query, "pbk", pbk);
                }
                let sid = get_str(reality, "shortId");
                if !sid.is_empty() {
                    add_q(query, "sid", sid);
                }
                let pqv = get_str(reality, "mldsa65Verify");
                if !pqv.is_empty() {
                    add_q(query, "pqv", pqv);
                }
                let spx = get_str(reality, "spiderX");
                if !spx.is_empty() {
                    add_q(query, "spx", spx);
                }
            }
        }
        _ => {}
    }

    if let Some(fm) = stream.get("finalmask").filter(|v| !v.is_null()) {
        if let Ok(s) = serde_json::to_string(fm) {
            add_q(query, "fm", &s);
        }
    }
}

fn string_or_array(v: Option<&Value>) -> Vec<String> {
    match v {
        Some(Value::String(s)) if !s.is_empty() => vec![s.clone()],
        Some(Value::Array(arr)) => arr
            .iter()
            .filter_map(|x| x.as_str().map(|s| s.to_string()))
            .collect(),
        _ => Vec::new(),
    }
}

fn add_q(query: &mut BTreeMap<String, Vec<String>>, key: &str, value: &str) {
    query
        .entry(key.to_string())
        .or_default()
        .push(value.to_string());
}

fn set_q(query: &mut BTreeMap<String, Vec<String>>, key: &str, value: &str) {
    query.insert(key.to_string(), vec![value.to_string()]);
}

fn encode_sorted_query(query: &BTreeMap<String, String>) -> String {
    let mut parts = Vec::with_capacity(query.len());
    for (k, v) in query {
        parts.push(format!("{}={}", query_escape(k), query_escape(v)));
    }
    parts.join("&")
}

fn format_share_url(
    scheme: &str,
    authority: &str,
    query: &BTreeMap<String, Vec<String>>,
    fragment: &str,
) -> String {
    let mut out = format!("{scheme}://{authority}");
    if !query.is_empty() {
        let mut parts = Vec::new();
        for (k, vals) in query {
            let ek = query_escape(k).replace('+', "%20");
            for v in vals {
                let ev = query_escape(v).replace('+', "%20");
                parts.push(format!("{ek}={ev}"));
            }
        }
        out.push('?');
        out.push_str(&parts.join("&"));
    }
    if !fragment.is_empty() {
        out.push('#');
        out.push_str(&fragment_escape(fragment));
    }
    out
}
