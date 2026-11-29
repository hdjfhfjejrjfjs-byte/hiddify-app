use std::collections::HashMap;

use serde_json::{json, Map, Value};

use crate::util::{
    decode_base64_fault_tolerant, format_go_duration_ns, legacy_listable_json, listable_json,
    parse_go_query, path_unescape,
};

/// Reports whether `text` is a `.ovpn` file: a `remote` directive, and at least one more
/// OpenVPN-specific directive.
pub fn is_openvpn_profile(text: &str) -> bool {
    if text.contains("://") && !text.contains("<ca>") {
        return false;
    }
    let mut matches = 0usize;
    let mut has_remote = false;
    for line in text.lines() {
        let trimmed = line.trim_start_matches([' ', '\t']);
        if is_ovpn_directive_line(trimmed) {
            matches += 1;
            if trimmed.starts_with("remote") && !trimmed.starts_with("remote-cert-tls") {
                has_remote = true;
            }
        }
    }
    has_remote && matches >= 2
}

fn is_ovpn_directive_line(trimmed: &str) -> bool {
    if let Some(rest) = trimmed.strip_prefix("remote") {
        // remote[ \t]+\S
        if let Some(after_ws) = strip_leading_spaces_tabs_nonempty(rest) {
            if after_ws.chars().next().is_some_and(|c| !c.is_whitespace()) {
                return true;
            }
        }
        // remote-cert-tls\b
        if let Some(after_rct) = trimmed.strip_prefix("remote-cert-tls") {
            if is_word_boundary(after_rct) {
                return true;
            }
        }
        return false;
    }
    if trimmed.starts_with("<ca>")
        || trimmed.starts_with("<tls-crypt")
        || trimmed.starts_with("<tls-auth")
    {
        return true;
    }
    if let Some(rest) = trimmed.strip_prefix("dev") {
        if let Some(after_ws) = strip_leading_spaces_tabs_nonempty(rest) {
            if after_ws.starts_with("tun") || after_ws.starts_with("tap") {
                return true;
            }
        }
        return false;
    }
    if let Some(rest) = trimmed.strip_prefix("auth-user-pass") {
        return is_word_boundary(rest);
    }
    false
}

fn strip_leading_spaces_tabs_nonempty(s: &str) -> Option<&str> {
    let trimmed = s.trim_start_matches([' ', '\t']);
    if trimmed.len() < s.len() {
        Some(trimmed)
    } else {
        None
    }
}

fn is_word_boundary(rest: &str) -> bool {
    match rest.chars().next() {
        None => true,
        Some(c) => !(c.is_ascii_alphanumeric() || c == '_'),
    }
}

/// Parses an `ovpn://` link into an `openvpn-client` endpoint JSON value.
pub fn openvpn_singbox(link: &str) -> Result<Value, String> {
    let mut rest = link.strip_prefix("ovpn://").unwrap_or(link);
    let mut name = String::new();
    if let Some(idx) = rest.find('#') {
        name = path_unescape(&rest[idx + 1..]).unwrap_or_default();
        rest = &rest[..idx];
    }
    let mut query_map: HashMap<String, String> = HashMap::new();
    if let Some(idx) = rest.find('?') {
        for (k, vals) in parse_go_query(&rest[idx + 1..]) {
            if let Some(first) = vals.into_iter().next() {
                query_map.entry(k).or_insert(first);
            }
        }
        rest = &rest[..idx];
    }
    let payload = path_unescape(rest).unwrap_or_else(|_| rest.to_string());
    let profile = decode_base64_fault_tolerant(payload.trim())
        .map_err(|e| format!("ovpn link: the profile is not base64: {e}"))?;
    let username = query_map
        .get("user")
        .filter(|s| !s.is_empty())
        .or_else(|| query_map.get("username"))
        .cloned()
        .unwrap_or_default();
    let password = query_map
        .get("pass")
        .filter(|s| !s.is_empty())
        .or_else(|| query_map.get("password"))
        .cloned()
        .unwrap_or_default();
    parse_ovpn(&profile, &name, &username, &password)
}

