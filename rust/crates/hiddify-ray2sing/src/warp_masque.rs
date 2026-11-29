//! WARP, MASQUE, WARP-over-MASQUE, Edge Search, and Aether chain conversion
//! matching `warp.go`, `masque.go`, `h_masque_warp.go`, `h_edge_search.go`, `aether.go`,
//! and `sing-box/common/cloudflare/h_warp_detect.go`.

use std::collections::BTreeMap;
use std::net::{IpAddr, SocketAddr};
use std::str::FromStr;

use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};

use crate::util::{
    encode_go_query, format_go_duration_ns, fragment_escape, get_one_of_n, hex_decode, hex_encode,
    ip_in_cidr, join_host_port, listable_json, normalize_str, parse_cidr_prefix, parse_go_query,
    parse_url, path_escape, path_unescape, split_host_port, split_list, to_bool, to_int,
    userinfo_escape, warp_duration_ns, GoUrl,
};
use crate::wireguard::{get_wireguard_noise, noise_preset_by_name, AwgOptions};

const WARP_PREFIXES: &[&str] = &[
    "162.159.192.0/21",
    "188.114.96.0/20",
    "8.6.112.0/24",
    "8.34.70.0/24",
    "8.34.146.0/24",
    "8.35.211.0/24",
    "8.39.125.0/24",
    "8.39.204.0/24",
    "8.39.214.0/24",
    "8.47.69.0/24",
    "2606:4700:100::/48",
    "2606:4700:d0::/48",
    "2606:4700:102::/48",
    "2606:4700:103::/48",
    "2606:4700:104::/48",
];

pub fn is_warp_address(addr: IpAddr) -> bool {
    WARP_PREFIXES.iter().any(|cidr| ip_in_cidr(addr, cidr))
}

/// Exact port of `cloudflare.IsWARPHost`.
pub fn is_warp_host(host: &str) -> bool {
    let mut h = host.trim();
    if let Ok(sa) = SocketAddr::from_str(h) {
        return is_warp_address(sa.ip());
    }
    h = h.trim_matches(|c| c == '[' || c == ']');
    if let Ok(ip) = IpAddr::from_str(h) {
        return is_warp_address(ip);
    }
    if let Some((name, _)) = h.split_once(':') {
        h = name;
    }
    let lower = h.to_ascii_lowercase();
    let trimmed = lower.trim_end_matches('.');
    trimmed == "cloudflareclient.com" || trimmed.ends_with(".cloudflareclient.com")
}

/// Inserts `EdgeSearchOptions` fields into a scanner JSON object (`h_edge_search.go`).
pub fn insert_edge_search_options(obj: &mut Map<String, Value>, params: &BTreeMap<String, String>) {
    let timeout_str = get_one_of_n(params, "", &["search_timeout"]);
    let search_timeout_ns: i64 = match timeout_str.to_ascii_lowercase().as_str() {
        "deep" | "unlimited" | "none" | "inf" | "infinite" => -1,
        _ => warp_duration_ns(timeout_str),
    };
    if search_timeout_ns != 0 {
        obj.insert(
            "search_timeout".to_string(),
            Value::String(format_go_duration_ns(search_timeout_ns)),
        );
    }
    let dc = to_int(get_one_of_n(params, "", &["deep_concurrency"]));
    if dc != 0 {
        obj.insert("deep_concurrency".to_string(), json!(dc));
    }
    let b4 = to_int(get_one_of_n(params, "", &["block_bits_ipv4", "block_bits_v4"]));
    if b4 != 0 {
        obj.insert("block_bits_ipv4".to_string(), json!(b4));
    }
    let b6 = to_int(get_one_of_n(params, "", &["block_bits_ipv6", "block_bits_v6"]));
    if b6 != 0 {
        obj.insert("block_bits_ipv6".to_string(), json!(b6));
    }
}

/// Exact port of `h_edge_search.go:psiphonScanner`.
pub fn psiphon_scanner(params: &BTreeMap<String, String>) -> Option<Value> {
    const KEYS: &[&str] = &[
        "scanner",
        "scan",
        "scan_sets",
        "scan_cidrs",
        "scan_sni",
        "scan_candidates",
        "scan_count",
        "scan_concurrency",
        "scan_timeout",
        "max_rtt",
        "search_timeout",
        "deep_concurrency",
        "block_bits_ipv4",
        "block_bits_v4",
        "block_bits_ipv6",
        "block_bits_v6",
    ];
    if !KEYS.iter().any(|k| params.contains_key(&normalize_str(k))) {
        return None;
    }
    let mut m = Map::new();
    let val = get_one_of_n(params, "", &["scanner", "scan"]);
    if !val.is_empty() {
        m.insert("enabled".to_string(), Value::Bool(to_bool(val, true)));
    }
    let cidrs_raw = get_one_of_n(params, "", &["scan_cidrs"]);
    if !cidrs_raw.is_empty() {
        let mut parsed_cidrs = Vec::new();
        let mut all_ok = true;
        for c in split_list(cidrs_raw) {
            match parse_cidr_prefix(&c) {
                Ok(p) => parsed_cidrs.push(p),
                Err(_) => {
                    all_ok = false;
                    break;
                }
            }
        }
        if all_ok {
            if let Some(v) = listable_json(parsed_cidrs) {
                m.insert("cidrs".to_string(), v);
            }
        }
    }
    if let Some(v) = listable_json(split_list(get_one_of_n(params, "", &["scan_sni"]))) {
        m.insert("server_names".to_string(), v);
    }
    if let Some(v) = listable_json(split_list(get_one_of_n(params, "", &["scan_sets"]))) {
        m.insert("sets".to_string(), v);
    }
    let max_rtt = warp_duration_ns(get_one_of_n(params, "", &["max_rtt", "scan_max_rtt"]));
    if max_rtt != 0 {
        m.insert("max_rtt".to_string(), Value::String(format_go_duration_ns(max_rtt)));
    }
    let timeout = warp_duration_ns(get_one_of_n(params, "", &["scan_timeout"]));
    if timeout != 0 {
        m.insert("timeout".to_string(), Value::String(format_go_duration_ns(timeout)));
    }
    let count = to_int(get_one_of_n(params, "", &["scan_count"]));
    if count != 0 {
        m.insert("count".to_string(), json!(count));
    }
    let conc = to_int(get_one_of_n(params, "", &["scan_concurrency"]));
    if conc != 0 {
        m.insert("concurrency".to_string(), json!(conc));
    }
    insert_edge_search_options(&mut m, params);
    let cand = to_int(get_one_of_n(params, "", &["scan_candidates"]));
    if cand != 0 {
        m.insert("candidates".to_string(), json!(cand));
    }
    Some(Value::Object(m))
}

