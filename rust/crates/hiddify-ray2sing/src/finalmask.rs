//! Xray finalmask (`fm=`), `dialMode=oob.*`, and Hysteria2 `quicParams` parsing
//! matching `finalmask.go`, `hysteria2_finalmask.go`, and `sing-box/hiddify/finalmask`.

use std::sync::OnceLock;

use regex::Regex;
use serde_json::{json, Map, Value};

use crate::util::{decode_base64_fault_tolerant, format_go_duration_ns, query_unescape};

fn fm_query_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"[?&]fm=([^&#]*)").unwrap())
}

fn dial_mode_query_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"[?&]dialMode=([^&#]*)").unwrap())
}

/// Extracts the Xray finalmask JSON from `fm=` query param or base64 `vmess://` `"fm"` field.
pub fn final_mask_param(config: &str) -> Result<String, String> {
    if let Some(caps) = fm_query_re().captures(config) {
        let raw = caps.get(1).map(|m| m.as_str()).unwrap_or("");
        return query_unescape(raw).map_err(|e| format!("decode fm: {e}"));
    }
    let Some((scheme, rest)) = config.split_once("://") else {
        return Ok(String::new());
    };
    if scheme != "vmess" && scheme != "svmess" {
        return Ok(String::new());
    }
    let Ok(decoded) = decode_base64_fault_tolerant(rest) else {
        return Ok(String::new());
    };
    let Ok(Value::Object(data)) = serde_json::from_str::<Value>(&decoded) else {
        return Ok(String::new());
    };
    let Some(raw) = data.get("fm") else {
        return Ok(String::new());
    };
    match raw {
        Value::String(s) => Ok(s.clone()),
        Value::Object(_) => Ok(raw.to_string()),
        _ => Ok(String::new()),
    }
}

fn validate_mask_item(item: &Value, tcp: bool, idx: usize) -> Result<(), String> {
    let obj = item
        .as_object()
        .ok_or_else(|| format!("finalmask[{}]: expected object", idx))?;
    let mtype = obj
        .get("type")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase();
    let valid = if tcp {
        matches!(
            mtype.as_str(),
            "header-custom" | "fragment" | "merge" | "mirage" | "oob" | "sudoku" | "xmc"
        )
    } else {
        matches!(
            mtype.as_str(),
            "header-custom"
                | "mkcp-legacy"
                | "noise"
                | "salamander"
                | "sudoku"
                | "xdns"
                | "xicmp"
                | "realm"
                | "udphop"
        )
    };
    if !valid {
        let kind = if tcp { "tcp" } else { "udp" };
        return Err(format!("fm: finalmask.{kind}[{idx}] {mtype}: unknown mask type"));
    }
    if let Some(settings) = obj.get("settings") {
        if !settings.is_null() && !settings.is_object() {
            return Err(format!("fm: finalmask[{idx}] {mtype}: invalid settings"));
        }
        if mtype == "oob" {
            if let Some(bytes) = settings.get("bytes").and_then(Value::as_array) {
                for b in bytes {
                    let Some(n) = b.as_i64() else {
                        return Err("fm: oob invalid byte".to_string());
                    };
                    if !(0..=255).contains(&n) {
                        return Err(format!("fm: oob byte out of range: {n}"));
                    }
                }
            }
        }
    }
    Ok(())
}

/// Parses and validates `fm=` into a sing-box `FinalMaskOptions` JSON object.
pub fn parse_final_mask(config: &str) -> Result<Option<Map<String, Value>>, String> {
    let content = final_mask_param(config)?;
    if content.trim().is_empty() {
        return Ok(None);
    }
    let val: Value = serde_json::from_str(&content).map_err(|e| format!("parse fm: {e}"))?;
    let obj = val
        .as_object()
        .ok_or_else(|| "parse fm: expected JSON object".to_string())?;

    let mut out = Map::new();
    let mut has_tcp = false;
    let mut has_udp = false;

    if let Some(tcp_arr) = obj.get("tcp").and_then(Value::as_array) {
        if !tcp_arr.is_empty() {
            for (i, item) in tcp_arr.iter().enumerate() {
                validate_mask_item(item, true, i)?;
            }
            out.insert("tcp".to_string(), Value::Array(tcp_arr.clone()));
            has_tcp = true;
        }
    }
    if let Some(udp_arr) = obj.get("udp").and_then(Value::as_array) {
        if !udp_arr.is_empty() {
            for (i, item) in udp_arr.iter().enumerate() {
                validate_mask_item(item, false, i)?;
            }
            out.insert("udp".to_string(), Value::Array(udp_arr.clone()));
            has_udp = true;
        }
    }
    if let Some(qp) = obj.get("quicParams").filter(|v| !v.is_null()) {
        out.insert("quicParams".to_string(), qp.clone());
    }

    if !has_tcp && !has_udp {
        return Ok(None);
    }
    Ok(Some(out))
}

/// Parses `dialMode=oob.<b>,<b>,...` into a single TCP finalmask item.
pub fn dial_mode_mask(config: &str) -> Result<Option<Value>, String> {
    let Some(caps) = dial_mode_query_re().captures(config) else {
        return Ok(None);
    };
    let raw = caps.get(1).map(|m| m.as_str()).unwrap_or("");
    let mode = query_unescape(raw)
        .map_err(|e| format!("dialMode: {e}"))?
        .trim()
        .to_ascii_lowercase();
    if mode.is_empty() {
        return Ok(None);
    }
    let Some(list) = mode.strip_prefix("oob.") else {
        return Err(format!("dialMode: unsupported mode {mode}"));
    };
    let mut oob_bytes = Vec::new();
    for part in list.split(',') {
        let n = part
            .trim()
            .parse::<i64>()
            .map_err(|_| format!("dialMode: invalid byte {part} in {mode}"))?;
        if !(0..=255).contains(&n) {
            return Err(format!("dialMode: invalid byte {part} in {mode}"));
        }
        oob_bytes.push(n);
    }
    Ok(Some(json!({
        "type": "oob",
        "settings": { "bytes": oob_bytes }
    })))
}