#[derive(Default)]
struct OvpnRemote {
    server: String,
    server_port: u16,
    network: String,
}

/// Parses a `.ovpn` profile into an `openvpn-client` endpoint JSON value.
pub fn parse_ovpn(
    profile: &str,
    name_in: &str,
    username_in: &str,
    password_in: &str,
) -> Result<Value, String> {
    let mut blocks: HashMap<String, Vec<String>> = HashMap::new();
    let mut remotes: Vec<OvpnRemote> = Vec::new();
    let mut port: u16 = 1194;
    let mut proto = String::new();
    let mut remote_random = false;
    let mut topology = String::new();
    let mut cipher = String::new();
    let mut data_ciphers: Vec<String> = Vec::new();
    let mut data_ciphers_fallback = String::new();
    let mut auth = String::new();
    let mut tls_auth_dir = String::new();
    let mut secret_dir = String::new();
    let mut key_direction = String::new();
    let mut auth_user_pass = false;
    let mut has_secret = false;
    let mut control_wrap = String::new();
    let mut has_data_cipher = false;

    let mut tls_server_name = String::new();
    let mut tls_server_name_type = String::new();
    let mut tls_remote_cert_tls = String::new();
    let mut tls_ns_cert_type = String::new();
    let mut tls_version_min = String::new();
    let mut tls_version_max = String::new();
    let mut tls_cert_profile = String::new();

    let mut comp_lzo = String::new();
    let mut compression = String::new();
    let mut allow_compression = String::new();
    let mut mtu: u32 = 0;
    let mut mss_fix: u32 = 0;
    let mut mss_fix_disabled = false;
    let mut fragment: u32 = 0;
    let mut ping_interval: i64 = 0;
    let mut ping_restart: i64 = 0;
    let mut renegotiate_interval: i64 = 0;
    let mut renegotiate_disabled = false;
    let mut handshake_window: i64 = 0;
    let mut route_no_pull = false;
    let mut redirect_gateway = false;
    let mut redirect_gateway_flags: Vec<String> = Vec::new();
    let mut block_ipv6 = false;
    let mut pull_filters: Vec<(String, String)> = Vec::new();
    let mut explicit_exit_notify: u32 = 0;
    let mut auth_retry = String::new();
    let mut static_challenge = String::new();
    let mut static_challenge_echo = false;

    let mut in_block = String::new();
    let mut block_lines: Vec<String> = Vec::new();

    let push_block_line = |line: &str,
                           in_block: &mut String,
                           block_lines: &mut Vec<String>,
                           blocks: &mut HashMap<String, Vec<String>>| {
        let closing = format!("</{}>", in_block);
        let lower = line.to_lowercase();
        let (content, closed) = if let Some(idx) = lower.find(&closing) {
            (line[..idx].trim(), true)
        } else {
            (line, false)
        };
        if !content.is_empty() {
            block_lines.push(content.to_string());
        }
        if closed {
            blocks.insert(std::mem::take(in_block), std::mem::take(block_lines));
        }
    };

    let normalized = profile.replace('\r', "");
    for raw_line in normalized.split('\n') {
        let line = raw_line.strip_prefix('\u{feff}').unwrap_or(raw_line).trim();
        if !in_block.is_empty() {
            push_block_line(line, &mut in_block, &mut block_lines, &mut blocks);
            continue;
        }
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('<') && !line.starts_with("</") {
            if let Some(end) = line.find('>') {
                if end > 1 {
                    in_block = line[1..end].trim().to_lowercase();
                    push_block_line(
                        line[end + 1..].trim(),
                        &mut in_block,
                        &mut block_lines,
                        &mut blocks,
                    );
                    continue;
                }
            }
        }
        let fields = ovpn_fields(line);
        if fields.is_empty() {
            continue;
        }
        let directive = fields[0]
            .strip_prefix("--")
            .unwrap_or(&fields[0])
            .to_lowercase();
        let args = &fields[1..];
        let arg = |i: usize| -> &str { args.get(i).map(|s| s.as_str()).unwrap_or("") };

        match directive.as_str() {
            "remote" => {
                let mut r = OvpnRemote {
                    server: arg(0).to_string(),
                    ..Default::default()
                };
                if let Ok(p) = arg(1).parse::<i64>() {
                    r.server_port = p as u16;
                }
                r.network = ovpn_network(arg(2)).to_string();
                remotes.push(r);
            }
            "port" | "rport" => {
                if let Ok(p) = arg(0).parse::<i64>() {
                    port = p as u16;
                }
            }
            "proto" => {
                proto = ovpn_network(arg(0)).to_string();
            }
            "remote-random" => {
                remote_random = true;
            }
            "dev" => {
                if arg(0).starts_with("tap") {
                    return Err("ovpn: a tap device (layer 2) is not supported, only tun".into());
                }
            }
            "dev-type" => {
                if arg(0) == "tap" {
                    return Err("ovpn: a tap device (layer 2) is not supported, only tun".into());
                }
            }
            "topology" => {
                topology = arg(0).to_string();
            }
            "cipher" => {
                cipher = arg(0).to_string();
            }
            "data-ciphers" | "ncp-ciphers" => {
                has_data_cipher = true;
                for c in arg(0).split(':') {
                    let c = c.trim();
                    if !c.is_empty() {
                        data_ciphers.push(c.to_string());
                    }
                }
            }
            "data-ciphers-fallback" => {
                data_ciphers_fallback = arg(0).to_string();
            }
            "auth" => {
                auth = arg(0).to_string();
            }
            "tls-auth" => {
                control_wrap = "tls_auth".to_string();
                tls_auth_dir = ovpn_last_direction(args).to_string();
            }
            "tls-crypt" => {
                control_wrap = "tls_crypt".to_string();
            }
            "tls-crypt-v2" => {
                control_wrap = "tls_crypt_v2".to_string();
            }
            "key-direction" => {
                key_direction = arg(0).to_string();
            }
            "secret" => {
                has_secret = true;
                secret_dir = ovpn_last_direction(args).to_string();
            }
            "remote-cert-tls" => {
                tls_remote_cert_tls = arg(0).to_string();
            }
            "ns-cert-type" => {
                tls_ns_cert_type = arg(0).to_string();
            }
            "verify-x509-name" => {
                tls_server_name = arg(0).to_string();
                match arg(1) {
                    "name" | "name-prefix" | "subject" => {
                        tls_server_name_type = arg(1).to_string();
                    }
                    _ => {}
                }
            }
            "tls-version-min" => {
                tls_version_min = arg(0).to_string();
            }
            "tls-version-max" => {
                tls_version_max = arg(0).to_string();
            }
            "tls-cert-profile" => {
                tls_cert_profile = arg(0).to_string();
            }
            "comp-lzo" => {
                comp_lzo = match arg(0) {
                    "" | "adaptive" => "adaptive".to_string(),
                    other => other.to_string(),
                };
            }
            "compress" => {
                compression = if arg(0).is_empty() {
                    "stub".to_string()
                } else {
                    arg(0).to_string()
                };
            }
            "allow-compression" => {
                allow_compression = arg(0).to_string();
            }
            "tun-mtu" => {
                if let Ok(v) = arg(0).parse::<i64>() {
                    mtu = v as u32;
                }
            }
            "mssfix" => {
                if arg(0) == "0" {
                    mss_fix_disabled = true;
                } else if let Ok(v) = arg(0).parse::<i64>() {
                    mss_fix = v as u32;
                }
            }
            "fragment" => {
                if let Ok(v) = arg(0).parse::<i64>() {
                    fragment = v as u32;
                }
            }
            "ping" => {
                ping_interval = ovpn_seconds(arg(0));
            }
            "ping-restart" => {
                ping_restart = ovpn_seconds(arg(0));
            }
            "keepalive" => {
                ping_interval = ovpn_seconds(arg(0));
                ping_restart = ovpn_seconds(arg(1));
            }
            "reneg-sec" => {
                if arg(0) == "0" {
                    renegotiate_disabled = true;
                } else {
                    renegotiate_interval = ovpn_seconds(arg(0));
                }
            }
            "hand-window" => {
                handshake_window = ovpn_seconds(arg(0));
            }
            "route-nopull" => {
                route_no_pull = true;
            }
            "redirect-gateway" => {
                redirect_gateway = true;
                redirect_gateway_flags.extend(args.iter().cloned());
            }
            "block-ipv6" => {
                block_ipv6 = true;
            }
            "pull-filter" => {
                if args.len() >= 2 {
                    pull_filters.push((arg(0).to_string(), arg(1).to_string()));
                }
            }
            "explicit-exit-notify" => {
                let mut n: i64 = 1;
                if let Ok(v) = arg(0).parse::<i64>() {
                    n = v;
                }
                explicit_exit_notify = n as u32;
            }
            "auth-user-pass" => {
                auth_user_pass = true;
            }
            "auth-retry" => {
                auth_retry = arg(0).to_string();
            }
            "static-challenge" => {
                static_challenge = arg(0).to_string();
                static_challenge_echo = arg(1) == "1";
            }
            _ => {}
        }
    }

    if !in_block.is_empty() {
        blocks.insert(in_block, block_lines);
    }
    if remotes.is_empty() {
        return Err("ovpn: no remote server".into());
    }
    for r in &mut remotes {
        if r.server_port == 0 {
            r.server_port = port;
        }
        if r.network.is_empty() {
            r.network = proto.clone();
        }
    }

    let mut obj = Map::new();
    let tag = if name_in.is_empty() {
        remotes[0].server.clone()
    } else {
        name_in.to_string()
    };
    obj.insert("type".into(), Value::String("openvpn-client".into()));
    obj.insert("tag".into(), Value::String(tag));

    if remotes.len() == 1 {
        if !remotes[0].server.is_empty() {
            obj.insert("server".into(), Value::String(remotes[0].server.clone()));
        }
        if remotes[0].server_port != 0 {
            obj.insert("server_port".into(), json!(remotes[0].server_port));
        }
        if !remotes[0].network.is_empty() {
            obj.insert("network".into(), Value::String(remotes[0].network.clone()));
        }
    } else {
        let servers_json: Vec<Value> = remotes
            .iter()
            .map(|r| {
                let mut m = Map::new();
                if !r.server.is_empty() {
                    m.insert("server".into(), Value::String(r.server.clone()));
                }
                if r.server_port != 0 {
                    m.insert("server_port".into(), json!(r.server_port));
                }
                if !r.network.is_empty() {
                    m.insert("network".into(), Value::String(r.network.clone()));
                }
                Value::Object(m)
            })
            .collect();
        obj.insert("servers".into(), Value::Array(servers_json));
        if !proto.is_empty() {
            obj.insert("network".into(), Value::String(proto));
        }
    }

    if remote_random {
        obj.insert("remote_random".into(), Value::Bool(true));
    }
    if !topology.is_empty() {
        obj.insert("topology".into(), Value::String(topology));
    }
    if mtu != 0 {
        obj.insert("mtu".into(), json!(mtu));
    }

    let mut final_username = String::new();
    let mut final_password = String::new();
    if let Some(lines) = blocks.get("auth-user-pass") {
        if !lines.is_empty() {
            final_username = lines[0].clone();
            if lines.len() > 1 {
                final_password = lines[1].clone();
            }
        }
    }
    if final_username.is_empty() && auth_user_pass {
        final_username = username_in.to_string();
        final_password = password_in.to_string();
    }
    if !final_username.is_empty() {
        obj.insert("username".into(), Value::String(final_username));
    }
    if !final_password.is_empty() {
        obj.insert("password".into(), Value::String(final_password));
    }
    if !auth_retry.is_empty() {
        obj.insert("auth_retry".into(), Value::String(auth_retry));
    }
    if !static_challenge.is_empty() {
        obj.insert("static_challenge".into(), Value::String(static_challenge));
    }
    if static_challenge_echo {
        obj.insert("static_challenge_echo".into(), Value::Bool(true));
    }

    let secret_block = blocks.get("secret").cloned().unwrap_or_default();
    if has_secret || !secret_block.is_empty() {
        obj.insert("mode".into(), Value::String("static_key".into()));
        if let Some(v) = listable_json(secret_block) {
            obj.insert("static_key".into(), v);
        }
        let dir = ovpn_direction(first_non_empty(&[&secret_dir, &key_direction]));
        if !dir.is_empty() {
            obj.insert("key_direction".into(), Value::String(dir.into()));
        }
        if !cipher.is_empty() {
            obj.insert("cipher".into(), Value::String(cipher));
        }
    } else {
        obj.insert("mode".into(), Value::String("tls".into()));
        if !cipher.is_empty() && data_ciphers_fallback.is_empty() {
            data_ciphers_fallback = cipher.clone();
            if !has_data_cipher {
                data_ciphers.push(cipher);
            }
        }
        let ca = blocks.get("ca").cloned().unwrap_or_default();
        if ca.is_empty() {
            return Err("ovpn: no inline <ca> certificate".into());
        }
        let cert = blocks.get("cert").cloned().unwrap_or_default();
        let key = blocks.get("key").cloned().unwrap_or_default();

        let mut tls_obj = Map::new();
        if !tls_server_name.is_empty() {
            tls_obj.insert("server_name".into(), Value::String(tls_server_name));
        }
        if !tls_server_name_type.is_empty() {
            tls_obj.insert(
                "server_name_type".into(),
                Value::String(tls_server_name_type),
            );
        }
        if let Some(v) = listable_json(ca) {
            tls_obj.insert("certificate".into(), v);
        }
        if let Some(v) = listable_json(cert) {
            tls_obj.insert("client_certificate".into(), v);
        }
        if let Some(v) = listable_json(key) {
            tls_obj.insert("client_key".into(), v);
        }
        if !tls_remote_cert_tls.is_empty() {
            tls_obj.insert(
                "remote_certificate_tls".into(),
                Value::String(tls_remote_cert_tls),
            );
        }
        if !tls_cert_profile.is_empty() {
            tls_obj.insert(
                "certificate_profile".into(),
                Value::String(tls_cert_profile),
            );
        }
        if !tls_ns_cert_type.is_empty() {
            tls_obj.insert("ns_certificate_type".into(), Value::String(tls_ns_cert_type));
        }
        if !tls_version_min.is_empty() {
            tls_obj.insert("version_min".into(), Value::String(tls_version_min));
        }
        if !tls_version_max.is_empty() {
            tls_obj.insert("version_max".into(), Value::String(tls_version_max));
        }

        for (kind, block_name) in [
            ("tls_crypt_v2", "tls-crypt-v2"),
            ("tls_crypt", "tls-crypt"),
            ("tls_auth", "tls-auth"),
        ] {
            if let Some(k) = blocks.get(block_name) {
                if !k.is_empty() && (control_wrap.is_empty() || control_wrap == kind) {
                    let mut ctrl = Map::new();
                    ctrl.insert("type".into(), Value::String(kind.into()));
                    if let Some(v) = listable_json(k.clone()) {
                        ctrl.insert("key".into(), v);
                    }
                    if kind == "tls_auth" {
                        let dir = ovpn_direction(first_non_empty(&[&tls_auth_dir, &key_direction]));
                        if !dir.is_empty() {
                            ctrl.insert("direction".into(), Value::String(dir.into()));
                        }
                    }
                    tls_obj.insert("control_wrap".into(), Value::Object(ctrl));
                    break;
                }
            }
        }
        obj.insert("tls".into(), Value::Object(tls_obj));
    }

    if let Some(v) = legacy_listable_json(data_ciphers) {
        obj.insert("data_ciphers".into(), v);
    }
    if !data_ciphers_fallback.is_empty() {
        obj.insert(
            "data_ciphers_fallback".into(),
            Value::String(data_ciphers_fallback),
        );
    }
    if !auth.is_empty() {
        obj.insert("auth".into(), Value::String(auth));
    }
    if mss_fix != 0 {
        obj.insert("mss_fix".into(), json!(mss_fix));
    }
    if mss_fix_disabled {
        obj.insert("mss_fix_disabled".into(), Value::Bool(true));
    }
    if fragment != 0 {
        obj.insert("fragment".into(), json!(fragment));
    }
    if !compression.is_empty() {
        obj.insert("compression".into(), Value::String(compression));
    }
    if !comp_lzo.is_empty() {
        obj.insert("compression_lzo".into(), Value::String(comp_lzo));
    }
    if !allow_compression.is_empty() {
        obj.insert("allow_compression".into(), Value::String(allow_compression));
    }
    if route_no_pull {
        obj.insert("route_no_pull".into(), Value::Bool(true));
    }
    if !pull_filters.is_empty() {
        let arr: Vec<Value> = pull_filters
            .into_iter()
            .map(|(action, text)| json!({"action": action, "text": text}))
            .collect();
        obj.insert("pull_filters".into(), Value::Array(arr));
    }
    if redirect_gateway {
        obj.insert("redirect_gateway".into(), Value::Bool(true));
    }
    if let Some(v) = legacy_listable_json(redirect_gateway_flags) {
        obj.insert("redirect_gateway_flags".into(), v);
    }
    if block_ipv6 {
        obj.insert("block_ipv6".into(), Value::Bool(true));
    }
    if ping_interval != 0 {
        obj.insert(
            "ping_interval".into(),
            Value::String(format_go_duration_ns(ping_interval)),
        );
    }
    if ping_restart != 0 {
        obj.insert(
            "ping_restart".into(),
            Value::String(format_go_duration_ns(ping_restart)),
        );
    }
    if renegotiate_interval != 0 {
        obj.insert(
            "renegotiate_interval".into(),
            Value::String(format_go_duration_ns(renegotiate_interval)),
        );
    }
    if renegotiate_disabled {
        obj.insert("renegotiate_disabled".into(), Value::Bool(true));
    }
    if handshake_window != 0 {
        obj.insert(
            "handshake_window".into(),
            Value::String(format_go_duration_ns(handshake_window)),
        );
    }
    if explicit_exit_notify != 0 {
        obj.insert("explicit_exit_notify".into(), json!(explicit_exit_notify));
    }

    Ok(Value::Object(obj))
}

