//! Extracts remote proxy, WireGuard/WARP, and multi-hop endpoint IPs and hostnames from sing-box
//! JSON configs, with optional bounded OS DNS resolution so domain-based profiles (`edge.example.com`)
//! populate `110.allowNets` prior to tunnel lockdown.

use std::collections::BTreeSet;
use std::net::{IpAddr, SocketAddr, ToSocketAddrs};
use std::str::FromStr;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::validate::parse_ip_or_cidr;

/// Extracts canonical literal IP addresses (excluding loopback, unspecified, and TUN private hijack IPs)
/// from a sing-box JSON config, Clash YAML, or proxy URI list document.
pub fn extract_endpoints_from_config_json(config_json: &str) -> Vec<String> {
    let mut found = BTreeSet::new();
    let mut domains = BTreeSet::new();
    if let Ok(root) = serde_json::from_str::<Value>(config_json) {
        collect_from_root(&root, &mut found, &mut domains);
    } else {
        collect_from_non_json_profile(config_json, &mut found, &mut domains);
    }
    found.into_iter().collect()
}

/// Extracts remote outbound/endpoint/DNS domain hostnames (e.g. `"edge.example.com"`) from a
/// sing-box JSON, Clash YAML, or proxy URI list document.
pub fn extract_endpoint_domains_from_config_json(config_json: &str) -> Vec<String> {
    let mut ips = BTreeSet::new();
    let mut domains = BTreeSet::new();
    if let Ok(root) = serde_json::from_str::<Value>(config_json) {
        collect_from_root(&root, &mut ips, &mut domains);
    } else {
        collect_from_non_json_profile(config_json, &mut ips, &mut domains);
    }
    domains.into_iter().collect()
}

/// Extracts literal IPs AND resolves up to 32 remote outbound hostnames in parallel within `timeout_ms`
/// (default `2500ms` when `0`), returning canonical routable remote server IP addresses.
pub fn resolve_endpoints_from_config_json(config_json: &str, timeout_ms: u64) -> Vec<String> {
    let mut ips = BTreeSet::new();
    let mut domains = BTreeSet::new();
    if let Ok(root) = serde_json::from_str::<Value>(config_json) {
        collect_from_root(&root, &mut ips, &mut domains);
    } else {
        collect_from_non_json_profile(config_json, &mut ips, &mut domains);
    }

    if !domains.is_empty() {
        let budget = Duration::from_millis(if timeout_ms == 0 { 2500 } else { timeout_ms.min(8000) });
        let resolved = resolve_domains_bounded(&domains.into_iter().take(32).collect::<Vec<_>>(), budget);
        for ip in resolved {
            if is_routable_remote_endpoint(&ip) {
                ips.insert(ip.to_string());
            }
        }
    }

    ips.into_iter().collect()
}

fn resolve_domains_bounded(domains: &[String], timeout: Duration) -> Vec<IpAddr> {
    if domains.is_empty() {
        return Vec::new();
    }
    let (tx, rx) = mpsc::channel::<Vec<IpAddr>>();
    let count = domains.len();
    for host in domains {
        let host_cloned = host.clone();
        let tx_cloned = tx.clone();
        thread::spawn(move || {
            let addrs: Vec<IpAddr> = (host_cloned.as_str(), 443u16)
                .to_socket_addrs()
                .map(|iter| iter.map(|sa| sa.ip()).collect())
                .unwrap_or_default();
            let _ = tx_cloned.send(addrs);
        });
    }
    drop(tx);

    let deadline = Instant::now() + timeout;
    let mut out = Vec::new();
    for _ in 0..count {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        match rx.recv_timeout(deadline - now) {
            Ok(batch) => out.extend(batch),
            Err(_) => break,
        }
    }
    out
}

fn collect_from_root(root: &Value, ips: &mut BTreeSet<String>, domains: &mut BTreeSet<String>) {
    if let Some(outbounds) = root.get("outbounds").and_then(Value::as_array) {
        for ob in outbounds {
            collect_outbound_tokens(ob, ips, domains);
        }
    }
    if let Some(endpoints) = root.get("endpoints").and_then(Value::as_array) {
        for ep in endpoints {
            collect_outbound_tokens(ep, ips, domains);
        }
    }
    if let Some(servers) = root
        .get("dns")
        .and_then(|d| d.get("servers"))
        .and_then(Value::as_array)
    {
        for srv in servers {
            collect_dns_server_tokens(srv, ips, domains);
        }
    }
}

fn collect_dns_server_tokens(
    srv: &Value,
    ips: &mut BTreeSet<String>,
    domains: &mut BTreeSet<String>,
) {
    let Some(map) = srv.as_object() else {
        return;
    };
    for field in ["address", "server"] {
        if let Some(raw) = map.get(field).and_then(Value::as_str) {
            let token = extract_host_from_url_or_addr(raw);
            if !token.is_empty() {
                insert_host_token(token, ips, domains);
            }
        }
    }
}

fn extract_host_from_url_or_addr(raw: &str) -> &str {
    let s = raw.trim();
    if s.eq_ignore_ascii_case("local")
        || s.eq_ignore_ascii_case("fakeip")
        || s.starts_with("rcode://")
        || s.starts_with("dhcp://")
    {
        return "";
    }
    let after_scheme = s.split_once("://").map(|(_, rest)| rest).unwrap_or(s);
    let authority = after_scheme
        .split(['/', '?', '#'])
        .next()
        .unwrap_or("")
        .trim();
    authority.rsplit_once('@').map(|(_, h)| h).unwrap_or(authority)
}