/// Exact port of `warp.go:WarpSingbox`.
pub fn warp_singbox(url_str: &str) -> Result<Value, String> {
    let u = parse_url(url_str, 0)?;
    let p = &u.params;
    let param = |keys: &[&str]| -> &str { get_one_of_n(p, "", keys) };
    let has = |keys: &[&str]| -> bool { keys.iter().any(|k| p.contains_key(&normalize_str(k))) };

    let mode = match param(&["mode"]).to_ascii_lowercase().as_str() {
        "wg" | "wireguard" => "wg",
        "awg" => "awg",
        "masque" => "masque",
        _ => "auto",
    };

    let server = match u.hostname.to_ascii_lowercase().as_str() {
        "auto" | "auto4" | "auto6" | "default" | "random" => String::new(),
        _ => u.hostname.clone(),
    };

    let mut noise = get_wireguard_noise(p, false);
    let preset = noise_preset_by_name(param(&["ifpm"]));
    if let Some(ref pr) = preset {
        let explicit = noise.clone();
        noise = pr.wireguard();
        if explicit.count.to != 0 {
            noise.count = explicit.count;
        }
        if explicit.size.to != 0 {
            noise.size = explicit.size;
        }
        if explicit.delay.to != 0 {
            noise.delay = explicit.delay;
        }
    }
    if has(&["ifpsni", "ifpp", "ifph", "ifpnomodify"]) {
        noise.enabled = true;
        noise.sni = param(&["ifpsni"]).to_string();
        let packets = param(&["ifpp"]);
        if !packets.is_empty() {
            noise.packets.extend(packets.split(',').map(str::to_string));
        }
        let header = param(&["ifph"]);
        if !header.is_empty() {
            let clean = header.to_ascii_lowercase();
            let clean = clean.strip_prefix("0x").unwrap_or(&clean);
            if let Ok(bytes) = hex_decode(clean) {
                noise.header = bytes;
            }
        }
        noise.no_modify = to_bool(param(&["ifpnomodify"]), false);
    }

    let mut awg = AwgOptions {
        jc: to_int(param(&["jc"])) as i32,
        jmin: to_int(param(&["jmin"])) as i32,
        jmax: to_int(param(&["jmax"])) as i32,
        s1: to_int(param(&["s1"])) as i32,
        s2: to_int(param(&["s2"])) as i32,
        s3: to_int(param(&["s3"])) as i32,
        s4: to_int(param(&["s4"])) as i32,
        h1: param(&["h1"]).to_string(),
        h2: param(&["h2"]).to_string(),
        h3: param(&["h3"]).to_string(),
        h4: param(&["h4"]).to_string(),
        i1: param(&["i1"]).to_string(),
        i2: param(&["i2"]).to_string(),
        i3: param(&["i3"]).to_string(),
        i4: param(&["i4"]).to_string(),
        i5: param(&["i5"]).to_string(),
        header_protection_key: param(&["header_protection_key"]).to_string(),
        content_padding_addition: param(&["content_padding_addition"]).to_string(),
        rekey_after_time: param(&["rekey_after_time"]).to_string(),
        rekey_timeout: param(&["rekey_timeout"]).to_string(),
        reject_after_time: param(&["reject_after_time"]).to_string(),
        keepalive_timeout: param(&["keepalive_timeout"]).to_string(),
        max_handshake_attempts: param(&["max_handshake_attempts"]).to_string(),
        random_trailers: to_bool(param(&["random_trailers"]), false),
        disable_cookies: to_bool(param(&["disable_cookies"]), false),
        ip: param(&["ip"]).to_string(),
        id: param(&["id"]).to_string(),
        ib: param(&["ib"]).to_string(),
    };
    let awg_opt: Option<AwgOptions> = if awg.is_available() {
        Some(awg)
    } else if let Some(ref pr) = preset {
        awg = pr.awg();
        Some(awg)
    } else {
        None
    };

    let masque_opt: Option<Value> = if has(&[
        "vhttp",
        "masque_sni",
        "masque_insecure",
        "masque_ipv6",
        "udp_keepalive_period",
        "udp_initial_packet_size",
        "reconnect_delay",
        "fragment",
        "fragment_fallback_delay",
        "record_fragment",
        "cipher_suites",
        "curve_preferences",
        "kernel_tx",
        "kernel_rx",
    ]) {
        let mut mm = Map::new();
        mm.insert("enabled".to_string(), Value::Bool(true));
        let mut tls_m = Map::new();
        if to_bool(param(&["masque_insecure"]), false) {
            tls_m.insert("insecure".to_string(), Value::Bool(true));
        }
        if let Some(v) = listable_json(split_list(param(&["cipher_suites"]))) {
            tls_m.insert("cipher_suites".to_string(), v);
        }
        let curves = parse_curve_preferences(param(&["curve_preferences"]));
        if let Some(v) = listable_json(curves) {
            tls_m.insert("curve_preferences".to_string(), v);
        }
        if to_bool(param(&["fragment"]), false) {
            tls_m.insert("fragment".to_string(), Value::Bool(true));
        }
        let ffd = warp_duration_ns(param(&["fragment_fallback_delay"]));
        if ffd != 0 {
            tls_m.insert(
                "fragment_fallback_delay".to_string(),
                Value::String(format_go_duration_ns(ffd)),
            );
        }
        if to_bool(param(&["record_fragment"]), false) {
            tls_m.insert("record_fragment".to_string(), Value::Bool(true));
        }
        if to_bool(param(&["kernel_tx"]), false) {
            tls_m.insert("kernel_tx".to_string(), Value::Bool(true));
        }
        if to_bool(param(&["kernel_rx"]), false) {
            tls_m.insert("kernel_rx".to_string(), Value::Bool(true));
        }
        if !tls_m.is_empty() {
            mm.insert("tls".to_string(), Value::Object(tls_m));
        }
        if to_bool(param(&["masque_ipv6"]), false) {
            mm.insert("use_ipv6".to_string(), Value::Bool(true));
        }
        let ka = warp_duration_ns(param(&["udp_keepalive_period"]));
        if ka != 0 {
            mm.insert(
                "udp_keepalive_period".to_string(),
                Value::String(format_go_duration_ns(ka)),
            );
        }
        let ips = to_int(param(&["udp_initial_packet_size"])) as u16;
        if ips != 0 {
            mm.insert("udp_initial_packet_size".to_string(), json!(ips));
        }
        let rd = warp_duration_ns(param(&["reconnect_delay"]));
        if rd != 0 {
            mm.insert(
                "reconnect_delay".to_string(),
                Value::String(format_go_duration_ns(rd)),
            );
        }
        let vhttp = param(&["vhttp"]);
        if !vhttp.is_empty() {
            mm.insert("vhttp".to_string(), Value::String(vhttp.to_string()));
        }
        let sni = param(&["masque_sni"]);
        if !sni.is_empty() {
            mm.insert("server_name".to_string(), Value::String(sni.to_string()));
        }
        Some(Value::Object(mm))
    } else {
        None
    };

    let mut scanner = Map::new();
    let scan_enabled = to_bool(param(&["scanner", "scan"]), true);
    if scan_enabled {
        scanner.insert("enabled".to_string(), Value::Bool(true));
    }
    let scan_ports: Vec<u16> = split_list(param(&["scan_ports"]))
        .into_iter()
        .filter_map(|s| {
            let v = to_int(&s);
            if (1..65536).contains(&v) {
                Some(v as u16)
            } else {
                None
            }
        })
        .collect();
    if let Some(v) = listable_json(scan_ports) {
        scanner.insert("ports".to_string(), v);
    }
    let cidrs_raw = param(&["scan_cidrs"]);
    if !cidrs_raw.is_empty() {
        let mut parsed = Vec::new();
        let mut all_ok = true;
        for c in split_list(cidrs_raw) {
            match parse_cidr_prefix(&c) {
                Ok(pfx) => parsed.push(pfx),
                Err(_) => {
                    all_ok = false;
                    break;
                }
            }
        }
        if all_ok {
            if let Some(v) = listable_json(parsed) {
                scanner.insert("cidrs".to_string(), v);
            }
        }
    }
    let max_rtt = warp_duration_ns(param(&["max_rtt", "scan_max_rtt"]));
    if max_rtt != 0 {
        scanner.insert("max_rtt".to_string(), Value::String(format_go_duration_ns(max_rtt)));
    }
    let scan_timeout = warp_duration_ns(param(&["scan_timeout"]));
    if scan_timeout != 0 {
        scanner.insert(
            "timeout".to_string(),
            Value::String(format_go_duration_ns(scan_timeout)),
        );
    }
    let scan_count = to_int(param(&["scan_count"]));
    if scan_count != 0 {
        scanner.insert("count".to_string(), json!(scan_count));
    }
    let scan_conc = to_int(param(&["scan_concurrency"]));
    if scan_conc != 0 {
        scanner.insert("concurrency".to_string(), json!(scan_conc));
    }
    if to_bool(param(&["search_noise", "noise_scan"]), true) {
        scanner.insert("search_noise".to_string(), Value::Bool(true));
    }
    let presets: Vec<String> = split_list(param(&["noise_presets"]))
        .into_iter()
        .filter_map(|n| noise_preset_by_name(&n).map(|pr| pr.name.to_string()))
        .collect();
    if let Some(v) = listable_json(presets) {
        scanner.insert("noise_presets".to_string(), v);
    }
    insert_edge_search_options(&mut scanner, p);

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("warp".to_string()));
    let tag = if u.name.is_empty() {
        "WARP".to_string()
    } else {
        u.name
    };
    obj.insert("tag".to_string(), Value::String(tag));

    let udp_timeout = warp_duration_ns(param(&["udp_timeout"]));
    if udp_timeout != 0 {
        obj.insert(
            "udp_timeout".to_string(),
            Value::String(format_go_duration_ns(udp_timeout)),
        );
    }
    let workers = to_int(param(&["workers"]));
    if workers != 0 {
        obj.insert("workers".to_string(), json!(workers));
    }

    let mut profile = Map::new();
    if to_bool(param(&["recreate"]), false) {
        profile.insert("recreate".to_string(), Value::Bool(true));
    }
    let lic = param(&["license"]);
    if !lic.is_empty() {
        profile.insert("license".to_string(), Value::String(lic.to_string()));
    }
    if !profile.is_empty() {
        obj.insert("profile".to_string(), Value::Object(profile));
    }

    if !u.username.is_empty() {
        obj.insert("unique_identifier".to_string(), Value::String(u.username));
    }
    obj.insert("server".to_string(), Value::String(server));
    if u.port != 0 {
        obj.insert("server_port".to_string(), json!(u.port));
    }
    obj.insert("noise".to_string(), noise.to_noise_json_always());
    if let Some(awg_val) = awg_opt {
        obj.insert("awg".to_string(), awg_val.to_json());
    }
    obj.insert("mode".to_string(), Value::String(mode.to_string()));
    if let Some(mv) = masque_opt {
        obj.insert("masque".to_string(), mv);
    }
    let mtu = to_int(get_one_of_n(p, "1280", &["mtu"])) as u32;
    if mtu != 0 {
        obj.insert("mtu".to_string(), json!(mtu));
    }
    obj.insert("scanner".to_string(), Value::Object(scanner));

    Ok(Value::Object(obj))
}