fn ovpn_fields(line: &str) -> Vec<String> {
    let mut fields = Vec::new();
    let mut current = String::new();
    let mut quoted = false;
    let mut has = false;
    for r in line.chars() {
        match r {
            '"' => {
                quoted = !quoted;
                has = true;
            }
            ' ' | '\t' if !quoted => {
                if has {
                    fields.push(std::mem::take(&mut current));
                    has = false;
                }
            }
            _ => {
                current.push(r);
                has = true;
            }
        }
    }
    if has {
        fields.push(current);
    }
    fields
}

fn ovpn_network(proto: &str) -> &'static str {
    let lower = proto.to_lowercase();
    let trimmed = lower.strip_suffix("-client").unwrap_or(&lower);
    match trimmed {
        "udp" => "udp",
        "udp4" => "udp4",
        "udp6" => "udp6",
        "tcp" => "tcp",
        "tcp4" => "tcp4",
        "tcp6" => "tcp6",
        _ => "",
    }
}

fn ovpn_last_direction(args: &[String]) -> &str {
    match args.last().map(|s| s.as_str()) {
        Some("0") => "0",
        Some("1") => "1",
        _ => "",
    }
}

fn ovpn_direction(direction: &str) -> &'static str {
    match direction {
        "0" => "server",
        "1" => "client",
        _ => "",
    }
}

fn ovpn_seconds(value: &str) -> i64 {
    match value.parse::<i64>() {
        Ok(secs) => secs.saturating_mul(1_000_000_000),
        Err(_) => 0,
    }
}

fn first_non_empty<'a>(values: &[&'a str]) -> &'a str {
    for v in values {
        if !v.is_empty() {
            return v;
        }
    }
    ""
}
