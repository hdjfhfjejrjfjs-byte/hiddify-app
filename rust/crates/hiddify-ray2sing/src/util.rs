//! Shared URL, Base64, duration, IP/CIDR, and JSON serialization utilities
//! matching Go's `net/url`, `time.Duration`, and `sing/common/json/badoption`.

use std::collections::BTreeMap;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::str::FromStr;
use std::sync::OnceLock;

use base64::Engine as _;
use percent_encoding::percent_decode_str;
use regex::Regex;
use serde_json::{Map, Value};

/// Fault-tolerant Base64 decoding matching `hb64.go:decodeBase64FaultTolerant`.
pub fn decode_base64_fault_tolerant(raw: &str) -> Result<String, String> {
    let mut s = raw.trim().to_string();
    let rem = s.len() % 4;
    if rem != 0 {
        for _ in 0..(4 - rem) {
            s.push('=');
        }
    }
    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(&s) {
        return Ok(String::from_utf8_lossy(&bytes).into_owned());
    }
    if let Ok(bytes) = base64::engine::general_purpose::URL_SAFE.decode(&s) {
        return Ok(String::from_utf8_lossy(&bytes).into_owned());
    }
    Err("invalid base64".to_string())
}

pub fn decode_base64_if_needed(raw: &str) -> (String, bool) {
    match decode_base64_fault_tolerant(raw) {
        Ok(decoded) => (decoded, true),
        Err(_) => (raw.to_string(), false),
    }
}

pub fn normalize_str(ss: &str) -> String {
    ss.trim()
        .to_lowercase()
        .replace('_', "")
        .replace('-', "")
}

pub fn unescape_html_ampersand(link: &str) -> String {
    if !link.contains("://") {
        return link.to_string();
    }
    link.replace("&amp;", "&")
}

pub fn is_base64_chars_only(s: &str) -> bool {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9+/=]+\z").unwrap())
        .is_match(s)
}

pub fn is_valid_char(s: &str) -> bool {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9+/=_)(: !~@#$%^&*\-]+\z").unwrap())
        .is_match(s)
}

/// Go `url.PathUnescape`: percent-decodes `%XX` without converting `+` to space.
pub fn path_unescape(s: &str) -> Result<String, String> {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return Err("invalid URL escape".to_string());
            }
            let hi = from_hex(bytes[i + 1]).ok_or_else(|| "invalid URL escape".to_string())?;
            let lo = from_hex(bytes[i + 2]).ok_or_else(|| "invalid URL escape".to_string())?;
            out.push((hi << 4) | lo);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    Ok(String::from_utf8_lossy(&out).into_owned())
}

/// Go `url.QueryUnescape`: converts `+` to space and percent-decodes `%XX`.
pub fn query_unescape(s: &str) -> Result<String, String> {
    let plus_replaced = s.replace('+', " ");
    path_unescape(&plus_replaced)
}

/// Go `url.ParseQuery`: parses `k=v&...` preserving multiple values per key.
pub fn parse_go_query(raw_query: &str) -> Vec<(String, Vec<String>)> {
    let mut order: Vec<String> = Vec::new();
    let mut map: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for pair in raw_query.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (k_raw, v_raw) = match pair.split_once('=') {
            Some((k, v)) => (k, v),
            None => (pair, ""),
        };
        let Ok(k) = query_unescape(k_raw) else {
            continue;
        };
        let Ok(v) = query_unescape(v_raw) else {
            continue;
        };
        if !map.contains_key(&k) {
            order.push(k.clone());
        }
        map.entry(k).or_default().push(v);
    }
    order
        .into_iter()
        .filter_map(|k| map.remove(&k).map(|v| (k, v)))
        .collect()
}

/// Go `url.Values.Encode()`: sorted keys, query-escaped (`+` for space).
pub fn encode_go_query(params: &BTreeMap<String, String>) -> String {
    params
        .iter()
        .map(|(k, v)| format!("{}={}", query_escape(k), query_escape(v)))
        .collect::<Vec<_>>()
        .join("&")
}

