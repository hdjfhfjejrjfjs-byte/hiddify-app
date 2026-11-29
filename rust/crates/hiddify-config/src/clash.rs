//! Pure-Rust port of Clash YAML -> sing-box conversion (`clash2singbox` `SINGLATEST`) plus
//! `hiddify-core/v2/config/parser.go` (`parseClashContent`, `numberClashDuplicates`,
//! `addClashWireGuardFields`).

use std::collections::HashMap;
use std::net::IpAddr;

use regex::Regex;
use serde_json::{json, Map, Value};

use crate::duplicate_names::number_duplicates;
use hiddify_ray2sing::move_amnezia_wireguard_fields;

const CLASH_AMNEZIA_FIELDS: &[&str] = &[
    "jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "i1", "i2", "i3", "i4",
    "i5",
];

/// Outcome of attempting to parse Clash YAML.
pub enum ClashParseOutcome {
    /// Input does not contain a Clash `proxies` list.
    NotClash,
    /// Input is a Clash document and was converted into a sing-box JSON tree.
    Parsed(Value),
    /// Input is a Clash document, but conversion failed.
    Error(String),
}

/// Attempts to parse `content` as a Clash YAML configuration.
pub fn parse_clash_content(content: &str) -> ClashParseOutcome {
    let Ok(yaml_val) = serde_yaml::from_str::<serde_yaml::Value>(content) else {
        return ClashParseOutcome::NotClash;
    };
    let Some(root_map) = yaml_val.as_mapping() else {
        return ClashParseOutcome::NotClash;
    };
    let Some(proxies_val) = root_map.get(serde_yaml::Value::String("proxies".into())) else {
        return ClashParseOutcome::NotClash;
    };
    if proxies_val.is_null() {
        return ClashParseOutcome::NotClash;
    }
    let Some(raw_proxies_seq) = proxies_val.as_sequence() else {
        return ClashParseOutcome::NotClash;
    };
    if raw_proxies_seq.is_empty() {
        return ClashParseOutcome::Error("[ClashParser] no outbounds found".into());
    }

    let mut proxies: Vec<ClashProxy> = raw_proxies_seq
        .iter()
        .map(ClashProxy::from_yaml)
        .collect();

    let mut groups: Vec<ClashGroup> = root_map
        .get(serde_yaml::Value::String("proxy-groups".into()))
        .and_then(|v| v.as_sequence())
        .map(|seq| seq.iter().map(ClashGroup::from_yaml).collect())
        .unwrap_or_default();

    number_clash_duplicates(&mut proxies, &mut groups);

    let (outbounds, endpoints, errs) = clash_to_sing(&proxies, &groups);
    if !errs.is_empty() {
        return ClashParseOutcome::Error(format!(
            "[ClashParser] converting clash to sing-box error: {}",
            errs.join("\n")
        ));
    }

    let mut patched = patch_clash_template(outbounds, endpoints);
    add_clash_wireguard_fields(raw_proxies_seq, &proxies, &mut patched);
    ClashParseOutcome::Parsed(Value::Object(patched))
}

#[derive(Default, Clone)]
struct ClashGroup {
    name: String,
    kind: String,
    proxies: Vec<String>,
}

impl ClashGroup {
    fn from_yaml(v: &serde_yaml::Value) -> Self {
        Self {
            name: y_str(v, "name"),
            kind: y_str(v, "type"),
            proxies: y_str_list(v, "proxies"),
        }
    }
}

#[derive(Default, Clone)]
struct ClashSmux {
    enabled: bool,
    max_connections: i64,
    max_streams: i64,
    min_streams: i64,
    padding: bool,
    protocol: String,
}

#[derive(Default, Clone)]
struct ClashWsOpts {
    early_data_header_name: String,
    headers: HashMap<String, String>,
    max_early_data: i64,
    path: String,
    v2ray_http_upgrade: bool,
}

#[derive(Default, Clone)]
struct ClashH2Opts {
    host: Vec<String>,
    path: String,
}

#[derive(Default, Clone)]
struct ClashHttpOpts {
    headers: HashMap<String, Vec<String>>,
    method: String,
    path: Vec<String>,
}

#[derive(Default, Clone)]
struct ClashRealityOpts {
    public_key: String,
    short_id: String,
}

#[derive(Default, Clone)]
struct ClashWgPeer {
    server: String,
    port: i64,
    public_key: String,
    pre_shared_key: String,
    reserved: Option<Vec<u8>>,
    allowed_ips: Vec<String>,
}

#[derive(Default, Clone)]
struct ClashProxy {
    name: String,
    kind: String,
    server: String,
    port: String,
    cipher: String,
    uuid: String,
    alter_id: i64,
    tls: bool,
    skip_cert_verify: bool,
    servername: String,
    network: String,
    ws_opts: ClashWsOpts,
    ws_headers: HashMap<String, String>,
    h2_opts: ClashH2Opts,
    http_opts: ClashHttpOpts,
    grpc_service_name: String,
    username: String,
    password: String,
    sni: String,
    alpn: Vec<String>,
    plugin: String,
    plugin_opts: serde_yaml::Value,
    obfs: String,
    protocol: String,
    client_fingerprint: String,
    flow: String,
    packet_encoding: String,
    packet_encoding1: String,
    global_padding: bool,
    authenticated_length: bool,
    reality_opts: ClashRealityOpts,
    auth_str: String,
    auth_str1: String,
    ca_str: String,
    ca_str1: String,
    disable_mtu_discovery: bool,
    down: String,
    recv_window: i64,
    recv_window_conn: i64,
    recv_window1: i64,
    recv_window_conn1: i64,
    up: String,
    ports: String,
    hop_interval: i64,
    smux: ClashSmux,
    udp_over_tcp: bool,
    udp_over_tcp_version: i64,
    ip: String,
    ipv6: String,
    public_key: String,
    pre_shared_key: String,
    private_key: String,
    reserved: Option<Vec<u8>>,
    dialer_proxy: String,
    peers: Vec<ClashWgPeer>,
    mtu: i64,
    disable_sni: bool,
    congestion_controller: String,
    udp_relay_mode: String,
    reduce_rtt: bool,
    heartbeat_interval: i64,
    udp_over_stream: bool,
    obfs_password: String,
    tfo: bool,
    mptcp: bool,
    idle_session_check_interval: i64,
    idle_session_timeout: i64,
    min_idle_session: i64,
}

