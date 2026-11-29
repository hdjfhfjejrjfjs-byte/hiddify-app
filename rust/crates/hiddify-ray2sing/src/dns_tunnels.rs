//! DNS tunnel protocol parsers matching `dnstt.go`, `masterdns.go`, `soar.go`,
//! `slipnet.go`, and `dnst.go`.

use std::collections::BTreeMap;

use base64::Engine as _;
use serde_json::{json, Map, Value};

use crate::common::insert_dialer_options;
use crate::util::{
    decode_base64_fault_tolerant, duration_or_seconds_ns, encode_go_query, format_go_duration_ns,
    fragment_escape, get_one_of_n, hex_decode, is_base64_chars_only, join_host_port,
    listable_json, normalize_str, parse_go_query, parse_url, path_unescape, to_bool, to_bool_opt,
    to_duration_opt_ns, to_float_opt, to_int, to_int_opt, userinfo_escape, GoUrl,
};

const DEFAULT_MASTERDNS_RESOLVERS: &[&str] = &[
    "8.8.8.8",
    "8.8.4.4",
    "1.1.1.1",
    "1.0.0.1",
    "9.9.9.9",
    "149.112.112.112",
    "208.67.222.222",
    "208.67.220.220",
];

// =========================================================================
// Shared SmartPool & ResolverDiscovery helpers
// =========================================================================

#[derive(Debug, Clone, Default)]
struct SmartPoolOpt {
    enabled: bool,
    load_balance: String,
    discovery: Option<DiscoveryOpt>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct DiscoveryOpt {
    country: String,
    sample_ranges: i64,
    want: i64,
    concurrency: i64,
    pace_ns: i64,
}

impl DiscoveryOpt {
    fn is_empty(&self) -> bool {
        self.country.is_empty()
            && self.sample_ranges == 0
            && self.want == 0
            && self.concurrency == 0
            && self.pace_ns == 0
    }

    fn to_json(&self) -> Value {
        let mut m = Map::new();
        if !self.country.is_empty() {
            m.insert("country".to_string(), Value::String(self.country.clone()));
        }
        if self.sample_ranges != 0 {
            m.insert("sample_ranges".to_string(), json!(self.sample_ranges));
        }
        if self.want != 0 {
            m.insert("want".to_string(), json!(self.want));
        }
        if self.concurrency != 0 {
            m.insert("concurrency".to_string(), json!(self.concurrency));
        }
        if self.pace_ns != 0 {
            m.insert(
                "pace".to_string(),
                Value::String(format_go_duration_ns(self.pace_ns)),
            );
        }
        Value::Object(m)
    }
}

impl SmartPoolOpt {
    fn to_json(&self) -> Value {
        let mut m = Map::new();
        if self.enabled {
            m.insert("enabled".to_string(), Value::Bool(true));
        }
        if !self.load_balance.is_empty() {
            m.insert(
                "load_balance".to_string(),
                Value::String(self.load_balance.clone()),
            );
        }
        if let Some(ref d) = self.discovery {
            m.insert("discovery".to_string(), d.to_json());
        }
        Value::Object(m)
    }
}

fn discovery_option(params: &BTreeMap<String, String>) -> Option<DiscoveryOpt> {
    let d = DiscoveryOpt {
        country: get_one_of_n(params, "", &["country", "cc"]).to_ascii_lowercase(),
        sample_ranges: to_int(get_one_of_n(params, "", &["sample_ranges"])),
        want: to_int(get_one_of_n(params, "", &["discovery_want"])),
        concurrency: to_int(get_one_of_n(params, "", &["discovery_concurrency"])),
        pace_ns: duration_or_seconds_ns(get_one_of_n(params, "", &["discovery_pace"])),
    };
    if d.is_empty() {
        None
    } else {
        Some(d)
    }
}

fn with_discovery(
    pool: Option<SmartPoolOpt>,
    params: &BTreeMap<String, String>,
    default_enabled: bool,
) -> Option<SmartPoolOpt> {
    let Some(disc) = discovery_option(params) else {
        return pool;
    };
    let mut p = pool.unwrap_or(SmartPoolOpt {
        enabled: default_enabled,
        load_balance: String::new(),
        discovery: None,
    });
    p.discovery = Some(disc);
    Some(p)
}

fn smart_pool_option(value: &str) -> Option<SmartPoolOpt> {
    let v = value.trim();
    if v.is_empty() {
        return None;
    }
    match v.to_ascii_lowercase().as_str() {
        "0" | "false" | "no" | "off" => None,
        "1" | "true" | "yes" | "on" => Some(SmartPoolOpt {
            enabled: true,
            ..Default::default()
        }),
        _ => Some(SmartPoolOpt {
            enabled: true,
            load_balance: v.to_string(),
            discovery: None,
        }),
    }
}

fn soar_smart_pool_option(value: &str) -> Option<SmartPoolOpt> {
    let v = value.trim();
    if v.is_empty() {
        return None;
    }
    if let Some(enabled) = to_bool_opt(v) {
        return Some(SmartPoolOpt {
            enabled,
            ..Default::default()
        });
    }
    Some(SmartPoolOpt {
        enabled: true,
        load_balance: v.to_string(),
        discovery: None,
    })
}

fn split_masterdns_list(value: &str) -> Vec<String> {
    value
        .split(|c: char| matches!(c, ',' | ';' | '\n' | '\r' | ' ' | '\t'))
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

fn json_value_string(val: &Value) -> String {
    match val {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        Value::Bool(b) => b.to_string(),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                i.to_string()
            } else if let Some(u) = n.as_u64() {
                u.to_string()
            } else if let Some(f) = n.as_f64() {
                format_go_float(f)
            } else {
                n.to_string()
            }
        }
        Value::Array(arr) => arr
            .iter()
            .map(json_value_string)
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(","),
        other => other.to_string(),
    }
}

fn format_go_float(f: f64) -> String {
    if f.fract() == 0.0 && f.abs() < (i64::MAX as f64) {
        (f as i64).to_string()
    } else {
        f.to_string()
    }
}

// =========================================================================
// DNSTT (`dnstt.go`)
// =========================================================================

