//! WireGuard, AmneziaWG (1.5 / 3.x), WARP noise presets, packet template validation,
//! and legacy WireGuard/AWG JSON migrations matching `wireguard.go`, `awg.go`,
//! `amnezia_wireguard.go`, and `legacy_wireguard.go`.

use std::collections::BTreeMap;

use base64::Engine as _;
use serde_json::{json, Map, Value};

use crate::util::{
    decode_base64_if_needed, get_one_of_n, hex_decode, hex_encode, legacy_listable_json,
    listable_json, normalize_str, parse_cidr_or_bare_ip, parse_cidr_prefix, parse_url,
    split_host_port, to_bool, to_int,
};

pub const NOISE_MODE_RAW: &str = "raw";
pub const NOISE_MODE_QUIC: &str = "quic";
pub const DEFAULT_QUIC_SNI: &str = "www.google.com";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct NoiseRange {
    pub from: i32,
    pub to: i32,
}

impl NoiseRange {
    pub fn parse(s: &str) -> Self {
        let s = s.trim();
        if s.is_empty() {
            return Self::default();
        }
        if let Some((a, b)) = s.split_once('-') {
            if let (Ok(from), Ok(to)) = (a.parse::<i32>(), b.parse::<i32>()) {
                if from <= to {
                    return Self { from, to };
                }
            }
            return Self::default();
        }
        if let Ok(v) = s.parse::<i32>() {
            return Self { from: v, to: v };
        }
        Self::default()
    }

    pub fn is_zero(&self) -> bool {
        self.from == 0 && self.to == 0
    }