impl ClashProxy {
    fn from_yaml(v: &serde_yaml::Value) -> Self {
        let ws = y_get(v, "ws-opts");
        let h2 = y_get(v, "h2-opts");
        let http = y_get(v, "http-opts");
        let grpc = y_get(v, "grpc-opts");
        let reality = y_get(v, "reality-opts");
        let smux = y_get(v, "smux");

        let peers = y_get(v, "peers")
            .and_then(|p| p.as_sequence())
            .map(|seq| {
                seq.iter()
                    .map(|p| ClashWgPeer {
                        server: y_str(p, "server"),
                        port: y_int(p, "port"),
                        public_key: y_str(p, "public-key"),
                        pre_shared_key: y_str(p, "pre-shared-key"),
                        reserved: y_reserved(p, "reserved"),
                        allowed_ips: y_str_list(p, "allowed_ips"),
                    })
                    .collect()
            })
            .unwrap_or_default();

        Self {
            name: y_str(v, "name"),
            kind: y_str(v, "type"),
            server: y_str(v, "server"),
            port: y_scalar_str(v, "port"),
            cipher: y_str(v, "cipher"),
            uuid: y_str(v, "uuid"),
            alter_id: y_int(v, "alterId"),
            tls: y_bool(v, "tls"),
            skip_cert_verify: y_bool(v, "skip-cert-verify"),
            servername: y_str(v, "servername"),
            network: y_str(v, "network"),
            ws_opts: ws
                .map(|w| ClashWsOpts {
                    early_data_header_name: y_str(w, "early-data-header-name"),
                    headers: y_str_map(w, "headers"),
                    max_early_data: y_int(w, "max-early-data"),
                    path: y_str(w, "path"),
                    v2ray_http_upgrade: y_bool(w, "v2ray-http-upgrade"),
                })
                .unwrap_or_default(),
            ws_headers: y_str_map(v, "ws-headers"),
            h2_opts: h2
                .map(|h| ClashH2Opts {
                    host: y_str_list(h, "host"),
                    path: y_str(h, "path"),
                })
                .unwrap_or_default(),
            http_opts: http
                .map(|h| ClashHttpOpts {
                    headers: y_str_list_map(h, "headers"),
                    method: y_str(h, "method"),
                    path: y_str_list(h, "path"),
                })
                .unwrap_or_default(),
            grpc_service_name: grpc.map(|g| y_str(g, "grpc-service-name")).unwrap_or_default(),
            username: y_str(v, "username"),
            password: y_str(v, "password"),
            sni: y_str(v, "sni"),
            alpn: y_str_list(v, "alpn"),
            plugin: y_str(v, "plugin"),
            plugin_opts: y_get(v, "plugin-opts")
                .cloned()
                .unwrap_or(serde_yaml::Value::Null),
            obfs: y_str(v, "obfs"),
            protocol: y_str(v, "protocol"),
            client_fingerprint: y_str(v, "client-fingerprint"),
            flow: y_str(v, "flow"),
            packet_encoding: y_str(v, "packet-encoding"),
            packet_encoding1: y_str(v, "packet_encoding"),
            global_padding: y_bool(v, "global-padding"),
            authenticated_length: y_bool(v, "authenticated-length"),
            reality_opts: reality
                .map(|r| ClashRealityOpts {
                    public_key: y_str(r, "public-key"),
                    short_id: y_str(r, "short-id"),
                })
                .unwrap_or_default(),
            auth_str: y_str(v, "auth-str"),
            auth_str1: y_str(v, "auth_str"),
            ca_str: y_str(v, "ca-str"),
            ca_str1: y_str(v, "ca_str"),
            disable_mtu_discovery: y_bool(v, "disable_mtu_discovery"),
            down: y_scalar_str(v, "down"),
            recv_window: y_int(v, "recv-window"),
            recv_window_conn: y_int(v, "recv-window-conn"),
            recv_window1: y_int(v, "recv_window"),
            recv_window_conn1: y_int(v, "recv_window_conn"),
            up: y_scalar_str(v, "up"),
            ports: y_scalar_str(v, "ports"),
            hop_interval: y_int(v, "hop-interval"),
            smux: smux
                .map(|s| ClashSmux {
                    enabled: y_bool(s, "enabled"),
                    max_connections: y_int(s, "max-connections"),
                    max_streams: y_int(s, "max-streams"),
                    min_streams: y_int(s, "min-streams"),
                    padding: y_bool(s, "padding"),
                    protocol: y_str(s, "protocol"),
                })
                .unwrap_or_default(),
            udp_over_tcp: y_bool(v, "udp-over-tcp"),
            udp_over_tcp_version: y_int(v, "udp-over-tcp-version"),
            ip: y_str(v, "ip"),
            ipv6: y_str(v, "ipv6"),
            public_key: y_str(v, "public-key"),
            pre_shared_key: y_str(v, "pre-shared-key"),
            private_key: y_str(v, "private-key"),
            reserved: y_reserved(v, "reserved"),
            dialer_proxy: y_str(v, "dialer-proxy"),
            peers,
            mtu: y_int(v, "mtu"),
            disable_sni: y_bool(v, "disable-sni"),
            congestion_controller: y_str(v, "congestion-controller"),
            udp_relay_mode: y_str(v, "udp-relay-mode"),
            reduce_rtt: y_bool(v, "reduce-rtt"),
            heartbeat_interval: y_int(v, "heartbeat-interval"),
            udp_over_stream: y_bool(v, "udp-over-stream"),
            obfs_password: y_str(v, "obfs-password"),
            tfo: y_bool(v, "tfo"),
            mptcp: y_bool(v, "mptcp"),
            idle_session_check_interval: y_int(v, "idle-session-check-interval"),
            idle_session_timeout: y_int(v, "idle-session-timeout"),
            min_idle_session: y_int(v, "min-idle-session"),
        }
    }
}