/// Validates curve preference names accepted by sing-box `option.CurvePreference`.
fn parse_curve_preferences(raw: &str) -> Vec<String> {
    let mut out = Vec::new();
    for item in split_list(raw) {
        let canonical = match item.to_ascii_lowercase().as_str() {
            "p256" => "P256",
            "p384" => "P384",
            "p521" => "P521",
            "x25519" => "X25519",
            "x25519mlkem768" => "X25519MLKEM768",
            _ => return Vec::new(),
        };
        out.push(canonical.to_string());
    }
    out
}

/// Exact port of `masque.go:splitMasqueKeyLink`.
fn split_masque_key_link(link: &str) -> (String, String, bool) {
    let Some(without_scheme) = link.strip_prefix("masque://") else {
        return (String::new(), link.to_string(), false);
    };
    let (base, frag) = match without_scheme.split_once('#') {
        Some((a, b)) => (a, Some(b)),
        None => (without_scheme, None),
    };
    let (body, raw_query) = match base.split_once('?') {
        Some((a, b)) => (a, Some(b)),
        None => (base, None),
    };
    let Some(at) = body.rfind('@') else {
        return (String::new(), link.to_string(), false);
    };
    if at == 0 {
        return (String::new(), link.to_string(), false);
    }
    if let Some(rq) = raw_query {
        let q = parse_go_query(rq);
        let has_key = q.iter().any(|(k, vals)| {
            (k == "key" || k == "private_key") && vals.first().map(|v| !v.is_empty()).unwrap_or(false)
        });
        if has_key {
            return (String::new(), link.to_string(), false);
        }
    }
    let key = path_unescape(&body[..at]).unwrap_or_else(|_| body[..at].to_string());
    let mut rest = format!("masque://{}", &body[at + 1..]);
    if let Some(rq) = raw_query {
        rest.push('?');
        rest.push_str(rq);
    }
    if let Some(f) = frag {
        rest.push('#');
        rest.push_str(f);
    }
    (key.trim().to_string(), rest, true)
}