pub fn query_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            b' ' => out.push('+'),
            _ => {
                out.push('%');
                out.push(HEX_UPPER[(b >> 4) as usize] as char);
                out.push(HEX_UPPER[(b & 0xf) as usize] as char);
            }
        }
    }
    out
}

pub fn path_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | b'$'
            | b'&'
            | b'+'
            | b','
            | b':'
            | b'='
            | b'@' => {
                out.push(b as char);
            }
            _ => {
                out.push('%');
                out.push(HEX_UPPER[(b >> 4) as usize] as char);
                out.push(HEX_UPPER[(b & 0xf) as usize] as char);
            }
        }
    }
    out
}

pub fn fragment_escape(s: &str) -> String {
    // Matches Go's url.URL.String() fragment escaping (encodeFragment).
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | b'!'
            | b'$'
            | b'&'
            | b'\''
            | b'('
            | b')'
            | b'*'
            | b'+'
            | b','
            | b';'
            | b'='
            | b':'
            | b'@'
            | b'/'
            | b'?' => out.push(b as char),
            _ => {
                out.push('%');
                out.push(HEX_UPPER[(b >> 4) as usize] as char);
                out.push(HEX_UPPER[(b & 0xf) as usize] as char);
            }
        }
    }
    out
}

pub fn userinfo_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | b'!'
            | b'$'
            | b'&'
            | b'\''
            | b'('
            | b')'
            | b'*'
            | b'+'
            | b','
            | b';'
            | b'=' => out.push(b as char),
            _ => {
                out.push('%');
                out.push(HEX_UPPER[(b >> 4) as usize] as char);
                out.push(HEX_UPPER[(b & 0xf) as usize] as char);
            }
        }
    }
    out
}

const HEX_UPPER: &[u8; 16] = b"0123456789ABCDEF";
const HEX_LOWER: &[u8; 16] = b"0123456789abcdef";

pub fn from_hex(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

pub fn hex_decode(s: &str) -> Result<Vec<u8>, String> {
    if s.len() % 2 != 0 {
        return Err("odd hex length".to_string());
    }
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len() / 2);
    let mut i = 0;
    while i < bytes.len() {
        let hi = from_hex(bytes[i]).ok_or_else(|| "invalid hex byte".to_string())?;
        let lo = from_hex(bytes[i + 1]).ok_or_else(|| "invalid hex byte".to_string())?;
        out.push((hi << 4) | lo);
        i += 2;
    }
    Ok(out)
}

pub fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX_LOWER[(b >> 4) as usize] as char);
        out.push(HEX_LOWER[(b & 0xf) as usize] as char);
    }
    out
}

/// Parsed Go-style URL matching `net/url.Parse` semantics.
#[derive(Debug, Clone, Default)]
pub struct GoUrl {
    pub scheme: String,
    pub username: String,
    pub password: String,
    pub has_password: bool,
    pub host: String,
    pub hostname: String,
    pub port_str: String,
    pub path: String,
    pub raw_query: String,
    pub fragment: String,
}