fn number_clash_duplicates(proxies: &mut [ClashProxy], groups: &mut [ClashGroup]) {
    let mut names = Vec::with_capacity(proxies.len() + groups.len());
    for p in proxies.iter() {
        names.push(p.name.clone());
    }
    for g in groups.iter() {
        names.push(g.name.clone());
    }
    let (renamed, duplicates) = number_duplicates(&names);
    if !duplicates.has() {
        return;
    }
    for (i, p) in proxies.iter_mut().enumerate() {
        p.name = renamed[i].clone();
        if !p.dialer_proxy.is_empty() {
            p.dialer_proxy = duplicates.detour(i, &p.dialer_proxy);
        }
    }
    let offset = proxies.len();
    for (j, g) in groups.iter_mut().enumerate() {
        let i = offset + j;
        g.name = renamed[i].clone();
        g.proxies = duplicates.members(i, &g.proxies);
    }
}

struct ConvertedOutbound {
    json: Map<String, Value>,
    ignored: bool,
}

fn clash_type(t: &str) -> Option<&'static str> {
    match t {
        "ss" => Some("shadowsocks"),
        "vmess" => Some("vmess"),
        "vless" => Some("vless"),
        "trojan" => Some("trojan"),
        "socks5" => Some("socks"),
        "http" => Some("http"),
        "hysteria" => Some("hysteria"),
        "hysteria2" => Some("hysteria2"),
        "wireguard" => Some("wireguard"),
        "tuic" => Some("tuic"),
        "anytls" => Some("anytls"),
        _ => None,
    }
}

