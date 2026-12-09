//! Standard proxy protocol parsers matching `vless.go`, `vmess.go`, `trojan.go`,
//! `shadowsocks.go`, `socks.go`, `http.go`, `direct.go`, `ssh.go`, `hysteria.go`,
//! `hysteria2.go`, `tuic.go`, `anytls.go`, `naive.go`, `snell.go`, `mieru.go`,
//! `beepass.go`, `psiphon.go`, and `tor.go`.

use std::collections::BTreeMap;

use serde_json::{json, Map, Value};

use crate::common::{
    get_mux_options, get_reality_options, get_tls_options, get_transport_options,
    insert_dialer_options, is_reality,
};
use crate::finalmask::apply_hysteria2_final_mask;
use crate::util::{
    decode_base64_fault_tolerant, format_go_duration_ns, get_one_of, get_one_of_n,
    http_header_json, is_ip_only, join_host_port, legacy_listable_json, listable_json, parse_url,
    split_list, to_bool, to_int, to_uint16, GoUrl,
};
use crate::warp_masque::psiphon_scanner;

pub fn decode_vmess(vmess_config: &str) -> Result<BTreeMap<String, String>, String> {
    let vmess_data = vmess_config
        .split_once("://")
        .map(|(_, rest)| rest)
        .unwrap_or(vmess_config);
    let decoded_data = decode_base64_fault_tolerant(vmess_data)?;
    let val: Value = serde_json::from_str(&decoded_data).map_err(|e| format!("vmess json: {e}"))?;
    let obj = val
        .as_object()
        .ok_or_else(|| "vmess: expected JSON object".to_string())?;
    let mut map = BTreeMap::new();
    for (k, v) in obj {
        match v {
            Value::Null => continue,
            Value::String(s) => {
                map.insert(k.clone(), s.clone());
            }
            Value::Number(n) => {
                if let Some(i) = n.as_i64() {
                    map.insert(k.clone(), i.to_string());
                } else if let Some(f) = n.as_f64() {
                    map.insert(k.clone(), (f as i64).to_string());
                }
            }
            Value::Bool(b) => {
                map.insert(k.clone(), b.to_string());
            }
            other => {
                map.insert(k.clone(), other.to_string());
            }
        }
    }
    Ok(map)
}

pub fn vless_singbox(vless_url: &str) -> Result<Value, String> {
    let mut u = parse_url(vless_url, 443)?;
    let transport = get_transport_options(&mut u.params)?;
    let mut tls_opt = get_tls_options(&u.params);
    if let Some(ref mut tls_m) = tls_opt {
        if is_reality(&u.params) {
            tls_m.insert("reality".to_string(), get_reality_options(&u.params));
        }
    }
    let mut encryption = u.params.get("encryption").cloned().unwrap_or_default();
    if encryption == "none" {
        encryption.clear();
    }
    let mut packet_encoding = u.params.get("packetencoding").cloned().unwrap_or_default();
    if packet_encoding.is_empty() {
        packet_encoding = "xudp".to_string();
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("vless".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, &u.params);
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    obj.insert("uuid".to_string(), Value::String(u.username));
    if let Some(flow) = u.params.get("flow").filter(|s| !s.is_empty()) {
        obj.insert("flow".to_string(), Value::String(flow.clone()));
    }
    if !encryption.is_empty() {
        obj.insert("encryption".to_string(), Value::String(encryption));
    }
    if let Some(tls_m) = tls_opt {
        obj.insert("tls".to_string(), Value::Object(tls_m));
    }
    if let Some(mux) = get_mux_options(&u.params) {
        obj.insert("multiplex".to_string(), mux);
    }
    if let Some(t) = transport {
        obj.insert("transport".to_string(), t);
    }
    obj.insert(
        "packet_encoding".to_string(),
        Value::String(packet_encoding),
    );
    Ok(Value::Object(obj))
}

pub fn vmess_singbox(vmess_url: &str) -> Result<Value, String> {
    let mut decoded = decode_vmess(vmess_url)?;
    let port = to_uint16(decoded.get("port").map(String::as_str).unwrap_or(""), 443);
    let transport = get_transport_options(&mut decoded)?;
    let security = decoded
        .get("scy")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| "auto".to_string());
    let packet_encoding = decoded
        .get("packetEncoding")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| "xudp".to_string());
    let mut tls_opt = get_tls_options(&decoded);
    if let Some(ref mut tls_m) = tls_opt {
        if is_reality(&decoded) {
            tls_m.insert("reality".to_string(), get_reality_options(&decoded));
        }
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("vmess".to_string()));
    obj.insert(
        "tag".to_string(),
        Value::String(decoded.get("ps").cloned().unwrap_or_default()),
    );
    insert_dialer_options(&mut obj, &decoded);
    obj.insert(
        "server".to_string(),
        Value::String(decoded.get("add").cloned().unwrap_or_default()),
    );
    obj.insert("server_port".to_string(), json!(port));
    obj.insert(
        "uuid".to_string(),
        Value::String(decoded.get("id").cloned().unwrap_or_default()),
    );
    obj.insert("security".to_string(), Value::String(security));
    let aid = decoded.get("aid").map(|s| to_int(s)).unwrap_or(0);
    if aid != 0 {
        obj.insert("alter_id".to_string(), json!(aid));
    }
    obj.insert("authenticated_length".to_string(), Value::Bool(true));
    if let Some(tls_m) = tls_opt {
        obj.insert("tls".to_string(), Value::Object(tls_m));
    }
    obj.insert(
        "packet_encoding".to_string(),
        Value::String(packet_encoding),
    );
    if let Some(mux) = get_mux_options(&decoded) {
        obj.insert("multiplex".to_string(), mux);
    }
    if let Some(t) = transport {
        obj.insert("transport".to_string(), t);
    }
    Ok(Value::Object(obj))
}