impl GoUrl {
    pub fn parse(raw: &str) -> Result<Self, String> {
        if raw.bytes().any(|b| b < 0x20 || b == 0x7f) {
            // Go url.Parse rejects ASCII control chars in URLs
            return Err("net/url: invalid control character in URL".to_string());
        }
        let (before_frag, raw_frag) = match raw.split_once('#') {
            Some((a, b)) => (a, Some(b)),
            None => (raw, None),
        };
        let fragment = match raw_frag {
            Some(f) => path_unescape(f)?,
            None => String::new(),
        };
        let (before_query, raw_query) = match before_frag.split_once('?') {
            Some((a, b)) => (a, b.to_string()),
            None => (before_frag, String::new()),
        };

        let scheme;
        let rest = if let Some(idx) = before_query.find("://") {
            let candidate = &before_query[..idx];
            if !candidate.is_empty()
                && candidate.as_bytes()[0].is_ascii_alphabetic()
                && candidate
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
            {
                scheme = candidate.to_ascii_lowercase();
                &before_query[idx + 3..]
            } else {
                return Err("invalid URL scheme".to_string());
            }
        } else if let Some((s, r)) = before_query.split_once(':') {
            if !s.is_empty()
                && s.as_bytes()[0].is_ascii_alphabetic()
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
            {
                scheme = s.to_ascii_lowercase();
                return Ok(GoUrl {
                    scheme,
                    path: path_unescape(r).unwrap_or_else(|_| r.to_string()),
                    raw_query,
                    fragment,
                    ..Default::default()
                });
            }
            return Ok(GoUrl {
                path: path_unescape(before_query).unwrap_or_else(|_| before_query.to_string()),
                raw_query,
                fragment,
                ..Default::default()
            });
        } else {
            return Ok(GoUrl {
                path: path_unescape(before_query).unwrap_or_else(|_| before_query.to_string()),
                raw_query,
                fragment,
                ..Default::default()
            });
        };

        let (authority, raw_path) = match rest.find('/') {
            Some(i) => (&rest[..i], &rest[i..]),
            None => (rest, ""),
        };
        let path = path_unescape(raw_path)?;

        let (userinfo_raw, host_raw) = match authority.rfind('@') {
            Some(i) => (Some(&authority[..i]), &authority[i + 1..]),
            None => (None, authority),
        };

        let (username, password, has_password) = if let Some(ui) = userinfo_raw {
            match ui.split_once(':') {
                Some((u, p)) => (path_unescape(u)?, path_unescape(p)?, true),
                None => (path_unescape(ui)?, String::new(), false),
            }
        } else {
            (String::new(), String::new(), false)
        };

        let host = path_unescape(host_raw)?;
        let (hostname, port_str) = split_go_host_port(&host)?;

        Ok(GoUrl {
            scheme,
            username,
            password,
            has_password,
            host,
            hostname,
            port_str,
            path,
            raw_query,
            fragment,
        })
    }

    pub fn query_get(&self, key: &str) -> String {
        for (k, vals) in parse_go_query(&self.raw_query) {
            if k == key {
                return vals.first().cloned().unwrap_or_default();
            }
        }
        String::new()
    }
}

fn split_go_host_port(host: &str) -> Result<(String, String), String> {
    if host.is_empty() {
        return Ok((String::new(), String::new()));
    }
    if host.starts_with('[') {
        let Some(end) = host.find(']') else {
            return Err("missing ']' in host".to_string());
        };
        let inner = &host[1..end];
        let rest = &host[end + 1..];
        if rest.is_empty() {
            return Ok((inner.to_string(), String::new()));
        }
        if let Some(p) = rest.strip_prefix(':') {
            if !p.bytes().all(|b| b.is_ascii_digit()) {
                return Err(format!("invalid port \":{p}\" after host"));
            }
            return Ok((inner.to_string(), p.to_string()));
        }
        return Err("invalid IPv6 host".to_string());
    }
    if let Some(colon) = host.rfind(':') {
        let port = &host[colon + 1..];
        if !port.bytes().all(|b| b.is_ascii_digit()) {
            return Err(format!("invalid port \":{port}\" after host"));
        }
        return Ok((host[..colon].to_string(), port.to_string()));
    }
    Ok((host.to_string(), String::new()))
}

/// Exact port of `url_schema.go:UrlSchema`.
#[derive(Debug, Clone)]
pub struct UrlSchema {
    pub scheme: String,
    pub username: String,
    pub password: String,
    pub hostname: String,
    pub port: u16,
    pub name: String,
    pub params: BTreeMap<String, String>,
    pub port_ranges: Vec<String>,
}