fn is_masque_address(host: &str) -> bool {
    let trimmed = host.trim_matches(|c| c == '[' || c == ']');
    if IpAddr::from_str(trimmed).is_ok() {
        return true;
    }
    host.contains('.')
}

fn is_ipv6_endpoint(endpoint: &str) -> bool {
    if endpoint.starts_with('[') {
        return true;
    }
    matches!(IpAddr::from_str(endpoint), Ok(IpAddr::V6(_)))
}

#[derive(Debug, Clone, Default)]
struct MasqueDevice {
    private_key: String,
    endpoint_public_key: String,
    ipv4: String,
    ipv6: String,
    endpoint_v4: String,
    endpoint_v6: String,
    endpoint_h2_v4: String,
    endpoint_h2_v6: String,
    id: String,
    license: String,
}

impl MasqueDevice {
    fn to_json(&self) -> Value {
        let mut m = Map::new();
        m.insert(
            "private_key".to_string(),
            Value::String(self.private_key.clone()),
        );
        for (k, v) in [
            ("endpoint_public_key", &self.endpoint_public_key),
            ("ipv4", &self.ipv4),
            ("ipv6", &self.ipv6),
            ("endpoint_v4", &self.endpoint_v4),
            ("endpoint_v6", &self.endpoint_v6),
            ("endpoint_h2_v4", &self.endpoint_h2_v4),
            ("endpoint_h2_v6", &self.endpoint_h2_v6),
            ("id", &self.id),
            ("license", &self.license),
        ] {
            if !v.is_empty() {
                m.insert(k.to_string(), Value::String(v.clone()));
            }
        }
        Value::Object(m)
    }

    fn first_endpoint_host_port(&self) -> (String, u16) {
        for ep in [
            &self.endpoint_v4,
            &self.endpoint_v6,
            &self.endpoint_h2_v4,
            &self.endpoint_h2_v6,
        ] {
            if ep.is_empty() {
                continue;
            }
            if let Ok((host, port_s)) = split_host_port(ep) {
                let mut port = port_s.parse::<i64>().unwrap_or(0);
                if !(1..=65535).contains(&port) {
                    port = 443;
                }
                return (host, port as u16);
            }
            return (ep.trim_matches(|c| c == '[' || c == ']').to_string(), 443);
        }
        (String::new(), 0)
    }
}