    pub fn to_json_string(&self) -> String {
        if self.is_zero() {
            String::new()
        } else {
            format!("{}-{}", self.from, self.to)
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct FakePacketOptions {
    pub enabled: bool,
    pub count: NoiseRange,
    pub size: NoiseRange,
    pub delay: NoiseRange,
    pub mode: String,
    pub packets: Vec<String>,
    pub sni: String,
    pub header: Vec<u8>,
    pub no_modify: bool,
}

impl FakePacketOptions {
    pub fn quic_server_name(&self) -> &str {
        if !self.sni.is_empty() {
            &self.sni
        } else {
            DEFAULT_QUIC_SNI
        }
    }

    pub fn is_empty(&self) -> bool {
        !self.enabled
            && self.count.is_zero()
            && self.size.is_zero()
            && self.delay.is_zero()
            && self.mode.is_empty()
            && self.packets.is_empty()
            && self.sni.is_empty()
            && self.header.is_empty()
            && !self.no_modify
    }

    pub fn to_noise_json(&self) -> Option<Value> {
        Some(self.to_noise_json_always())
    }

    pub fn to_noise_json_always(&self) -> Value {
        let mut fp = Map::new();
        if self.enabled {
            fp.insert("enabled".to_string(), Value::Bool(true));
        }
        fp.insert("count".to_string(), Value::String(self.count.to_json_string()));
        fp.insert("size".to_string(), Value::String(self.size.to_json_string()));
        fp.insert("delay".to_string(), Value::String(self.delay.to_json_string()));
        if !self.mode.is_empty() {
            fp.insert("mode".to_string(), Value::String(self.mode.clone()));
        }
        if !self.packets.is_empty() {
            fp.insert(
                "packets".to_string(),
                Value::Array(self.packets.iter().cloned().map(Value::String).collect()),
            );
        }
        if !self.sni.is_empty() {
            fp.insert("sni".to_string(), Value::String(self.sni.clone()));
        }
        if !self.header.is_empty() {
            fp.insert(
                "header".to_string(),
                Value::String(base64::engine::general_purpose::STANDARD.encode(&self.header)),
            );
        }
        if self.no_modify {
            fp.insert("no_modify".to_string(), Value::Bool(true));
        }
        json!({ "fake_packet": Value::Object(fp) })
    }
}

#[derive(Debug, Clone)]
pub struct NoisePreset {
    pub name: &'static str,
    pub noise: FakePacketOptions,
}

impl NoisePreset {
    pub fn wireguard(&self) -> FakePacketOptions {
        let mut n = self.noise.clone();
        n.enabled = true;
        n
    }

    pub fn awg(&self) -> AwgOptions {
        let mut awg = AwgOptions::default();
        let mut packets = self.noise.packets.clone();
        if self.noise.mode == NOISE_MODE_QUIC {
            for _ in 0..self.noise.count.to {
                packets.push(format!("<qi {}>", self.noise.quic_server_name()));
            }
        } else {
            awg.jc = self.noise.count.to;
            awg.jmin = self.noise.size.from;
            awg.jmax = self.noise.size.to;
        }
        if let Some(p) = packets.first() {
            awg.i1 = p.clone();
        }
        if let Some(p) = packets.get(1) {
            awg.i2 = p.clone();
        }
        if let Some(p) = packets.get(2) {
            awg.i3 = p.clone();
        }
        if let Some(p) = packets.get(3) {
            awg.i4 = p.clone();
        }
        if let Some(p) = packets.get(4) {
            awg.i5 = p.clone();
        }
        awg
    }
}

/// Exact port of `wireguard-go/hiddify/presets.go:NoisePresetByName`.
pub fn noise_preset_by_name(name: &str) -> Option<NoisePreset> {
    let lower = name.trim().to_ascii_lowercase();
    let canonical = match lower.as_str() {
        "dns" => "dns-google",
        "random" => "xray-random",
        other => other,
    };
    match canonical {
        "xray-random" => Some(NoisePreset {
            name: "xray-random",
            noise: FakePacketOptions {
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 5, to: 5 },
                size: NoiseRange { from: 5, to: 10 },
                delay: NoiseRange { from: 2, to: 5 },
                ..Default::default()
            },
        }),
        "quic" => Some(NoisePreset {
            name: "quic",
            noise: FakePacketOptions {
                mode: NOISE_MODE_QUIC.to_string(),
                count: NoiseRange { from: 2, to: 4 },
                delay: NoiseRange { from: 10, to: 30 },
                ..Default::default()
            },
        }),
        "dns-google" => Some(NoisePreset {
            name: "dns-google",
            noise: FakePacketOptions {
                packets: vec![
                    "<r 2><b 0x0100000100000000000106676f6f676c6503636f6d00000100010000291000000000000000>".to_string(),
                    "<r 2><b 0x0100000100000000000106676f6f676c6503636f6d00001c00010000291000000000000000>".to_string(),
                    "<r 2><b 0x0100000100000000000106676f6f676c6503636f6d000041000100002904d0000000000000>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 6, to: 6 },
                size: NoiseRange { from: 56, to: 160 },
                ..Default::default()
            },
        }),
        "dns-cloudflare" => Some(NoisePreset {
            name: "dns-cloudflare",
            noise: FakePacketOptions {
                packets: vec![
                    "<r 2><b 0x010000010000000000010a636c6f7564666c61726503636f6d000001000100002904d0000000000000>".to_string(),
                    "<r 2><b 0x010000010000000000010a636c6f7564666c61726503636f6d00001c000100002904d0000000000000>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 9, to: 9 },
                size: NoiseRange { from: 81, to: 224 },
                ..Default::default()
            },
        }),
        "dns-www-cloudflare" => Some(NoisePreset {
            name: "dns-www-cloudflare",
            noise: FakePacketOptions {
                packets: vec![
                    "<r 2><b 0x01000001000000000001037777770a636c6f7564666c61726503636f6d000001000100002904d0000000000000>".to_string(),
                    "<r 2><b 0x01000001000000000001037777770a636c6f7564666c61726503636f6d00001c00010000291000000000000000>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 6, to: 6 },
                size: NoiseRange { from: 43, to: 109 },
                ..Default::default()
            },
        }),
        "quic-mimic" => Some(NoisePreset {
            name: "quic-mimic",
            noise: FakePacketOptions {
                packets: vec![
                    "<b 0xc30000000108f9a15db6b62f2eca00004102a86db502291b19dedd8bae27fc40532582410069940fe6d06c77e2312ea305087f47592f26b626d87812ce68e2ae6fdeac49f3137eb88bbaa540b7de515deb24733a58af75f03acc9dd676ac9a7ee96ea837006e8ed1a0d110adc21be31caf11d83a4ec7fbe330b944ee4b278783551a1090c8d38f142e9ee102442cd8e1210a5fcf727222887cf1d7b47c536083ed4644569bdeefa8388efbc80a7a86a7b526273f43d3063df805db3a5aa8d4a35e9a097f32bd1eb4770ce59a589694016d0d14baeb2c415b50b04d06f06e0ea0626678accbfda916a61d3f623cfd5286d8723a8c946ab1ab2541ef0a1c959e96bc9accbb5a598bc2722ffdc391c5c35ef91c06fb><r 934>".to_string(),
                    "<b 0x47e4a9a16a11ea385d><r 29>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 4, to: 4 },
                size: NoiseRange { from: 60, to: 199 },
                ..Default::default()
            },
        }),
        "sip" => Some(NoisePreset {
            name: "sip",
            noise: FakePacketOptions {
                packets: vec![
                    "<b 0x494e56495445207369703a6672616e6b407369702e6578616d706c652e6f7267205349502f322e300d0a5669613a205349502f322e302f55445020706331372e736f667470686f6e652e6578616d706c652e6e65743b6272616e63683d7a39684734624b446b366f536e54327839377a384279620d0a4d61782d466f7277617264733a2036390d0a546f3a204672616e6b203c7369703a6672616e6b407369702e6578616d706c652e6f72673e0d0a46726f6d3a204572696e203c7369703a6572696e40736f667470686f6e652e6578616d706c652e6e65743e3b7461673d35353531323230380d0a43616c6c2d49443a203238643533656365616438613430306240706331372e736f667470686f6e652e6578616d706c652e6e65740d0a435365713a2036363038333720494e564954450d0a436f6e746163743a203c7369703a6572696e40706331372e736f667470686f6e652e6578616d706c652e6e65743e0d0a436f6e74656e742d547970653a206170706c69636174696f6e2f7364700d0a436f6e74656e742d4c656e6774683a20300d0a0d0a>".to_string(),
                    "<b 0x5349502f322e302031303020547279696e670d0a5669613a205349502f322e302f55445020706331372e736f667470686f6e652e6578616d706c652e6e65743b6272616e63683d7a39684734624b446b366f536e54327839377a384279620d0a546f3a204672616e6b203c7369703a6672616e6b407369702e6578616d706c652e6f72673e0d0a46726f6d3a204572696e203c7369703a6572696e40736f667470686f6e652e6578616d706c652e6e65743e3b7461673d35353531323230380d0a43616c6c2d49443a203238643533656365616438613430306240706331372e736f667470686f6e652e6578616d706c652e6e65740d0a435365713a2036363038333720494e564954450d0a436f6e746163743a203c7369703a6572696e40706331372e736f667470686f6e652e6578616d706c652e6e65743e0d0a436f6e74656e742d547970653a206170706c69636174696f6e2f7364700d0a436f6e74656e742d4c656e6774683a20300d0a0d0a>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 10, to: 10 },
                size: NoiseRange { from: 42, to: 224 },
                ..Default::default()
            },
        }),
        "stun" => Some(NoisePreset {
            name: "stun",
            noise: FakePacketOptions {
                packets: vec![
                    "<b 0x000100002112a442><r 12>".to_string(),
                    "<b 0x000100082112a442><r 12><b 0x0024000400000000>".to_string(),
                ],
                mode: NOISE_MODE_RAW.to_string(),
                count: NoiseRange { from: 4, to: 4 },
                size: NoiseRange { from: 40, to: 120 },
                ..Default::default()
            },
        }),
        _ => None,
    }
}

/// Validates an AmneziaWG packet template (`<b>`, `<r>`, `<rc>`, `<rd>`, `<t>`, `<qi>`)
/// identically to `wireguard-go/hiddify/fake_packets.go:ExpandPacket`.
pub fn validate_expand_packet(template: &str) -> bool {
    let mut rem = template;
    let mut total_bytes: usize = 0;
    loop {
        let Some(start) = rem.find('<') else {
            if !rem.trim().is_empty() {
                return false;
            }
            break;
        };
        if !rem[..start].trim().is_empty() {
            return false;
        }
        let Some(end) = rem[start..].find('>') else {
            return false;
        };
        let inner = &rem[start + 1..start + end];
        rem = &rem[start + end + 1..];
        let fields: Vec<&str> = inner.split_whitespace().collect();
        if fields.is_empty() {
            return false;
        }
        let val = fields.get(1).copied().unwrap_or("");
        match fields[0] {
            "b" => {
                let clean = val
                    .strip_prefix("0x")
                    .or_else(|| val.strip_prefix("0X"))
                    .unwrap_or(val);
                let Ok(bytes) = hex_decode(clean) else {
                    return false;
                };
                total_bytes += bytes.len();
            }
            "r" | "rc" | "rd" => {
                let Ok(n) = val.parse::<i32>() else {
                    return false;
                };
                if !(0..=65535).contains(&n) {
                    return false;
                }
                total_bytes += n as usize;
            }
            "t" => {
                total_bytes += 4;
            }
            "qi" => {
                total_bytes += 1200;
            }
            _ => return false,
        }
    }
    total_bytes > 0
}

pub fn get_wireguard_noise(
    d: &BTreeMap<String, String>,
    add_default: bool,
) -> FakePacketOptions {
    let fake_packet_count = NoiseRange::parse(get_one_of_n(d, "", &["ifp", "wnoisecount"]));
    let fake_packet_delay = NoiseRange::parse(get_one_of_n(d, "", &["ifpd", "wnoisedelay"]));
    let fake_packet_size = NoiseRange::parse(get_one_of_n(d, "", &["ifps", "wpayloadsize"]));
    let mut fake_packet_mode = d.get("ifpm").cloned().unwrap_or_default();
    if let Some(wnoise) = d.get("wnoise") {
        match wnoise.as_str() {
            "quic" => fake_packet_mode = NOISE_MODE_QUIC.to_string(),
            "random" => fake_packet_mode = NOISE_MODE_RAW.to_string(),
            other => {
                if noise_preset_by_name(other).is_some() {
                    fake_packet_mode = other.to_string();
                }
            }
        }
    }
    if fake_packet_count.to == 0
        && fake_packet_delay.to == 0
        && fake_packet_size.to == 0
        && fake_packet_mode.is_empty()
    {
        if add_default {
            return default_wireguard_noise_options();
        }
        return FakePacketOptions::default();
    }
    FakePacketOptions {
        enabled: true,
        count: fake_packet_count,
        size: fake_packet_size,
        delay: fake_packet_delay,
        mode: fake_packet_mode,
        ..Default::default()
    }
}

pub fn default_wireguard_noise_options() -> FakePacketOptions {
    FakePacketOptions {
        enabled: true,
        count: NoiseRange::parse("2-10"),
        size: NoiseRange::parse("30-50"),
        delay: NoiseRange::parse("30-50"),
        ..Default::default()
    }
}

#[derive(Debug, Clone, Default)]
pub struct AwgOptions {
    pub jc: i32,
    pub jmin: i32,
    pub jmax: i32,
    pub s1: i32,
    pub s2: i32,
    pub s3: i32,
    pub s4: i32,
    pub h1: String,
    pub h2: String,
    pub h3: String,
    pub h4: String,
    pub i1: String,
    pub i2: String,
    pub i3: String,
    pub i4: String,
    pub i5: String,
    pub header_protection_key: String,
    pub content_padding_addition: String,
    pub rekey_after_time: String,
    pub rekey_timeout: String,
    pub reject_after_time: String,
    pub keepalive_timeout: String,
    pub max_handshake_attempts: String,
    pub random_trailers: bool,
    pub disable_cookies: bool,
    pub ip: String,
    pub id: String,
    pub ib: String,
}

impl AwgOptions {
    pub fn is_available(&self) -> bool {
        self.jc != 0
            || self.jmin != 0
            || self.jmax != 0
            || self.s1 != 0
            || self.s2 != 0
            || self.s3 != 0
            || self.s4 != 0
            || !self.h1.is_empty()
            || !self.h2.is_empty()
            || !self.h3.is_empty()
            || !self.h4.is_empty()
            || !self.i1.is_empty()
            || !self.i2.is_empty()
            || !self.i3.is_empty()
            || !self.i4.is_empty()
            || !self.i5.is_empty()
            || !self.header_protection_key.is_empty()
            || !self.content_padding_addition.is_empty()
            || !self.rekey_after_time.is_empty()
            || !self.rekey_timeout.is_empty()
            || !self.reject_after_time.is_empty()
            || !self.keepalive_timeout.is_empty()
            || !self.max_handshake_attempts.is_empty()
            || self.random_trailers
            || self.disable_cookies
            || !self.ip.is_empty()
            || !self.id.is_empty()
            || !self.ib.is_empty()
    }

    pub fn reserved_message_types_ok(&self) -> bool {
        if self.s1 != 0 || self.s2 != 0 || self.s3 != 0 || self.s4 != 0 {
            return false;
        }
        if !self.header_protection_key.is_empty() {
            return false;
        }
        for h in [&self.h1, &self.h2, &self.h3, &self.h4] {
            if !h.is_empty() {
                let Ok(v) = h.parse::<u32>() else {
                    return false;
                };
                if v == 0 || v > 255 {
                    return false;
                }
            }
        }
        true
    }

    pub fn to_json(&self) -> Value {
        let mut m = Map::new();
        for (k, v) in [
            ("jc", self.jc),
            ("jmin", self.jmin),
            ("jmax", self.jmax),
            ("s1", self.s1),
            ("s2", self.s2),
            ("s3", self.s3),
            ("s4", self.s4),
        ] {
            if v != 0 {
                m.insert(k.to_string(), json!(v));
            }
        }
        for (k, v) in [
            ("h1", &self.h1),
            ("h2", &self.h2),
            ("h3", &self.h3),
            ("h4", &self.h4),
            ("i1", &self.i1),
            ("i2", &self.i2),
            ("i3", &self.i3),
            ("i4", &self.i4),
            ("i5", &self.i5),
            ("header_protection_key", &self.header_protection_key),
            ("content_padding_addition", &self.content_padding_addition),
            ("rekey_after_time", &self.rekey_after_time),
            ("rekey_timeout", &self.rekey_timeout),
            ("reject_after_time", &self.reject_after_time),
            ("keepalive_timeout", &self.keepalive_timeout),
            ("max_handshake_attempts", &self.max_handshake_attempts),
            ("ip", &self.ip),
            ("id", &self.id),
            ("ib", &self.ib),
        ] {
            if !v.is_empty() {
                m.insert(k.to_string(), Value::String(v.clone()));
            }
        }
        if self.random_trailers {
            m.insert("random_trailers".to_string(), Value::Bool(true));
        }
        if self.disable_cookies {
            m.insert("disable_cookies".to_string(), Value::Bool(true));
        }
        Value::Object(m)
    }

    pub fn from_json_map(m: &Map<String, Value>) -> Result<Self, String> {
        let mut o = Self::default();
        let get_i = |k: &str| -> Result<i32, String> {
            match m.get(k) {
                None | Some(Value::Null) => Ok(0),
                Some(Value::Number(n)) => n
                    .as_i64()
                    .map(|v| v as i32)
                    .ok_or_else(|| format!("invalid int {k}")),
                _ => Err(format!("invalid int {k}")),
            }
        };
        let get_s = |k: &str| -> Result<String, String> {
            match m.get(k) {
                None | Some(Value::Null) => Ok(String::new()),
                Some(Value::String(s)) => Ok(s.clone()),
                _ => Err(format!("invalid string {k}")),
            }
        };
        let get_range = |k: &str| -> Result<String, String> {
            match m.get(k) {
                None | Some(Value::Null) => Ok(String::new()),
                Some(Value::String(s)) => Ok(s.clone()),
                Some(Value::Number(n)) => n
                    .as_u64()
                    .map(|v| v.to_string())
                    .ok_or_else(|| format!("invalid awg range {k}")),
                _ => Err(format!("invalid awg range {k}")),
            }
        };
        let get_b = |k: &str| -> bool { m.get(k).and_then(Value::as_bool).unwrap_or(false) };

        o.jc = get_i("jc")?;
        o.jmin = get_i("jmin")?;
        o.jmax = get_i("jmax")?;
        o.s1 = get_i("s1")?;
        o.s2 = get_i("s2")?;
        o.s3 = get_i("s3")?;
        o.s4 = get_i("s4")?;
        o.h1 = get_s("h1")?;
        o.h2 = get_s("h2")?;
        o.h3 = get_s("h3")?;
        o.h4 = get_s("h4")?;
        o.i1 = get_s("i1")?;
        o.i2 = get_s("i2")?;
        o.i3 = get_s("i3")?;
        o.i4 = get_s("i4")?;
        o.i5 = get_s("i5")?;
        o.header_protection_key = get_s("header_protection_key")?;
        o.content_padding_addition = get_range("content_padding_addition")?;
        o.rekey_after_time = get_range("rekey_after_time")?;
        o.rekey_timeout = get_range("rekey_timeout")?;
        o.reject_after_time = get_range("reject_after_time")?;
        o.keepalive_timeout = get_range("keepalive_timeout")?;
        o.max_handshake_attempts = get_range("max_handshake_attempts")?;
        o.random_trailers = get_b("random_trailers");
        o.disable_cookies = get_b("disable_cookies");
        o.ip = get_s("ip")?;
        o.id = get_s("id")?;
        o.ib = get_s("ib")?;
        Ok(o)
    }
}

pub fn awg_as_wireguard_noise(awg: &AwgOptions) -> Option<FakePacketOptions> {
    if awg.s1 != 0
        || awg.s2 != 0
        || awg.s3 != 0
        || awg.s4 != 0
        || !awg.header_protection_key.is_empty()
        || !awg.content_padding_addition.is_empty()
        || !awg.rekey_after_time.is_empty()
        || !awg.rekey_timeout.is_empty()
        || !awg.reject_after_time.is_empty()
        || !awg.keepalive_timeout.is_empty()
        || !awg.max_handshake_attempts.is_empty()
        || awg.random_trailers
        || awg.disable_cookies
    {
        return None;
    }
    for (i, h) in [&awg.h1, &awg.h2, &awg.h3, &awg.h4].iter().enumerate() {
        if !h.is_empty() && h.as_str() != (i + 1).to_string() {
            return None;
        }
    }
    let mut packets = [
        awg.i1.clone(),
        awg.i2.clone(),
        awg.i3.clone(),
        awg.i4.clone(),
        awg.i5.clone(),
    ];
    let mut mode = NOISE_MODE_RAW.to_string();
    if !awg.ip.is_empty() || !awg.id.is_empty() {
        if !awg.i1.is_empty() {
            return None;
        }
        if awg.ip.eq_ignore_ascii_case("quic") {
            if awg.id.is_empty() {
                return None;
            }
            packets[0] = format!("<qi {}>", awg.id);
        } else if noise_preset_by_name(&awg.ip).is_some() {
            mode = awg.ip.clone();
        } else {
            return None;
        }
    }
    let mut fake = FakePacketOptions {
        mode: mode.clone(),
        ..Default::default()
    };
    for p in packets {
        if p.is_empty() {
            continue;
        }
        if !validate_expand_packet(&p) {
            return None;
        }
        fake.packets.push(p);
    }
    if awg.jc > 0 && awg.jmax > 0 {
        fake.count = NoiseRange {
            from: awg.jc,
            to: awg.jc,
        };
        fake.size = NoiseRange {
            from: awg.jmin,
            to: awg.jmax,
        };
    }
    fake.enabled = !fake.packets.is_empty() || fake.count.to > 0 || mode != NOISE_MODE_RAW;
    Some(fake)
}

pub fn link_key(s: &str) -> String {
    s.trim().replace(' ', "+")
}

pub fn awg_header_protection_key(s: &str) -> String {
    let s = link_key(s);
    if s.len() == 64 && hex_decode(&s).is_ok() {
        return s;
    }
    if let Ok(key) = base64::engine::general_purpose::STANDARD.decode(&s) {
        if key.len() == 32 {
            return hex_encode(&key);
        }
    }
    s
}

pub fn awg_bool(value: &str) -> bool {
    if let Ok(n) = value.parse::<u32>() {
        return n != 0;
    }
    to_bool(value, false)
}

pub fn set_awg3_option(awg: &mut AwgOptions, key: &str, value: &str) -> bool {
    let val = value.trim();
    match key {
        "headerprotectionkey" => awg.header_protection_key = awg_header_protection_key(val),
        "contentpaddingaddition" => awg.content_padding_addition = val.to_string(),
        "rekeyaftertime" => awg.rekey_after_time = val.to_string(),
        "rekeytimeout" => awg.rekey_timeout = val.to_string(),
        "rejectaftertime" => awg.reject_after_time = val.to_string(),
        "keepalivetimeout" => awg.keepalive_timeout = val.to_string(),
        "maxhandshakeattempts" => awg.max_handshake_attempts = val.to_string(),
        "randomtrailers" => awg.random_trailers = awg_bool(val),
        "disablecookies" => awg.disable_cookies = awg_bool(val),
        _ => return false,
    }
    true
}

struct WgPeerData {
    address: String,
    port: u16,
    public_key: String,
    pre_shared_key: String,
    allowed_ips: Vec<String>,
    persistent_keepalive_interval: u16,
    reserved: Vec<u8>,
}

fn build_amnezia_wireguard_endpoint(
    tag: &str,
    private_key: &str,
    addresses: &[String],
    mtu: u32,
    workers: i64,
    peers: &[WgPeerData],
    mut noise: FakePacketOptions,
    awg: &AwgOptions,
) -> Value {
    let has_reserved = peers.iter().any(|p| !p.reserved.is_empty());
    let emit_wireguard = !awg.is_available() || {
        if has_reserved {
            if let Some(converted_noise) = awg_as_wireguard_noise(awg) {
                noise = converted_noise;
                true
            } else {
                false
            }
        } else {
            false
        }
    };

    if emit_wireguard {
        let mut obj = Map::new();
        obj.insert("type".to_string(), Value::String("wireguard".to_string()));
        obj.insert("tag".to_string(), Value::String(tag.to_string()));
        if mtu != 0 {
            obj.insert("mtu".to_string(), json!(mtu));
        }
        if let Some(v) = listable_json(addresses.to_vec()) {
            obj.insert("address".to_string(), v);
        } else {
            obj.insert("address".to_string(), Value::Null);
        }
        obj.insert("private_key".to_string(), Value::String(private_key.to_string()));
        if !peers.is_empty() {
            let parr: Vec<Value> = peers
                .iter()
                .map(|p| {
                    let mut pm = Map::new();
                    if !p.address.is_empty() {
                        pm.insert("address".to_string(), Value::String(p.address.clone()));
                    }
                    if p.port != 0 {
                        pm.insert("port".to_string(), json!(p.port));
                    }
                    if !p.public_key.is_empty() {
                        pm.insert("public_key".to_string(), Value::String(p.public_key.clone()));
                    }
                    if !p.pre_shared_key.is_empty() {
                        pm.insert(
                            "pre_shared_key".to_string(),
                            Value::String(p.pre_shared_key.clone()),
                        );
                    }
                    if let Some(aips) = legacy_listable_json(p.allowed_ips.clone()) {
                        pm.insert("allowed_ips".to_string(), aips);
                    }
                    if p.persistent_keepalive_interval != 0 {
                        pm.insert(
                            "persistent_keepalive_interval".to_string(),
                            json!(p.persistent_keepalive_interval),
                        );
                    }
                    if !p.reserved.is_empty() {
                        pm.insert(
                            "reserved".to_string(),
                            Value::String(
                                base64::engine::general_purpose::STANDARD.encode(&p.reserved),
                            ),
                        );
                    }
                    Value::Object(pm)
                })
                .collect();
            obj.insert("peers".to_string(), Value::Array(parr));
        }
        if workers != 0 {
            obj.insert("workers".to_string(), json!(workers));
        }
        obj.insert("noise".to_string(), noise.to_noise_json_always());
        return Value::Object(obj);
    }

    // AWG endpoint
    let mut obj = Map::new();
    obj.insert("type".to_string(), Value::String("awg".to_string()));
    obj.insert("tag".to_string(), Value::String(tag.to_string()));
    obj.insert("useIntegratedTun".to_string(), Value::Bool(false));
    obj.insert("private_key".to_string(), Value::String(private_key.to_string()));
    if let Some(v) = listable_json(addresses.to_vec()) {
        obj.insert("address".to_string(), v);
    } else {
        obj.insert("address".to_string(), Value::Null);
    }
    if mtu != 0 {
        obj.insert("mtu".to_string(), json!(mtu));
    }
    let awg_json = awg.to_json();
    if !awg_json.as_object().map(|m| m.is_empty()).unwrap_or(true) {
        obj.insert("awg".to_string(), awg_json);
    }
    let reserved_ok = awg.reserved_message_types_ok() && peers.len() == 1;
    if !peers.is_empty() {
        let parr: Vec<Value> = peers
            .iter()
            .map(|p| {
                let mut pm = Map::new();
                if !p.address.is_empty() {
                    pm.insert("address".to_string(), Value::String(p.address.clone()));
                }
                if p.port != 0 {
                    pm.insert("port".to_string(), json!(p.port));
                }
                if !p.public_key.is_empty() {
                    pm.insert("public_key".to_string(), Value::String(p.public_key.clone()));
                }
                if !p.pre_shared_key.is_empty() {
                    pm.insert(
                        "preshared_key".to_string(),
                        Value::String(p.pre_shared_key.clone()),
                    );
                }
                if let Some(aips) = listable_json(p.allowed_ips.clone()) {
                    pm.insert("allowed_ips".to_string(), aips);
                }
                if p.persistent_keepalive_interval != 0 {
                    pm.insert(
                        "persistent_keepalive_interval".to_string(),
                        json!(p.persistent_keepalive_interval),
                    );
                }
                if reserved_ok && !p.reserved.is_empty() {
                    pm.insert(
                        "reserved".to_string(),
                        Value::Array(p.reserved.iter().map(|&b| json!(b)).collect()),
                    );
                }
                Value::Object(pm)
            })
            .collect();
        obj.insert("peers".to_string(), Value::Array(parr));
    }
    Value::Object(obj)
}

/// Exact port of `awg.go:AWGSingboxTxt`.
pub fn awg_singbox_txt(content: &str) -> Result<Value, String> {
    let mut private_key = String::new();
    let mut mtu: u32 = 0;
    let mut addresses: Vec<String> = Vec::new();
    let mut awg = AwgOptions::default();
    let mut peer = WgPeerData {
        address: String::new(),
        port: 0,
        public_key: String::new(),
        pre_shared_key: String::new(),
        allowed_ips: Vec::new(),
        persistent_keepalive_interval: 0,
        reserved: Vec::new(),
    };
    let mut section = String::new();
    let mut name = String::new();

    for raw in content.split('\n') {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].to_ascii_lowercase();
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = v.trim();
        match section.as_str() {
            "interface" => match key {
                "Name" => name = val.to_string(),
                "PrivateKey" => private_key = val.to_string(),
                "MTU" => mtu = val.parse::<i64>().unwrap_or(0) as u32,
                "Address" => {
                    for add in val.split(',') {
                        let pfx = parse_cidr_prefix(add)
                            .map_err(|e| format!("invalid Address: {e}"))?;
                        addresses.push(pfx);
                    }
                }
                "Jc" => awg.jc = val.parse::<i32>().unwrap_or(0),
                "Jmin" => awg.jmin = val.parse::<i32>().unwrap_or(0),
                "Jmax" => awg.jmax = val.parse::<i32>().unwrap_or(0),
                "S1" => awg.s1 = val.parse::<i32>().unwrap_or(0),
                "S2" => awg.s2 = val.parse::<i32>().unwrap_or(0),
                "S3" => awg.s3 = val.parse::<i32>().unwrap_or(0),
                "S4" => awg.s4 = val.parse::<i32>().unwrap_or(0),
                "H1" => awg.h1 = val.to_string(),
                "H2" => awg.h2 = val.to_string(),
                "H3" => awg.h3 = val.to_string(),
                "H4" => awg.h4 = val.to_string(),
                "I1" => awg.i1 = val.to_string(),
                "I2" => awg.i2 = val.to_string(),
                "I3" => awg.i3 = val.to_string(),
                "I4" => awg.i4 = val.to_string(),
                "I5" => awg.i5 = val.to_string(),
                _ => {
                    set_awg3_option(&mut awg, &normalize_str(key), val);
                }
            },
            "peer" => match key {
                "PublicKey" => peer.public_key = val.to_string(),
                "PresharedKey" => peer.pre_shared_key = val.to_string(),
                "AllowedIPs" => {
                    for ip in val.split(',') {
                        let pfx = parse_cidr_prefix(ip)
                            .map_err(|e| format!("invalid AllowedIPs: {e}"))?;
                        peer.allowed_ips.push(pfx);
                    }
                }
                "Endpoint" => {
                    let (host, port_s) = split_host_port(val)
                        .map_err(|e| format!("invalid Endpoint: {e}"))?;
                    let port: i64 = port_s
                        .parse()
                        .map_err(|e| format!("invalid Endpoint port: {e}"))?;
                    peer.address = host;
                    peer.port = port as u16;
                }
                "PersistentKeepalive" => {
                    peer.persistent_keepalive_interval = val.parse::<i64>().unwrap_or(0) as u16;
                }
                "Reserved" => {
                    for part in val.split(',') {
                        if let Ok(num) = part.trim().parse::<u8>() {
                            peer.reserved.push(num);
                        }
                    }
                }
                _ => {}
            },
            _ => {}
        }
    }

    if private_key.is_empty() {
        return Err("missing PrivateKey".to_string());
    }
    if peer.address.is_empty() || peer.port == 0 {
        return Err("missing peer Endpoint".to_string());
    }
    if peer.allowed_ips.is_empty() {
        peer.allowed_ips = vec!["0.0.0.0/0".to_string(), "::/0".to_string()];
    }
    let noise = if !awg.is_available() {
        if name.is_empty() {
            name = "wireguard".to_string();
        }
        default_wireguard_noise_options()
    } else {
        if name.is_empty() {
            name = "awg".to_string();
        }
        FakePacketOptions::default()
    };
    Ok(build_amnezia_wireguard_endpoint(
        &name,
        &private_key,
        &addresses,
        mtu,
        0,
        &[peer],
        noise,
        &awg,
    ))
}

/// Exact port of `awg.go:AWGSingbox`.
pub fn awg_singbox(raw_input: &str) -> Result<Value, String> {
    let mut raw = raw_input.to_string();
    let mut content = raw_input.to_string();
    if let Some((scheme, rest)) = raw_input.split_once("://") {
        let (d, _) = decode_base64_if_needed(rest);
        raw = format!("{scheme}://{d}");
        content = d;
    }
    let parsed = parse_url(&raw, 0);
    let mut u = match parsed {
        Ok(u) if !u.params.is_empty() => u,
        other => {
            if let Ok(end) = awg_singbox_txt(&content) {
                return Ok(end);
            }
            return match other {
                Ok(_) => Err("missing parameters".to_string()),
                Err(e) => Err(e),
            };
        }
    };

    if let Some(param) = u.params.get("obfsparam").cloned() {
        let val: Value =
            serde_json::from_str(&param).map_err(|e| format!("invalid obfsParam: {e}"))?;
        let Some(map) = val.as_object() else {
            return Err("invalid obfsParam: expected object".to_string());
        };
        for (k, v) in map {
            let nk = normalize_str(k);
            if !u.params.contains_key(&nk) {
                let s = match v {
                    Value::String(st) => st.clone(),
                    other => other.to_string(),
                };
                u.params.insert(nk, s);
            }
        }
    }

    let get_int = |params: &BTreeMap<String, String>, key: &str| -> i32 {
        params
            .get(key)
            .and_then(|v| v.parse::<i32>().ok())
            .unwrap_or(0)
    };

    let parse_prefixes = |raw_s: &str| -> Result<Vec<String>, String> {
        let mut out = Vec::new();
        for s in raw_s.split(',') {
            if !s.is_empty() {
                out.push(parse_cidr_or_bare_ip(s)?);
            }
        }
        Ok(out)
    };

    let addresses = parse_prefixes(get_one_of_n(&u.params, "", &["ip", "address", "localaddress"]))?;
    let mut allowed_ips = parse_prefixes(get_one_of_n(&u.params, "", &["allowedips"]))?;
    if allowed_ips.is_empty() {
        allowed_ips = vec!["0.0.0.0/0".to_string(), "::/0".to_string()];
    }

    let mut pk = link_key(get_one_of_n(&u.params, "", &["privatekey", "pk"]));
    if pk.is_empty() {
        pk = u.username.clone();
    }
    if pk.is_empty() {
        return Err("missing private_key".to_string());
    }
    let pub_key = link_key(get_one_of_n(
        &u.params,
        "",
        &["peerpublickey", "publickey", "pub", "peerpub", "peerpk"],
    ));
    if pub_key.is_empty() {
        return Err("missing peer_public_key".to_string());
    }
    let psk = link_key(get_one_of_n(&u.params, "", &["presharedkey", "psk"]));
    let keepalive = to_int(get_one_of_n(
        &u.params,
        "",
        &["keepalive", "persistentkeepaliveinterval", "persistentkeepalive"],
    )) as u16;

    let mut awg = AwgOptions {
        jc: get_int(&u.params, "jc"),
        jmin: get_int(&u.params, "jmin"),
        jmax: get_int(&u.params, "jmax"),
        s1: get_int(&u.params, "s1"),
        s2: get_int(&u.params, "s2"),
        s3: get_int(&u.params, "s3"),
        s4: get_int(&u.params, "s4"),
        h1: get_one_of_n(&u.params, "", &["h1"]).to_string(),
        h2: get_one_of_n(&u.params, "", &["h2"]).to_string(),
        h3: get_one_of_n(&u.params, "", &["h3"]).to_string(),
        h4: get_one_of_n(&u.params, "", &["h4"]).to_string(),
        i1: get_one_of_n(&u.params, "", &["i1"]).to_string(),
        i2: get_one_of_n(&u.params, "", &["i2"]).to_string(),
        i3: get_one_of_n(&u.params, "", &["i3"]).to_string(),
        i4: get_one_of_n(&u.params, "", &["i4"]).to_string(),
        i5: get_one_of_n(&u.params, "", &["i5"]).to_string(),
        ..Default::default()
    };
    for (k, v) in &u.params {
        set_awg3_option(&mut awg, k, v);
    }

    let is_awg = awg.is_available();
    let awg_mtu = u
        .params
        .get("mtu")
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0);
    let wg_mtu = to_int(get_one_of_n(&u.params, "1280", &["mtu"])) as u32;
    let mtu = if is_awg { awg_mtu } else { wg_mtu };

    let mut reserved = Vec::new();
    if let Some(res_str) = u.params.get("reserved") {
        for part in res_str.split(',') {
            let num: u8 = part
                .parse()
                .map_err(|e| format!("invalid reserved byte {part:?}: {e}"))?;
            reserved.push(num);
        }
    }
    let workers = u
        .params
        .get("workers")
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(0);

    let peer = WgPeerData {
        address: u.hostname,
        port: u.port,
        public_key: pub_key,
        pre_shared_key: psk,
        allowed_ips,
        persistent_keepalive_interval: keepalive,
        reserved,
    };

    let tag = if !u.name.is_empty() {
        u.name
    } else if is_awg {
        "AWG".to_string()
    } else {
        "WG".to_string()
    };

    let noise = get_wireguard_noise(&u.params, false);
    Ok(build_amnezia_wireguard_endpoint(
        &tag,
        &pk,
        &addresses,
        mtu,
        workers,
        &[peer],
        noise,
        &awg,
    ))
}

const LEGACY_WG_FIELDS: &[&str] = &[
    "type",
    "tag",
    "server",
    "server_port",
    "local_address",
    "private_key",
    "peer_public_key",
    "pre_shared_key",
    "reserved",
    "peers",
    "system_interface",
    "interface_name",
    "gso",
    "mtu",
    "workers",
    "network",
];

/// Exact port of `legacy_wireguard.go:LegacyWireGuardOutboundToEndpoint`.
pub fn legacy_wireguard_outbound_to_endpoint(outbound: &Map<String, Value>) -> Option<Value> {
    if outbound.get("type").and_then(Value::as_str) != Some("wireguard") {
        return None;
    }
    if !outbound.contains_key("local_address") && !outbound.contains_key("peer_public_key") {
        return None;
    }
    let mut ep = Map::new();
    ep.insert("type".to_string(), Value::String("wireguard".to_string()));
    for (k, v) in outbound {
        if !LEGACY_WG_FIELDS.contains(&k.as_str()) {
            ep.insert(k.clone(), v.clone());
        }
    }
    for (from, to) in [
        ("tag", "tag"),
        ("private_key", "private_key"),
        ("mtu", "mtu"),
        ("workers", "workers"),
        ("system_interface", "system"),
        ("interface_name", "name"),
    ] {
        if let Some(v) = outbound.get(from) {
            ep.insert(to.to_string(), v.clone());
        }
    }
    match outbound.get("local_address") {
        Some(Value::String(s)) => {
            ep.insert("address".to_string(), Value::String(s.clone()));
        }
        Some(Value::Array(arr)) => {
            if let Some(v) = listable_json(arr.clone()) {
                ep.insert("address".to_string(), v);
            }
        }
        _ => {}
    }
    let convert_peer = |from: &Map<String, Value>, pub_key_field: &str| -> Value {
        let mut p = Map::new();
        for (src, dst) in [
            ("server", "address"),
            ("server_port", "port"),
            (pub_key_field, "public_key"),
            ("pre_shared_key", "pre_shared_key"),
            ("reserved", "reserved"),
        ] {
            if let Some(v) = from.get(src).filter(|v| !v.is_null()) {
                p.insert(dst.to_string(), v.clone());
            }
        }
        if let Some(allowed) = from.get("allowed_ips") {
            p.insert("allowed_ips".to_string(), allowed.clone());
        } else {
            p.insert("allowed_ips".to_string(), json!(["0.0.0.0/0", "::/0"]));
        }
        Value::Object(p)
    };
    let mut peers = Vec::new();
    if let Some(arr) = outbound
        .get("peers")
        .and_then(Value::as_array)
        .filter(|a| !a.is_empty())
    {
        for item in arr {
            if let Some(lp) = item.as_object() {
                peers.push(convert_peer(lp, "public_key"));
            }
        }
    } else {
        peers.push(convert_peer(outbound, "peer_public_key"));
    }
    ep.insert("peers".to_string(), Value::Array(peers));
    if !ep.contains_key("noise") {
        ep.insert(
            "noise".to_string(),
            FakePacketOptions::default().to_noise_json_always(),
        );
    }
    Some(Value::Object(ep))
}

/// Exact port of `legacy_wireguard.go:MoveLegacyWireGuardOutbounds`.
pub fn move_legacy_wireguard_outbounds(
    outbounds: Vec<Value>,
    mut endpoints: Vec<Value>,
) -> (Vec<Value>, Vec<Value>) {
    let mut kept = Vec::with_capacity(outbounds.len());
    for item in outbounds {
        if let Some(obj) = item.as_object() {
            if let Some(ep) = legacy_wireguard_outbound_to_endpoint(obj) {
                endpoints.push(ep);
                continue;
            }
        }
        kept.push(item);
    }
    (kept, endpoints)
}

const AWG_FIELDS: &[&str] = &[
    "jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "i1", "i2", "i3", "i4",
    "i5", "ip", "id", "ib",
];
const WG_ONLY_FIELDS: &[&str] = &["system", "name", "workers", "udp_timeout", "noise"];

fn awg_value_normalize(key: &str, value: Value) -> Value {
    match key {
        "h1" | "h2" | "h3" | "h4" => match &value {
            Value::Number(n) => {
                if let Some(i) = n.as_i64() {
                    Value::String(i.to_string())
                } else if let Some(f) = n.as_f64() {
                    Value::String((f as i64).to_string())
                } else {
                    value
                }
            }
            _ => value,
        },
        "jc" | "jmin" | "jmax" | "s1" | "s2" | "s3" | "s4" => match &value {
            Value::String(s) => {
                if let Ok(n) = s.parse::<i64>() {
                    json!(n)
                } else {
                    value
                }
            }
            _ => value,
        },
        _ => value,
    }
}

/// Exact port of `amnezia_wireguard.go:MoveAmneziaWireGuardFields`.
pub fn move_amnezia_wireguard_fields(mut endpoints: Vec<Value>) -> Vec<Value> {
    for item in &mut endpoints {
        let Some(ep) = item.as_object_mut() else {
            continue;
        };
        if ep.get("type").and_then(Value::as_str) != Some("wireguard") {
            continue;
        }
        let mut reserved = false;
        if let Some(peers) = ep.get_mut("peers").and_then(Value::as_array_mut) {
            for p_item in peers {
                if let Some(peer) = p_item.as_object_mut() {
                    if !peer.contains_key("allowed_ips") {
                        peer.insert("allowed_ips".to_string(), json!(["0.0.0.0/0", "::/0"]));
                    }
                    match peer.get("reserved") {
                        Some(Value::Array(a)) if !a.is_empty() => reserved = true,
                        Some(Value::String(s)) if !s.is_empty() => reserved = true,
                        _ => {}
                    }
                }
            }
        }
        let mut values = Map::new();
        for &key in AWG_FIELDS {
            if let Some(v) = ep.remove(key) {
                values.insert(key.to_string(), awg_value_normalize(key, v));
            }
        }
        if values.is_empty() {
            continue;
        }
        let Ok(awg) = AwgOptions::from_json_map(&values) else {
            continue;
        };
        if reserved {
            if let Some(noise) = awg_as_wireguard_noise(&awg) {
                if let Some(nv) = noise.to_noise_json() {
                    ep.insert("noise".to_string(), nv);
                }
                continue;
            }
        }
        ep.insert("type".to_string(), Value::String("awg".to_string()));
        if !ep.contains_key("useIntegratedTun") {
            ep.insert("useIntegratedTun".to_string(), Value::Bool(false));
        }
        if let Some(Value::Array(addrs)) = ep.get("address").cloned() {
            if let Some(v) = listable_json(addrs) {
                ep.insert("address".to_string(), v);
            }
        }
        ep.insert("awg".to_string(), Value::Object(values));
        for &k in WG_ONLY_FIELDS {
            ep.remove(k);
        }
        let reserved_ok = awg.reserved_message_types_ok();
        if let Some(peers) = ep.get_mut("peers").and_then(Value::as_array_mut) {
            let multi_peer = peers.len() > 1;
            for p_item in peers {
                if let Some(peer) = p_item.as_object_mut() {
                    if !reserved_ok || multi_peer {
                        peer.remove("reserved");
                    }
                    peer.remove("name");
                    if let Some(psk) = peer.remove("pre_shared_key") {
                        peer.insert("preshared_key".to_string(), psk);
                    }
                    if let Some(Value::Array(aips)) = peer.get("allowed_ips").cloned() {
                        if let Some(v) = listable_json(aips) {
                            peer.insert("allowed_ips".to_string(), v);
                        }
                    }
                }
            }
        }
    }
    endpoints
}