/// Exact port of `url_schema.go:extractPortRanges`.
pub fn extract_port_ranges(input_url: &str) -> (String, Vec<String>) {
    static PORT_LIST_RE: OnceLock<Regex> = OnceLock::new();
    let re = PORT_LIST_RE.get_or_init(|| Regex::new(r"^[0-9]+([-,][0-9]+)*\z").unwrap());

    let Some(scheme_end) = input_url.find("://") else {
        return (input_url.to_string(), Vec::new());
    };
    let auth_start = scheme_end + 3;
    let auth_end = input_url[auth_start..]
        .find(['/', '?', '#'])
        .map(|i| auth_start + i)
        .unwrap_or(input_url.len());
    let authority = &input_url[auth_start..auth_end];
    let host_start = authority.rfind('@').map(|i| i + 1).unwrap_or(0);
    let Some(colon) = authority.rfind(':') else {
        return (input_url.to_string(), Vec::new());
    };
    if colon < host_start || authority[colon..].contains(']') {
        return (input_url.to_string(), Vec::new());
    }
    let port_spec = &authority[colon + 1..];
    if !port_spec.contains([',', '-']) || !re.is_match(port_spec) {
        return (input_url.to_string(), Vec::new());
    }
    let mut ranges = Vec::new();
    for part in port_spec.split(',') {
        let mut bounds = part.splitn(2, '-');
        let start = bounds.next().unwrap_or("");
        let end = bounds.next().unwrap_or(start);
        ranges.push(format!("{start}:{end}"));
    }
    let first_part = port_spec.split(',').next().unwrap_or("");
    let first_port = first_part.split('-').next().unwrap_or("");
    let rewritten = format!(
        "{}{}{}{}",
        &input_url[..auth_start],
        &authority[..colon + 1],
        first_port,
        &input_url[auth_end..]
    );
    (rewritten, ranges)
}

/// Exact port of `url_schema.go:ParseUrl`.
pub fn parse_url(input_url: &str, default_port: u16) -> Result<UrlSchema, String> {
    let (rewritten, port_ranges) = extract_port_ranges(input_url);
    let parsed = GoUrl::parse(&rewritten)?;
    let port = to_uint16(&parsed.port_str, default_port);

    let mut name = parsed.fragment.clone();
    if let Some(i) = name.find(['\r', '\n']) {
        name.truncate(i);
    }

    let mut username = parsed.username;
    let mut password = parsed.password;

    if is_base64_chars_only(&username) {
        let (user_info, ok) = decode_base64_if_needed(&username);
        if ok && is_valid_char(&user_info) {
            if let Some((u, p)) = user_info.split_once(':') {
                username = u.to_string();
                password = p.to_string();
            }
        }
    }

    let mut params = BTreeMap::new();
    for (k, values) in parse_go_query(&parsed.raw_query) {
        params.insert(normalize_str(&k), values.join(","));
    }

    Ok(UrlSchema {
        scheme: parsed.scheme,
        username,
        password,
        hostname: parsed.hostname,
        port,
        name,
        params,
        port_ranges,
    })
}

pub fn get_one_of<'a>(dic: &'a BTreeMap<String, String>, keys: &[&str]) -> Option<&'a str> {
    for &k in keys {
        if let Some(v) = dic.get(&normalize_str(k)) {
            return Some(v.as_str());
        }
    }
    None
}

pub fn get_one_of_n<'a>(
    dic: &'a BTreeMap<String, String>,
    default_val: &'a str,
    keys: &[&str],
) -> &'a str {
    get_one_of(dic, keys).unwrap_or(default_val)
}

pub fn to_int(s: &str) -> i64 {
    s.parse::<i64>().unwrap_or(0)
}

pub fn to_int_opt(s: &str) -> Option<i64> {
    s.parse::<i64>().ok()
}

pub fn to_float_opt(s: &str) -> Option<f64> {
    s.parse::<f64>().ok()
}

