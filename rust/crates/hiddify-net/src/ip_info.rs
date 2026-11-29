//! Multi-source IP geolocation lookup and heterogeneous JSON parsing.
//!
//! Direct Rust port of `lib/features/proxy/model/ip_info_entity.dart` and
//! `ProxyRepositoryImpl.getCurrentIpInfo` (`lib/features/proxy/data/proxy_repository.dart`).

use std::net::TcpStream;
use std::sync::OnceLock;
use std::time::Duration;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::cancel::is_cancelled;
use crate::fetch_url::{fetch_url_ext, FetchUrlError, FetchUrlRequest};
use crate::proxy_dial::LocalHttpProxySpec;

/// Built-in IP geolocation sources in exact fallback priority order.
pub const DEFAULT_IP_INFO_SOURCES: &[(&str, &str)] = &[
    ("https://ipwho.is/", "ipwhois"),
    ("https://api.ip.sb/geoip/", "ipsb"),
    ("https://ipapi.co/json/", "ipapi"),
    ("https://ipinfo.io/json", "ipinfo"),
    ("https://ifconfig.co/json", "ifconfig"),
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpInfoData {
    pub ip: String,
    pub country_code: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub region: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub city: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timezone: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub asn: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub org: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpInfoSourceSpec {
    pub url: String,
    #[serde(default = "default_flexible_format")]
    pub format: String,
}

fn default_flexible_format() -> String {
    "flexible".to_string()
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpInfoLookupRequest {
    #[serde(default)]
    pub custom_url: Option<String>,
    #[serde(default)]
    pub sources: Option<Vec<IpInfoSourceSpec>>,
    #[serde(default)]
    pub user_agent: String,
    #[serde(default)]
    pub proxy_port: u16,
    #[serde(default)]
    pub proxy_secret: String,
    #[serde(default)]
    pub proxy_only: bool,
    #[serde(default = "default_lookup_timeout_ms")]
    pub timeout_ms: i32,
    #[serde(default)]
    pub cancel_task_id: u64,
}

fn default_lookup_timeout_ms() -> i32 {
    15_000
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IpInfoLookupOutcome {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub info: Option<IpInfoData>,
    #[serde(default)]
    pub cancelled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

fn normalize_string(val: Option<&Value>) -> Option<String> {
    let val = val?;
    let raw = match val {
        Value::Null => return None,
        Value::String(s) => s.clone(),
        Value::Bool(b) => b.to_string(),
        Value::Number(n) => n.to_string(),
        Value::Array(_) | Value::Object(_) => val.to_string(),
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed == "null" {
        None
    } else {
        Some(trimmed.to_string())
    }
}

/// Accepts `"FR"`, or falls back to `country` only when it looks like a 2-letter ISO code.
fn country_code_ipapi(obj: &serde_json::Map<String, Value>) -> Option<String> {
    let code = normalize_string(obj.get("country_code"));
    if let Some(ref c) = code {
        if c.len() == 2 {
            return Some(c.to_uppercase());
        }
    }
    let country = normalize_string(obj.get("country"));
    if let Some(ref c) = country {
        if c.len() == 2 {
            return Some(c.to_uppercase());
        }
    }
    code.map(|c| c.to_uppercase())
}

/// Normalizes `12322`, `"12322"`, or `"AS12322"` / `"as12322"` -> `"AS12322"`.
fn normalize_asn(val: Option<&Value>) -> Option<String> {
    static ASN_RE: OnceLock<Regex> = OnceLock::new();
    let raw = normalize_string(val)?;
    let re = ASN_RE.get_or_init(|| Regex::new(r"(?i)^(?:AS)?(\d+)$").expect("asn regex"));
    if let Some(caps) = re.captures(&raw) {
        if let Some(digits) = caps.get(1) {
            return Some(format!("AS{}", digits.as_str()));
        }
    }
    Some(raw)
}

/// Parses `ipapi.co` / custom panel schema.
pub fn parse_ip_api_json(val: &Value) -> Result<IpInfoData, String> {
    let obj = val.as_object().ok_or_else(|| "invalid ipapi json".to_string())?;
    let ip = normalize_string(obj.get("ip")).ok_or_else(|| "invalid ipapi json".to_string())?;
    let country_code =
        country_code_ipapi(obj).ok_or_else(|| "invalid ipapi json".to_string())?;
    Ok(IpInfoData {
        ip,
        country_code,
        region: normalize_string(obj.get("region")),
        city: normalize_string(obj.get("city")),
        timezone: normalize_string(obj.get("timezone")),
        asn: normalize_asn(obj.get("asn")),
        org: normalize_string(obj.get("org")),
    })
}

/// Parses `ipinfo.io` schema (`country`, optional `"AS12322 Org Name"` split).
pub fn parse_ip_info_io_json(val: &Value) -> Result<IpInfoData, String> {
    static ORG_ASN_RE: OnceLock<Regex> = OnceLock::new();
    let obj = val.as_object().ok_or_else(|| "invalid ipinfo.io json".to_string())?;
    let ip = normalize_string(obj.get("ip")).ok_or_else(|| "invalid ipinfo.io json".to_string())?;
    let country_code = normalize_string(obj.get("country"))
        .or_else(|| normalize_string(obj.get("country_code")))
        .ok_or_else(|| "invalid ipinfo.io json".to_string())?;

    let org_raw = normalize_string(obj.get("org"));
    let mut asn = normalize_asn(obj.get("asn"));
    let mut org = org_raw.clone();
    if asn.is_none() {
        if let Some(ref raw) = org_raw {
            let re = ORG_ASN_RE
                .get_or_init(|| Regex::new(r"^(AS\d+)\s+(.*)$").expect("ipinfo org regex"));
            if let Some(caps) = re.captures(raw) {
                asn = caps.get(1).map(|m| m.as_str().to_string());
                org = caps.get(2).map(|m| m.as_str().to_string());
            }
        }
    }

    Ok(IpInfoData {
        ip,
        country_code,
        region: normalize_string(obj.get("region")),
        city: normalize_string(obj.get("city")),
        timezone: normalize_string(obj.get("timezone")),
        asn,
        org,
    })
}

/// Parses `api.ip.sb/geoip/` schema.
pub fn parse_ip_sb_json(val: &Value) -> Result<IpInfoData, String> {
    let obj = val.as_object().ok_or_else(|| "invalid ip.sb json".to_string())?;
    let ip = normalize_string(obj.get("ip")).ok_or_else(|| "invalid ip.sb json".to_string())?;
    let country_code =
        normalize_string(obj.get("country_code")).ok_or_else(|| "invalid ip.sb json".to_string())?;
    Ok(IpInfoData {
        ip,
        country_code,
        region: normalize_string(obj.get("region")),
        city: normalize_string(obj.get("city")),
        timezone: normalize_string(obj.get("timezone")),
        asn: normalize_asn(obj.get("asn")),
        org: normalize_string(obj.get("asn_organization"))
            .or_else(|| normalize_string(obj.get("organization"))),
    })
}

/// Parses `ipwho.is` schema (`success`, nested `connection` & `timezone`).
pub fn parse_ipwho_is_json(val: &Value) -> Result<IpInfoData, String> {
    let obj = val.as_object().ok_or_else(|| "invalid ipwho.is json".to_string())?;
    if obj.get("success") == Some(&Value::Bool(false)) {
        let msg = obj
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("null");
        return Err(format!("ipwho.is error: {msg}"));
    }
    let ip = normalize_string(obj.get("ip")).ok_or_else(|| "invalid ipwho.is json".to_string())?;
    let country_code = normalize_string(obj.get("country_code"))
        .ok_or_else(|| "invalid ipwho.is json".to_string())?;

    let (asn, org) = match obj.get("connection").and_then(|v| v.as_object()) {
        Some(conn) => (normalize_asn(conn.get("asn")), normalize_string(conn.get("org"))),
        None => (None, None),
    };

    let timezone = match obj.get("timezone") {
        Some(Value::Object(tz)) => normalize_string(tz.get("id")),
        other => normalize_string(other),
    };

    Ok(IpInfoData {
        ip,
        country_code,
        region: normalize_string(obj.get("region")),
        city: normalize_string(obj.get("city")),
        timezone,
        asn,
        org,
    })
}

/// Parses `ifconfig.co/json` schema.
pub fn parse_ifconfig_co_json(val: &Value) -> Result<IpInfoData, String> {
    let obj = val.as_object().ok_or_else(|| "invalid ifconfig.co json".to_string())?;
    let ip =
        normalize_string(obj.get("ip")).ok_or_else(|| "invalid ifconfig.co json".to_string())?;
    let country_code = normalize_string(obj.get("country_iso"))
        .or_else(|| normalize_string(obj.get("country_code")))
        .ok_or_else(|| "invalid ifconfig.co json".to_string())?;
    Ok(IpInfoData {
        ip,
        country_code,
        region: None,
        city: None,
        timezone: normalize_string(obj.get("time_zone"))
            .or_else(|| normalize_string(obj.get("timezone"))),
        asn: normalize_asn(obj.get("asn")),
        org: normalize_string(obj.get("asn_org")).or_else(|| normalize_string(obj.get("org"))),
    })
}

/// Tries all known schemas in exact Dart order: ipapi -> ipinfo -> ipsb -> ipwhois -> ifconfig.
pub fn parse_flexible_json(val: &Value) -> Result<IpInfoData, String> {
    let parsers: &[fn(&Value) -> Result<IpInfoData, String>] = &[
        parse_ip_api_json,
        parse_ip_info_io_json,
        parse_ip_sb_json,
        parse_ipwho_is_json,
        parse_ifconfig_co_json,
    ];
    let mut last_err = String::new();
    for parser in parsers {
        match parser(val) {
            Ok(info) => return Ok(info),
            Err(err) => last_err = err,
        }
    }
    Err(format!("unrecognized ip info json: {last_err}"))
}

/// Dispatches by source format tag (`flexible`, `ipapi`, `ipinfo`, `ipsb`, `ipwhois`, `ifconfig`).
pub fn parse_ip_info_str(source: &str, payload: &str) -> Result<IpInfoData, String> {
    let val: Value = serde_json::from_str(payload).map_err(|e| format!("invalid json: {e}"))?;
    match source.trim().to_ascii_lowercase().as_str() {
        "ipapi" | "ipapico" => parse_ip_api_json(&val),
        "ipinfo" | "ipinfoio" => parse_ip_info_io_json(&val),
        "ipsb" => parse_ip_sb_json(&val),
        "ipwhois" => parse_ipwho_is_json(&val),
        "ifconfig" | "ifconfigco" => parse_ifconfig_co_json(&val),
        "" | "flexible" => parse_flexible_json(&val),
        other => Err(format!("unknown ip info source format: {other}")),
    }
}

pub(crate) fn is_local_port_open(port: u16) -> bool {
    if port == 0 {
        return false;
    }
    let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port));
    TcpStream::connect_timeout(&addr, Duration::from_millis(250)).is_ok()
}

pub(crate) fn resolve_local_proxy(
    proxy_port: u16,
    proxy_secret: &str,
    proxy_only: bool,
) -> (Option<LocalHttpProxySpec>, bool) {
    if proxy_port == 0 || !is_local_port_open(proxy_port) {
        // In VPN mode the local mixed port may be closed and the OS VPN routes direct sockets.
        return (None, true);
    }
    let spec = LocalHttpProxySpec {
        port: proxy_port,
        secret: proxy_secret.to_string(),
    };
    (Some(spec), !proxy_only)
}

/// Queries custom and built-in IP geolocation sources sequentially until one succeeds.
pub fn lookup_ip_info(req: &IpInfoLookupRequest) -> IpInfoLookupOutcome {
    if is_cancelled(req.cancel_task_id) {
        return IpInfoLookupOutcome {
            ok: false,
            info: None,
            cancelled: true,
            error: Some("cancelled".to_string()),
        };
    }

    let mut targets: Vec<IpInfoSourceSpec> = Vec::new();
    if let Some(ref custom) = req.custom_url {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            targets.push(IpInfoSourceSpec {
                url: trimmed.to_string(),
                format: "flexible".to_string(),
            });
        }
    }
    match &req.sources {
        Some(custom_sources) => targets.extend(custom_sources.iter().cloned()),
        None => {
            for &(url, format) in DEFAULT_IP_INFO_SOURCES {
                targets.push(IpInfoSourceSpec {
                    url: url.to_string(),
                    format: format.to_string(),
                });
            }
        }
    }

    let (proxy_spec, fallback_direct) =
        resolve_local_proxy(req.proxy_port, &req.proxy_secret, req.proxy_only);
    let timeout_ms = if req.timeout_ms > 0 {
        req.timeout_ms
    } else {
        15_000
    };

    let mut last_error: Option<String> = None;
    for target in targets {
        if is_cancelled(req.cancel_task_id) {
            return IpInfoLookupOutcome {
                ok: false,
                info: None,
                cancelled: true,
                error: Some("cancelled".to_string()),
            };
        }
        let fetch_req = FetchUrlRequest {
            url: target.url.clone(),
            user_agent: req.user_agent.clone(),
            timeout_ms,
        };
        match fetch_url_ext(
            &fetch_req,
            proxy_spec.as_ref(),
            fallback_direct,
            req.cancel_task_id,
            None,
        ) {
            Ok(outcome) => {
                if outcome.error == FetchUrlError::None && outcome.status_code == 200 {
                    match std::str::from_utf8(&outcome.body)
                        .map_err(|e| format!("invalid utf-8: {e}"))
                        .and_then(|text| parse_ip_info_str(&target.format, text))
                    {
                        Ok(info) => {
                            return IpInfoLookupOutcome {
                                ok: true,
                                info: Some(info),
                                cancelled: false,
                                error: None,
                            };
                        }
                        Err(err) => {
                            last_error = Some(err);
                        }
                    }
                } else if outcome.error != FetchUrlError::None {
                    last_error = Some(outcome.error_detail);
                } else {
                    last_error = Some(format!("HTTP {}", outcome.status_code));
                }
            }
            Err(err) if err == "cancelled" => {
                return IpInfoLookupOutcome {
                    ok: false,
                    info: None,
                    cancelled: true,
                    error: Some(err),
                };
            }
            Err(err) => {
                last_error = Some(err);
            }
        }
    }

    IpInfoLookupOutcome {
        ok: false,
        info: None,
        cancelled: false,
        error: Some(last_error.unwrap_or_else(|| "unable to retrieve ip info".to_string())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;

    #[test]
    fn parses_all_five_ip_info_schemas_and_flexible_fallback() {
        let ipapi = parse_ip_info_str(
            "ipapi",
            r#"{"ip":"1.2.3.4","city":"Paris","region":"Ile-de-France","country_code":"fr","timezone":"Europe/Paris","asn":1234,"org":"cloudflare"}"#,
        )
        .unwrap();
        assert_eq!(ipapi.country_code, "FR");
        assert_eq!(ipapi.asn.as_deref(), Some("AS1234"));
        assert_eq!(ipapi.city.as_deref(), Some("Paris"));

        let ipwhois = parse_ip_info_str(
            "ipwhois",
            r#"{"success":true,"ip":"1.1.1.1","country_code":"AU","region":"Queensland","city":"South Brisbane","connection":{"asn":13335,"org":"Cloudflare, Inc."},"timezone":{"id":"Australia/Brisbane"}}"#,
        )
        .unwrap();
        assert_eq!(ipwhois.asn.as_deref(), Some("AS13335"));
        assert_eq!(ipwhois.org.as_deref(), Some("Cloudflare, Inc."));
        assert_eq!(ipwhois.timezone.as_deref(), Some("Australia/Brisbane"));

        assert!(parse_ip_info_str("ipwhois", r#"{"success":false,"message":"rate limit"}"#).is_err());

        let ipinfo = parse_ip_info_str(
            "ipinfo",
            r#"{"ip":"8.8.8.8","country":"US","timezone":"America/Los_Angeles","org":"AS15169 Google LLC"}"#,
        )
        .unwrap();
        assert_eq!(ipinfo.asn.as_deref(), Some("AS15169"));
        assert_eq!(ipinfo.org.as_deref(), Some("Google LLC"));

        let ipsb = parse_ip_info_str(
            "ipsb",
            r#"{"ip":"5.6.7.8","country_code":"JP","asn":2516,"asn_organization":"KDDI"}"#,
        )
        .unwrap();
        assert_eq!(ipsb.asn.as_deref(), Some("AS2516"));
        assert_eq!(ipsb.org.as_deref(), Some("KDDI"));

        let ifconfig = parse_ip_info_str(
            "flexible",
            r#"{"ip":"9.9.9.9","country_iso":"DE","time_zone":"Europe/Berlin","asn":"AS42","asn_org":"Test Org"}"#,
        )
        .unwrap();
        assert_eq!(ifconfig.country_code, "DE");
        assert_eq!(ifconfig.timezone.as_deref(), Some("Europe/Berlin"));
        assert_eq!(ifconfig.org.as_deref(), Some("Test Org"));
    }

    #[test]
    fn lookup_falls_back_from_failing_first_source_to_working_second_source() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            for _ in 0..2 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut buf = [0u8; 2048];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                if req.starts_with("GET /bad ") {
                    let body = r#"{"success":false,"message":"blocked"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes());
                } else {
                    let body = r#"{"ip":"9.9.9.9","country_iso":"DE","time_zone":"Europe/Berlin","asn":"AS42","asn_org":"Quad9"}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes());
                }
            }
        });

        let outcome = lookup_ip_info(&IpInfoLookupRequest {
            custom_url: Some(format!("http://{addr}/bad")),
            sources: Some(vec![IpInfoSourceSpec {
                url: format!("http://{addr}/good"),
                format: "ifconfig".to_string(),
            }]),
            user_agent: "HiddifyTest/1.0".to_string(),
            proxy_port: 0,
            proxy_secret: String::new(),
            proxy_only: false,
            timeout_ms: 5_000,
            cancel_task_id: 0,
        });
        server.join().unwrap();

        assert!(outcome.ok);
        let info = outcome.info.unwrap();
        assert_eq!(info.ip, "9.9.9.9");
        assert_eq!(info.country_code, "DE");
        assert_eq!(info.asn.as_deref(), Some("AS42"));
        assert_eq!(info.org.as_deref(), Some("Quad9"));
    }
}