/// Exact port of `masque.go:MasqueSingbox` + `h_masque_warp.go:MasqueLinkSingbox`.
/// Returns `(Option<outbound>, Option<endpoint>)`.
pub fn masque_link_singbox(link: &str) -> Result<(Option<Value>, Option<Value>), String> {
    let (key, rest_link, is_key_link) = split_masque_key_link(link);
    let mut u = parse_url(&rest_link, 443)?;
    let p = &u.params;
    let param = |keys: &[&str]| -> &str { get_one_of_n(p, "", keys) };

    let host_is_endpoint = !is_key_link
        && u.username.is_empty()
        && param(&["endpoint", "endpoint6"]).is_empty()
        && is_masque_address(&u.hostname);

    let mut id = u.username.clone();
    if id.is_empty() && !is_key_link && !host_is_endpoint {
        id = u.hostname.clone();
    }

    let mut device = MasqueDevice {
        id: id.clone(),
        private_key: param(&["key", "private_key"]).to_string(),
        endpoint_public_key: param(&["peer", "endpoint_public_key", "public_key"]).to_string(),
        ipv4: param(&["addr", "ipv4"]).to_string(),
        ipv6: param(&["addr6", "ipv6_addr"]).to_string(),
        endpoint_h2_v4: param(&["cfdef", "endpoint_h2"]).to_string(),
        license: param(&["license"]).to_string(),
        ..Default::default()
    };

    for ep in [param(&["endpoint"]), param(&["endpoint6"])] {
        if ep.is_empty() {
            continue;
        }
        if is_ipv6_endpoint(ep) {
            device.endpoint_v6 = ep.to_string();
        } else {
            device.endpoint_v4 = ep.to_string();
        }
    }
    if !device.endpoint_h2_v4.is_empty() && is_ipv6_endpoint(&device.endpoint_h2_v4) {
        device.endpoint_h2_v6 = std::mem::take(&mut device.endpoint_h2_v4);
    }

    let mut insecure = to_bool(param(&["insecure", "masque_insecure"]), false);
    if is_key_link || host_is_endpoint {
        if is_key_link {
            device.private_key = key;
        }
        let endpoint = join_host_port(&u.hostname, &u.port.to_string());
        if is_ipv6_endpoint(&u.hostname) {
            device.endpoint_v6 = endpoint;
        } else {
            device.endpoint_v4 = endpoint;
        }
        for raw_addr in split_list(param(&["address", "ip"])) {
            let ip_part = raw_addr.split('/').next().unwrap_or(&raw_addr);
            if let Ok(ip) = IpAddr::from_str(ip_part) {
                match ip {
                    IpAddr::V4(_) if device.ipv4.is_empty() => device.ipv4 = ip.to_string(),
                    IpAddr::V6(_) if device.ipv6.is_empty() => device.ipv6 = ip.to_string(),
                    _ => {}
                }
            }
        }
        if device.ipv4.is_empty() && device.ipv6.is_empty() {
            device.ipv4 = "172.16.0.2".to_string();
        }
        if is_key_link {
            insecure = to_bool(param(&["insecure", "allow_insecure"]), true);
        }
        u.name = u.name.replace('+', " ");
    }

    let mut tls_m = Map::new();
    if insecure {
        tls_m.insert("insecure".to_string(), Value::Bool(true));
    }
    let pins = split_list(param(&[
        "pin",
        "pinned_peer_public_key_sha256",
        "certificate_public_key_sha256",
    ]));
    if let Some(v) = listable_json(pins) {
        tls_m.insert("certificate_public_key_sha256".to_string(), v);
    }
    if let Some(v) = listable_json(split_list(param(&["cipher_suites"]))) {
        tls_m.insert("cipher_suites".to_string(), v);
    }
    let curves = parse_curve_preferences(param(&["curve_preferences"]));
    if let Some(v) = listable_json(curves) {
        tls_m.insert("curve_preferences".to_string(), v);
    }
    let frag = !param(&["split"]).is_empty()
        || to_bool(param(&["fragment"]), false)
        || !param(&["packets"]).is_empty();
    if frag {
        tls_m.insert("fragment".to_string(), Value::Bool(true));
    }
    let ffd = warp_duration_ns(param(&["fragment_fallback_delay"]));
    if ffd != 0 {
        tls_m.insert(
            "fragment_fallback_delay".to_string(),
            Value::String(format_go_duration_ns(ffd)),
        );
    }
    if to_bool(param(&["record_fragment"]), false) {
        tls_m.insert("record_fragment".to_string(), Value::Bool(true));
    }
    if to_bool(param(&["kernel_tx"]), false) {
        tls_m.insert("kernel_tx".to_string(), Value::Bool(true));
    }
    if to_bool(param(&["kernel_rx"]), false) {
        tls_m.insert("kernel_rx".to_string(), Value::Bool(true));
    }
    let ech = param(&["ech", "ech_config_list"]).replace(' ', "+");
    if !ech.is_empty() {
        tls_m.insert("ech".to_string(), json!({ "enabled": true, "config": ech }));
    }

    let use_ipv6 = to_bool(param(&["ipv6", "use_ipv6", "masque_ipv6"]), false);
    let udp_timeout = warp_duration_ns(param(&["udp_timeout"]));
    let udp_keepalive = warp_duration_ns(param(&[
        "udp_keepalive_period",
        "keepalive",
        "keep_alive_period",
    ]));
    let udp_init_pkt = to_int(param(&["udp_initial_packet_size"])) as u16;
    let mtu = to_int(param(&["mtu"])) as u32;
    let reconnect_delay = warp_duration_ns(param(&["reconnect_delay"]));
    let mut vhttp = param(&["vhttp", "transport"]).to_ascii_lowercase();
    if vhttp.is_empty() && to_bool(param(&["h2"]), false) {
        vhttp = "h2".to_string();
    }
    if !matches!(vhttp.as_str(), "h2" | "h3" | "auto") {
        vhttp.clear();
    }
    let server_name = param(&["sni", "masque_sni", "server_name"]).to_string();

    let scan_enabled = to_bool(param(&["scanner", "scan"]), true);
    let mut scanner = Map::new();
    if scan_enabled {
        scanner.insert("enabled".to_string(), Value::Bool(true));
    }
    let scan_max_rtt = warp_duration_ns(param(&["max_rtt", "scan_max_rtt"]));
    if scan_max_rtt != 0 {
        scanner.insert(
            "max_rtt".to_string(),
            Value::String(format_go_duration_ns(scan_max_rtt)),
        );
    }
    let scan_timeout = warp_duration_ns(param(&["scan_timeout"]));
    if scan_timeout != 0 {
        scanner.insert(
            "timeout".to_string(),
            Value::String(format_go_duration_ns(scan_timeout)),
        );
    }
    let scan_count = to_int(param(&["scan_count"]));
    if scan_count != 0 {
        scanner.insert("count".to_string(), json!(scan_count));
    }
    let scan_conc = to_int(param(&["scan_concurrency"]));
    if scan_conc != 0 {
        scanner.insert("concurrency".to_string(), json!(scan_conc));
    }

    let tag = if u.name.is_empty() {
        "MASQUE".to_string()
    } else {
        u.name
    };

    // Determine if this masque:// link is Cloudflare WARP (`isWARPMasque`).
    let sn_lower = server_name.trim().to_ascii_lowercase();
    let is_warp = sn_lower.is_empty()
        || is_warp_host(&sn_lower)
        || [
            &device.endpoint_v4,
            &device.endpoint_v6,
            &device.endpoint_h2_v4,
            &device.endpoint_h2_v6,
        ]
        .iter()
        .any(|ep| !ep.is_empty() && is_warp_host(ep));

    if is_warp {
        let unique_id = if !id.is_empty() {
            id.clone()
        } else if !device.id.is_empty() {
            device.id.clone()
        } else {
            let seed = if !device.private_key.is_empty() {
                device.private_key.clone()
            } else {
                [
                    device.endpoint_v4.as_str(),
                    device.endpoint_v6.as_str(),
                    device.endpoint_h2_v4.as_str(),
                    device.endpoint_h2_v6.as_str(),
                    server_name.as_str(),
                ]
                .join("|")
            };
            let sum = Sha256::digest(seed.as_bytes());
            format!("masque-{}", hex_encode(&sum[..6]))
        };

        let mut wm = Map::new();
        wm.insert("enabled".to_string(), Value::Bool(true));
        if !tls_m.is_empty() {
            wm.insert("tls".to_string(), Value::Object(tls_m));
        }
        if use_ipv6 {
            wm.insert("use_ipv6".to_string(), Value::Bool(true));
        }
        if udp_keepalive != 0 {
            wm.insert(
                "udp_keepalive_period".to_string(),
                Value::String(format_go_duration_ns(udp_keepalive)),
            );
        }
        if udp_init_pkt != 0 {
            wm.insert("udp_initial_packet_size".to_string(), json!(udp_init_pkt));
        }
        if reconnect_delay != 0 {
            wm.insert(
                "reconnect_delay".to_string(),
                Value::String(format_go_duration_ns(reconnect_delay)),
            );
        }
        if !vhttp.is_empty() {
            wm.insert("vhttp".to_string(), Value::String(vhttp));
        }
        if !server_name.is_empty() {
            wm.insert("server_name".to_string(), Value::String(server_name));
        }
        let mut ep_server = String::new();
        let mut ep_port: u16 = 0;
        if !device.private_key.is_empty() {
            wm.insert("device".to_string(), device.to_json());
        } else if !scan_enabled {
            let (h, pt) = device.first_endpoint_host_port();
            ep_server = h;
            ep_port = pt;
        }

        let mut ep = Map::new();
        ep.insert("type".to_string(), Value::String("warp".to_string()));
        ep.insert("tag".to_string(), Value::String(tag));
        if udp_timeout != 0 {
            ep.insert(
                "udp_timeout".to_string(),
                Value::String(format_go_duration_ns(udp_timeout)),
            );
        }
        if !device.license.is_empty() {
            ep.insert("profile".to_string(), json!({ "license": device.license }));
        }
        if !unique_id.is_empty() {
            ep.insert("unique_identifier".to_string(), Value::String(unique_id));
        }
        ep.insert("server".to_string(), Value::String(ep_server));
        if ep_port != 0 {
            ep.insert("server_port".to_string(), json!(ep_port));
        }
        ep.insert(
            "noise".to_string(),
            crate::wireguard::FakePacketOptions::default().to_noise_json_always(),
        );
        ep.insert("mode".to_string(), Value::String("masque".to_string()));
        ep.insert("masque".to_string(), Value::Object(wm));
        let warp_mtu = if mtu == 0 { 1280 } else { mtu };
        ep.insert("mtu".to_string(), json!(warp_mtu));
        ep.insert("scanner".to_string(), Value::Object(scanner));
        return Ok((None, Some(Value::Object(ep))));
    }

    if device.private_key.is_empty() {
        return Err("masque link to a server that is not WARP has no device key".to_string());
    }

    let mut out = Map::new();
    out.insert("type".to_string(), Value::String("masque".to_string()));
    out.insert("tag".to_string(), Value::String(tag));
    out.insert("device".to_string(), device.to_json());
    if !tls_m.is_empty() {
        out.insert("tls".to_string(), Value::Object(tls_m));
    }
    if use_ipv6 {
        out.insert("use_ipv6".to_string(), Value::Bool(true));
    }
    if udp_timeout != 0 {
        out.insert(
            "udp_timeout".to_string(),
            Value::String(format_go_duration_ns(udp_timeout)),
        );
    }
    if udp_keepalive != 0 {
        out.insert(
            "udp_keepalive_period".to_string(),
            Value::String(format_go_duration_ns(udp_keepalive)),
        );
    }
    if udp_init_pkt != 0 {
        out.insert("udp_initial_packet_size".to_string(), json!(udp_init_pkt));
    }
    if mtu != 0 {
        out.insert("mtu".to_string(), json!(mtu));
    }
    if !id.is_empty() {
        out.insert("unique_identifier".to_string(), Value::String(id));
    }
    if reconnect_delay != 0 {
        out.insert(
            "reconnect_delay".to_string(),
            Value::String(format_go_duration_ns(reconnect_delay)),
        );
    }
    out.insert("scanner".to_string(), Value::Object(scanner));
    if !vhttp.is_empty() {
        out.insert("vhttp".to_string(), Value::String(vhttp));
    }
    if !server_name.is_empty() {
        out.insert("server_name".to_string(), Value::String(server_name));
    }
    Ok((Some(Value::Object(out)), None))
}