fn clash_to_sing(
    proxies: &[ClashProxy],
    groups: &[ClashGroup],
) -> (Vec<ConvertedOutbound>, Vec<Value>, Vec<String>) {
    let mut sl: Vec<ConvertedOutbound> = Vec::with_capacity(proxies.len() + 1);
    let mut eps: Vec<Value> = Vec::new();
    let mut errs: Vec<String> = Vec::new();

    for p in proxies {
        let Some(t) = clash_type(&p.kind) else {
            errs.push(format!("comm: unsupported type {}", p.kind));
            continue;
        };
        if t == "wireguard" {
            match convert_wireguard(p) {
                Ok(ep) => eps.push(ep),
                Err(e) => errs.push(e),
            }
            continue;
        }
        let mut s = match build_common(p, t) {
            Ok(m) => m,
            Err(e) => {
                errs.push(e);
                continue;
            }
        };
        let converted = match t {
            "vmess" => convert_vmess(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "vless" => convert_vless(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "shadowsocks" => convert_ss(p, s),
            "trojan" => convert_trojan(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "http" | "socks" => {
                let mut p_copy = p.clone();
                apply_tls(&p_copy, &mut s);
                if !p_copy.username.is_empty() {
                    s.insert("username".into(), Value::String(std::mem::take(&mut p_copy.username)));
                }
                Ok(vec![ConvertedOutbound { json: s, ignored: false }])
            }
            "hysteria" => convert_hysteria(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "hysteria2" => convert_hysteria2(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "tuic" => convert_tuic(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            "anytls" => convert_anytls(p, &mut s).map(|_| vec![ConvertedOutbound { json: s, ignored: false }]),
            _ => Err(format!("unsupported type {t}")),
        };
        match converted {
            Ok(items) => sl.extend(items),
            Err(e) => errs.push(e),
        }
    }

    let mut by_tag: HashMap<String, Map<String, Value>> = HashMap::new();
    for item in &sl {
        if let Some(tag) = item.json.get("tag").and_then(|v| v.as_str()) {
            by_tag.insert(tag.to_string(), item.json.clone());
        }
    }

    for g in groups {
        if g.kind != "relay" || g.proxies.len() < 2 {
            continue;
        }
        let pl = &g.proxies;
        let Some(mut s0) = by_tag.get(&pl[pl.len() - 1]).cloned() else {
            continue;
        };
        let mut relay_items = Vec::new();
        let mut ok = true;
        for i in (0..pl.len() - 1).rev() {
            let Some(mut s1) = by_tag.get(&pl[i]).cloned() else {
                ok = false;
                break;
            };
            let s0_tag = s0
                .get("tag")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let s1_tag = s1
                .get("tag")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            s1.insert("detour".into(), Value::String(s0_tag));
            let new_tag = format!("{s1_tag}-relay-{}", g.name);
            s1.insert("tag".into(), Value::String(new_tag));
            let ignored = i != 0;
            s0 = s1.clone();
            relay_items.push(ConvertedOutbound { json: s1, ignored });
        }
        if ok {
            sl.extend(relay_items);
        }
    }

    (sl, eps, errs)
}

fn build_common(p: &ClashProxy, sing_type: &str) -> Result<Map<String, Value>, String> {
    let port = p
        .port
        .parse::<i64>()
        .map_err(|e| format!("comm: invalid port {}: {e}", p.port))?;
    let mut s = Map::new();
    s.insert("type".into(), Value::String(sing_type.into()));
    if !p.name.is_empty() {
        s.insert("tag".into(), Value::String(p.name.clone()));
    }
    if !p.server.is_empty() {
        s.insert("server".into(), Value::String(p.server.clone()));
    }
    if port != 0 {
        s.insert("server_port".into(), json!(port));
    }
    if !p.password.is_empty() {
        s.insert("password".into(), Value::String(p.password.clone()));
    }
    if p.smux.enabled {
        let mut mux = Map::new();
        mux.insert("enabled".into(), Value::Bool(true));
        if p.smux.max_streams != 0 {
            mux.insert("max_streams".into(), json!(p.smux.max_streams));
        } else {
            mux.insert("min_streams".into(), json!(p.smux.min_streams.max(4)));
            mux.insert(
                "max_connections".into(),
                json!(p.smux.max_connections.max(4)),
            );
        }
        if p.smux.padding {
            mux.insert("padding".into(), Value::Bool(true));
        }
        if !p.smux.protocol.is_empty() {
            mux.insert("protocol".into(), Value::String(p.smux.protocol.clone()));
        }
        s.insert("multiplex".into(), Value::Object(mux));
    }
    if p.tfo {
        s.insert("tcp_fast_open".into(), Value::Bool(true));
    }
    if p.mptcp {
        s.insert("tcp_multi_path".into(), Value::Bool(true));
    }
    Ok(s)
}

fn apply_tls(p: &ClashProxy, s: &mut Map<String, Value>) {
    let mut tls = Map::new();
    if p.tls {
        tls.insert("enabled".into(), Value::Bool(true));
        if p.disable_sni {
            tls.insert("disable_sni".into(), Value::Bool(true));
        }
        let sni = if !p.servername.is_empty() {
            &p.servername
        } else if !p.sni.is_empty() {
            &p.sni
        } else {
            &p.server
        };
        if !sni.is_empty() {
            tls.insert("server_name".into(), Value::String(sni.to_string()));
        }
        if !p.client_fingerprint.is_empty() {
            tls.insert(
                "utls".into(),
                json!({"enabled": true, "fingerprint": p.client_fingerprint}),
            );
        }
        if p.skip_cert_verify {
            tls.insert("insecure".into(), Value::Bool(true));
        }
        if !p.alpn.is_empty() {
            tls.insert("alpn".into(), json!(p.alpn));
        }
    }
    if !p.reality_opts.public_key.is_empty() {
        let mut reality = Map::new();
        reality.insert("enabled".into(), Value::Bool(true));
        reality.insert(
            "public_key".into(),
            Value::String(p.reality_opts.public_key.clone()),
        );
        if !p.reality_opts.short_id.is_empty() {
            reality.insert(
                "short_id".into(),
                Value::String(p.reality_opts.short_id.clone()),
            );
        }
        tls.insert("reality".into(), Value::Object(reality));
    }
    if !tls.is_empty() {
        s.insert("tls".into(), Value::Object(tls));
    }
}

fn packet_encoding_value(p: &ClashProxy) -> &str {
    let pe = if !p.packet_encoding.is_empty() {
        p.packet_encoding.as_str()
    } else {
        p.packet_encoding1.as_str()
    };
    match pe {
        "packetaddr" | "packet" | "xudp" => pe,
        _ => "",
    }
}

fn apply_ws_opts(p: &ClashProxy, s: &mut Map<String, Value>) {
    let mut tr = Map::new();
    let ty = if p.ws_opts.v2ray_http_upgrade {
        "httpupgrade"
    } else {
        "ws"
    };
    tr.insert("type".into(), Value::String(ty.into()));
    let mut headers = Map::new();
    let src = if !p.ws_headers.is_empty() {
        &p.ws_headers
    } else {
        &p.ws_opts.headers
    };
    for (k, v) in src {
        headers.insert(k.clone(), Value::String(v.clone()));
    }
    if !headers.is_empty() {
        tr.insert("headers".into(), Value::Object(headers));
    }
    if p.ws_opts.v2ray_http_upgrade {
        let host = if !p.servername.is_empty() {
            p.servername.clone()
        } else {
            p.ws_opts.headers.get("Host").cloned().unwrap_or_default()
        };
        if !host.is_empty() {
            tr.insert("host".into(), Value::String(host));
        }
    }
    if !p.ws_opts.path.is_empty() {
        tr.insert("path".into(), Value::String(p.ws_opts.path.clone()));
    }
    if !p.ws_opts.early_data_header_name.is_empty() {
        tr.insert(
            "early_data_header_name".into(),
            Value::String(p.ws_opts.early_data_header_name.clone()),
        );
    }
    if p.ws_opts.max_early_data != 0 {
        tr.insert("max_early_data".into(), json!(p.ws_opts.max_early_data));
    }
    s.insert("transport".into(), Value::Object(tr));
}

fn convert_vmess(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    apply_tls(p, s);
    if p.alter_id != 0 {
        s.insert("alter_id".into(), json!(p.alter_id));
    }
    if !p.uuid.is_empty() {
        s.insert("uuid".into(), Value::String(p.uuid.clone()));
    }
    if !p.cipher.is_empty() {
        s.insert("security".into(), Value::String(p.cipher.clone()));
    }
    if p.global_padding {
        s.insert("global_padding".into(), Value::Bool(true));
    }
    if p.authenticated_length {
        s.insert("authenticated_length".into(), Value::Bool(true));
    }
    let pe = packet_encoding_value(p);
    if !pe.is_empty() {
        s.insert("packet_encoding".into(), Value::String(pe.into()));
    }

    if !p.ws_opts.path.is_empty() || p.network == "ws" {
        apply_ws_opts(p, s);
        return Ok(());
    }
    if !p.grpc_service_name.is_empty() {
        s.insert(
            "transport".into(),
            json!({"type": "grpc", "service_name": p.grpc_service_name}),
        );
        return Ok(());
    }
    if !p.h2_opts.path.is_empty() || p.network == "h2" {
        let mut tr = Map::new();
        tr.insert("type".into(), Value::String("http".into()));
        if !p.h2_opts.host.is_empty() {
            tr.insert("host".into(), json!(p.h2_opts.host));
        }
        if !p.h2_opts.path.is_empty() {
            tr.insert("path".into(), Value::String(p.h2_opts.path.clone()));
        }
        s.insert("transport".into(), Value::Object(tr));
        return Ok(());
    }
    if p.network == "http"
        || !p.http_opts.path.is_empty()
        || !p.http_opts.headers.is_empty()
        || !p.http_opts.method.is_empty()
    {
        let mut tr = Map::new();
        tr.insert("type".into(), Value::String("http".into()));
        if let Some(hosts) = p.http_opts.headers.get("Host") {
            if !hosts.is_empty() {
                tr.insert("host".into(), json!(hosts));
            }
        }
        if let Some(first_path) = p.http_opts.path.first() {
            if !first_path.is_empty() {
                tr.insert("path".into(), Value::String(first_path.clone()));
            }
        }
        if !p.http_opts.method.is_empty() {
            tr.insert("method".into(), Value::String(p.http_opts.method.clone()));
        }
        if !p.http_opts.headers.is_empty() {
            tr.insert("headers".into(), json!(p.http_opts.headers));
        }
        s.insert("transport".into(), Value::Object(tr));
    }
    Ok(())
}

fn convert_vless(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    convert_vmess(p, s)?;
    s.shift_remove("security");
    s.shift_remove("global_padding");
    s.shift_remove("authenticated_length");
    if p.network != "ws" && !p.flow.is_empty() {
        if p.flow != "xtls-rprx-vision" {
            return Err(format!("vless: Flow unsupported: {}", p.flow));
        }
        s.insert("flow".into(), Value::String(p.flow.clone()));
    }
    Ok(())
}

fn convert_trojan(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    let mut p_tls = p.clone();
    p_tls.tls = true;
    apply_tls(&p_tls, s);
    if !p.ws_opts.path.is_empty() || p.network == "ws" {
        apply_ws_opts(p, s);
    }
    if !p.grpc_service_name.is_empty() {
        s.insert(
            "transport".into(),
            json!({"type": "grpc", "service_name": p.grpc_service_name}),
        );
    }
    Ok(())
}

fn convert_ss(p: &ClashProxy, mut s: Map<String, Value>) -> Result<Vec<ConvertedOutbound>, String> {
    if !p.cipher.is_empty() {
        s.insert("method".into(), Value::String(p.cipher.clone()));
    }
    if p.udp_over_tcp {
        let ver = if p.udp_over_tcp_version != 0 {
            p.udp_over_tcp_version
        } else {
            1
        };
        s.insert(
            "udp_over_tcp".into(),
            json!({"enabled": true, "version": ver}),
        );
    }
    if !p.plugin.is_empty() {
        if p.plugin == "shadow-tls" {
            let host = y_str(&p.plugin_opts, "host");
            let password = y_str(&p.plugin_opts, "password");
            let version = y_int(&p.plugin_opts, "version");

            let orig_server = s.shift_remove("server");
            let orig_port = s.shift_remove("server_port");
            let tag = s
                .get("tag")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let detour = format!("{tag}-shadowtls");
            s.insert("detour".into(), Value::String(detour.clone()));

            let mut tlss = Map::new();
            tlss.insert("type".into(), Value::String("shadowtls".into()));
            tlss.insert("tag".into(), Value::String(detour));
            if let Some(sv) = orig_server {
                tlss.insert("server".into(), sv);
            }
            if let Some(sp) = orig_port {
                tlss.insert("server_port".into(), sp);
            }
            if version != 0 {
                tlss.insert("version".into(), json!(version));
            }
            if !password.is_empty() {
                tlss.insert("password".into(), Value::String(password));
            }
            let mut tls_map = Map::new();
            tls_map.insert("enabled".into(), Value::Bool(true));
            if !host.is_empty() {
                tls_map.insert("server_name".into(), Value::String(host));
            }
            if !p.client_fingerprint.is_empty() {
                tls_map.insert(
                    "utls".into(),
                    json!({"enabled": true, "fingerprint": p.client_fingerprint}),
                );
            }
            tlss.insert("tls".into(), Value::Object(tls_map));
            return Ok(vec![
                ConvertedOutbound {
                    json: s,
                    ignored: false,
                },
                ConvertedOutbound {
                    json: tlss,
                    ignored: true,
                },
            ]);
        } else if p.plugin == "v2ray-plugin" {
            s.insert("plugin".into(), Value::String("v2ray-plugin".into()));
            let mut parts = Vec::new();
            if y_bool(&p.plugin_opts, "tls") {
                parts.push("tls".to_string());
            }
            let host = y_str(&p.plugin_opts, "host");
            if !host.is_empty() {
                parts.push(format!("host={}", backslash_escape(&host)));
            }
            let path = y_str(&p.plugin_opts, "path");
            if !path.is_empty() {
                parts.push(format!("path={}", backslash_escape(&path)));
            }
            let mode = y_str(&p.plugin_opts, "mode");
            if !mode.is_empty() {
                parts.push(format!("mode={}", backslash_escape(&mode)));
            }
            if y_bool(&p.plugin_opts, "mux") {
                parts.push("mux".to_string());
            }
            let opts_str = parts.join(";");
            if !opts_str.is_empty() {
                s.insert("plugin_opts".into(), Value::String(opts_str));
            }
        } else if p.plugin == "obfs" {
            s.insert("plugin".into(), Value::String("obfs-local".into()));
            let mut parts = Vec::new();
            let mode = y_str(&p.plugin_opts, "mode");
            if !mode.is_empty() {
                parts.push(format!("obfs={}", backslash_escape(&mode)));
            }
            let host = y_str(&p.plugin_opts, "host");
            if !host.is_empty() {
                parts.push(format!("obfs-host={}", backslash_escape(&host)));
            }
            let opts_str = parts.join(";");
            if !opts_str.is_empty() {
                s.insert("plugin_opts".into(), Value::String(opts_str));
            }
        } else {
            return Err(format!("ssPlugin: unsupported plugin {}", p.plugin));
        }
    }
    Ok(vec![ConvertedOutbound {
        json: s,
        ignored: false,
    }])
}

fn backslash_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        if matches!(c, '\\' | '=' | ';') {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

fn convert_hysteria(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    let mut p_tls = p.clone();
    p_tls.tls = true;
    apply_tls(&p_tls, s);
    if p.port.is_empty() && p.ports.is_empty() {
        return Err("hysteria: missing port".into());
    }
    if !p.ports.is_empty() {
        let ports = ports_to_ports(&p.ports)?;
        s.shift_remove("server_port");
        s.insert("server_ports".into(), json!(ports));
    }
    let auth_str = if !p.auth_str.is_empty() {
        &p.auth_str
    } else {
        &p.auth_str1
    };
    if !auth_str.is_empty() {
        s.insert("auth_str".into(), Value::String(auth_str.to_string()));
    }
    if !p.obfs.is_empty() {
        s.insert("obfs".into(), Value::String(p.obfs.clone()));
    }
    if !p.protocol.is_empty() && p.protocol != "udp" {
        return Err(format!("hysteria: unsupported protocol {}", p.protocol));
    }
    if !p.up.is_empty() {
        if let Ok(up) = p.up.parse::<i64>() {
            if up != 0 {
                s.insert("up_mbps".into(), json!(up));
            }
        } else {
            s.insert("up".into(), Value::String(p.up.clone()));
        }
    }
    if !p.down.is_empty() {
        if let Ok(down) = p.down.parse::<i64>() {
            if down != 0 {
                s.insert("down_mbps".into(), json!(down));
            }
        } else {
            s.insert("down".into(), Value::String(p.down.clone()));
        }
    }
    let rw = if p.recv_window != 0 {
        p.recv_window
    } else {
        p.recv_window1
    };
    if rw != 0 {
        s.insert("recv_window".into(), json!(rw));
    }
    let rwc = if p.recv_window_conn != 0 {
        p.recv_window_conn
    } else {
        p.recv_window_conn1
    };
    if rwc != 0 {
        s.insert("recv_window_conn".into(), json!(rwc));
    }
    let ca = if !p.ca_str.is_empty() {
        &p.ca_str
    } else {
        &p.ca_str1
    };
    if !ca.is_empty() {
        if let Some(Value::Object(tls)) = s.get_mut("tls") {
            tls.insert("certificate".into(), json!([ca]));
        }
    }
    if p.disable_mtu_discovery {
        s.insert("disable_mtu_discovery".into(), Value::Bool(true));
    }
    if p.hop_interval != 0 {
        s.insert(
            "hop_interval".into(),
            Value::String(format!("{}s", p.hop_interval)),
        );
    }
    Ok(())
}

fn convert_hysteria2(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    let mut p_tls = p.clone();
    p_tls.tls = true;
    apply_tls(&p_tls, s);
    if !p.ports.is_empty() {
        let ports = ports_to_ports(&p.ports)?;
        s.insert("server_ports".into(), json!(ports));
    }
    let up = any_to_mbps(&p.up)?;
    if up != 0 {
        s.insert("up_mbps".into(), json!(up));
    }
    let down = any_to_mbps(&p.down)?;
    if down != 0 {
        s.insert("down_mbps".into(), json!(down));
    }
    if p.hop_interval != 0 {
        s.insert(
            "hop_interval".into(),
            Value::String(format!("{}s", p.hop_interval)),
        );
    }
    if !p.obfs_password.is_empty() && !p.obfs.is_empty() {
        s.insert(
            "obfs".into(),
            json!({"type": p.obfs, "password": p.obfs_password}),
        );
    }
    Ok(())
}

fn any_to_mbps(s: &str) -> Result<i64, String> {
    if s.is_empty() {
        return Ok(0);
    }
    if let Ok(mb) = s.parse::<i64>() {
        return Ok(mb);
    }
    let re = Regex::new(r"^(\d+)\s*([KMGT]?)([Bb])ps$").unwrap();
    let Some(caps) = re.captures(s) else {
        return Err(format!("anyToMbps: unsupported rate {s}"));
    };
    let mut n = match caps.get(2).map(|m| m.as_str()).unwrap_or("") {
        "K" => 1.0 / 1000.0,
        "M" => 1.0,
        "G" => 1000.0,
        "T" => 1000.0 * 1000.0,
        _ => 1.0,
    };
    if caps.get(3).map(|m| m.as_str()) == Some("B") {
        n *= 8.0;
    }
    let v: i64 = caps[1]
        .parse()
        .map_err(|_| format!("anyToMbps: invalid number in {s}"))?;
    let mut mb = ((v as f64) * n) as i64;
    if mb == 0 {
        mb = 1;
    }
    Ok(mb)
}

fn ports_to_ports(ports: &str) -> Result<Vec<String>, String> {
    let mut list = Vec::new();
    for tmp in ports.split(',') {
        for part in tmp.split('/') {
            list.push(part);
        }
    }
    let mut out = Vec::with_capacity(list.len());
    for v in list {
        if let Some((start_s, end_s)) = v.split_once('-') {
            let start: i64 = start_s
                .parse()
                .map_err(|e| format!("portsToPorts: {e}"))?;
            let end: i64 = end_s.parse().map_err(|e| format!("portsToPorts: {e}"))?;
            if end < start {
                return Err("portsToPorts: end < start".into());
            }
            out.push(format!("{start}:{end}"));
        } else {
            out.push(format!("{v}:{v}"));
        }
    }
    Ok(out)
}

fn convert_tuic(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    let mut p_tls = p.clone();
    p_tls.tls = true;
    apply_tls(&p_tls, s);
    if !p.uuid.is_empty() {
        s.insert("uuid".into(), Value::String(p.uuid.clone()));
    }
    if !p.congestion_controller.is_empty() {
        s.insert(
            "congestion_control".into(),
            Value::String(p.congestion_controller.clone()),
        );
    }
    if !p.udp_relay_mode.is_empty() {
        s.insert(
            "udp_relay_mode".into(),
            Value::String(p.udp_relay_mode.clone()),
        );
    }
    if p.udp_over_stream {
        s.insert("udp_over_stream".into(), Value::Bool(true));
    }
    if p.reduce_rtt {
        s.insert("zero_rtt_handshake".into(), Value::Bool(true));
    }
    if p.heartbeat_interval != 0 {
        s.insert(
            "heartbeat".into(),
            Value::String(format!("{}ms", p.heartbeat_interval)),
        );
    }
    if !p.ip.is_empty() {
        s.insert("server".into(), Value::String(p.ip.clone()));
    }
    Ok(())
}

fn convert_anytls(p: &ClashProxy, s: &mut Map<String, Value>) -> Result<(), String> {
    let mut p_tls = p.clone();
    p_tls.tls = true;
    apply_tls(&p_tls, s);
    s.shift_remove("tcp_fast_open");
    if p.idle_session_check_interval != 0 {
        s.insert(
            "idle_session_check_interval".into(),
            Value::String(format!("{}s", p.idle_session_check_interval)),
        );
    }
    if p.idle_session_timeout != 0 {
        s.insert(
            "idle_session_timeout".into(),
            Value::String(format!("{}s", p.idle_session_timeout)),
        );
    }
    if p.min_idle_session != 0 {
        s.insert("min_idle_session".into(), json!(p.min_idle_session));
    }
    Ok(())
}

fn convert_wireguard(p: &ClashProxy) -> Result<Value, String> {
    let address = add_cidr(&[&p.ip, &p.ipv6])?;
    let mut ep = Map::new();
    ep.insert("type".into(), Value::String("wireguard".into()));
    if !p.name.is_empty() {
        ep.insert("tag".into(), Value::String(p.name.clone()));
    }
    if !address.is_empty() {
        ep.insert("address".into(), json!(address));
    }
    if !p.private_key.is_empty() {
        ep.insert("private_key".into(), Value::String(p.private_key.clone()));
    }
    if !p.dialer_proxy.is_empty() {
        ep.insert("detour".into(), Value::String(p.dialer_proxy.clone()));
    }
    if p.mtu != 0 {
        ep.insert("mtu".into(), json!(p.mtu as u32));
    }

    let mut peers_json = Vec::new();
    if !p.peers.is_empty() {
        for peer in &p.peers {
            let mut m = Map::new();
            if !peer.server.is_empty() {
                m.insert("address".into(), Value::String(peer.server.clone()));
            }
            if peer.port != 0 {
                m.insert("port".into(), json!(peer.port as u16));
            }
            if !peer.public_key.is_empty() {
                m.insert("public_key".into(), Value::String(peer.public_key.clone()));
            }
            if !peer.pre_shared_key.is_empty() {
                m.insert(
                    "pre_shared_key".into(),
                    Value::String(peer.pre_shared_key.clone()),
                );
            }
            if !peer.allowed_ips.is_empty() {
                m.insert("allowed_ips".into(), json!(peer.allowed_ips));
            }
            if let Some(res) = &peer.reserved {
                if !res.is_empty() {
                    m.insert("reserved".into(), json!(res));
                }
            }
            peers_json.push(Value::Object(m));
        }
    } else {
        let port: u16 = p
            .port
            .parse()
            .map_err(|e| format!("wireguard: invalid port {}: {e}", p.port))?;
        let mut m = Map::new();
        if !p.server.is_empty() {
            m.insert("address".into(), Value::String(p.server.clone()));
        }
        if port != 0 {
            m.insert("port".into(), json!(port));
        }
        if !p.public_key.is_empty() {
            m.insert("public_key".into(), Value::String(p.public_key.clone()));
        }
        if !p.pre_shared_key.is_empty() {
            m.insert(
                "pre_shared_key".into(),
                Value::String(p.pre_shared_key.clone()),
            );
        }
        if let Some(res) = &p.reserved {
            if !res.is_empty() {
                m.insert("reserved".into(), json!(res));
            }
        }
        peers_json.push(Value::Object(m));
    }
    ep.insert("peers".into(), Value::Array(peers_json));
    Ok(Value::Object(ep))
}

fn add_cidr(ips: &[&str]) -> Result<Vec<String>, String> {
    let mut out = Vec::new();
    for raw in ips {
        if raw.is_empty() {
            continue;
        }
        if let Some((ip_part, prefix_part)) = raw.split_once('/') {
            let ip: IpAddr = ip_part
                .parse()
                .map_err(|e| format!("addCidr: invalid IP {raw}: {e}"))?;
            let prefix: u8 = prefix_part
                .parse()
                .map_err(|e| format!("addCidr: invalid prefix {raw}: {e}"))?;
            out.push(format!("{ip}/{prefix}"));
        } else {
            let ip: IpAddr = raw
                .parse()
                .map_err(|e| format!("addCidr: invalid IP {raw}: {e}"))?;
            match ip {
                IpAddr::V4(v4) => out.push(format!("{v4}/32")),
                IpAddr::V6(v6) => out.push(format!("{v6}/128")),
            }
        }
    }
    Ok(out)
}

fn patch_clash_template(
    converted: Vec<ConvertedOutbound>,
    endpoints: Vec<Value>,
) -> Map<String, Value> {
    let tags: Vec<String> = converted
        .iter()
        .filter(|c| !c.ignored)
        .filter_map(|c| c.json.get("tag").and_then(|v| v.as_str()))
        .filter(|t| !t.is_empty())
        .map(|t| t.to_string())
        .collect();

    let mut outbounds: Vec<Value> = Vec::new();
    if !tags.is_empty() {
        let mut select_outbounds = Vec::with_capacity(tags.len() + 1);
        select_outbounds.push("urltest".to_string());
        select_outbounds.extend(tags.iter().cloned());
        outbounds.push(json!({
            "type": "selector",
            "tag": "select",
            "outbounds": select_outbounds,
            "default": "urltest",
        }));
        outbounds.push(json!({
            "type": "urltest",
            "tag": "urltest",
            "outbounds": tags,
        }));
    }
    for c in converted {
        outbounds.push(Value::Object(c.json));
    }
    outbounds.push(json!({"type": "direct", "tag": "direct"}));
    outbounds.push(json!({"type": "block", "tag": "block"}));

    let mut root = Map::new();
    root.insert("log".into(), json!({}));
    root.insert("dns".into(), json!({}));
    root.insert("outbounds".into(), Value::Array(outbounds));
    if !endpoints.is_empty() {
        root.insert("endpoints".into(), Value::Array(endpoints));
    }
    root.insert("route".into(), json!({}));
    root.insert("experimental".into(), json!({}));
    root
}

fn add_clash_wireguard_fields(
    raw_proxies: &[serde_yaml::Value],
    proxies: &[ClashProxy],
    config: &mut Map<String, Value>,
) {
    let mut awg_options: HashMap<String, Map<String, Value>> = HashMap::new();
    let mut peer_fields: HashMap<String, Map<String, Value>> = HashMap::new();

    for (i, raw_proxy) in raw_proxies.iter().enumerate() {
        if i >= proxies.len() || y_str(raw_proxy, "type") != "wireguard" {
            continue;
        }
        let name = proxies[i].name.clone();
        let mut pf = Map::new();
        if y_get(raw_proxy, "peers").is_none() {
            if let Some(allowed) = y_get(raw_proxy, "allowed-ips").and_then(|v| v.as_sequence()) {
                let arr: Vec<Value> = allowed.iter().filter_map(yaml_to_json).collect();
                pf.insert("allowed_ips".into(), Value::Array(arr));
            }
        }
        if let Some(ka) = y_get(raw_proxy, "persistent-keepalive") {
            if let Some(v) = yaml_to_json(ka) {
                pf.insert("persistent_keepalive_interval".into(), v);
            }
        }
        peer_fields.insert(name.clone(), pf);

        if let Some(awg_map) = y_get(raw_proxy, "amnezia-wg-option").and_then(|v| v.as_mapping()) {
            let mut vals = Map::new();
            for (k, v) in awg_map {
                if let Some(ks) = k.as_str() {
                    if CLASH_AMNEZIA_FIELDS.contains(&ks) {
                        if let Some(jv) = yaml_to_json(v) {
                            vals.insert(ks.to_string(), jv);
                        }
                    }
                }
            }
            awg_options.insert(name, vals);
        }
    }

    let Some(Value::Array(mut endpoints)) = config.shift_remove("endpoints") else {
        return;
    };
    if endpoints.is_empty() {
        return;
    }

    for item in &mut endpoints {
        let Some(ep) = item.as_object_mut() else {
            continue;
        };
        let tag = ep
            .get("tag")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if let Some(opts) = awg_options.get(&tag) {
            for (k, v) in opts {
                ep.insert(k.clone(), v.clone());
            }
        }
        if let Some(pf) = peer_fields.get(&tag) {
            if let Some(Value::Array(peers)) = ep.get_mut("peers") {
                if peers.len() == 1 {
                    if let Some(peer) = peers[0].as_object_mut() {
                        for (k, v) in pf {
                            peer.insert(k.clone(), v.clone());
                        }
                    }
                }
            }
        }
    }

    let migrated = move_amnezia_wireguard_fields(endpoints);
    config.insert("endpoints".into(), Value::Array(migrated));
}

// =========================================================================
// YAML value helpers
// =========================================================================

fn y_get<'a>(v: &'a serde_yaml::Value, key: &str) -> Option<&'a serde_yaml::Value> {
    v.as_mapping()?.get(serde_yaml::Value::String(key.into()))
}

fn y_str(v: &serde_yaml::Value, key: &str) -> String {
    y_get(v, key)
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string()
}

fn y_scalar_str(v: &serde_yaml::Value, key: &str) -> String {
    match y_get(v, key) {
        Some(serde_yaml::Value::String(s)) => s.clone(),
        Some(serde_yaml::Value::Number(n)) => n.to_string(),
        Some(serde_yaml::Value::Bool(b)) => b.to_string(),
        _ => String::new(),
    }
}

fn y_int(v: &serde_yaml::Value, key: &str) -> i64 {
    match y_get(v, key) {
        Some(serde_yaml::Value::Number(n)) => n.as_i64().unwrap_or(0),
        Some(serde_yaml::Value::String(s)) => s.parse::<i64>().unwrap_or(0),
        _ => 0,
    }
}

fn y_bool(v: &serde_yaml::Value, key: &str) -> bool {
    match y_get(v, key) {
        Some(serde_yaml::Value::Bool(b)) => *b,
        Some(serde_yaml::Value::Number(n)) => n.as_i64() == Some(1),
        Some(serde_yaml::Value::String(s)) => matches!(s.as_str(), "true" | "1"),
        _ => false,
    }
}

fn y_str_list(v: &serde_yaml::Value, key: &str) -> Vec<String> {
    let Some(seq) = y_get(v, key).and_then(|x| x.as_sequence()) else {
        return Vec::new();
    };
    seq.iter()
        .filter_map(|item| match item {
            serde_yaml::Value::String(s) => Some(s.clone()),
            serde_yaml::Value::Number(n) => Some(n.to_string()),
            _ => None,
        })
        .collect()
}

fn y_str_map(v: &serde_yaml::Value, key: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let Some(map) = y_get(v, key).and_then(|x| x.as_mapping()) else {
        return out;
    };
    for (k, val) in map {
        if let Some(ks) = k.as_str() {
            let vs = match val {
                serde_yaml::Value::String(s) => s.clone(),
                serde_yaml::Value::Number(n) => n.to_string(),
                _ => continue,
            };
            out.insert(ks.to_string(), vs);
        }
    }
    out
}

fn y_str_list_map(v: &serde_yaml::Value, key: &str) -> HashMap<String, Vec<String>> {
    let mut out = HashMap::new();
    let Some(map) = y_get(v, key).and_then(|x| x.as_mapping()) else {
        return out;
    };
    for (k, val) in map {
        if let Some(ks) = k.as_str() {
            let vals = match val {
                serde_yaml::Value::Sequence(seq) => seq
                    .iter()
                    .filter_map(|x| x.as_str().map(|s| s.to_string()))
                    .collect(),
                serde_yaml::Value::String(s) => vec![s.clone()],
                _ => continue,
            };
            out.insert(ks.to_string(), vals);
        }
    }
    out
}

fn y_reserved(v: &serde_yaml::Value, key: &str) -> Option<Vec<u8>> {
    match y_get(v, key)? {
        serde_yaml::Value::String(s) => Some(s.as_bytes().to_vec()),
        serde_yaml::Value::Sequence(seq) => {
            let bytes: Vec<u8> = seq
                .iter()
                .filter_map(|x| x.as_u64().and_then(|n| u8::try_from(n).ok()))
                .collect();
            Some(bytes)
        }
        _ => None,
    }
}

fn yaml_to_json(v: &serde_yaml::Value) -> Option<Value> {
    serde_json::to_value(v).ok()
}