/// Applies `fm=` and `dialMode=` to the parsed outbound/endpoint JSON object.
pub fn apply_final_mask(config: &str, obj: &mut Map<String, Value>) -> Result<(), String> {
    let mut fm = parse_final_mask(config)?;
    let dm = dial_mode_mask(config)?;
    if let Some(dm_item) = dm {
        let map = fm.get_or_insert_with(Map::new);
        let tcp = map
            .entry("tcp".to_string())
            .or_insert_with(|| Value::Array(Vec::new()));
        if let Some(arr) = tcp.as_array_mut() {
            arr.push(dm_item);
        }
    }
    if let Some(fm_map) = fm {
        obj.insert("finalmask".to_string(), Value::Object(fm_map));
    }
    Ok(())
}

/// Exact port of `hysteria2_finalmask.go:xrayBandwidthMbps`.
pub fn xray_bandwidth_mbps(raw: Option<&Value>) -> Result<i64, String> {
    let Some(val) = raw else {
        return Ok(0);
    };
    if val.is_null() {
        return Ok(0);
    }
    let s = match val {
        Value::String(st) => st.trim().to_ascii_lowercase(),
        Value::Number(n) => n.to_string(),
        _ => return Err("invalid bandwidth value".to_string()),
    };
    if s.is_empty() {
        return Ok(0);
    }
    let mut idx = s.len();
    for (i, ch) in s.char_indices() {
        if !ch.is_ascii_digit() && ch != '.' {
            idx = i;
            break;
        }
    }
    let num: f64 = s[..idx]
        .parse()
        .map_err(|_| format!("invalid bandwidth number {s:?}"))?;
    let unit = s[idx..].trim();
    let mul: f64 = match unit {
        "" | "b" | "bps" => 1.0,
        "k" | "kb" | "kbps" => 1024.0,
        "m" | "mb" | "mbps" => 1024.0 * 1024.0,
        "g" | "gb" | "gbps" => 1024.0 * 1024.0 * 1024.0,
        "t" | "tb" | "tbps" => 1024.0 * 1024.0 * 1024.0 * 1024.0,
        other => return Err(format!("unsupported unit: {other}")),
    };
    let bytes_per_sec = num * mul / 8.0;
    if bytes_per_sec <= 0.0 {
        return Ok(0);
    }
    let mbps = (bytes_per_sec / 125_000.0).round() as i64;
    Ok(mbps.max(1))
}

/// Exact port of `hysteria2_finalmask.go:applyHysteria2FinalMask`.
pub fn apply_hysteria2_final_mask(link: &str, opts: &mut Map<String, Value>) -> Result<(), String> {
    let Ok(content) = final_mask_param(link) else {
        return Ok(());
    };
    if content.trim().is_empty() {
        return Ok(());
    }
    let Ok(Value::Object(fm)) = serde_json::from_str::<Value>(&content) else {
        return Ok(());
    };

    if let Some(udp_arr) = fm.get("udp").and_then(Value::as_array) {
        for mask in udp_arr {
            if let Some(t) = mask.get("type").and_then(Value::as_str) {
                if t.eq_ignore_ascii_case("salamander") {
                    opts.remove("obfs");
                    break;
                }
            }
        }
    }

    let Some(q) = fm.get("quicParams").and_then(Value::as_object) else {
        return Ok(());
    };

    let up = xray_bandwidth_mbps(q.get("brutalUp"))
        .map_err(|e| format!("fm quicParams brutalUp: {e}"))?;
    let down = xray_bandwidth_mbps(q.get("brutalDown"))
        .map_err(|e| format!("fm quicParams brutalDown: {e}"))?;

    let congestion = q
        .get("congestion")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase();
    match congestion.as_str() {
        "" | "brutal" | "force-brutal" => {
            if up != 0 {
                opts.insert("up_mbps".to_string(), json!(up));
            }
        }
        "bbr" | "reno" => {}
        other => return Err(format!("fm quicParams: unknown congestion {other}")),
    }
    if down != 0 {
        opts.insert("down_mbps".to_string(), json!(down));
    }
    if let Some(profile) = q
        .get("bbrProfile")
        .and_then(Value::as_str)
        .map(|s| s.to_ascii_lowercase())
        .filter(|s| !s.is_empty())
    {
        opts.insert("bbr_profile".to_string(), Value::String(profile));
    }
    if let Some(idle) = q.get("maxIdleTimeout").and_then(Value::as_i64).filter(|&v| v > 0) {
        opts.insert(
            "idle_timeout".to_string(),
            Value::String(format_go_duration_ns(idle * 1_000_000_000)),
        );
    }
    if let Some(ka) = q.get("keepAlivePeriod").and_then(Value::as_i64).filter(|&v| v > 0) {
        opts.insert(
            "keep_alive_period".to_string(),
            Value::String(format_go_duration_ns(ka * 1_000_000_000)),
        );
    }
    if q.get("disablePathMTUDiscovery")
        .and_then(Value::as_bool)
        .unwrap_or(false)
    {
        opts.insert("disable_path_mtu_discovery".to_string(), Value::Bool(true));
    }
    if q.get("disableChromeParrot")
        .and_then(Value::as_bool)
        .unwrap_or(false)
    {
        opts.insert("disable_chrome_parrot".to_string(), Value::Bool(true));
    }

    Ok(())
}