/// Exact port of `masque.go:expandInnerLinks`.
pub fn expand_inner_links(config: &str) -> String {
    if !config.starts_with("masque://") || config.contains(" -> ") {
        return config.to_string();
    }
    let Ok(u) = GoUrl::parse(config) else {
        return config.to_string();
    };
    let mut inner = String::new();
    let mut kept = BTreeMap::new();
    for (k, vals) in parse_go_query(&u.raw_query) {
        if k == "inner" {
            if let Some(first) = vals.first() {
                inner = first.clone();
            }
        } else if let Some(first) = vals.first() {
            kept.insert(k, first.clone());
        }
    }
    if inner.is_empty() {
        return config.to_string();
    }
    let mut outer = format!("{}://", u.scheme);
    if !u.username.is_empty() || u.has_password {
        outer.push_str(&userinfo_escape(&u.username));
        if u.has_password {
            outer.push(':');
            outer.push_str(&userinfo_escape(&u.password));
        }
        outer.push('@');
    }
    outer.push_str(&u.host);
    outer.push_str(&u.path);
    if !kept.is_empty() {
        outer.push('?');
        outer.push_str(&encode_go_query(&kept));
    }
    if !u.fragment.is_empty() {
        outer.push('#');
        outer.push_str(&fragment_escape(&u.fragment));
    }
    format!("{} -> {}", expand_inner_links(&inner), outer)
}