fn collect_from_non_json_profile(
    raw: &str,
    ips: &mut BTreeSet<String>,
    domains: &mut BTreeSet<String>,
) {
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        // URI links: vless://, trojan://, ss://, hysteria2://, hy2://, tuic://, wireguard://, etc.
        if let Some((_, rest)) = trimmed.split_once("://") {
            let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
            if let Some((_, host_port)) = authority.rsplit_once('@') {
                insert_host_token(host_port.trim(), ips, domains);
            }
            continue;
        }
        // Clash / YAML `server: ...` entries (single-line or inline map)
        if let Some(idx) = trimmed.find("server:") {
            let after = trimmed[idx + "server:".len()..].trim_start();
            let token = after
                .split([',', '}', '\n', '\r'])
                .next()
                .unwrap_or("")
                .trim()
                .trim_matches(['"', '\'']);
            if !token.is_empty() {
                insert_host_token(token, ips, domains);
            }
        }
    }
}

fn insert_host_token(token: &str, ips: &mut BTreeSet<String>, domains: &mut BTreeSet<String>) {
    if let Some(ip) = parse_endpoint_host_ip(token) {
        if is_routable_remote_endpoint(&ip) {
            ips.insert(ip.to_string());
        }
    } else if let Some(domain) = parse_endpoint_hostname(token) {
        domains.insert(domain);
    }
}

fn collect_outbound_tokens(
    obj: &Value,
    ips: &mut BTreeSet<String>,
    domains: &mut BTreeSet<String>,
) {
    let Some(map) = obj.as_object() else {
        return;
    };

    for field in ["server", "address", "endpoint", "host"] {
        if let Some(val) = map.get(field) {
            extract_tokens_from_value(val, ips, domains);
        }
    }

    if let Some(peers) = map.get("peers").and_then(Value::as_array) {
        for peer in peers {
            collect_outbound_tokens(peer, ips, domains);
        }
    }
}

fn extract_tokens_from_value(
    val: &Value,
    ips: &mut BTreeSet<String>,
    domains: &mut BTreeSet<String>,
) {
    match val {
        Value::String(s) => {
            if let Some(ip) = parse_endpoint_host_ip(s) {
                if is_routable_remote_endpoint(&ip) {
                    ips.insert(ip.to_string());
                }
            } else if let Some(domain) = parse_endpoint_hostname(s) {
                domains.insert(domain);
            }
        }
        Value::Array(arr) => {
            for item in arr {
                extract_tokens_from_value(item, ips, domains);
            }
        }
        _ => {}
    }
}

/// Parses an IP literal from `"1.2.3.4"`, `"1.2.3.4:443"`, `"[2001:db8::1]:443"`, or `"1.2.3.4/32"`.
pub fn parse_endpoint_host_ip(raw: &str) -> Option<IpAddr> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(sock) = SocketAddr::from_str(s) {
        return Some(sock.ip());
    }
    if let Ok(ip) = IpAddr::from_str(s) {
        return Some(ip);
    }
    if let Some(inner) = s.strip_prefix('[').and_then(|v| v.strip_suffix(']')) {
        if let Ok(ip) = IpAddr::from_str(inner) {
            return Some(ip);
        }
    }
    if let Ok(cidr) = parse_ip_or_cidr(s) {
        if cidr.prefix_len == cidr.max_prefix() {
            return Some(cidr.addr);
        }
    }
    None
}

/// Parses a valid DNS hostname from `"edge.example.com"` or `"edge.example.com:443"`, rejecting IPs,
/// `localhost`, `.local`, and non-domain strings.
pub fn parse_endpoint_hostname(raw: &str) -> Option<String> {
    let s = raw.trim();
    if s.is_empty() || s.contains('/') || s.starts_with('[') {
        return None;
    }
    let host = match s.rsplit_once(':') {
        Some((h, port)) if !h.contains(':') && port.bytes().all(|b| b.is_ascii_digit()) => h,
        _ => s,
    };
    let lower = host.trim_end_matches('.').to_ascii_lowercase();
    if lower.len() < 4
        || lower.len() > 253
        || !lower.contains('.')
        || lower == "localhost"
        || lower.ends_with(".local")
        || lower.ends_with(".localhost")
        || IpAddr::from_str(&lower).is_ok()
    {
        return None;
    }
    let valid = lower.split('.').all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }) && lower
        .rsplit('.')
        .next()
        .map(|tld| tld.len() >= 2 && tld.bytes().any(|b| b.is_ascii_alphabetic()))
        .unwrap_or(false);
    valid.then_some(lower)
}

pub fn is_routable_remote_endpoint(ip: &IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            if v4.is_unspecified() || v4.is_loopback() || v4.is_multicast() || v4.is_broadcast() {
                return false;
            }
            let oct = v4.octets();
            if (oct[0] == 172 && oct[1] == 19)
                || (oct[0] == 172 && oct[1] == 20)
                || (oct[0] == 198 && (oct[1] == 18 || oct[1] == 19))
            {
                return false;
            }
            true
        }
        IpAddr::V6(v6) => {
            if v6.is_unspecified() || v6.is_loopback() || v6.is_multicast() {
                return false;
            }
            let seg = v6.segments();
            if seg[0] == 0xfdfe && seg[1] == 0xdcba && seg[2] == 0x9876 {
                return false;
            }
            true
        }
    }
}