pub fn dnstt_singbox(dnstt_url: &str) -> Result<Value, String> {
    let u = parse_url(dnstt_url, 443)?;
    let d = &u.params;

    let pubkey = get_one_of_n(d, "", &["pubkey", "publickey", "serverpublickey"]);
    let domain = get_one_of_n(d, "", &["domain", "serveraddress", "address"]);
    let resolvers: Vec<String> = get_one_of_n(d, "", &["resolver"])
        .split(',')
        .map(str::to_string)
        .collect();
    let pretest_domain = get_one_of_n(d, "", &["pretest-domain"]);
    let pretest_record_type = get_one_of_n(d, "", &["pretest-record-type"]);
    let record_type = get_one_of_n(d, "", &["record-type"]);
    let utls = get_one_of_n(d, "", &["utls"]);

    let mut dnstt_compat = to_bool(get_one_of_n(d, "false", &["dnstt-compat"]), false);
    let clientid_size = to_int_opt(get_one_of_n(d, "", &["clientid-size"]));
    let max_qname_len = to_int_opt(get_one_of_n(d, "", &["max-qname-len"]));
    let max_num_labels = to_int_opt(get_one_of_n(d, "", &["max-num-labels"]));
    let rps = to_float_opt(get_one_of_n(d, "", &["rps"]));
    let single_resolver = to_bool(get_one_of_n(d, "false", &["single-resolver"]), false);
    let mtu = to_int_opt(get_one_of_n(d, "0", &["mtu"]));
    let max_streams = to_int_opt(get_one_of_n(d, "", &["max-streams"]));
    let idle_timeout = to_duration_opt_ns(get_one_of_n(d, "", &["idle-timeout"]));
    let keepalive = to_duration_opt_ns(get_one_of_n(d, "", &["keepalive"]));
    let udp_accept_errors = to_bool(get_one_of_n(d, "false", &["udp-accept-errors"]), false);
    let udp_shared_socket = to_bool(get_one_of_n(d, "true", &["udp-shared-socket"]), true);
    let udp_workers = to_int_opt(get_one_of_n(d, "", &["udp-workers"]));
    let smart_pool = with_discovery(
        smart_pool_option(get_one_of_n(d, "", &["smart-pool", "smart_pool"])),
        d,
        false,
    );

    if clientid_size.is_none()
        && record_type.is_empty()
        && get_one_of_n(d, "", &["dnstt-compat"]).is_empty()
    {
        dnstt_compat = true;
    }

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("dnstt".to_string()));
    obj.insert("tag".to_string(), Value::String(format!("{}§hide§", u.name)));
    insert_dialer_options(&mut obj, d);
    if !pubkey.is_empty() {
        obj.insert("pubkey".to_string(), Value::String(pubkey.to_string()));
    }
    if !domain.is_empty() {
        obj.insert("domain".to_string(), Value::String(domain.to_string()));
    }
    if !pretest_domain.is_empty() {
        obj.insert(
            "pretest-domain".to_string(),
            Value::String(pretest_domain.to_string()),
        );
    }
    if !pretest_record_type.is_empty() {
        obj.insert(
            "pretest-record-type".to_string(),
            Value::String(pretest_record_type.to_string()),
        );
    }
    if !record_type.is_empty() {
        obj.insert(
            "record-type".to_string(),
            Value::String(record_type.to_string()),
        );
    }
    if !utls.is_empty() {
        obj.insert("utls".to_string(), Value::String(utls.to_string()));
    }
    if !resolvers.is_empty() {
        obj.insert(
            "resolvers".to_string(),
            Value::Array(resolvers.into_iter().map(Value::String).collect()),
        );
    }
    if single_resolver {
        obj.insert("single-resolver".to_string(), Value::Bool(true));
    }
    if dnstt_compat {
        obj.insert("dnstt-compat".to_string(), Value::Bool(true));
    }
    if let Some(v) = clientid_size {
        obj.insert("clientid-size".to_string(), json!(v));
    }
    if let Some(v) = max_qname_len {
        obj.insert("max-qname-len".to_string(), json!(v));
    }
    if let Some(v) = max_num_labels {
        obj.insert("max-num-labels".to_string(), json!(v));
    }
    if let Some(v) = rps {
        obj.insert("rps".to_string(), json!(v));
    }
    if let Some(v) = mtu {
        obj.insert("mtu".to_string(), json!(v));
    }
    if let Some(ns) = idle_timeout {
        obj.insert(
            "idle-timeout".to_string(),
            Value::String(format_go_duration_ns(ns)),
        );
    }
    if let Some(ns) = keepalive {
        obj.insert(
            "keepalive".to_string(),
            Value::String(format_go_duration_ns(ns)),
        );
    }
    if let Some(v) = max_streams {
        obj.insert("max-streams".to_string(), json!(v));
    }
    if udp_accept_errors {
        obj.insert("udp-accept-errors".to_string(), Value::Bool(true));
    }
    if udp_shared_socket {
        obj.insert("udp-shared-socket".to_string(), Value::Bool(true));
    }
    if let Some(v) = udp_workers {
        obj.insert("udp-workers".to_string(), json!(v));
    }
    if let Some(sp) = smart_pool {
        obj.insert("smart_pool".to_string(), sp.to_json());
    }
    Ok(Value::Object(obj))
}

// =========================================================================
// WhiteDNS profile JSON (`soar.go:whiteDNSProfileLink`)
// =========================================================================