pub fn to_uint16(s: &str, default_port: u16) -> u16 {
    match s.parse::<i32>() {
        Ok(val) if (-65536..=65535).contains(&val) => val as u16,
        _ => default_port,
    }
}

pub fn to_int16(s: &str, default_port: i16) -> i16 {
    match s.parse::<i32>() {
        Ok(val) if (-65536..=65535).contains(&val) => val as i16,
        _ => default_port,
    }
}

pub fn to_bool(s: &str, def: bool) -> bool {
    match s.to_ascii_lowercase().as_str() {
        "true" | "1" | "yes" | "on" => true,
        "false" | "0" | "no" | "off" => false,
        _ => def,
    }
}

pub fn to_bool_opt(s: &str) -> Option<bool> {
    match s.trim().to_ascii_lowercase().as_str() {
        "true" | "1" | "yes" | "on" => Some(true),
        "false" | "0" | "no" | "off" => Some(false),
        _ => None,
    }
}

pub fn is_ip_only(s: &str) -> bool {
    IpAddr::from_str(s).is_ok()
}

pub fn split_host_port(addr: &str) -> Result<(String, String), String> {
    if let Some(rest) = addr.strip_prefix('[') {
        let Some((host, after)) = rest.split_once("]:") else {
            return Err("invalid host:port".to_string());
        };
        Ok((host.to_string(), after.to_string()))
    } else {
        let Some(colon) = addr.rfind(':') else {
            return Err("missing port in address".to_string());
        };
        if addr[..colon].contains(':') {
            return Err("too many colons in address".to_string());
        }
        Ok((addr[..colon].to_string(), addr[colon + 1..].to_string()))
    }
}

pub fn join_host_port(host: &str, port: &str) -> String {
    if host.contains(':') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    }
}