pub fn trojan_singbox(trojan_url: &str) -> Result<Value, String> {
    let mut u = parse_url(trojan_url, 443)?;
    if !u.params.contains_key("security")
        && u.params.get("tls").map(String::as_str).unwrap_or("").is_empty()
    {
        u.params.insert("security".to_string(), "tls".to_string());
    }
    let transport = get_transport_options(&mut u.params)?;
    let mut tls_opt = get_tls_options(&u.params);
    if let Some(ref mut tls_m) = tls_opt {
        if is_reality(&u.params) {
            tls_m.insert("reality".to_string(), get_reality_options(&u.params));
        }
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("trojan".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, &u.params);
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    obj.insert("password".to_string(), Value::String(u.username));
    if let Some(tls_m) = tls_opt {
        obj.insert("tls".to_string(), Value::Object(tls_m));
    }
    if let Some(mux) = get_mux_options(&u.params) {
        obj.insert("multiplex".to_string(), mux);
    }
    if let Some(t) = transport {
        obj.insert("transport".to_string(), t);
    }
    Ok(Value::Object(obj))
}

pub fn shadowsocks_singbox(ss_url: &str) -> Result<Value, String> {
    let u = parse_url(ss_url, 443)?;
    let (method, pass) = if u.password.is_empty() {
        ("none".to_string(), u.username)
    } else {
        (u.username, u.password)
    };
    let plugin_raw = u.params.get("plugin").map(String::as_str).unwrap_or("");
    let (plugin, mut plugin_opts) = match plugin_raw.split_once(';') {
        Some((p, o)) => (p.to_string(), o.to_string()),
        None => (plugin_raw.to_string(), String::new()),
    };
    if plugin_opts.is_empty() {
        if let Some(po) = u.params.get("pluginopts") {
            plugin_opts = po.clone();
        }
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("shadowsocks".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    obj.insert("method".to_string(), Value::String(method));
    if !pass.is_empty() {
        obj.insert("password".to_string(), Value::String(pass));
    }
    if !plugin.is_empty() {
        obj.insert("plugin".to_string(), Value::String(plugin));
    }
    if !plugin_opts.is_empty() {
        obj.insert("plugin_opts".to_string(), Value::String(plugin_opts));
    }
    if to_bool(u.params.get("uot").map(String::as_str).unwrap_or(""), false) {
        obj.insert("udp_over_tcp".to_string(), Value::Bool(true));
    }
    Ok(Value::Object(obj))
}

pub fn socks_singbox(url_str: &str) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("socks".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    if u.port != 0 {
        obj.insert("server_port".to_string(), json!(u.port));
    }
    if let Some(ver) = get_one_of(&u.params, &["v", "ver", "version"]) {
        if !ver.is_empty() {
            obj.insert("version".to_string(), Value::String(ver.to_string()));
        }
    }
    if !u.username.is_empty() {
        obj.insert("username".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    Ok(Value::Object(obj))
}

pub fn http_singbox(url_str: &str, force_tls: bool) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    if u.port == 0 {
        return Err(format!("not an HTTP proxy, it has no port: {url_str}"));
    }
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("http".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if !u.username.is_empty() {
        obj.insert("username".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    if let Some(path) = get_one_of(&u.params, &["path"]).filter(|s| !s.is_empty()) {
        obj.insert("path".to_string(), Value::String(path.to_string()));
    }
    let has_tls = force_tls || get_one_of(&u.params, &["tls", "sni", "insecure"]).is_some();
    if has_tls {
        let mut tls_m = Map::new();
        tls_m.insert("enabled".to_string(), Value::Bool(true));
        if let Some(sni) = get_one_of(&u.params, &["sni"]).filter(|s| !s.is_empty()) {
            tls_m.insert("server_name".to_string(), Value::String(sni.to_string()));
        }
        if let Some(ins) = get_one_of(&u.params, &["insecure"]) {
            if ins != "0" {
                tls_m.insert("insecure".to_string(), Value::Bool(true));
            }
        }
        obj.insert("tls".to_string(), Value::Object(tls_m));
    }
    Ok(Value::Object(obj))
}

pub fn direct_singbox(url_str: &str) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("direct".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, &u.params);
    Ok(Value::Object(obj))
}

pub fn ssh_singbox(ssh_url: &str) -> Result<Value, String> {
    let u = parse_url(ssh_url, 22)?;
    let prefix = "-----BEGIN OPENSSH PRIVATE KEY-----";
    let suffix = "-----END OPENSSH PRIVATE KEY-----";

    let pk_raw = u.params.get("pk").map(String::as_str).unwrap_or("");
    let mut privkeys: Vec<String> = if pk_raw.is_empty() {
        Vec::new()
    } else {
        pk_raw.split(',').map(str::to_string).collect()
    };
    for pk in &mut privkeys {
        if pk.contains("-----BEGIN ") && !pk.contains(prefix) {
            *pk = format!("{}\n", pk.trim());
        } else {
            let body = pk.replace(prefix, "").replace(suffix, "");
            *pk = format!("{prefix}\n{}\n{suffix}\n", body.trim());
        }
    }

    let hk_raw = u.params.get("hk").map(String::as_str).unwrap_or("");
    let hostkeys: Vec<String> = hk_raw.split(',').map(str::to_string).collect();

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("ssh".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if !u.username.is_empty() {
        obj.insert("user".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    if let Some(v) = listable_json(privkeys) {
        obj.insert("private_key".to_string(), v);
    }
    // Go: strings.Split("", ",") produces []string{""} which is len 1 -> `host_key: ""`!
    if let Some(v) = listable_json(hostkeys) {
        obj.insert("host_key".to_string(), v);
    }
    obj.insert("udp_over_tcp".to_string(), Value::Bool(true));
    Ok(Value::Object(obj))
}

pub fn hysteria_singbox(hy_url: &str) -> Result<Value, String> {
    let u = parse_url(hy_url, 443)?;
    let sni = get_one_of_n(&u.params, "", &["peer", "sni"]);

    let mut tls_m = Map::new();
    tls_m.insert("enabled".to_string(), Value::Bool(true));
    if is_ip_only(sni) {
        tls_m.insert("disable_sni".to_string(), Value::Bool(true));
    }
    if !sni.is_empty() {
        tls_m.insert("server_name".to_string(), Value::String(sni.to_string()));
    }
    if u.params.get("insecure").map(String::as_str) == Some("1") {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    if let Some(alpn) = u.params.get("alpn").filter(|s| !s.is_empty()) {
        let alpn_vec: Vec<String> = alpn.split(',').map(str::to_string).collect();
        if let Some(v) = listable_json(alpn_vec) {
            tls_m.insert("alpn".to_string(), v);
        }
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String(u.scheme));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if let Some(pr) = legacy_listable_json(u.port_ranges) {
        obj.insert("server_ports".to_string(), pr);
    }
    if let Ok(up) = u
        .params
        .get("upmbps")
        .map(String::as_str)
        .unwrap_or("")
        .parse::<i64>()
    {
        if up != 0 {
            obj.insert("up_mbps".to_string(), json!(up));
        }
    }
    if let Ok(down) = u
        .params
        .get("downmbps")
        .map(String::as_str)
        .unwrap_or("")
        .parse::<i64>()
    {
        if down != 0 {
            obj.insert("down_mbps".to_string(), json!(down));
        }
    }
    let mut obfs = get_one_of_n(&u.params, "", &["obfsparam", "obfspassword"]).to_string();
    if obfs.is_empty() {
        if let Some(o) = u.params.get("obfs") {
            if !o.is_empty() && o != "xplus" && o != "none" && o != "plain" {
                obfs = o.clone();
            }
        }
    }
    if !obfs.is_empty() {
        obj.insert("obfs".to_string(), Value::String(obfs));
    }
    if let Some(auth) = u.params.get("auth").filter(|s| !s.is_empty()) {
        obj.insert("auth_str".to_string(), Value::String(auth.clone()));
    }
    obj.insert("tls".to_string(), Value::Object(tls_m));
    Ok(Value::Object(obj))
}

pub fn hysteria2_singbox(hy2_url: &str) -> Result<Value, String> {
    let u = parse_url(hy2_url, 443)?;
    let decoded = &u.params;

    let mut obfs_opt = None;
    if let Some(obfs) = decoded.get("obfs") {
        let lower = obfs.to_ascii_lowercase();
        if !lower.is_empty() && lower != "none" && lower != "plain" {
            let mut om = Map::new();
            om.insert("type".to_string(), Value::String(lower));
            if let Some(pw) = decoded.get("obfspassword").filter(|s| !s.is_empty()) {
                om.insert("password".to_string(), Value::String(pw.clone()));
            }
            obfs_opt = Some(Value::Object(om));
        }
    }

    let has_ech = decoded
        .get("ech")
        .map(|v| v != "0")
        .unwrap_or(false);

    let sni = decoded
        .get("sni")
        .filter(|s| !s.is_empty())
        .or_else(|| decoded.get("hostname"))
        .cloned()
        .unwrap_or_default();

    let mut pass = u.username;
    if !u.password.is_empty() {
        pass.push(':');
        pass.push_str(&u.password);
    }

    let mut tls_m = Map::new();
    tls_m.insert("enabled".to_string(), Value::Bool(true));
    if is_ip_only(&sni) {
        tls_m.insert("disable_sni".to_string(), Value::Bool(true));
    }
    if !sni.is_empty() {
        tls_m.insert("server_name".to_string(), Value::String(sni));
    }
    if decoded.get("insecure").map(String::as_str) == Some("1") {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    if has_ech {
        tls_m.insert("ech".to_string(), json!({ "enabled": true }));
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("hysteria2".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if let Some(pr) = legacy_listable_json(u.port_ranges) {
        obj.insert("server_ports".to_string(), pr);
    }
    if let Some(ob) = obfs_opt {
        obj.insert("obfs".to_string(), ob);
    }
    if !pass.is_empty() {
        obj.insert("password".to_string(), Value::String(pass));
    }
    obj.insert("tls".to_string(), Value::Object(tls_m));

    apply_hysteria2_final_mask(hy2_url, &mut obj)?;

    Ok(Value::Object(obj))
}

pub fn tuic_singbox(tuic_url: &str) -> Result<Value, String> {
    let u = parse_url(tuic_url, 443)?;
    let decoded = &u.params;
    let has_ech = decoded.get("ech").map(|v| v != "0").unwrap_or(false);
    let sni = decoded.get("sni").cloned().unwrap_or_default();

    let mut tls_m = Map::new();
    tls_m.insert("enabled".to_string(), Value::Bool(true));
    if sni.is_empty() {
        tls_m.insert("disable_sni".to_string(), Value::Bool(true));
    } else {
        tls_m.insert("server_name".to_string(), Value::String(sni));
    }
    if decoded.get("allowinsecure").map(String::as_str) == Some("1")
        || decoded.get("insecure").map(String::as_str) == Some("1")
    {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    let alpn_vec: Vec<String> = get_one_of_n(decoded, "h3,spdy/3.1", &["alpn"])
        .split(',')
        .map(str::to_string)
        .collect();
    if let Some(v) = listable_json(alpn_vec) {
        tls_m.insert("alpn".to_string(), v);
    }
    if has_ech {
        tls_m.insert("ech".to_string(), json!({ "enabled": true }));
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("tuic".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if !u.username.is_empty() {
        obj.insert("uuid".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    if let Some(cc) = decoded.get("congestioncontrol").filter(|s| !s.is_empty()) {
        obj.insert("congestion_control".to_string(), Value::String(cc.clone()));
    }
    if let Some(urm) = decoded.get("udprelaymode").filter(|s| !s.is_empty()) {
        obj.insert("udp_relay_mode".to_string(), Value::String(urm.clone()));
    }
    obj.insert(
        "heartbeat".to_string(),
        Value::String(format_go_duration_ns(10_000_000_000)),
    );
    obj.insert("tls".to_string(), Value::Object(tls_m));
    Ok(Value::Object(obj))
}

pub fn juicity_singbox(juicity_url: &str) -> Result<Value, String> {
    let u = parse_url(juicity_url, 443)?;
    let decoded = &u.params;
    let mut sni = get_one_of_n(decoded, "", &["sni", "peer"]).to_string();
    if sni.is_empty() && !is_ip_only(&u.hostname) {
        sni = u.hostname.clone();
    }
    let insecure = to_bool(
        get_one_of_n(decoded, "", &["allowinsecure", "allow_insecure", "insecure"]),
        false,
    );
    let pinned = get_one_of_n(
        decoded,
        "",
        &["pinned_certchain_sha256", "pinnedcertchainsha256"],
    )
    .to_string();
    let underlay = to_bool(get_one_of_n(decoded, "", &["underlay"]), false);

    let mut tls_m = Map::new();
    tls_m.insert("enabled".to_string(), Value::Bool(true));
    if sni.is_empty() {
        tls_m.insert("disable_sni".to_string(), Value::Bool(true));
    } else {
        tls_m.insert("server_name".to_string(), Value::String(sni));
    }
    if insecure {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    let alpn_raw = get_one_of_n(decoded, "", &["alpn"]);
    if !alpn_raw.is_empty() {
        let alpn_vec: Vec<String> = alpn_raw
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect();
        if let Some(v) = listable_json(alpn_vec) {
            tls_m.insert("alpn".to_string(), v);
        }
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("juicity".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if !u.username.is_empty() {
        obj.insert("uuid".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    let cc = get_one_of_n(decoded, "", &["congestion_control", "congestioncontrol"]);
    if !cc.is_empty() {
        obj.insert("congestion_control".to_string(), Value::String(cc.to_string()));
    }
    if !pinned.is_empty() {
        obj.insert(
            "pinned_certchain_sha256".to_string(),
            Value::String(pinned),
        );
    }
    if underlay {
        obj.insert("underlay".to_string(), Value::Bool(true));
    }
    obj.insert("tls".to_string(), Value::Object(tls_m));
    Ok(Value::Object(obj))
}

pub fn shadowquic_singbox(sq_url: &str) -> Result<Value, String> {
    let u = parse_url(sq_url, 443)?;
    if u.username.is_empty() || u.password.is_empty() {
        return Err("shadowquic: missing username or password".to_string());
    }
    let decoded = &u.params;
    let sni = get_one_of_n(decoded, "", &["sni", "server_name", "peer"]);
    let cc = get_one_of_n(
        decoded,
        "",
        &["congestion_control", "congestioncontrol", "cc"],
    )
    .to_ascii_lowercase();
    let udp_over_stream = if let Some(mode) = get_one_of(decoded, &["udp_mode", "udpmode"]) {
        !mode.eq_ignore_ascii_case("datagram")
    } else {
        to_bool(
            get_one_of_n(decoded, "1", &["udp_over_stream", "udpoverstream", "uos"]),
            true,
        )
    };
    let zero_rtt = get_one_of(
        decoded,
        &["zero_rtt", "zero_rtt_handshake", "zerortt", "0rtt"],
    )
    .is_some_and(|v| v != "0" && !v.eq_ignore_ascii_case("false"));

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("shadowquic".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, decoded);
    if !u.hostname.is_empty() {
        obj.insert("server".to_string(), Value::String(u.hostname));
    }
    if u.port != 0 {
        obj.insert("server_port".to_string(), json!(u.port));
    }
    obj.insert("username".to_string(), Value::String(u.username));
    obj.insert("password".to_string(), Value::String(u.password));
    if !sni.is_empty() {
        obj.insert("server_name".to_string(), Value::String(sni.to_string()));
    }
    let alpn_raw = get_one_of_n(decoded, "", &["alpn"]);
    if !alpn_raw.is_empty() {
        let alpn_vec: Vec<String> = alpn_raw
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect();
        if let Some(v) = listable_json(alpn_vec) {
            obj.insert("alpn".to_string(), v);
        }
    }
    if !cc.is_empty() {
        obj.insert("congestion_control".to_string(), Value::String(cc));
    }
    if udp_over_stream {
        obj.insert("udp_over_stream".to_string(), Value::Bool(true));
    }
    if zero_rtt {
        obj.insert("zero_rtt_handshake".to_string(), Value::Bool(true));
    }
    Ok(Value::Object(obj))
}

fn goose_relay_script_ids(value: &str) -> Vec<String> {
    let mut ids = split_list(value);
    for id in &mut ids {
        if let Some((_, after)) = id.split_once("/macros/s/") {
            let extracted = after.split('/').next().unwrap_or(after);
            *id = extracted.to_string();
        }
    }
    ids
}

pub fn gooserelay_singbox(link: &str) -> Result<Value, String> {
    let u = parse_url(link, 443)?;
    let parsed = GoUrl::parse(link)?;
    let mut tunnel_key = get_one_of_n(&u.params, "", &["key", "tunnel_key"]).to_string();
    if tunnel_key.is_empty() && !parsed.username.is_empty() {
        tunnel_key = parsed.username;
    }
    let tunnel_key = tunnel_key.trim().to_string();
    let mut google_host = get_one_of_n(&u.params, "", &["google_host"]).to_string();
    if google_host.is_empty() && !u.hostname.is_empty() {
        google_host = join_host_port(&u.hostname, &u.port.to_string());
    }
    let script_keys = goose_relay_script_ids(get_one_of_n(
        &u.params,
        "",
        &["script", "scripts", "script_keys", "script_key"],
    ));
    let sni = split_list(get_one_of_n(&u.params, "", &["sni"]));

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("gooserelay".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    if !script_keys.is_empty() {
        obj.insert("script_keys".to_string(), json!(script_keys));
    }
    if !tunnel_key.is_empty() {
        obj.insert("tunnel_key".to_string(), Value::String(tunnel_key));
    }
    if !google_host.is_empty() {
        obj.insert("google_host".to_string(), Value::String(google_host));
    }
    if !sni.is_empty() {
        obj.insert("sni".to_string(), json!(sni));
    }
    Ok(Value::Object(obj))
}
pub fn anytls_singbox(anytls_url: &str) -> Result<Value, String> {
    let u = parse_url(anytls_url, 443)?;
    let decoded = &u.params;
    let mut password = u.username;
    if !u.password.is_empty() {
        password.push(':');
        password.push_str(&u.password);
    }
    let mut sni = get_one_of_n(decoded, "", &["sni", "peer"]).to_string();
    if sni.is_empty() && !is_ip_only(&u.hostname) {
        sni = u.hostname.clone();
    }
    let mut tls_m = Map::new();
    tls_m.insert("enabled".to_string(), Value::Bool(true));
    if !sni.is_empty() {
        tls_m.insert("server_name".to_string(), Value::String(sni));
    }
    if to_bool(decoded.get("insecure").map(String::as_str).unwrap_or(""), false)
        || to_bool(
            decoded.get("allowinsecure").map(String::as_str).unwrap_or(""),
            false,
        )
    {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    if let Some(fp) = decoded.get("fp").filter(|s| !s.is_empty()) {
        tls_m.insert(
            "utls".to_string(),
            json!({ "enabled": true, "fingerprint": fp }),
        );
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("anytls".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, decoded);
    // anytls refuses tcp_fast_open
    obj.remove("tcp_fast_open");
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    obj.insert("tls".to_string(), Value::Object(tls_m));
    if !password.is_empty() {
        obj.insert("password".to_string(), Value::String(password));
    }
    Ok(Value::Object(obj))
}

fn get_http_headers_naive(header: &str) -> BTreeMap<String, Vec<String>> {
    let mut res: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for raw in header.split(',') {
        if let Some((k, v)) = raw.split_once(':') {
            res.entry(k.to_string()).or_default().push(v.to_string());
        }
    }
    res
}

pub fn naive_singbox(naive_url: &str) -> Result<Value, String> {
    let mut u = parse_url(naive_url, 443)?;
    if u.params
        .get("security")
        .map(String::as_str)
        .unwrap_or("")
        .is_empty()
    {
        u.params.insert("security".to_string(), "tls".to_string());
    }
    let mut tls_opt = get_tls_options(&u.params);
    if let Some(ref mut tls_m) = tls_opt {
        if u.params.get("security").map(String::as_str) == Some("reality") {
            tls_m.insert("reality".to_string(), get_reality_options(&u.params));
        }
    }
    let uot_val = get_one_of_n(&u.params, "", &["uot"]);
    let uot_enabled = uot_val != "false" && uot_val != "0";

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("naive".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, &u.params);
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    if !u.username.is_empty() {
        obj.insert("username".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    let inc = to_int(get_one_of_n(&u.params, "0", &["insecure_concurrency"]));
    if inc != 0 {
        obj.insert("insecure_concurrency".to_string(), json!(inc));
    }
    let hdrs = get_http_headers_naive(get_one_of_n(&u.params, "", &["extraheaders", "header"]));
    if let Some(hv) = http_header_json(&hdrs) {
        obj.insert("extra_headers".to_string(), hv);
    }
    obj.insert("udp_over_tcp".to_string(), Value::Bool(uot_enabled));
    let quic = u.scheme == "naive+quic" || !get_one_of_n(&u.params, "", &["quic"]).is_empty();
    if quic {
        obj.insert("quic".to_string(), Value::Bool(true));
    }
    let qcc = get_one_of_n(&u.params, "", &["quic_congestion_control"]);
    if !qcc.is_empty() {
        obj.insert(
            "quic_congestion_control".to_string(),
            Value::String(qcc.to_string()),
        );
    }
    if let Some(tls_m) = tls_opt {
        obj.insert("tls".to_string(), Value::Object(tls_m));
    }
    Ok(Value::Object(obj))
}

pub fn snell_singbox(snell_url: &str) -> Result<Value, String> {
    let u = parse_url(snell_url, 443)?;
    let decoded = &u.params;
    let mut psk = decoded.get("psk").cloned().unwrap_or_default();
    let mut user_key = get_one_of_n(decoded, "", &["userkey"]).to_string();
    if psk.is_empty() {
        psk = u.username;
    } else if user_key.is_empty() && !u.username.is_empty() {
        user_key = u.username;
    }
    let mut version = to_int(get_one_of_n(decoded, "4", &["version"]));
    if version == 5 {
        version = 4;
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("snell".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, decoded);
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("server_port".to_string(), json!(u.port));
    obj.insert("psk".to_string(), Value::String(psk));
    if !user_key.is_empty() {
        obj.insert("userkey".to_string(), Value::String(user_key));
    }
    if to_bool(decoded.get("reuse").map(String::as_str).unwrap_or(""), false) {
        obj.insert("reuse".to_string(), Value::Bool(true));
    }
    if version != 0 {
        obj.insert("version".to_string(), json!(version));
    }
    match version {
        4 => {
            let obfs_mode = get_one_of_n(decoded, "", &["obfs", "obfsmode"]);
            let obfs_host = get_one_of_n(decoded, "", &["obfshost"]);
            if !obfs_mode.is_empty() {
                obj.insert("obfs_mode".to_string(), Value::String(obfs_mode.to_string()));
            }
            if !obfs_host.is_empty() {
                obj.insert("obfs_host".to_string(), Value::String(obfs_host.to_string()));
            }
        }
        6 => {
            if let Some(m) = decoded.get("mode").filter(|s| !s.is_empty()) {
                obj.insert("mode".to_string(), Value::String(m.clone()));
            }
        }
        _ => {}
    }
    Ok(Value::Object(obj))
}

pub fn mieru_singbox(uri: &str) -> Result<Value, String> {
    let u = parse_url(uri, 0)?;
    let decoded = &u.params;
    let protocols: Vec<String> = get_one_of_n(decoded, "", &["protocol"])
        .split(',')
        .map(str::to_string)
        .collect();
    let mut ports: Vec<String> = get_one_of_n(decoded, "", &["port"])
        .split(',')
        .map(str::to_string)
        .collect();
    if protocols.len() == ports.len() + 1 {
        ports.insert(0, u.port.to_string());
    }
    if protocols.len() != ports.len() {
        return Err("the number of protocols must be the same as the number of ports".to_string());
    }
    let mut bindings = Vec::with_capacity(protocols.len());
    for (proto, port_s) in protocols.into_iter().zip(ports) {
        let mut bm = Map::new();
        if !proto.is_empty() {
            bm.insert("protocol".to_string(), Value::String(proto));
        }
        if port_s.contains('-') {
            bm.insert("portRange".to_string(), Value::String(port_s));
        } else {
            let p = to_uint16(&port_s, 0);
            if p != 0 {
                bm.insert("port".to_string(), json!(p));
            }
        }
        bindings.push(Value::Object(bm));
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("mieru".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    insert_dialer_options(&mut obj, decoded);
    obj.insert("server".to_string(), Value::String(u.hostname));
    obj.insert("portBindings".to_string(), Value::Array(bindings));
    if !u.username.is_empty() {
        obj.insert("username".to_string(), Value::String(u.username));
    }
    if !u.password.is_empty() {
        obj.insert("password".to_string(), Value::String(u.password));
    }
    let mux = get_one_of_n(decoded, "", &["multiplexing"]);
    if !mux.is_empty() {
        obj.insert("multiplexing".to_string(), Value::String(mux.to_string()));
    }
    let hm = get_one_of_n(decoded, "", &["handshakemode"]);
    if !hm.is_empty() {
        obj.insert("handshake_mode".to_string(), Value::String(hm.to_string()));
    }
    Ok(Value::Object(obj))
}

pub fn psiphon_singbox(url_str: &str) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("psiphon".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    let reg = get_one_of_n(&u.params, "", &["region", "egress_region"]);
    if !reg.is_empty() {
        obj.insert("egress_region".to_string(), Value::String(reg.to_string()));
    }
    for (k, keys) in [
        ("remote_server_list_url", &["remote_server_list_url"][..]),
        (
            "remote_server_list_download_filename",
            &["remote_server_list_download_filename"][..],
        ),
        (
            "remote_server_list_signature_public_key",
            &["remote_server_list_signature_public_key"][..],
        ),
    ] {
        let v = get_one_of_n(&u.params, "", keys);
        if !v.is_empty() {
            obj.insert(k.to_string(), Value::String(v.to_string()));
        }
    }
    if let Some(sc) = psiphon_scanner(&u.params) {
        obj.insert("scanner".to_string(), sc);
    }
    Ok(Value::Object(obj))
}

pub fn tor_singbox(url_str: &str) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("tor".to_string()));
    obj.insert("tag".to_string(), Value::String(u.name));
    Ok(Value::Object(obj))
}

/// Parses an `ssconf://` body (already fetched or JSON/ss:// text); offline parsing returns
/// an error if remote HTTP fetch is required without a fetcher.
pub fn parse_beepass_body(body: &str, fallback_fragment: &str) -> Result<Value, String> {
    if let Ok(Value::Object(m)) = serde_json::from_str::<Value>(body) {
        let server = m
            .get("server")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let port_str = match m.get("server_port") {
            Some(Value::String(s)) => s.clone(),
            Some(Value::Number(n)) => n.to_string(),
            _ => String::new(),
        };
        let password = m
            .get("password")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let method = m
            .get("method")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let mut name = m
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        if name.is_empty() {
            name = fallback_fragment.to_string();
        }
        let mut obj = Map::new();
        obj.insert("type".to_string(), Value::String("shadowsocks".to_string()));
        obj.insert("tag".to_string(), Value::String(name));
        obj.insert("server".to_string(), Value::String(server));
        obj.insert(
            "server_port".to_string(),
            json!(to_uint16(&port_str, 443)),
        );
        obj.insert("method".to_string(), Value::String(method));
        if !password.is_empty() {
            obj.insert("password".to_string(), Value::String(password));
        }
        return Ok(Value::Object(obj));
    }
    shadowsocks_singbox(body.trim())
}

pub fn beepass_singbox(beepass_url: &str) -> Result<Value, String> {
    let u = crate::util::GoUrl::parse(beepass_url)?;
    Err(format!(
        "ssconf:// remote fetch required for https://{}{} (expand before offline conversion)",
        u.host, u.path
    ))
}