fn white_dns_profile_link(
    link: &str,
    scheme: &str,
) -> Option<(BTreeMap<String, String>, String)> {
    if !link.to_ascii_lowercase().starts_with(scheme) {
        return None;
    }
    let mut body = &link[scheme.len()..];
    let mut name = String::new();
    if let Some(i) = body.find('#') {
        name = path_unescape(&body[i + 1..]).unwrap_or_default();
        body = &body[..i];
    }
    if let Some(i) = body.find('?') {
        body = &body[..i];
    }
    let body = body.trim();
    if body.is_empty() || body.contains(['@', '.', ':']) {
        return None;
    }
    let decoded = decode_base64_fault_tolerant(body).ok()?;
    let root: Value = serde_json::from_str(&decoded).ok()?;
    if root.get("schema").and_then(Value::as_str) != Some("whitedns.profile") {
        return None;
    }
    let profile = root.get("profile")?.as_object()?;
    let server = profile.get("server").and_then(Value::as_object);

    let mut params = BTreeMap::new();
    let domain = server
        .and_then(|s| s.get("domain"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .trim_end_matches('.')
        .to_string();
    params.insert("domain".to_string(), domain);
    if let Some(pk) = server
        .and_then(|s| s.get("public_key"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
    {
        params.insert("publickey".to_string(), pk.to_string());
    }
    if let Some(ek) = server
        .and_then(|s| s.get("encryption_key"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
    {
        params.insert("key".to_string(), ek.to_string());
    }
    if let Some(em) = server
        .and_then(|s| s.get("encryption_method"))
        .and_then(Value::as_i64)
    {
        params.insert("encryption".to_string(), em.to_string());
    }
    if let Some(arr) = profile.get("resolvers").and_then(Value::as_array) {
        let res: Vec<String> = arr
            .iter()
            .filter_map(|v| v.as_str().map(str::to_string))
            .collect();
        if !res.is_empty() {
            params.insert("resolvers".to_string(), res.join(","));
        }
    }
    if scheme == "soar://" {
        let settings = profile.get("soarSettings").and_then(Value::as_object);
        apply_white_dns_soar_settings(&mut params, settings);
    }
    if name.is_empty() {
        name = profile
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
    }
    Some((params, name))
}

fn apply_white_dns_soar_settings(
    params: &mut BTreeMap<String, String>,
    settings: Option<&Map<String, Value>>,
) {
    let get_str = |key: &str| -> Option<String> {
        let raw = settings?.get(key)?;
        match raw {
            Value::String(s) => Some(s.clone()),
            other => Some(other.to_string().trim_matches('"').to_string()),
        }
    };
    let (discovery, country) = if settings.is_some() {
        (
            get_str("discovery").unwrap_or_default(),
            get_str("country").unwrap_or_default(),
        )
    } else {
        ("true".to_string(), "ir".to_string())
    };
    params.insert("discovery".to_string(), discovery.clone());
    if !to_bool(&discovery, false)
        && params
            .get("resolvers")
            .map(String::is_empty)
            .unwrap_or(true)
    {
        params.insert("resolvers".to_string(), "1.1.1.1".to_string());
    }
    let cc = country.trim().to_ascii_lowercase();
    if cc.len() == 2 {
        params.insert("country".to_string(), cc);
    }
    let set_plain = |params: &mut BTreeMap<String, String>, p_key: &str, s_key: &str| {
        if let Some(v) = get_str(s_key).filter(|s| !s.is_empty()) {
            params.insert(p_key.to_string(), v);
        }
    };
    let set_scaled =
        |params: &mut BTreeMap<String, String>, p_key: &str, s_key: &str, factor_ns: i64| {
            if let Some(v) = get_str(s_key).filter(|s| !s.is_empty()) {
                if let Ok(n) = v.parse::<i64>() {
                    params.insert(p_key.to_string(), format_go_duration_ns(n * factor_ns));
                }
            }
        };
    let set_kib = |params: &mut BTreeMap<String, String>, p_key: &str, s_key: &str| {
        if let Some(v) = get_str(s_key).filter(|s| !s.is_empty()) {
            if let Ok(n) = v.parse::<i64>() {
                params.insert(p_key.to_string(), (n * 1024).to_string());
            }
        }
    };

    set_plain(params, "tcp", "transport");
    set_plain(params, "discoverywant", "discoveryWant");
    set_plain(params, "discoveryconcurrency", "discoveryConcurrency");
    set_scaled(params, "discoverypace", "discoveryPaceMs", 1_000_000);
    set_plain(params, "safeqname", "safeQName");
    set_plain(params, "maxqname", "maxQName");
    set_plain(params, "maxanswer", "maxAnswer");
    set_scaled(params, "hold", "holdMs", 1_000_000);
    set_plain(params, "maxinflight", "maxInflight");
    set_plain(params, "maxpathwindow", "maxPathWindow");
    set_plain(params, "maxstreams", "maxStreams");
    set_kib(params, "streamwindow", "streamWindowKiB");
    set_kib(params, "sendbuffer", "sendBufferKiB");
    set_scaled(params, "sessionidle", "sessionIdleSeconds", 1_000_000_000);
    set_scaled(params, "connecttimeout", "dialTimeoutSeconds", 1_000_000_000);
}

// =========================================================================
// Soar (`soar.go`)
// =========================================================================

fn validate_ed25519_public_key(value: &str) -> Result<(), String> {
    let v = value.trim();
    if v.is_empty() {
        return Err("public_key is required: the server's key, from soar-server pubkey".to_string());
    }
    let engines = [
        base64::engine::general_purpose::STANDARD,
        base64::engine::general_purpose::STANDARD_NO_PAD,
        base64::engine::general_purpose::URL_SAFE,
        base64::engine::general_purpose::URL_SAFE_NO_PAD,
    ];
    for eng in engines {
        if let Ok(bytes) = eng.decode(v) {
            if bytes.len() == 32 {
                return Ok(());
            }
        }
    }
    if let Ok(bytes) = hex_decode(v) {
        if bytes.len() == 32 {
            return Ok(());
        }
    }
    Err("public_key: not a 32-byte Ed25519 key in base64 or hex".to_string())
}

fn soar_key_param<'a>(params: &'a BTreeMap<String, String>) -> &'a str {
    get_one_of_n(
        params,
        "",
        &[
            "public_key",
            "pk",
            "pubkey",
            "publickey",
            "server_key",
            "key",
        ],
    )
}

fn soar_outbound(params: &BTreeMap<String, String>, name: &str) -> Result<Value, String> {
    let domain = get_one_of_n(params, "", &["domain", "zone"]).trim_end_matches('.');
    if domain.is_empty() {
        return Err("soar link: the tunnel domain is missing".to_string());
    }
    let key = soar_key_param(params).trim().replace(' ', "+");
    validate_ed25519_public_key(&key).map_err(|e| format!("soar link: {e}"))?;

    let mut resolvers = split_masterdns_list(get_one_of_n(params, "", &["resolvers", "resolver", "dns"]));
    if to_bool(get_one_of_n(params, "", &["discovery"]), false) && !resolvers.is_empty() {
        resolvers.push("auto".to_string());
    }

    let smart_pool = with_discovery(
        soar_smart_pool_option(get_one_of_n(params, "", &["smart_pool", "smart-pool"])),
        params,
        true,
    );

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("soar".to_string()));
    obj.insert(
        "tag".to_string(),
        Value::String(if name.is_empty() {
            "soar".to_string()
        } else {
            name.to_string()
        }),
    );
    insert_dialer_options(&mut obj, params);
    obj.insert("domain".to_string(), Value::String(domain.to_string()));
    obj.insert("public_key".to_string(), Value::String(key));
    if let Some(v) = listable_json(resolvers) {
        obj.insert("resolvers".to_string(), v);
    }
    if let Some(sp) = smart_pool {
        obj.insert("smart_pool".to_string(), sp.to_json());
    }
    let pt_dom = get_one_of_n(params, "", &["pretest_domain"]);
    if !pt_dom.is_empty() {
        obj.insert("pretest_domain".to_string(), Value::String(pt_dom.to_string()));
    }
    let pt_rt = get_one_of_n(params, "", &["pretest_record_type"]);
    if !pt_rt.is_empty() {
        obj.insert(
            "pretest_record_type".to_string(),
            Value::String(pt_rt.to_string()),
        );
    }
    let tcp = get_one_of_n(params, "", &["tcp", "transport"]).to_ascii_lowercase();
    if !tcp.is_empty() {
        obj.insert("tcp".to_string(), Value::String(tcp));
    }
    for (k, keys) in [
        ("safe_qname", &["safe_qname"][..]),
        ("max_qname", &["max_qname"][..]),
        ("max_answer", &["max_answer"][..]),
        ("max_inflight", &["max_inflight"][..]),
        ("max_path_window", &["max_path_window"][..]),
        ("max_streams", &["max_streams"][..]),
        ("stream_window", &["stream_window"][..]),
        ("send_buffer", &["send_buffer"][..]),
    ] {
        let v = to_int(get_one_of_n(params, "", keys));
        if v != 0 {
            obj.insert(k.to_string(), json!(v));
        }
    }
    for (k, keys) in [
        ("hold", &["hold"][..]),
        ("session_idle", &["session_idle"][..]),
        ("connect_timeout", &["connect_timeout"][..]),
    ] {
        let ns = duration_or_seconds_ns(get_one_of_n(params, "", keys));
        if ns != 0 {
            obj.insert(k.to_string(), Value::String(format_go_duration_ns(ns)));
        }
    }
    Ok(Value::Object(obj))
}

pub fn soar_singbox(link: &str) -> Result<Value, String> {
    if let Some((params, name)) = white_dns_profile_link(link, "soar://") {
        return soar_outbound(&params, &name);
    }
    let mut u = parse_url(link, 53)?;
    if !u.hostname.is_empty() && get_one_of_n(&u.params, "", &["domain", "zone"]).is_empty() {
        u.params.insert("domain".to_string(), u.hostname);
    }
    if !u.username.is_empty() && soar_key_param(&u.params).is_empty() {
        u.params.insert("publickey".to_string(), u.username);
    }
    soar_outbound(&u.params, &u.name)
}

// =========================================================================
// MasterDNS (`masterdns.go`)
// =========================================================================

fn masterdns_json_link(link: &str) -> Option<(BTreeMap<String, String>, String)> {
    let mut body = link.strip_prefix("masterdns://")?;
    let mut name = String::new();
    if let Some(i) = body.find('#') {
        name = body[i + 1..].to_string();
        body = &body[..i];
    }
    let body = body.trim();
    if body.is_empty()
        || (body.contains(['?', '@', ':', '/', '.'])
            && !body.ends_with('=')
            && !is_base64_chars_only(body.trim_end_matches('=')))
    {
        return None;
    }
    let decoded = decode_base64_fault_tolerant(body).ok()?;
    let decoded = decoded.trim();
    if !decoded.starts_with('{') {
        return None;
    }
    let Value::Object(doc) = serde_json::from_str::<Value>(decoded).ok()? else {
        return None;
    };
    let mut params = BTreeMap::new();
    for (k, v) in doc {
        params.insert(normalize_str(&k), json_value_string(&v));
    }
    if name.is_empty() {
        name = get_one_of_n(&params, "", &["name", "tag", "remarks"]).to_string();
    } else if let Ok(un) = path_unescape(&name) {
        name = un;
    }
    Some((params, name))
}

fn masterdns_compression_name(value: &str) -> String {
    match value.trim() {
        "0" => "off".to_string(),
        "1" => "zstd".to_string(),
        "2" => "lz4".to_string(),
        "3" => "zlib".to_string(),
        other => other.to_string(),
    }
}

fn masterdns_smart_pool(value: &str, resolvers: &[String]) -> Option<SmartPoolOpt> {
    if value.trim().is_empty() {
        for r in resolvers {
            if r.contains('/') && !r.contains("://") {
                return None;
            }
        }
        return Some(SmartPoolOpt {
            enabled: true,
            ..Default::default()
        });
    }
    let opt = soar_smart_pool_option(value)?;
    if opt.enabled {
        Some(opt)
    } else {
        None
    }
}

fn masterdns_outbound(params: &BTreeMap<String, String>, name: &str) -> Result<Value, String> {
    let domains = split_masterdns_list(get_one_of_n(params, "", &["domains", "domain"]));
    if domains.is_empty() {
        return Err("masterdns link: the tunnel domain is missing".to_string());
    }
    let mut resolvers =
        split_masterdns_list(get_one_of_n(params, "", &["resolvers", "resolver", "dns"]));
    let smart_pool = masterdns_smart_pool(
        get_one_of_n(params, "", &["smart_pool", "smart-pool"]),
        &resolvers,
    );
    let sp_enabled = smart_pool.as_ref().map(|p| p.enabled).unwrap_or(false);
    if resolvers.is_empty() {
        if sp_enabled {
            resolvers = vec!["auto".to_string()];
        } else {
            resolvers = DEFAULT_MASTERDNS_RESOLVERS
                .iter()
                .map(|s| s.to_string())
                .collect();
        }
    }
    let smart_pool = with_discovery(smart_pool, params, false);

    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("masterdns".to_string()));
    obj.insert(
        "tag".to_string(),
        Value::String(if name.is_empty() {
            "masterdns".to_string()
        } else {
            name.to_string()
        }),
    );
    insert_dialer_options(&mut obj, params);
    if let Some(v) = listable_json(domains) {
        obj.insert("domains".to_string(), v);
    }
    if let Some(v) = listable_json(resolvers) {
        obj.insert("resolvers".to_string(), v);
    }

    for (dst, keys) in [
        (
            "encryption",
            &["encryption", "enc", "method", "data_encryption_method"][..],
        ),
        ("key", &["key", "encryption_key", "password"][..]),
        (
            "balancing",
            &[
                "balancing",
                "balance",
                "strategy",
                "resolver_balancing_strategy",
            ][..],
        ),
        ("pretest_domain", &["pretest_domain"][..]),
        ("pretest_record_type", &["pretest_record_type"][..]),
    ] {
        let v = get_one_of_n(params, "", keys);
        if !v.is_empty() {
            obj.insert(dst.to_string(), Value::String(v.to_string()));
        }
    }
    let mode = get_one_of_n(params, "", &["mode", "protocol_type"]).to_ascii_lowercase();
    if !mode.is_empty() {
        obj.insert("mode".to_string(), Value::String(mode));
    }
    if let Some(sp) = smart_pool {
        obj.insert("smart_pool".to_string(), sp.to_json());
    }
    let ucomp = masterdns_compression_name(get_one_of_n(
        params,
        "",
        &["upload_compression", "ucomp", "upload_compression_type"],
    ));
    if !ucomp.is_empty() {
        obj.insert("upload_compression".to_string(), Value::String(ucomp));
    }
    let dcomp = masterdns_compression_name(get_one_of_n(
        params,
        "",
        &["download_compression", "dcomp", "download_compression_type"],
    ));
    if !dcomp.is_empty() {
        obj.insert("download_compression".to_string(), Value::String(dcomp));
    }
    if to_bool(get_one_of_n(params, "", &["base_encode", "base_encode_data"]), false) {
        obj.insert("base_encode".to_string(), Value::Bool(true));
    }

    for (dst, keys) in [
        (
            "packet_duplication",
            &[
                "packet_duplication",
                "dup",
                "duplication",
                "packet_duplication_count",
            ][..],
        ),
        (
            "setup_packet_duplication",
            &[
                "setup_packet_duplication",
                "setup_dup",
                "setup_packet_duplication_count",
            ][..],
        ),
        ("min_upload_mtu", &["min_upload_mtu"][..]),
        ("max_upload_mtu", &["max_upload_mtu"][..]),
        ("min_download_mtu", &["min_download_mtu"][..]),
        ("max_download_mtu", &["max_download_mtu"][..]),
        ("mtu_test_retries", &["mtu_test_retries"][..]),
        ("mtu_test_parallelism", &["mtu_test_parallelism"][..]),
        ("workers", &["workers", "rx_tx_workers"][..]),
        (
            "process_workers",
            &["process_workers", "tunnel_process_workers"][..],
        ),
        ("arq_window", &["arq_window", "arq_window_size"][..]),
    ] {
        let v = to_int(get_one_of_n(params, "", keys));
        if v != 0 {
            obj.insert(dst.to_string(), json!(v));
        }
    }
    for (dst, keys) in [
        ("mtu_test_timeout", &["mtu_test_timeout"][..]),
        ("ready_timeout", &["ready_timeout"][..]),
        ("connect_timeout", &["connect_timeout"][..]),
    ] {
        let ns = duration_or_seconds_ns(get_one_of_n(params, "", keys));
        if ns != 0 {
            obj.insert(dst.to_string(), Value::String(format_go_duration_ns(ns)));
        }
    }
    for (dst, keys) in [
        (
            "auto_remove_low_mtu_resolvers",
            &["auto_remove_low_mtu_resolvers", "auto_remove_low_mtu_servers"][..],
        ),
        (
            "recheck_inactive_resolvers",
            &[
                "recheck_inactive_resolvers",
                "recheck_inactive_servers_enabled",
            ][..],
        ),
        (
            "auto_disable_timeout_resolvers",
            &[
                "auto_disable_timeout_resolvers",
                "auto_disable_timeout_servers",
            ][..],
        ),
    ] {
        if let Some(b) = to_bool_opt(get_one_of_n(params, "", keys)) {
            obj.insert(dst.to_string(), Value::Bool(b));
        }
    }
    let log_level = get_one_of_n(params, "", &["log_level"]).to_ascii_lowercase();
    if !log_level.is_empty() {
        obj.insert("log_level".to_string(), Value::String(log_level));
    }
    if to_bool(get_one_of_n(params, "", &["uot", "udp_over_tcp"]), false) {
        obj.insert("udp_over_tcp".to_string(), Value::Bool(true));
    }
    Ok(Value::Object(obj))
}

pub fn masterdns_singbox(link: &str) -> Result<Value, String> {
    if let Some((params, name)) = white_dns_profile_link(link, "masterdns://") {
        return masterdns_outbound(&params, &name);
    }
    if let Some((params, name)) = masterdns_json_link(link) {
        return masterdns_outbound(&params, &name);
    }
    let mut u = parse_url(link, 53)?;
    if !u.hostname.is_empty()
        && !u.params.contains_key("domains")
        && !u.params.contains_key("domain")
    {
        u.params.insert("domains".to_string(), u.hostname);
    }
    if !u.username.is_empty()
        && get_one_of_n(&u.params, "", &["key", "encryption_key", "password"]).is_empty()
    {
        let mut key = u.username;
        if !u.password.is_empty() {
            key.push(':');
            key.push_str(&u.password);
        }
        u.params.insert("key".to_string(), key);
    }
    masterdns_outbound(&u.params, &u.name)
}

// =========================================================================
// SlipNet (`slipnet.go`)
// =========================================================================

struct SlipnetProfile {
    tunnel_type: String,
    name: String,
    domain: String,
    resolvers: String,
    public_key: String,
    socks_user: String,
    socks_pass: String,
    ssh_user: String,
    ssh_pass: String,
    ssh_port: i64,
    ssh_host: String,
    dns_transport: String,
    doh_url: String,
    payload_size: i64,
    vaydns_dnstt_compat: bool,
    vaydns_record_type: String,
    vaydns_max_qname_len: i64,
    vaydns_rps: f64,
    vaydns_max_num_labels: i64,
    vaydns_client_id_size: i64,
    ssh_tls: bool,
    ssh_ws: bool,
    ssh_http_proxy: String,
}

fn parse_slipnet_profile(link: &str) -> Result<SlipnetProfile, String> {
    let lower = link.to_ascii_lowercase();
    if lower.starts_with("slipnet-enc://") {
        return Err(
            "slipnet-enc:// locked profiles are not supported, export the profile as a plain slipnet:// link"
                .to_string(),
        );
    }
    if !lower.starts_with("slipnet://") {
        return Err("not a slipnet:// link".to_string());
    }
    let body_ws: String = link["slipnet://".len()..]
        .split_whitespace()
        .collect::<Vec<_>>()
        .join("");
    let body = body_ws.split_once('#').map(|(a, _)| a).unwrap_or(&body_ws);
    let decoded = decode_base64_fault_tolerant(body).map_err(|e| format!("slipnet link: {e}"))?;
    let fields: Vec<&str> = decoded.split('|').collect();
    if fields.len() < 12 {
        return Err(format!(
            "slipnet link: {} fields, at least 12 needed",
            fields.len()
        ));
    }
    let field = |i: usize| -> String { fields.get(i).copied().unwrap_or("").to_string() };
    let int_field = |i: usize| -> i64 { fields.get(i).copied().unwrap_or("").parse().unwrap_or(0) };

    let mut p = SlipnetProfile {
        tunnel_type: field(1).to_ascii_lowercase(),
        name: field(2),
        domain: field(3),
        resolvers: field(4),
        public_key: field(11),
        socks_user: field(12),
        socks_pass: field(13),
        ssh_user: String::new(),
        ssh_pass: String::new(),
        ssh_port: 0,
        ssh_host: String::new(),
        doh_url: field(21),
        dns_transport: field(22).to_ascii_lowercase(),
        payload_size: int_field(39),
        vaydns_dnstt_compat: false,
        vaydns_record_type: String::new(),
        vaydns_max_qname_len: 0,
        vaydns_rps: 0.0,
        vaydns_max_num_labels: 0,
        vaydns_client_id_size: 0,
        ssh_tls: false,
        ssh_ws: false,
        ssh_http_proxy: String::new(),
    };
    if fields.len() > 19 {
        p.ssh_user = field(15);
        p.ssh_pass = field(16);
        p.ssh_port = int_field(17);
        if p.ssh_port <= 0 {
            p.ssh_port = 22;
        }
        p.ssh_host = field(19);
    }
    if fields.len() > 49 {
        p.vaydns_dnstt_compat = field(41) == "1";
        p.vaydns_record_type = field(42);
        p.vaydns_max_qname_len = int_field(43);
        p.vaydns_rps = field(44).parse::<f64>().unwrap_or(0.0);
        p.vaydns_max_num_labels = int_field(48);
        p.vaydns_client_id_size = int_field(49);
    }
    if fields.len() > 59 {
        p.ssh_tls = field(50) == "1";
        p.ssh_http_proxy = field(52);
        p.ssh_ws = field(55) == "1";
    }
    Ok(p)
}

impl SlipnetProfile {
    fn dnstt_resolvers(&self) -> Vec<String> {
        let mut out = Vec::new();
        for entry in self.resolvers.split(',') {
            let parts: Vec<&str> = entry.trim().split(':').collect();
            let host = parts.first().copied().unwrap_or("");
            if host.is_empty() {
                continue;
            }
            let mut port = parts
                .get(1)
                .copied()
                .filter(|s| !s.is_empty())
                .unwrap_or("53");
            match self.dns_transport.as_str() {
                "https" | "doh" => {
                    if !self.doh_url.is_empty() {
                        return vec![self.doh_url.clone()];
                    }
                    out.push(format!("https://{host}/dns-query"));
                }
                "tls" | "dot" => {
                    if port == "53" {
                        port = "853";
                    }
                    out.push(format!("dot://{}", join_host_port(host, port)));
                }
                _ => out.push(join_host_port(host, port)),
            }
        }
        if out.is_empty() {
            out.push("auto".to_string());
        }
        out
    }

    fn ssh_link_with(&self, user: &str, pass: &str, host: &str, port: i64) -> String {
        let mut s = "ssh://".to_string();
        if !user.is_empty() {
            s.push_str(&userinfo_escape(user));
            s.push(':');
            s.push_str(&userinfo_escape(pass));
            s.push('@');
        }
        s.push_str(&join_host_port(host, &port.to_string()));
        if !self.name.is_empty() {
            s.push('#');
            s.push_str(&fragment_escape(&self.name));
        }
        s
    }

    fn chain(&self) -> Result<String, String> {
        let ssh_mode = self.tunnel_type.ends_with("_ssh");
        let base = self.tunnel_type.strip_suffix("_ssh").unwrap_or(&self.tunnel_type);
        match base {
            "dnstt" | "sayedns" | "vaydns" | "" => {}
            "ssh" | "direct" => {
                if self.ssh_tls || self.ssh_ws || !self.ssh_http_proxy.is_empty() {
                    return Err(format!(
                        "slipnet profile {:?}: SSH over TLS, WebSocket or an HTTP proxy is not supported",
                        self.name
                    ));
                }
                if self.ssh_host.is_empty() {
                    return Err(format!(
                        "slipnet profile {:?}: the SSH server address is missing",
                        self.name
                    ));
                }
                let (u, pw) = if self.ssh_user.is_empty() {
                    (&self.socks_user, &self.socks_pass)
                } else {
                    (&self.ssh_user, &self.ssh_pass)
                };
                return Ok(self.ssh_link_with(u, pw, &self.ssh_host, self.ssh_port));
            }
            _ => {
                return Err(format!(
                    "slipnet profile {:?}: tunnel type {:?} is not supported (DNSTT, NoizDNS, VayDNS and SSH are)",
                    self.name, self.tunnel_type
                ));
            }
        }
        if self.public_key.is_empty() {
            return Err(format!(
                "slipnet profile {:?}: the server's public key is missing",
                self.name
            ));
        }
        if self.domain.is_empty() {
            return Err(format!(
                "slipnet profile {:?}: the tunnel domain is missing",
                self.name
            ));
        }

        let mut q = BTreeMap::new();
        q.insert("domain".to_string(), self.domain.clone());
        q.insert("pubkey".to_string(), self.public_key.clone());
        q.insert("resolver".to_string(), self.dnstt_resolvers().join(","));
        match base {
            "vaydns" => {
                q.insert(
                    "dnstt-compat".to_string(),
                    if self.vaydns_dnstt_compat { "1" } else { "0" }.to_string(),
                );
                if !self.vaydns_record_type.is_empty() {
                    q.insert("record-type".to_string(), self.vaydns_record_type.clone());
                }
                if self.vaydns_max_qname_len > 0 {
                    q.insert(
                        "max-qname-len".to_string(),
                        self.vaydns_max_qname_len.to_string(),
                    );
                }
                if self.vaydns_rps > 0.0 {
                    q.insert("rps".to_string(), format_go_float(self.vaydns_rps));
                }
                if self.vaydns_max_num_labels > 0 {
                    q.insert(
                        "max-num-labels".to_string(),
                        self.vaydns_max_num_labels.to_string(),
                    );
                }
                if self.vaydns_client_id_size > 0 {
                    q.insert(
                        "clientid-size".to_string(),
                        self.vaydns_client_id_size.to_string(),
                    );
                }
            }
            "sayedns" => {
                q.insert("dnstt-compat".to_string(), "1".to_string());
                q.insert("max-qname-len".to_string(), "150".to_string());
            }
            _ => {
                q.insert("dnstt-compat".to_string(), "1".to_string());
            }
        }
        if self.payload_size > 0 {
            q.insert("mtu".to_string(), self.payload_size.to_string());
        }
        let mut tunnel = format!("dnstt://{}?{}", self.domain, encode_go_query(&q));
        if !self.name.is_empty() {
            tunnel.push('#');
            tunnel.push_str(&fragment_escape(&self.name));
        }

        let front = if ssh_mode {
            let (u, pw) = if self.ssh_user.is_empty() {
                (&self.socks_user, &self.socks_pass)
            } else {
                (&self.ssh_user, &self.ssh_pass)
            };
            if u.is_empty() {
                return Err(format!(
                    "slipnet profile {:?}: the SSH user is missing",
                    self.name
                ));
            }
            self.ssh_link_with(u, pw, "127.0.0.1", self.ssh_port)
        } else {
            let mut s = "socks://".to_string();
            if !self.socks_user.is_empty() {
                s.push_str(&userinfo_escape(&self.socks_user));
                s.push(':');
                s.push_str(&userinfo_escape(&self.socks_pass));
                s.push('@');
            }
            s.push_str("127.0.0.1:1080");
            if !self.name.is_empty() {
                s.push('#');
                s.push_str(&fragment_escape(&self.name));
            }
            s
        };
        Ok(format!("{front} -> {tunnel}"))
    }
}

pub fn expand_slipnet_link(config: &str) -> String {
    if !config.to_ascii_lowercase().starts_with("slipnet://") {
        return config.to_string();
    }
    parse_slipnet_profile(config)
        .and_then(|p| p.chain())
        .unwrap_or_else(|_| config.to_string())
}

pub fn slipnet_singbox(link: &str) -> Result<Value, String> {
    let p = parse_slipnet_profile(link)?;
    p.chain()?;
    Err(format!(
        "slipnet profile {:?} stands for several outbounds and is read as a chain",
        p.name
    ))
}

// =========================================================================
// DNST (`dnst.go`)
// =========================================================================

struct DnstLink {
    transport: String,
    backend: String,
    domain: String,
    tag: String,
    params: BTreeMap<String, String>,
}

/// Detects OpenSSH, PKCS#8, PKCS#1 RSA, or SEC1 EC private key DER and wraps into PEM.
fn dnst_key_body_to_pem(body: &str) -> Result<String, String> {
    let clean = body.trim().trim_end_matches('=');
    let der = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(clean)
        .or_else(|_| base64::engine::general_purpose::STANDARD_NO_PAD.decode(clean))
        .map_err(|_| "not base64url".to_string())?;

    let kind = if der.starts_with(b"openssh-key-v1\0") {
        "OPENSSH PRIVATE KEY"
    } else if is_valid_pkcs8(&der) {
        "PRIVATE KEY"
    } else if is_valid_pkcs1_rsa(&der) {
        "RSA PRIVATE KEY"
    } else if is_valid_sec1_ec(&der) {
        "EC PRIVATE KEY"
    } else {
        return Err("not an OpenSSH, PKCS#8, PKCS#1 or EC private key".to_string());
    };

    let std = base64::engine::general_purpose::STANDARD.encode(&der);
    let mut lines = Vec::new();
    let mut rem = std.as_str();
    while rem.len() > 64 {
        lines.push(&rem[..64]);
        rem = &rem[64..];
    }
    lines.push(rem);
    Ok(format!(
        "-----BEGIN {kind}-----\n{}\n-----END {kind}-----\n",
        lines.join("\n")
    ))
}

/// Structural DER validators matching Go `x509.ParsePKCS8PrivateKey`, `ParsePKCS1PrivateKey`,
/// `ParseECPrivateKey` for PEM header classification.
fn is_valid_pkcs8(bytes: &[u8]) -> bool {
    // PKCS#8 PrivateKeyInfo ::= SEQUENCE { version INTEGER (0), algorithm AlgorithmIdentifier SEQUENCE, privateKey OCTET STRING, ... }
    use der::{Decode, Reader, SliceReader};
    let Ok(mut reader) = SliceReader::new(bytes) else {
        return false;
    };
    let ok: der::Result<bool> = reader.sequence(|r| {
        let ver: u8 = u8::decode(r)?;
        if ver != 0 && ver != 1 {
            return Ok(false);
        }
        let _alg = spki::AlgorithmIdentifierRef::decode(r)?;
        let _priv_oct = der::asn1::OctetStringRef::decode(r)?;
        while !r.is_finished() {
            let _ = der::AnyRef::decode(r)?;
        }
        Ok(true)
    });
    matches!(ok, Ok(true)) && reader.is_finished()
}

fn is_valid_pkcs1_rsa(bytes: &[u8]) -> bool {
    // PKCS#1 RSAPrivateKey ::= SEQUENCE { version INTEGER (0), n INTEGER, e INTEGER, d INTEGER, p INTEGER, q INTEGER, dp INTEGER, dq INTEGER, qinv INTEGER }
    use der::{Decode, Reader, SliceReader};
    let Ok(mut reader) = SliceReader::new(bytes) else {
        return false;
    };
    let ok: der::Result<bool> = reader.sequence(|r| {
        let ver: u8 = u8::decode(r)?;
        if ver != 0 {
            return Ok(false);
        }
        for _ in 0..8 {
            let _ = der::asn1::UintRef::decode(r)?;
        }
        while !r.is_finished() {
            let _ = der::AnyRef::decode(r)?;
        }
        Ok(true)
    });
    matches!(ok, Ok(true)) && reader.is_finished()
}

fn is_valid_sec1_ec(bytes: &[u8]) -> bool {
    // SEC1 ECPrivateKey ::= SEQUENCE { version INTEGER (1), privateKey OCTET STRING, [0] EXPLICIT OID OPTIONAL, [1] EXPLICIT BIT STRING OPTIONAL }
    use der::{Decode, Reader, SliceReader};
    let Ok(mut reader) = SliceReader::new(bytes) else {
        return false;
    };
    let ok: der::Result<bool> = reader.sequence(|r| {
        let ver: u8 = u8::decode(r)?;
        if ver != 1 {
            return Ok(false);
        }
        let _key = der::asn1::OctetStringRef::decode(r)?;
        while !r.is_finished() {
            let _ = der::AnyRef::decode(r)?;
        }
        Ok(true)
    });
    matches!(ok, Ok(true)) && reader.is_finished()
}

fn parse_dnst_json(body: &str) -> Result<DnstLink, String> {
    let body = body.split_once('#').map(|(a, _)| a).unwrap_or(body);
    let raw = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(body.trim_end_matches('='))
        .or_else(|_| decode_base64_fault_tolerant(body).map(|s| s.into_bytes()))
        .map_err(|e| format!("dnst link: not base64url JSON: {e}"))?;
    let val: Value =
        serde_json::from_slice(&raw).map_err(|e| format!("dnst link: invalid JSON: {e}"))?;
    let obj = val
        .as_object()
        .ok_or_else(|| "dnst link: invalid JSON".to_string())?;
    let transport_obj = obj
        .get("transport")
        .and_then(Value::as_object)
        .ok_or_else(|| "dnst link: the JSON needs \"transport\" and \"backend\" objects".to_string())?;
    let backend_obj = obj
        .get("backend")
        .and_then(Value::as_object)
        .ok_or_else(|| "dnst link: the JSON needs \"transport\" and \"backend\" objects".to_string())?;

    let mut d = DnstLink {
        transport: String::new(),
        backend: String::new(),
        domain: String::new(),
        tag: obj
            .get("tag")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        params: BTreeMap::new(),
    };
    for (k, v) in transport_obj {
        let s = json_value_string(v);
        match normalize_str(k).as_str() {
            "type" => d.transport = s.to_ascii_lowercase(),
            "domain" => d.domain = s,
            nk => {
                d.params.insert(nk.to_string(), s);
            }
        }
    }
    for (k, v) in backend_obj {
        let s = json_value_string(v);
        let nk = normalize_str(k);
        if nk == "type" {
            d.backend = s.to_ascii_lowercase();
        } else {
            d.params.insert(nk, s);
        }
    }
    Ok(d)
}

fn parse_dnst_link(link: &str) -> Result<DnstLink, String> {
    if !link.to_ascii_lowercase().starts_with("dnst://") {
        return Err("not a dnst:// link".to_string());
    }
    let body = link["dnst://".len()..].trim();
    if !body.contains('/') {
        return parse_dnst_json(body);
    }
    let u = GoUrl::parse(link).map_err(|e| format!("dnst link: {e}"))?;
    let parts: Vec<&str> = u.path.trim_matches('/').split('/').collect();
    if parts.len() != 2 || parts[0].is_empty() || parts[1].is_empty() {
        return Err(format!(
            "dnst link: the path must be /<transport>/<backend>, got {:?}",
            u.path
        ));
    }
    let mut params = BTreeMap::new();
    for (k, vals) in parse_go_query(&u.raw_query) {
        params.insert(normalize_str(&k), vals.join(","));
    }
    if let Some(pk) = params.get("pk").cloned() {
        if !pk.is_empty() && !pk.contains("-----BEGIN") {
            let pem = dnst_key_body_to_pem(&pk).map_err(|e| format!("dnst link: pk: {e}"))?;
            params.insert("pk".to_string(), pem);
        }
    }
    Ok(DnstLink {
        transport: parts[0].to_ascii_lowercase(),
        backend: parts[1].to_ascii_lowercase(),
        domain: u.hostname,
        tag: u.fragment,
        params,
    })
}

const DNST_BACKEND_PARAMS: &[&str] = &["user", "password", "pk", "method"];

impl DnstLink {
    fn dnstt_link(&self) -> String {
        let mut q = BTreeMap::new();
        for (k, v) in &self.params {
            if DNST_BACKEND_PARAMS.contains(&k.as_str()) || k == "type" || k == "domain" {
                continue;
            }
            q.insert(k.clone(), v.clone());
        }
        q.insert("domain".to_string(), self.domain.clone());
        if !self.params.contains_key("dnsttcompat") {
            q.insert(
                "dnstt-compat".to_string(),
                if self.transport == "dnstt" { "1" } else { "0" }.to_string(),
            );
        }
        if !self.params.contains_key("resolver") {
            if let Some(r) = self.params.get("resolvers") {
                q.remove("resolvers");
                q.insert("resolver".to_string(), r.clone());
            } else {
                q.insert("resolver".to_string(), "auto".to_string());
            }
        }
        let mut s = format!("dnstt://{}?{}", self.domain, encode_go_query(&q));
        if !self.tag.is_empty() {
            s.push('#');
            s.push_str(&fragment_escape(&self.tag));
        }
        s
    }

    fn masterdns_link(&self) -> Result<String, String> {
        let key = get_one_of_n(&self.params, "", &["mkey", "key"]);
        let encryption = self
            .params
            .get("encryption")
            .map(String::as_str)
            .unwrap_or("");
        if key.is_empty() && encryption != "0" && !encryption.eq_ignore_ascii_case("none") {
            return Err(format!(
                "dnst link {:?}: mkey (the MasterDnsVPN encryption key) is missing",
                self.tag
            ));
        }
        let mut q = BTreeMap::new();
        for (k, v) in &self.params {
            if DNST_BACKEND_PARAMS.contains(&k.as_str())
                || matches!(k.as_str(), "type" | "domain" | "mkey" | "key")
            {
                continue;
            }
            q.insert(k.clone(), v.clone());
        }
        if !key.is_empty() {
            q.insert("key".to_string(), key.to_string());
        }
        if self.backend != "socks" {
            q.insert("mode".to_string(), "tcp".to_string());
        }
        let mut s = format!("masterdns://{}?{}", self.domain, encode_go_query(&q));
        if !self.tag.is_empty() {
            s.push('#');
            s.push_str(&fragment_escape(&self.tag));
        }
        Ok(s)
    }

    fn chain(&self) -> Result<String, String> {
        if self.domain.is_empty() {
            return Err("dnst link: the tunnel domain is missing".to_string());
        }
        let tunnel = match self.transport.as_str() {
            "dnstt" | "vaydns" => self.dnstt_link(),
            "masterdns" => self.masterdns_link()?,
            "slipstream" => {
                return Err(format!(
                    "dnst link {:?}: the slipstream transport is not supported",
                    self.tag
                ));
            }
            "" => return Err("dnst link: the transport is missing".to_string()),
            other => {
                return Err(format!(
                    "dnst link {:?}: unknown transport {:?} (dnstt, vaydns and masterdns are supported)",
                    self.tag, other
                ));
            }
        };

        let user = self.params.get("user").map(String::as_str).unwrap_or("");
        let password = self.params.get("password").map(String::as_str).unwrap_or("");

        let mut front = match self.backend.as_str() {
            "socks" => {
                if self.transport == "masterdns" {
                    return Ok(tunnel);
                }
                let mut s = "socks://".to_string();
                if !user.is_empty() {
                    s.push_str(&userinfo_escape(user));
                    s.push(':');
                    s.push_str(&userinfo_escape(password));
                    s.push('@');
                }
                s.push_str("127.0.0.1:1080");
                s
            }
            "ssh" => {
                if user.is_empty() {
                    return Err(format!(
                        "dnst link {:?}: the SSH user is missing",
                        self.tag
                    ));
                }
                let mut s = "ssh://".to_string();
                s.push_str(&userinfo_escape(user));
                if !password.is_empty() {
                    s.push(':');
                    s.push_str(&userinfo_escape(password));
                }
                s.push_str("@127.0.0.1:22");
                if let Some(pk) = self.params.get("pk").filter(|x| !x.is_empty()) {
                    let mut q = BTreeMap::new();
                    q.insert("pk".to_string(), pk.clone());
                    s.push('?');
                    s.push_str(&encode_go_query(&q));
                }
                s
            }
            "shadowsocks" => {
                let method = self.params.get("method").map(String::as_str).unwrap_or("");
                if method.is_empty() || password.is_empty() {
                    return Err(format!(
                        "dnst link {:?}: the Shadowsocks method and password are required",
                        self.tag
                    ));
                }
                format!(
                    "ss://{}:{}@127.0.0.1:8388",
                    userinfo_escape(method),
                    userinfo_escape(password)
                )
            }
            "custom" => return Ok(tunnel),
            "" => return Err("dnst link: the backend is missing".to_string()),
            other => {
                return Err(format!(
                    "dnst link {:?}: unknown backend {:?} (socks, ssh, shadowsocks and custom are supported)",
                    self.tag, other
                ));
            }
        };
        if !self.tag.is_empty() {
            front.push('#');
            front.push_str(&fragment_escape(&self.tag));
        }
        Ok(format!("{front} -> {tunnel}"))
    }
}

pub fn expand_dnst_link(config: &str) -> String {
    if !config.to_ascii_lowercase().starts_with("dnst://") {
        return config.to_string();
    }
    parse_dnst_link(config)
        .and_then(|d| d.chain())
        .unwrap_or_else(|_| config.to_string())
}

pub fn dnst_singbox(link: &str) -> Result<Value, String> {
    let d = parse_dnst_link(link)?;
    d.chain()?;
    Err(format!("dnst link {:?} is read as a chain of links", d.tag))
}