pub fn split_list(value: &str) -> Vec<String> {
    value
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

/// Parses a CIDR prefix (`ip/bits`), returning canonical Go `netip.Prefix.String()` representation.
pub fn parse_cidr_prefix(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    let Some((ip_s, bits_s)) = s.split_once('/') else {
        return Err(format!("netip.ParsePrefix({s:?}): no '/'"));
    };
    let ip = IpAddr::from_str(ip_s).map_err(|_| format!("netip.ParsePrefix({s:?}): invalid ip"))?;
    let max_bits: u8 = match ip {
        IpAddr::V4(_) => 32,
        IpAddr::V6(_) => 128,
    };
    let bits: u8 = bits_s
        .parse()
        .map_err(|_| format!("netip.ParsePrefix({s:?}): bad bits"))?;
    if bits > max_bits {
        return Err(format!("netip.ParsePrefix({s:?}): prefix length out of range"));
    }
    Ok(format!("{ip}/{bits}"))
}

/// Parses a CIDR or bare IP (defaulting to `/32` for IPv4 or `/128` for IPv6).
pub fn parse_cidr_or_bare_ip(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    if let Ok(pfx) = parse_cidr_prefix(s) {
        return Ok(pfx);
    }
    let ip = IpAddr::from_str(s).map_err(|_| format!("invalid {raw}"))?;
    let bits = match ip {
        IpAddr::V4(_) => 32,
        IpAddr::V6(_) => 128,
    };
    Ok(format!("{ip}/{bits}"))
}

/// Parses Go `time.ParseDuration` (supports `ns`, `us`, `µs`, `μs`, `ms`, `s`, `m`, `h` and optional sign).
pub fn parse_go_duration_ns(s: &str) -> Result<i64, String> {
    let mut rest = s.trim();
    if rest.is_empty() {
        return Err("empty duration".to_string());
    }
    if rest == "0" {
        return Ok(0);
    }
    let neg = if let Some(r) = rest.strip_prefix('-') {
        rest = r;
        true
    } else if let Some(r) = rest.strip_prefix('+') {
        rest = r;
        false
    } else {
        false
    };
    if rest.is_empty() {
        return Err("invalid duration".to_string());
    }
    let mut total: f64 = 0.0;
    while !rest.is_empty() {
        let mut num_end = 0;
        let mut seen_dot = false;
        for (idx, ch) in rest.char_indices() {
            if ch.is_ascii_digit() {
                num_end = idx + ch.len_utf8();
            } else if ch == '.' && !seen_dot {
                seen_dot = true;
                num_end = idx + 1;
            } else {
                break;
            }
        }
        if num_end == 0 {
            return Err(format!("invalid duration {s:?}"));
        }
        let val: f64 = rest[..num_end]
            .parse()
            .map_err(|_| format!("invalid duration number {s:?}"))?;
        rest = &rest[num_end..];
        let mut unit_end = 0;
        for (idx, ch) in rest.char_indices() {
            if ch.is_ascii_digit() || ch == '.' {
                break;
            }
            unit_end = idx + ch.len_utf8();
        }
        let unit = &rest[..unit_end];
        let mul: f64 = match unit {
            "ns" => 1.0,
            "us" | "µs" | "μs" => 1_000.0,
            "ms" => 1_000_000.0,
            "s" => 1_000_000_000.0,
            "m" => 60_000_000_000.0,
            "h" => 3_600_000_000_000.0,
            _ => return Err(format!("unknown unit {unit:?} in duration {s:?}")),
        };
        total += val * mul;
        rest = &rest[unit_end..];
    }
    let ns = total.round() as i64;
    Ok(if neg { -ns } else { ns })
}

/// Formats nanoseconds identically to Go's `time.Duration.String()`.
pub fn format_go_duration_ns(ns: i64) -> String {
    if ns == 0 {
        return "0s".to_string();
    }
    let neg = ns < 0;
    let u = ns.unsigned_abs();
    let prefix = if neg { "-" } else { "" };

    if u < 1_000_000_000 {
        // Sub-second: ns, µs, or ms
        if u < 1_000 {
            return format!("{prefix}{u}ns");
        } else if u < 1_000_000 {
            return format!("{prefix}{}µs", trim_frac(u, 3));
        } else {
            return format!("{prefix}{}ms", trim_frac(u, 6));
        }
    }

    let mut rem = u;
    let frac_ns = rem % 1_000_000_000;
    rem /= 1_000_000_000;
    let secs = rem % 60;
    rem /= 60;
    let mins = rem % 60;
    let hours = rem / 60;

    let sec_str = if frac_ns == 0 {
        format!("{secs}s")
    } else {
        format!("{}s", trim_frac(secs * 1_000_000_000 + frac_ns, 9))
    };

    if hours > 0 {
        format!("{prefix}{hours}h{mins}m{sec_str}")
    } else if mins > 0 {
        format!("{prefix}{mins}m{sec_str}")
    } else {
        format!("{prefix}{sec_str}")
    }
}

fn trim_frac(val: u64, scale_digits: usize) -> String {
    let denom = 10u64.pow(scale_digits as u32);
    let whole = val / denom;
    let frac = val % denom;
    if frac == 0 {
        return whole.to_string();
    }
    let frac_str = format!("{:0width$}", frac, width = scale_digits);
    let trimmed = frac_str.trim_end_matches('0');
    format!("{whole}.{trimmed}")
}

/// Parses Go duration or float seconds (matching `warpDuration`).
pub fn warp_duration_ns(value: &str) -> i64 {
    if value.is_empty() {
        return 0;
    }
    if let Ok(seconds) = value.parse::<f64>() {
        return (seconds * 1_000_000_000.0) as i64;
    }
    parse_go_duration_ns(value).unwrap_or(0)
}

/// Parses Go duration or positive float seconds (matching `durationOrSeconds`).
pub fn duration_or_seconds_ns(value: &str) -> i64 {
    let v = value.trim();
    if v.is_empty() {
        return 0;
    }
    if let Ok(ns) = parse_go_duration_ns(v) {
        return ns;
    }
    if let Ok(seconds) = v.parse::<f64>() {
        if seconds > 0.0 {
            return (seconds * 1_000_000_000.0) as i64;
        }
    }
    0
}

/// Parses Go duration or positive integer seconds (matching `dnstt.go:toDurationN`).
pub fn to_duration_opt_ns(s: &str) -> Option<i64> {
    let v = s.trim();
    if v.is_empty() {
        return None;
    }
    if let Ok(ns) = parse_go_duration_ns(v) {
        return Some(ns);
    }
    let seconds = to_int(v);
    if seconds <= 0 {
        return None;
    }
    Some(seconds * 1_000_000_000)
}

/// Marshals `badoption.Listable[T]`: single element -> bare value, else JSON array.
pub fn listable_json<T: Into<Value>>(items: Vec<T>) -> Option<Value> {
    if items.is_empty() {
        return None;
    }
    if items.len() == 1 {
        return Some(items.into_iter().next().unwrap().into());
    }
    Some(Value::Array(items.into_iter().map(Into::into).collect()))
}

/// Marshals `LegacyListable[T]`: always a JSON array (omitted when empty).
pub fn legacy_listable_json<T: Into<Value>>(items: Vec<T>) -> Option<Value> {
    if items.is_empty() {
        return None;
    }
    Some(Value::Array(items.into_iter().map(Into::into).collect()))
}

/// Marshals `badoption.HTTPHeader` (map of header name -> `Listable<String>`).
pub fn http_header_json(headers: &BTreeMap<String, Vec<String>>) -> Option<Value> {
    if headers.is_empty() {
        return None;
    }
    let mut map = Map::new();
    for (k, vals) in headers {
        if let Some(v) = listable_json(vals.clone()) {
            map.insert(k.clone(), v);
        }
    }
    if map.is_empty() {
        None
    } else {
        Some(Value::Object(map))
    }
}

/// Helper to check whether an IPv4 or IPv6 address falls inside a CIDR prefix.
pub fn ip_in_cidr(ip: IpAddr, cidr: &str) -> bool {
    let Some((net_s, bits_s)) = cidr.split_once('/') else {
        return false;
    };
    let Ok(net_ip) = IpAddr::from_str(net_s) else {
        return false;
    };
    let Ok(bits) = bits_s.parse::<u32>() else {
        return false;
    };
    match (ip, net_ip) {
        (IpAddr::V4(a), IpAddr::V4(b)) => {
            if bits == 0 {
                return true;
            }
            if bits > 32 {
                return false;
            }
            let mask = u32::MAX.checked_shl(32 - bits).unwrap_or(0);
            (u32::from(a) & mask) == (u32::from(b) & mask)
        }
        (IpAddr::V6(a), IpAddr::V6(b)) => {
            if let Some(mapped) = a.to_ipv4_mapped() {
                return ip_in_cidr(IpAddr::V4(mapped), cidr);
            }
            if bits == 0 {
                return true;
            }
            if bits > 128 {
                return false;
            }
            let mask = u128::MAX.checked_shl(128 - bits).unwrap_or(0);
            (u128::from(a) & mask) == (u128::from(b) & mask)
        }
        (IpAddr::V6(a), IpAddr::V4(_)) => {
            if let Some(mapped) = a.to_ipv4_mapped() {
                return ip_in_cidr(IpAddr::V4(mapped), cidr);
            }
            false
        }
        _ => false,
    }
}

/// Checks if a string represents an IPv4 address.
pub fn parse_ipv4(s: &str) -> Option<Ipv4Addr> {
    Ipv4Addr::from_str(s).ok()
}

/// Checks if a string represents an IPv6 address.
pub fn parse_ipv6(s: &str) -> Option<Ipv6Addr> {
    Ipv6Addr::from_str(s).ok()
}

/// Percent-decodes UTF-8 lossily for non-strict paths.
pub fn percent_decode_lossy(s: &str) -> String {
    percent_decode_str(s).decode_utf8_lossy().into_owned()
}