/// Exact port of `warp.go:warpBehindDetour` on JSON endpoint object.
pub fn warp_behind_detour(ep: &mut Map<String, Value>) {
    if ep.get("type").and_then(Value::as_str) != Some("warp") {
        return;
    }
    let remove_scanner = if let Some(scanner) = ep.get_mut("scanner").and_then(Value::as_object_mut)
    {
        scanner.remove("enabled");
        scanner.remove("search_noise");
        scanner.is_empty()
    } else {
        false
    };
    if remove_scanner {
        ep.remove("scanner");
    }
    ep.insert("rotate_ports".to_string(), Value::Bool(false));
}

/// Exact port of `warp.go:disableMasqueScanner` on JSON outbound object.
pub fn disable_masque_scanner(out: &mut Map<String, Value>) {
    if out.get("type").and_then(Value::as_str) != Some("masque") {
        return;
    }
    if let Some(scanner) = out.get_mut("scanner").and_then(Value::as_object_mut) {
        scanner.remove("enabled");
    }
}

// =========================================================================
// Aether (`aether.go`)
// =========================================================================

const AETHER_MASQUE_SNI: &str = "www.cloudflare.com";

struct AetherHop {
    role: &'static str,
    masque: bool,
    endpoint: String,
    scan: bool,
}

fn aether_carrier_mode(value: &str) -> &'static str {
    match value.to_ascii_lowercase().as_str() {
        "chain" => "chain",
        "reverse" => "reverse",
        "only" => "only",
        _ => "",
    }
}

fn aether_endpoint(value: &str) -> String {
    let Ok((host, port_s)) = split_host_port(value.trim()) else {
        return String::new();
    };
    if host.is_empty() {
        return String::new();
    }
    let Ok(n) = port_s.parse::<i64>() else {
        return String::new();
    };
    if !(1..=65535).contains(&n) {
        return String::new();
    }
    join_host_port(&host, &port_s)
}

fn aether_same_host(outer: &str, inner: &str) -> bool {
    if outer.is_empty() || inner.is_empty() {
        return false;
    }
    let oh = split_host_port(outer).map(|(h, _)| h).unwrap_or_default();
    let ih = split_host_port(inner).map(|(h, _)| h).unwrap_or_default();
    oh == ih
}

fn aether_identity(link: &str) -> String {
    let base = link.split_once('#').map(|(a, _)| a).unwrap_or(link).trim();
    let sum = Sha256::digest(base.as_bytes());
    format!("aether-{}", hex_encode(&sum[..6]))
}

pub fn aether_chain(link: &str) -> Result<String, String> {
    let u = parse_url(link, 0)?;
    let param = |k: &str| -> String {
        u.params
            .get(&normalize_str(k))
            .map(|s| s.trim().to_string())
            .unwrap_or_default()
    };
    let name = if u.name.is_empty() {
        "Aether".to_string()
    } else {
        u.name.clone()
    };

    let mut protocol = param("protocol").to_ascii_lowercase();
    if protocol.is_empty() {
        protocol = "wg".to_string();
    }
    let psiphon_raw = param("psiphon");
    let tor_raw = param("tor");
    let psiphon = aether_carrier_mode(&psiphon_raw);
    let tor = aether_carrier_mode(&tor_raw);
    if (psiphon.is_empty() && !psiphon_raw.is_empty()) || (tor.is_empty() && !tor_raw.is_empty()) {
        return Err(format!("aether link {name:?}: unknown psiphon or tor mode"));
    }
    if !psiphon.is_empty()
        && !tor.is_empty()
        && !((psiphon == "chain" && tor == "reverse") || (psiphon == "reverse" && tor == "chain"))
    {
        return Err(format!(
            "aether link {name:?}: psiphon and tor go together only one inside the tunnel and the other around it"
        ));
    }

    let mut inside = Vec::new();
    let mut around = Vec::new();
    let mut only = Vec::new();

    if !psiphon.is_empty() {
        let mut q = BTreeMap::new();
        let region = param("region").to_ascii_uppercase();
        if !region.is_empty() {
            q.insert("region".to_string(), region);
        }
        let pl = format!("psiphon://?{}#{}", encode_go_query(&q), path_escape(&name));
        match psiphon {
            "chain" => inside.push(pl),
            "reverse" => around.push(pl),
            _ => only.push(pl),
        }
    }
    if !tor.is_empty() {
        let tl = format!("tor://#{}", path_escape(&name));
        match tor {
            "chain" => inside.push(tl),
            "reverse" => around.push(tl),
            _ => only.push(tl),
        }
    }
    if !only.is_empty() {
        if only.len() > 1 || !inside.is_empty() || !around.is_empty() {
            return Err(format!(
                "aether link {name:?}: psiphon or tor alone goes with nothing else"
            ));
        }
        return Ok(only.remove(0));
    }

    let endpoint = if !u.hostname.is_empty() && u.port != 0 {
        join_host_port(&u.hostname, &u.port.to_string())
    } else {
        String::new()
    };
    let outer = aether_endpoint(&param("outer"));
    let mut inner = aether_endpoint(&param("inner"));

    let hops: Vec<AetherHop> = match protocol.as_str() {
        "wg" | "wireguard" | "warp" => vec![AetherHop {
            role: "wg",
            masque: false,
            endpoint,
            scan: true,
        }],
        "masque" => vec![AetherHop {
            role: "masque",
            masque: true,
            endpoint,
            scan: true,
        }],
        "gool" | "gool-classic" | "wiw" | "warp-in-warp" => {
            if aether_same_host(&outer, &inner) {
                inner.clear();
            }
            vec![
                AetherHop {
                    role: "inner-wg",
                    masque: false,
                    endpoint: inner,
                    scan: false,
                },
                AetherHop {
                    role: "wg",
                    masque: false,
                    endpoint: outer,
                    scan: true,
                },
            ]
        }
        "wg-over-masque" => vec![
            AetherHop {
                role: "inner-wg",
                masque: false,
                endpoint: inner,
                scan: false,
            },
            AetherHop {
                role: "masque",
                masque: true,
                endpoint: outer,
                scan: true,
            },
        ],
        "mim" | "masque-in-masque" => {
            if aether_same_host(&outer, &inner) {
                inner.clear();
            }
            vec![
                AetherHop {
                    role: "inner-masque",
                    masque: true,
                    endpoint: inner,
                    scan: false,
                },
                AetherHop {
                    role: "masque",
                    masque: true,
                    endpoint: outer,
                    scan: true,
                },
            ]
        }
        other => return Err(format!("aether link {name:?}: unknown protocol {other:?}")),
    };

    let mut transport = param("transport").to_ascii_lowercase();
    if transport != "h2" {
        transport = "h3".to_string();
    }
    if !around.is_empty() {
        if !hops.last().map(|h| h.masque).unwrap_or(false) {
            return Err(format!(
                "aether link {name:?}: WARP through psiphon or tor needs a MASQUE protocol"
            ));
        }
        transport = "h2".to_string();
    }
    let ip_p = param("ip").to_ascii_lowercase();
    let ipv6 = ip_p == "v6" || ip_p == "6";
    let mut sni = param("sni");
    if sni.is_empty() {
        sni = AETHER_MASQUE_SNI.to_string();
    }
    let no_noise = param("noize").eq_ignore_ascii_case("off");
    let identity = aether_identity(link);
    let scan_mode = param("scan").to_ascii_lowercase();
    let frag_on = param("fragment") == "1";

    let mut links = inside;
    for hop in hops {
        let mut q = BTreeMap::new();
        if hop.masque {
            q.insert("mode".to_string(), "masque".to_string());
            q.insert("vhttp".to_string(), transport.clone());
            q.insert("masque_sni".to_string(), sni.clone());
            if ipv6 {
                q.insert("masque_ipv6".to_string(), "1".to_string());
            }
            if frag_on {
                q.insert("fragment".to_string(), "1".to_string());
            }
        } else {
            q.insert("mode".to_string(), "wg".to_string());
            if no_noise {
                q.insert("search_noise".to_string(), "0".to_string());
            }
        }
        if hop.scan && hop.endpoint.is_empty() {
            match scan_mode.as_str() {
                "turbo" => {
                    q.insert("scan_count".to_string(), "16".to_string());
                }
                "thorough" => {
                    q.insert("scan_count".to_string(), "256".to_string());
                }
                "ironclad" => {
                    q.insert("max_rtt".to_string(), "2s".to_string());
                }
                _ => {}
            }
            if ipv6 {
                if hop.masque {
                    q.insert("scan_cidrs".to_string(), "2606:4700:103::/64".to_string());
                } else {
                    q.insert(
                        "scan_cidrs".to_string(),
                        "2606:4700:d0::/64,2606:4700:d1::/64".to_string(),
                    );
                }
            }
        }
        let server = if hop.endpoint.is_empty() {
            "auto".to_string()
        } else {
            hop.endpoint
        };
        let user = format!("{identity}-{}", hop.role);
        let warp_url = format!(
            "warp://{}@{}?{}#{}",
            userinfo_escape(&user),
            server,
            encode_go_query(&q),
            fragment_escape(&name)
        );
        links.push(warp_url);
    }
    links.extend(around);
    Ok(links.join(" -> "))
}

pub fn expand_aether_link(config: &str) -> String {
    if !config.to_ascii_lowercase().starts_with("aether://") {
        return config.to_string();
    }
    aether_chain(config).unwrap_or_else(|_| config.to_string())
}

pub fn aether_singbox(link: &str) -> Result<Value, String> {
    aether_chain(link)?;
    Err("aether link stands for several outbounds and is read as a chain".to_string())
}
