//! Core Web + WebSocket/SSE + single-port `h2c` gRPC debug/control gateway.
//!
//! 100% behavioral and protocol port of `hiddify-core/cmd/grpcweb/{server,bus,rpc_catalog}.go`
//! and `cmd/cmd_grpcweb.go`, without requiring `-tags with_dev_tools` or `coder/websocket`.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use percent_encoding::{percent_decode_str, utf8_percent_encode, AsciiSet, CONTROLS};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::fetch_url::{
    decode_hpack_headers_stateful, encode_hpack_literal, fetch_url, FetchUrlError, FetchUrlRequest,
};

const INDEX_HTML: &str = include_str!("grpcweb_index.html");

const H2_CLIENT_PREFACE: &[u8; 24] = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
const H2_DATA: u8 = 0x0;
const H2_HEADERS: u8 = 0x1;
const H2_RST_STREAM: u8 = 0x3;
const H2_SETTINGS: u8 = 0x4;
const H2_PING: u8 = 0x6;
const H2_GOAWAY: u8 = 0x7;
const H2_WINDOW_UPDATE: u8 = 0x8;
const H2_CONTINUATION: u8 = 0x9;

const FLAG_END_STREAM: u8 = 0x1;
const FLAG_ACK: u8 = 0x1;
const FLAG_END_HEADERS: u8 = 0x4;
const FLAG_PADDED: u8 = 0x8;
const FLAG_PRIORITY: u8 = 0x20;

const WS_GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const GRPC_PERCENT_SET: &AsciiSet = &CONTROLS.add(b'%');
const RPC_MINUTE_SLOTS: usize = 60;

// ============================================================================
// Options & UI Settings (`server.go:52-73`)
// ============================================================================

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GrpcWebOptions {
    #[serde(default)]
    pub workdir: String,
    #[serde(default)]
    pub listen: String,
    #[serde(default, alias = "grpc")]
    pub grpc_addr: String,
    #[serde(default)]
    pub connect_only: bool,
    #[serde(default)]
    pub config_path: String,
    #[serde(default)]
    pub mixed_port: u16,
    #[serde(default)]
    pub core_bin: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct UiSettings {
    #[serde(default)]
    pub mixed_port: u16,
    #[serde(default)]
    pub service_mode: String,
    #[serde(default)]
    pub chain: String,
    #[serde(default)]
    pub enable_tun: bool,
    #[serde(default)]
    pub set_system_proxy: bool,
    #[serde(default)]
    pub router_mode: bool,
}

impl Default for UiSettings {
    fn default() -> Self {
        Self {
            mixed_port: 12334,
            service_mode: "proxy".to_string(),
            chain: "off".to_string(),
            enable_tun: false,
            set_system_proxy: false,
            router_mode: false,
        }
    }
}

pub fn normalize_service_mode(st: &mut UiSettings) {
    match st.service_mode.as_str() {
        "vpn" => {
            st.enable_tun = true;
            st.set_system_proxy = false;
            st.router_mode = false;
        }
        "router" => {
            st.enable_tun = true;
            st.set_system_proxy = false;
            st.router_mode = true;
        }
        "system-proxy" => {
            st.enable_tun = false;
            st.set_system_proxy = true;
            st.router_mode = false;
        }
        _ => {
            st.service_mode = "proxy".to_string();
            st.enable_tun = false;
            st.set_system_proxy = false;
            st.router_mode = false;
        }
    }
}

pub fn build_settings_json(st_in: &UiSettings, clash_port_in: u16) -> String {
    let mut st = st_in.clone();
    normalize_service_mode(&mut st);
    let clash_port = if clash_port_in == 0 { 16756 } else { clash_port_in };

    let mut m = serde_json::Map::new();
    m.insert("mixed-port".into(), json!(st.mixed_port));
    m.insert("tproxy-port".into(), json!(0));
    m.insert("redirect-port".into(), json!(0));
    m.insert("direct-port".into(), json!(0));
    m.insert("enable-clash-api".into(), json!(true));
    m.insert("clash-api-port".into(), json!(clash_port));
    m.insert("log-level".into(), json!("warn"));
    m.insert("enable-tun".into(), json!(st.enable_tun));
    m.insert("set-system-proxy".into(), json!(st.set_system_proxy));
    m.insert("router-mode".into(), json!(st.router_mode));
    m.insert("enable-tun-service".into(), json!(false));
    m.insert("chain-status".into(), json!("off"));

    match st.chain.as_str() {
        "extra_security_warp_auto" => {
            m.insert("chain-status".into(), json!("extra_security"));
            m.insert("extra-security".into(), json!({"mode": "warp_auto"}));
        }
        "extra_security_warp" => {
            m.insert("chain-status".into(), json!("extra_security"));
            m.insert("extra-security".into(), json!({"mode": "warp"}));
        }
        "extra_security_warp_masque" => {
            m.insert("chain-status".into(), json!("extra_security"));
            m.insert("extra-security".into(), json!({"mode": "warp_masque"}));
        }
        "extra_security_warp_awg" => {
            m.insert("chain-status".into(), json!("extra_security"));
            m.insert("extra-security".into(), json!({"mode": "warp_awg"}));
        }
        "extra_security_psiphon" => {
            m.insert("chain-status".into(), json!("extra_security"));
            m.insert(
                "extra-security".into(),
                json!({"mode": "psiphon", "psiphon": {"region": "AUTO"}}),
            );
        }
        "unblocker_warp_auto" => {
            m.insert("chain-status".into(), json!("unblocker"));
            m.insert("unblocker".into(), json!({"mode": "warp_auto"}));
        }
        "unblocker_warp" => {
            m.insert("chain-status".into(), json!("unblocker"));
            m.insert("unblocker".into(), json!({"mode": "warp"}));
        }
        "unblocker_warp_masque" => {
            m.insert("chain-status".into(), json!("unblocker"));
            m.insert("unblocker".into(), json!({"mode": "warp_masque"}));
        }
        "unblocker_warp_awg" => {
            m.insert("chain-status".into(), json!("unblocker"));
            m.insert("unblocker".into(), json!({"mode": "warp_awg"}));
        }
        "unblocker_psiphon" => {
            m.insert("chain-status".into(), json!("unblocker"));
            m.insert(
                "unblocker".into(),
                json!({"mode": "psiphon", "psiphon": {"region": "AUTO"}}),
            );
        }
        _ => {
            m.insert("chain-status".into(), json!("off"));
        }
    }

    Value::Object(m).to_string()
}

pub fn grpcweb_user_agent() -> String {
    let goos = if cfg!(target_os = "macos") {
        "darwin"
    } else if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "linux") {
        "linux"
    } else {
        env::consts::OS
    };
    format!("HiddifyNext/5.0.0 ({goos}) like ClashMeta v2ray sing-box")
}

pub fn display_url(listen: &str) -> String {
    if let Some((host, port)) = split_host_port(listen) {
        let h = if host.is_empty() || host == "0.0.0.0" || host == "::" {
            "127.0.0.1"
        } else {
            host.as_str()
        };
        if h.contains(':') {
            format!("http://[{h}]:{port}")
        } else {
            format!("http://{h}:{port}")
        }
    } else {
        format!("http://{listen}")
    }
}

pub fn dial_target(listen: &str) -> String {
    if let Some((host, port)) = split_host_port(listen) {
        let h = if host.is_empty() || host == "0.0.0.0" || host == "::" {
            "127.0.0.1"
        } else {
            host.as_str()
        };
        if h.contains(':') {
            format!("[{h}]:{port}")
        } else {
            format!("{h}:{port}")
        }
    } else {
        listen.to_string()
    }
}

fn split_host_port(addr: &str) -> Option<(String, u16)> {
    let trimmed = addr.trim();
    if let Some(rest) = trimmed.strip_prefix('[') {
        let (host, port_part) = rest.split_once("]:")?;
        let port = port_part.parse::<u16>().ok()?;
        Some((host.to_string(), port))
    } else {
        let (host, port_part) = trimmed.rsplit_once(':')?;
        let port = port_part.parse::<u16>().ok()?;
        Some((host.to_string(), port))
    }
}

fn free_loopback_port(fallback: u16) -> u16 {
    TcpListener::bind("127.0.0.1:0")
        .ok()
        .and_then(|l| l.local_addr().ok().map(|a| a.port()))
        .unwrap_or(fallback)
}

// ============================================================================
// RPC Catalog & 60s Rolling Meter (`rpc_catalog.go`)
// ============================================================================

#[derive(Debug, Clone, Serialize)]
pub struct RpcMeta {
    pub name: &'static str,
    pub kind: &'static str,
    pub desc: &'static str,
    pub path: &'static str,
}

pub const CORE_RPC_CATALOG: &[RpcMeta] = &[
    RpcMeta { name: "Start", kind: "unary", desc: "Start the core", path: "/api/start" },
    RpcMeta { name: "StartService", kind: "unary", desc: "Start service (same as Start)", path: "/api/rpc" },
    RpcMeta { name: "Stop", kind: "unary", desc: "Stop the core", path: "/api/stop" },
    RpcMeta { name: "Restart", kind: "unary", desc: "Restart the core", path: "/api/restart" },
    RpcMeta { name: "HotReload", kind: "unary", desc: "Hot reload config", path: "/api/hotreload" },
    RpcMeta { name: "CoreInfoListener", kind: "server_stream", desc: "Core state stream", path: "/api/stream/core" },
    RpcMeta { name: "OutboundsInfo", kind: "server_stream", desc: "All outbound groups", path: "/api/stream/proxies" },
    RpcMeta { name: "MainOutboundsInfo", kind: "server_stream", desc: "Main outbound groups", path: "/api/stream/main" },
    RpcMeta { name: "GetSystemInfo", kind: "unary", desc: "One-shot system info", path: "/api/rpc" },
    RpcMeta { name: "GetSystemInfoStream", kind: "server_stream", desc: "Live system info", path: "/api/stream/system" },
    RpcMeta { name: "Setup", kind: "unary", desc: "Setup working dirs / mode", path: "/api/rpc" },
    RpcMeta { name: "Parse", kind: "unary", desc: "Parse share links / config", path: "/api/resolve" },
    RpcMeta { name: "ChangeHiddifySettings", kind: "unary", desc: "Apply Hiddify options", path: "/api/settings" },
    RpcMeta { name: "SelectOutbound", kind: "unary", desc: "Select proxy in a group", path: "/api/select" },
    RpcMeta { name: "UrlTest", kind: "unary", desc: "URL-test a tag", path: "/api/urltest" },
    RpcMeta { name: "UrlTestActive", kind: "unary", desc: "URL-test active outbound", path: "/api/urltest-active" },
    RpcMeta { name: "GenerateWarpConfig", kind: "unary", desc: "Generate WARP account/config", path: "/api/rpc" },
    RpcMeta { name: "GetSystemProxyStatus", kind: "unary", desc: "System proxy available/enabled", path: "/api/rpc" },
    RpcMeta { name: "SetSystemProxyEnabled", kind: "unary", desc: "Enable/disable system proxy", path: "/api/rpc" },
    RpcMeta { name: "LogListener", kind: "server_stream", desc: "Core log stream", path: "/api/stream/logs" },
    RpcMeta { name: "Close", kind: "unary", desc: "Close / tear down mode", path: "/api/rpc" },
    RpcMeta { name: "GetLANIP", kind: "unary", desc: "LAN IP address", path: "/api/rpc" },
    RpcMeta { name: "NeedAdminBgService", kind: "unary", desc: "Whether admin_bgservice is required", path: "/api/rpc" },
    RpcMeta { name: "EnsureAdminBgService", kind: "server_stream", desc: "Install/start admin_bgservice (Windows/Linux)", path: "/api/stream/ensure-admin" },
];

#[derive(Debug, Clone, Copy, Default)]
struct RpcSecBucket {
    packets: i64,
    bytes: i64,
}

#[derive(Debug)]
struct RpcMeterInner {
    total_packets: i64,
    total_bytes: i64,
    last_size: usize,
    win_packets: i64,
    win_bytes: i64,
    win_start: Option<Instant>,
    packets_per_sec: f64,
    bytes_per_sec: f64,
    minute: [RpcSecBucket; RPC_MINUTE_SLOTS],
    minute_epoch: [i64; RPC_MINUTE_SLOTS],
}

impl Default for RpcMeterInner {
    fn default() -> Self {
        Self {
            total_packets: 0,
            total_bytes: 0,
            last_size: 0,
            win_packets: 0,
            win_bytes: 0,
            win_start: None,
            packets_per_sec: 0.0,
            bytes_per_sec: 0.0,
            minute: [RpcSecBucket::default(); RPC_MINUTE_SLOTS],
            minute_epoch: [0; RPC_MINUTE_SLOTS],
        }
    }
}

impl RpcMeterInner {
    fn now_unix_secs() -> i64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0)
    }

    fn add_minute(&mut self, sec: i64, packets: i64, bytes: i64) {
        let idx = sec.rem_euclid(RPC_MINUTE_SLOTS as i64) as usize;
        if self.minute_epoch[idx] != sec {
            self.minute[idx] = RpcSecBucket::default();
            self.minute_epoch[idx] = sec;
        }
        self.minute[idx].packets += packets;
        self.minute[idx].bytes += bytes;
    }

    fn minute_totals(&self, sec: i64) -> (i64, i64) {
        let cutoff = sec - (RPC_MINUTE_SLOTS as i64) + 1;
        let mut pkts = 0;
        let mut bytes = 0;
        for i in 0..RPC_MINUTE_SLOTS {
            if self.minute_epoch[i] >= cutoff {
                pkts += self.minute[i].packets;
                bytes += self.minute[i].bytes;
            }
        }
        (pkts, bytes)
    }

    fn note(&mut self, size: usize) {
        let now = Instant::now();
        let sec = Self::now_unix_secs();
        let ws = *self.win_start.get_or_insert(now);
        self.total_packets += 1;
        self.total_bytes += size as i64;
        self.last_size = size;
        self.win_packets += 1;
        self.win_bytes += size as i64;
        self.add_minute(sec, 1, size as i64);
        let elapsed = now.duration_since(ws);
        if elapsed >= Duration::from_secs(1) {
            let s = elapsed.as_secs_f64();
            if s > 0.0 {
                self.packets_per_sec = (self.win_packets as f64) / s;
                self.bytes_per_sec = (self.win_bytes as f64) / s;
            }
            self.win_packets = 0;
            self.win_bytes = 0;
            self.win_start = Some(now);
        }
    }

    fn snapshot(&self, meta: Option<&RpcMeta>, name: &str) -> Value {
        let now = Instant::now();
        let sec = Self::now_unix_secs();
        let mut pps = self.packets_per_sec;
        let mut bps = self.bytes_per_sec;
        if let Some(ws) = self.win_start {
            let elapsed = now.duration_since(ws);
            if elapsed >= Duration::from_millis(200) && elapsed < Duration::from_secs(1) {
                let s = elapsed.as_secs_f64();
                if s > 0.0 {
                    pps = (self.win_packets as f64) / s;
                    bps = (self.win_bytes as f64) / s;
                }
            } else if elapsed >= Duration::from_secs(2) && self.win_packets == 0 {
                pps = 0.0;
                bps = 0.0;
            }
        }
        let (min_pkts, min_bytes) = self.minute_totals(sec);
        let mut m = serde_json::Map::new();
        m.insert("name".into(), json!(name));
        m.insert("packets".into(), json!(self.total_packets));
        m.insert("bytes".into(), json!(self.total_bytes));
        m.insert("lastSize".into(), json!(self.last_size));
        m.insert("packetsPerSec".into(), json!(pps));
        m.insert("bytesPerSec".into(), json!(bps));
        m.insert("packetsLastMin".into(), json!(min_pkts));
        m.insert("bytesLastMin".into(), json!(min_bytes));
        if let Some(meta) = meta {
            m.insert("kind".into(), json!(meta.kind));
            m.insert("desc".into(), json!(meta.desc));
            m.insert("path".into(), json!(meta.path));
        }
        Value::Object(m)
    }
}

pub struct RpcStatsHub {
    meters: Mutex<HashMap<String, RpcMeterInner>>,
}

impl Default for RpcStatsHub {
    fn default() -> Self {
        Self::new()
    }
}

impl RpcStatsHub {
    pub fn new() -> Self {
        let mut meters = HashMap::with_capacity(CORE_RPC_CATALOG.len());
        for m in CORE_RPC_CATALOG {
            meters.insert(m.name.to_string(), RpcMeterInner::default());
        }
        Self {
            meters: Mutex::new(meters),
        }
    }

    pub fn note(&self, method: &str, size: usize) {
        if let Ok(mut guard) = self.meters.lock() {
            guard.entry(method.to_string()).or_default().note(size);
        }
    }

    pub fn snapshot(&self) -> Value {
        let guard = self.meters.lock().unwrap();
        let mut methods = Vec::with_capacity(CORE_RPC_CATALOG.len());
        let mut total_pkts = 0i64;
        let mut total_bytes = 0i64;
        let mut total_min_pkts = 0i64;
        let mut total_min_bytes = 0i64;
        let mut total_pps = 0.0f64;
        let mut total_bps = 0.0f64;

        for meta in CORE_RPC_CATALOG {
            let snap = guard
                .get(meta.name)
                .map(|m| m.snapshot(Some(meta), meta.name))
                .unwrap_or_else(|| RpcMeterInner::default().snapshot(Some(meta), meta.name));
            total_pkts += snap["packets"].as_i64().unwrap_or(0);
            total_bytes += snap["bytes"].as_i64().unwrap_or(0);
            total_pps += snap["packetsPerSec"].as_f64().unwrap_or(0.0);
            total_bps += snap["bytesPerSec"].as_f64().unwrap_or(0.0);
            total_min_pkts += snap["packetsLastMin"].as_i64().unwrap_or(0);
            total_min_bytes += snap["bytesLastMin"].as_i64().unwrap_or(0);
            methods.push(snap);
        }

        json!({
            "total": {
                "packets": total_pkts,
                "bytes": total_bytes,
                "packetsPerSec": total_pps,
                "bytesPerSec": total_bps,
                "packetsLastMin": total_min_pkts,
                "bytesLastMin": total_min_bytes,
            },
            "methods": methods,
            "catalog": CORE_RPC_CATALOG,
        })
    }
}

// ============================================================================
// Pure-Rust Protobuf Wire Codec + `protojson` (`EmitUnpopulated: true`)
// ============================================================================

pub mod pb {
    use serde_json::{json, Value};

    pub fn encode_varint(mut v: u64, out: &mut Vec<u8>) {
        while v >= 0x80 {
            out.push(((v as u8) & 0x7f) | 0x80);
            v >>= 7;
        }
        out.push(v as u8);
    }

    pub fn encode_tag(field: u32, wire: u8, out: &mut Vec<u8>) {
        encode_varint(((field as u64) << 3) | (wire as u64), out);
    }

    pub fn encode_string(field: u32, val: &str, out: &mut Vec<u8>) {
        if !val.is_empty() {
            encode_tag(field, 2, out);
            encode_varint(val.len() as u64, out);
            out.extend_from_slice(val.as_bytes());
        }
    }

    pub fn encode_bool(field: u32, val: bool, out: &mut Vec<u8>) {
        if val {
            encode_tag(field, 0, out);
            out.push(1);
        }
    }

    pub fn encode_i32(field: u32, val: i32, out: &mut Vec<u8>) {
        if val != 0 {
            encode_tag(field, 0, out);
            encode_varint(val as i64 as u64, out);
        }
    }

    pub fn decode_varint(buf: &[u8], pos: &mut usize) -> Result<u64, String> {
        let mut val = 0u64;
        let mut shift = 0u32;
        while *pos < buf.len() {
            let b = buf[*pos];
            *pos += 1;
            val |= ((b & 0x7f) as u64) << shift;
            if (b & 0x80) == 0 {
                return Ok(val);
            }
            shift += 7;
            if shift >= 64 {
                return Err("protobuf varint overflow".into());
            }
        }
        Err("truncated protobuf varint".into())
    }

    pub fn decode_bytes<'a>(buf: &'a [u8], pos: &mut usize) -> Result<&'a [u8], String> {
        let len = decode_varint(buf, pos)? as usize;
        if *pos + len > buf.len() {
            return Err("truncated protobuf length-delimited field".into());
        }
        let s = &buf[*pos..*pos + len];
        *pos += len;
        Ok(s)
    }

    pub fn skip_field(buf: &[u8], pos: &mut usize, wire: u8) -> Result<(), String> {
        match wire {
            0 => {
                let _ = decode_varint(buf, pos)?;
            }
            1 => {
                if *pos + 8 > buf.len() {
                    return Err("truncated fixed64".into());
                }
                *pos += 8;
            }
            2 => {
                let _ = decode_bytes(buf, pos)?;
            }
            5 => {
                if *pos + 4 > buf.len() {
                    return Err("truncated fixed32".into());
                }
                *pos += 4;
            }
            other => return Err(format!("unsupported wire type {other}")),
        }
        Ok(())
    }

    pub fn core_state_name(v: i32) -> &'static str {
        match v {
            0 => "STOPPED",
            1 => "STARTING",
            2 => "STARTED",
            3 => "STOPPING",
            4 => "HOT_RELOADING",
            5 => "WAITING",
            6 => "NO_AVAILABLE_PROXIES",
            _ => "STOPPED",
        }
    }

    pub fn message_type_name(v: i32) -> &'static str {
        match v {
            0 => "EMPTY",
            1 => "EMPTY_CONFIGURATION",
            2 => "START_COMMAND_SERVER",
            3 => "CREATE_SERVICE",
            4 => "START_SERVICE",
            5 => "UNEXPECTED_ERROR",
            6 => "ALREADY_STARTED",
            7 => "ALREADY_STOPPED",
            8 => "INSTANCE_NOT_FOUND",
            9 => "INSTANCE_NOT_STOPPED",
            10 => "INSTANCE_NOT_STARTED",
            11 => "ERROR_BUILDING_CONFIG",
            12 => "ERROR_PARSING_CONFIG",
            13 => "ERROR_READING_CONFIG",
            14 => "ERROR_EXTENSION",
            15 => "HOT_RELOAD_FAILED",
            _ => "EMPTY",
        }
    }

    pub fn response_code_name(v: i32) -> &'static str {
        match v {
            0 => "OK",
            1 => "FAILED",
            2 => "AUTH_NEED",
            _ => "OK",
        }
    }

    pub fn outbound_status_name(v: i32) -> &'static str {
        match v {
            0 => "READY",
            1 => "CONNECTING",
            2 => "RECONNECTING",
            3 => "SEARCHING",
            4 => "FAILED",
            5 => "REGISTERING",
            _ => "READY",
        }
    }

    pub fn log_level_from_str(s: &str) -> Option<i32> {
        match s.trim().to_ascii_uppercase().as_str() {
            "TRACE" => Some(0),
            "DEBUG" => Some(1),
            "INFO" => Some(2),
            "WARNING" => Some(3),
            "ERROR" => Some(4),
            "FATAL" => Some(5),
            _ => None,
        }
    }

    pub fn log_level_name(v: i32) -> &'static str {
        match v {
            0 => "TRACE",
            1 => "DEBUG",
            2 => "INFO",
            3 => "WARNING",
            4 => "ERROR",
            5 => "FATAL",
            _ => "INFO",
        }
    }

    pub fn log_type_name(v: i32) -> &'static str {
        match v {
            0 => "CORE",
            1 => "SERVICE",
            2 => "CONFIG",
            _ => "CORE",
        }
    }

    pub fn admin_decision_name(v: i32) -> &'static str {
        match v {
            0 => "ADMIN_BG_SERVICE_NO",
            1 => "ADMIN_BG_SERVICE_ALREADY_CONNECTED",
            2 => "ADMIN_BG_SERVICE_NEEDS_ADMIN",
            3 => "ADMIN_BG_SERVICE_OPTIONAL_PROXY_NEED_ADMIN",
            _ => "ADMIN_BG_SERVICE_NO",
        }
    }

    // --- Encoders for requests ---
    pub fn encode_start_request(config_content: &str, config_name: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(2, config_content, &mut out);
        encode_string(7, config_name, &mut out);
        out
    }

    pub fn encode_parse_request(content: &str, debug: bool) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, content, &mut out);
        encode_bool(4, debug, &mut out);
        out
    }

    pub fn encode_change_settings_request(settings_json: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, settings_json, &mut out);
        out
    }

    pub fn encode_select_outbound_request(group_tag: &str, outbound_tag: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, group_tag, &mut out);
        encode_string(2, outbound_tag, &mut out);
        out
    }

    pub fn encode_urltest_request(tag: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, tag, &mut out);
        out
    }

    pub fn encode_log_request(level: i32) -> Vec<u8> {
        let mut out = Vec::new();
        encode_i32(1, level, &mut out);
        out
    }

    pub fn encode_need_admin_request(service_mode: &str, settings_json: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, service_mode, &mut out);
        encode_string(2, settings_json, &mut out);
        out
    }

    pub fn encode_set_system_proxy_request(is_enabled: bool, address: &str, support_socks: bool) -> Vec<u8> {
        let mut out = Vec::new();
        encode_bool(1, is_enabled, &mut out);
        encode_string(2, address, &mut out);
        encode_bool(3, support_socks, &mut out);
        out
    }

    pub fn encode_warp_request(license_key: &str, account_id: &str, access_token: &str) -> Vec<u8> {
        let mut out = Vec::new();
        encode_string(1, license_key, &mut out);
        encode_string(2, account_id, &mut out);
        encode_string(3, access_token, &mut out);
        out
    }

    pub fn encode_close_request(mode: i32) -> Vec<u8> {
        let mut out = Vec::new();
        encode_i32(1, mode, &mut out);
        out
    }

    // --- Decoders producing `protojson` (`EmitUnpopulated: true, UseEnumNumbers: false`) ---
    pub fn decode_timestamp_rfc3339(buf: &[u8]) -> Result<String, String> {
        let mut pos = 0;
        let mut secs = 0i64;
        let mut nanos = 0i32;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match (tag >> 3) as u32 {
                1 if (tag & 7) == 0 => secs = decode_varint(buf, &mut pos)? as i64,
                2 if (tag & 7) == 0 => nanos = decode_varint(buf, &mut pos)? as i32,
                _ => skip_field(buf, &mut pos, (tag & 7) as u8)?,
            }
        }
        Ok(unix_to_rfc3339(secs, nanos))
    }

    fn unix_to_rfc3339(secs: i64, nanos: i32) -> String {
        let days = secs.div_euclid(86_400);
        let rem = secs.rem_euclid(86_400);
        let hour = rem / 3600;
        let min = (rem % 3600) / 60;
        let sec = rem % 60;

        // Howard Hinnant's civil_from_days algorithm (exact proleptic Gregorian).
        let z = days + 719_468;
        let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
        let doe = (z - era * 146_097) as u64;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
        let y = (yoe as i64) + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = if m <= 2 { y + 1 } else { y };

        if nanos > 0 {
            let frac = format!("{:09}", nanos.unsigned_abs());
            let trimmed = frac.trim_end_matches('0');
            format!("{year:04}-{m:02}-{d:02}T{hour:02}:{min:02}:{sec:02}.{trimmed}Z")
        } else {
            format!("{year:04}-{m:02}-{d:02}T{hour:02}:{min:02}:{sec:02}Z")
        }
    }

    pub fn decode_core_info(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut core_state = 0i32;
        let mut message_type = 0i32;
        let mut message = String::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => core_state = decode_varint(buf, &mut pos)? as i32,
                (2, 0) => message_type = decode_varint(buf, &mut pos)? as i32,
                (3, 2) => message = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "coreState": core_state_name(core_state),
            "messageType": message_type_name(message_type),
            "message": message,
        }))
    }

    pub fn decode_common_response(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut code = 0i32;
        let mut message = String::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => code = decode_varint(buf, &mut pos)? as i32,
                (2, 2) => message = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "code": response_code_name(code),
            "message": message,
        }))
    }

    pub fn decode_parse_response(buf: &[u8]) -> Result<(i32, String, String, Value), String> {
        let mut pos = 0;
        let mut code = 0i32;
        let mut content = String::new();
        let mut message = String::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => code = decode_varint(buf, &mut pos)? as i32,
                (2, 2) => content = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (3, 2) => message = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        let v = json!({
            "responseCode": response_code_name(code),
            "content": content,
            "message": message,
        });
        Ok((code, content, message, v))
    }

    pub fn decode_system_info(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut memory = 0i64;
        let mut goroutines = 0i32;
        let mut connections_in = 0i32;
        let mut connections_out = 0i32;
        let mut traffic_available = false;
        let mut uplink = 0i64;
        let mut downlink = 0i64;
        let mut uplink_total = 0i64;
        let mut downlink_total = 0i64;
        let mut current_outbound = String::new();
        let mut current_profile = String::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => memory = decode_varint(buf, &mut pos)? as i64,
                (2, 0) => goroutines = decode_varint(buf, &mut pos)? as i32,
                (3, 0) => connections_in = decode_varint(buf, &mut pos)? as i32,
                (4, 0) => connections_out = decode_varint(buf, &mut pos)? as i32,
                (5, 0) => traffic_available = decode_varint(buf, &mut pos)? != 0,
                (6, 0) => uplink = decode_varint(buf, &mut pos)? as i64,
                (7, 0) => downlink = decode_varint(buf, &mut pos)? as i64,
                (8, 0) => uplink_total = decode_varint(buf, &mut pos)? as i64,
                (9, 0) => downlink_total = decode_varint(buf, &mut pos)? as i64,
                (10, 2) => current_outbound = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (11, 2) => current_profile = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "memory": memory.to_string(),
            "goroutines": goroutines,
            "connectionsIn": connections_in,
            "connectionsOut": connections_out,
            "trafficAvailable": traffic_available,
            "uplink": uplink.to_string(),
            "downlink": downlink.to_string(),
            "uplinkTotal": uplink_total.to_string(),
            "downlinkTotal": downlink_total.to_string(),
            "currentOutbound": current_outbound,
            "currentProfile": current_profile,
        }))
    }

    pub fn decode_ip_info(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut ip = String::new();
        let mut country_code = String::new();
        let mut region = String::new();
        let mut city = String::new();
        let mut asn = 0i32;
        let mut org = String::new();
        let mut latitude = 0.0f64;
        let mut longitude = 0.0f64;
        let mut postal_code = String::new();
        let mut from_cache = false;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => ip = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (2, 2) => country_code = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (3, 2) => region = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (4, 2) => city = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (5, 0) => asn = decode_varint(buf, &mut pos)? as i32,
                (6, 2) => org = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (7, 1) => {
                    if pos + 8 > buf.len() {
                        return Err("truncated double".into());
                    }
                    latitude = f64::from_le_bytes(buf[pos..pos + 8].try_into().unwrap());
                    pos += 8;
                }
                (8, 1) => {
                    if pos + 8 > buf.len() {
                        return Err("truncated double".into());
                    }
                    longitude = f64::from_le_bytes(buf[pos..pos + 8].try_into().unwrap());
                    pos += 8;
                }
                (9, 2) => postal_code = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (10, 0) => from_cache = decode_varint(buf, &mut pos)? != 0,
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "ip": ip,
            "country_code": country_code,
            "region": region,
            "city": city,
            "asn": asn,
            "org": org,
            "latitude": latitude,
            "longitude": longitude,
            "postal_code": postal_code,
            "from_cache": from_cache,
        }))
    }

    pub fn decode_outbound_info(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut tag_name = String::new();
        let mut kind = String::new();
        let mut url_test_time: Option<String> = None;
        let mut url_test_delay = 0i32;
        let mut ipinfo: Option<Value> = None;
        let mut is_selected = false;
        let mut is_group = false;
        let mut is_secure = false;
        let mut is_visible = false;
        let mut port = 0u32;
        let mut host = String::new();
        let mut tag_display = String::new();
        let mut group_selected_tag: Option<String> = None;
        let mut group_selected_tag_display: Option<String> = None;
        let mut upload = 0i64;
        let mut download = 0i64;
        let mut detour = String::new();
        let mut status = 0i32;
        let mut upload_speed = 0i64;
        let mut upload_testing = false;
        let mut download_speed = 0i64;
        let mut download_testing = false;
        let mut upload_speed_cached = false;
        let mut download_speed_cached = false;
        let mut error = String::new();
        let mut sort_delay = 0i32;
        let mut resting = false;
        let mut insecure_reason = String::new();
        let mut deep_search_available = false;

        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => tag_name = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (2, 2) => kind = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (3, 2) => url_test_time = Some(decode_timestamp_rfc3339(decode_bytes(buf, &mut pos)?)?),
                (4, 0) => url_test_delay = decode_varint(buf, &mut pos)? as i32,
                (5, 2) => ipinfo = Some(decode_ip_info(decode_bytes(buf, &mut pos)?)?),
                (6, 0) => is_selected = decode_varint(buf, &mut pos)? != 0,
                (7, 0) => is_group = decode_varint(buf, &mut pos)? != 0,
                (8, 0) => is_secure = decode_varint(buf, &mut pos)? != 0,
                (9, 0) => is_visible = decode_varint(buf, &mut pos)? != 0,
                (10, 0) => port = decode_varint(buf, &mut pos)? as u32,
                (11, 2) => host = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (12, 2) => tag_display = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (13, 2) => group_selected_tag = Some(String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned()),
                (14, 2) => group_selected_tag_display = Some(String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned()),
                (15, 0) => upload = decode_varint(buf, &mut pos)? as i64,
                (16, 0) => download = decode_varint(buf, &mut pos)? as i64,
                (17, 2) => detour = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (18, 0) => status = decode_varint(buf, &mut pos)? as i32,
                (19, 0) => upload_speed = decode_varint(buf, &mut pos)? as i64,
                (20, 0) => upload_testing = decode_varint(buf, &mut pos)? != 0,
                (21, 0) => download_speed = decode_varint(buf, &mut pos)? as i64,
                (22, 0) => download_testing = decode_varint(buf, &mut pos)? != 0,
                (23, 0) => upload_speed_cached = decode_varint(buf, &mut pos)? != 0,
                (24, 0) => download_speed_cached = decode_varint(buf, &mut pos)? != 0,
                (25, 2) => error = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (26, 0) => sort_delay = decode_varint(buf, &mut pos)? as i32,
                (27, 0) => resting = decode_varint(buf, &mut pos)? != 0,
                (28, 2) => insecure_reason = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (29, 0) => deep_search_available = decode_varint(buf, &mut pos)? != 0,
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }

        let mut m = serde_json::Map::new();
        m.insert("tag".into(), json!(tag_name));
        m.insert("type".into(), json!(kind));
        m.insert("urlTestTime".into(), match url_test_time {
            Some(t) => Value::String(t),
            None => Value::Null,
        });
        m.insert("urlTestDelay".into(), json!(url_test_delay));
        if let Some(ip) = ipinfo {
            m.insert("ipinfo".into(), ip);
        }
        m.insert("isSelected".into(), json!(is_selected));
        m.insert("isGroup".into(), json!(is_group));
        if let Some(gst) = group_selected_tag {
            m.insert("groupSelectedTag".into(), json!(gst));
        }
        if let Some(gstd) = group_selected_tag_display {
            m.insert("groupSelectedTagDisplay".into(), json!(gstd));
        }
        m.insert("isSecure".into(), json!(is_secure));
        m.insert("isVisible".into(), json!(is_visible));
        m.insert("port".into(), json!(port));
        m.insert("host".into(), json!(host));
        m.insert("tagDisplay".into(), json!(tag_display));
        m.insert("upload".into(), json!(upload.to_string()));
        m.insert("download".into(), json!(download.to_string()));
        m.insert("detour".into(), json!(detour));
        m.insert("status".into(), json!(outbound_status_name(status)));
        m.insert("uploadSpeed".into(), json!(upload_speed.to_string()));
        m.insert("uploadTesting".into(), json!(upload_testing));
        m.insert("downloadSpeed".into(), json!(download_speed.to_string()));
        m.insert("downloadTesting".into(), json!(download_testing));
        m.insert("uploadSpeedCached".into(), json!(upload_speed_cached));
        m.insert("downloadSpeedCached".into(), json!(download_speed_cached));
        m.insert("error".into(), json!(error));
        m.insert("sortDelay".into(), json!(sort_delay));
        m.insert("resting".into(), json!(resting));
        m.insert("insecureReason".into(), json!(insecure_reason));
        m.insert("deepSearchAvailable".into(), json!(deep_search_available));
        Ok(Value::Object(m))
    }

    pub fn decode_outbound_group(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut tag_name = String::new();
        let mut kind = String::new();
        let mut selected = String::new();
        let mut selectable = false;
        let mut is_expand = false;
        let mut items = Vec::new();
        let mut keep_top_picking = false;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => tag_name = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (2, 2) => kind = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (3, 2) => selected = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (4, 0) => selectable = decode_varint(buf, &mut pos)? != 0,
                (5, 0) => is_expand = decode_varint(buf, &mut pos)? != 0,
                (6, 2) => items.push(decode_outbound_info(decode_bytes(buf, &mut pos)?)?),
                (7, 0) => keep_top_picking = decode_varint(buf, &mut pos)? != 0,
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "tag": tag_name,
            "type": kind,
            "selected": selected,
            "selectable": selectable,
            "IsExpand": is_expand,
            "items": items,
            "keepTopPicking": keep_top_picking,
        }))
    }

    pub fn decode_outbound_group_list(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut items = Vec::new();
        let mut chain_hop: Option<Value> = None;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => items.push(decode_outbound_group(decode_bytes(buf, &mut pos)?)?),
                (2, 2) => chain_hop = Some(decode_outbound_info(decode_bytes(buf, &mut pos)?)?),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        let mut m = serde_json::Map::new();
        m.insert("items".into(), json!(items));
        if let Some(ch) = chain_hop {
            m.insert("chainHop".into(), ch);
        }
        Ok(Value::Object(m))
    }

    pub fn decode_log_message(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut level = 0i32;
        let mut log_type = 0i32;
        let mut message = String::new();
        let mut time_val: Option<String> = None;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => level = decode_varint(buf, &mut pos)? as i32,
                (2, 0) => log_type = decode_varint(buf, &mut pos)? as i32,
                (3, 2) => message = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (4, 2) => time_val = Some(decode_timestamp_rfc3339(decode_bytes(buf, &mut pos)?)?),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "level": log_level_name(level),
            "type": log_type_name(log_type),
            "message": message,
            "time": time_val,
        }))
    }

    pub fn decode_system_proxy_status(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut available = false;
        let mut enabled = false;
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => available = decode_varint(buf, &mut pos)? != 0,
                (2, 0) => enabled = decode_varint(buf, &mut pos)? != 0,
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "available": available,
            "enabled": enabled,
        }))
    }

    pub fn decode_lan_ip(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut ip = String::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => ip = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({ "ip": ip }))
    }

    pub fn decode_warp_response(buf: &[u8]) -> Result<Value, String> {
        let mut pos = 0;
        let mut account_id = String::new();
        let mut access_token = String::new();
        let mut log = String::new();
        let mut private_key = String::new();
        let mut ipv4 = String::new();
        let mut ipv6 = String::new();
        let mut peer_pub = String::new();
        let mut client_id = String::new();

        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 2) => {
                    let sub = decode_bytes(buf, &mut pos)?;
                    let mut sp = 0;
                    while sp < sub.len() {
                        let st = decode_varint(sub, &mut sp)?;
                        match ((st >> 3) as u32, (st & 7) as u8) {
                            (1, 2) => account_id = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (2, 2) => access_token = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (_, w) => skip_field(sub, &mut sp, w)?,
                        }
                    }
                }
                (2, 2) => log = String::from_utf8_lossy(decode_bytes(buf, &mut pos)?).into_owned(),
                (3, 2) => {
                    let sub = decode_bytes(buf, &mut pos)?;
                    let mut sp = 0;
                    while sp < sub.len() {
                        let st = decode_varint(sub, &mut sp)?;
                        match ((st >> 3) as u32, (st & 7) as u8) {
                            (1, 2) => private_key = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (2, 2) => ipv4 = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (3, 2) => ipv6 = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (4, 2) => peer_pub = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (5, 2) => client_id = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (_, w) => skip_field(sub, &mut sp, w)?,
                        }
                    }
                }
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        Ok(json!({
            "account": {
                "accountId": account_id,
                "accessToken": access_token,
            },
            "log": log,
            "config": {
                "private-key": private_key,
                "local-address-ipv4": ipv4,
                "local-address-ipv6": ipv6,
                "peer-public-key": peer_pub,
                "client-id": client_id,
            }
        }))
    }

    pub fn decode_need_admin_response(buf: &[u8]) -> Result<(i32, Value), String> {
        let mut pos = 0;
        let mut decision = 0i32;
        let mut proxies = Vec::new();
        while pos < buf.len() {
            let tag = decode_varint(buf, &mut pos)?;
            match ((tag >> 3) as u32, (tag & 7) as u8) {
                (1, 0) => decision = decode_varint(buf, &mut pos)? as i32,
                (2, 2) => {
                    let sub = decode_bytes(buf, &mut pos)?;
                    let mut sp = 0;
                    let mut p_tag = String::new();
                    let mut summary = String::new();
                    let mut detail = String::new();
                    while sp < sub.len() {
                        let st = decode_varint(sub, &mut sp)?;
                        match ((st >> 3) as u32, (st & 7) as u8) {
                            (1, 2) => p_tag = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (2, 2) => summary = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (3, 2) => detail = String::from_utf8_lossy(decode_bytes(sub, &mut sp)?).into_owned(),
                            (_, w) => skip_field(sub, &mut sp, w)?,
                        }
                    }
                    proxies.push(json!({
                        "tag": p_tag,
                        "summary": summary,
                        "detail": detail,
                    }));
                }
                (_, w) => skip_field(buf, &mut pos, w)?,
            }
        }
        let v = json!({
            "decision": admin_decision_name(decision),
            "adminNeededProxies": proxies,
        });
        Ok((decision, v))
    }
}

// ============================================================================
// Pure-Rust RFC 3174 SHA-1 + RFC 6455 WebSocket Frame Codec (`bus.go`)
// ============================================================================

pub fn sha1_digest(data: &[u8]) -> [u8; 20] {
    let mut h0: u32 = 0x6745_2301;
    let mut h1: u32 = 0xEFCD_AB89;
    let mut h2: u32 = 0x98BA_DCFE;
    let mut h3: u32 = 0x1032_5476;
    let mut h4: u32 = 0xC3D2_E1F0;

    let bit_len = (data.len() as u64) * 8;
    let mut padded = Vec::with_capacity(data.len() + 72);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 80];
        for (i, word) in chunk.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([word[0], word[1], word[2], word[3]]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }

        let (mut a, mut b, mut c, mut d, mut e) = (h0, h1, h2, h3, h4);
        for (i, &wi) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | ((!b) & d), 0x5A82_7999u32),
                20..=39 => (b ^ c ^ d, 0x6ED9_EBA1u32),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8F1B_BCDCu32),
                _ => (b ^ c ^ d, 0xCA62_C1D6u32),
            };
            let temp = a
                .rotate_left(5)
                .wrapping_add(f)
                .wrapping_add(e)
                .wrapping_add(k)
                .wrapping_add(wi);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }
        h0 = h0.wrapping_add(a);
        h1 = h1.wrapping_add(b);
        h2 = h2.wrapping_add(c);
        h3 = h3.wrapping_add(d);
        h4 = h4.wrapping_add(e);
    }

    let mut out = [0u8; 20];
    out[0..4].copy_from_slice(&h0.to_be_bytes());
    out[4..8].copy_from_slice(&h1.to_be_bytes());
    out[8..12].copy_from_slice(&h2.to_be_bytes());
    out[12..16].copy_from_slice(&h3.to_be_bytes());
    out[16..20].copy_from_slice(&h4.to_be_bytes());
    out
}

pub fn websocket_accept_key(client_key: &str) -> String {
    let mut combined = String::with_capacity(client_key.len() + WS_GUID.len());
    combined.push_str(client_key.trim());
    combined.push_str(WS_GUID);
    BASE64_STANDARD.encode(sha1_digest(combined.as_bytes()))
}

fn ws_encode_frame(opcode: u8, payload: &[u8]) -> Vec<u8> {
    let mut frame = Vec::with_capacity(10 + payload.len());
    frame.push(0x80 | (opcode & 0x0f));
    if payload.len() < 126 {
        frame.push(payload.len() as u8);
    } else if payload.len() <= 65_535 {
        frame.push(126);
        frame.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    } else {
        frame.push(127);
        frame.extend_from_slice(&(payload.len() as u64).to_be_bytes());
    }
    frame.extend_from_slice(payload);
    frame
}

enum WsInbound {
    Text(String),
    Ping(Vec<u8>),
    Close,
}

fn ws_read_message<R: Read>(r: &mut R) -> io::Result<WsInbound> {
    let mut assembled = Vec::new();
    let mut msg_opcode: Option<u8> = None;

    loop {
        let mut hdr = [0u8; 2];
        r.read_exact(&mut hdr)?;
        let fin = (hdr[0] & 0x80) != 0;
        let opcode = hdr[0] & 0x0f;
        let masked = (hdr[1] & 0x80) != 0;
        let mut len = (hdr[1] & 0x7f) as usize;
        if len == 126 {
            let mut b = [0u8; 2];
            r.read_exact(&mut b)?;
            len = u16::from_be_bytes(b) as usize;
        } else if len == 127 {
            let mut b = [0u8; 8];
            r.read_exact(&mut b)?;
            len = u64::from_be_bytes(b) as usize;
        }
        if len > (16 << 20) {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "ws frame too large"));
        }
        let mut mask = [0u8; 4];
        if masked {
            r.read_exact(&mut mask)?;
        }
        let mut payload = vec![0u8; len];
        if len > 0 {
            r.read_exact(&mut payload)?;
        }
        if masked {
            for (i, b) in payload.iter_mut().enumerate() {
                *b ^= mask[i & 3];
            }
        }

        match opcode {
            0x8 => return Ok(WsInbound::Close),
            0x9 => return Ok(WsInbound::Ping(payload)),
            0xA => continue, // Pong
            0x1 | 0x2 => {
                msg_opcode = Some(opcode);
                assembled.extend_from_slice(&payload);
                if fin {
                    return Ok(WsInbound::Text(
                        String::from_utf8_lossy(&assembled).into_owned(),
                    ));
                }
            }
            0x0 => {
                if msg_opcode.is_some() {
                    assembled.extend_from_slice(&payload);
                    if fin {
                        return Ok(WsInbound::Text(
                            String::from_utf8_lossy(&assembled).into_owned(),
                        ));
                    }
                }
            }
            _ => return Ok(WsInbound::Close),
        }
    }
}

// ============================================================================
// HTTP/2 `h2c` gRPC Client (Unary & Server-Streaming)
// ============================================================================

fn write_h2_frame<W: Write>(
    w: &mut W,
    frame_type: u8,
    flags: u8,
    stream_id: u32,
    payload: &[u8],
) -> io::Result<()> {
    let len = payload.len();
    let hdr = [
        ((len >> 16) & 0xff) as u8,
        ((len >> 8) & 0xff) as u8,
        (len & 0xff) as u8,
        frame_type,
        flags,
        ((stream_id >> 24) & 0x7f) as u8,
        ((stream_id >> 16) & 0xff) as u8,
        ((stream_id >> 8) & 0xff) as u8,
        (stream_id & 0xff) as u8,
    ];
    w.write_all(&hdr)?;
    if !payload.is_empty() {
        w.write_all(payload)?;
    }
    Ok(())
}

fn connect_h2c_stream(
    grpc_addr: &str,
    path: &str,
    req_pb: &[u8],
    connect_timeout: Duration,
    read_timeout: Option<Duration>,
) -> Result<TcpStream, String> {
    let sock_addr: SocketAddr = grpc_addr
        .to_socket_addrs()
        .map_err(|e| format!("resolve {grpc_addr}: {e}"))?
        .next()
        .ok_or_else(|| format!("no address for {grpc_addr}"))?;
    let mut stream = TcpStream::connect_timeout(&sock_addr, connect_timeout)
        .map_err(|e| format!("dial {grpc_addr}: {e}"))?;
    let _ = stream.set_nodelay(true);
    let _ = stream.set_read_timeout(read_timeout);
    let _ = stream.set_write_timeout(Some(Duration::from_secs(15)));

    stream
        .write_all(H2_CLIENT_PREFACE)
        .map_err(|e| e.to_string())?;
    write_h2_frame(&mut stream, H2_SETTINGS, 0, 0, &[]).map_err(|e| e.to_string())?;
    write_h2_frame(
        &mut stream,
        H2_WINDOW_UPDATE,
        0,
        0,
        &(16u32 << 20).to_be_bytes(),
    )
    .map_err(|e| e.to_string())?;

    let mut hdr_block = Vec::with_capacity(128);
    hdr_block.push(0x83); // :method = POST
    hdr_block.push(0x86); // :scheme = http
    encode_hpack_literal(&mut hdr_block, ":path", path);
    encode_hpack_literal(&mut hdr_block, ":authority", grpc_addr);
    encode_hpack_literal(&mut hdr_block, "content-type", "application/grpc");
    encode_hpack_literal(&mut hdr_block, "te", "trailers");

    write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, 1, &hdr_block)
        .map_err(|e| e.to_string())?;

    let mut framed = Vec::with_capacity(5 + req_pb.len());
    framed.push(0);
    framed.extend_from_slice(&(req_pb.len() as u32).to_be_bytes());
    framed.extend_from_slice(req_pb);
    let chunks: Vec<&[u8]> = if framed.is_empty() {
        vec![&[][..]]
    } else {
        framed.chunks(16_384).collect()
    };
    for (idx, chunk) in chunks.iter().enumerate() {
        let flags = if idx + 1 == chunks.len() {
            FLAG_END_STREAM
        } else {
            0
        };
        write_h2_frame(&mut stream, H2_DATA, flags, 1, chunk).map_err(|e| e.to_string())?;
    }
    stream.flush().map_err(|e| e.to_string())?;
    Ok(stream)
}

pub fn grpc_call_unary(
    grpc_addr: &str,
    method_path: &str,
    req_pb: &[u8],
    timeout: Duration,
) -> Result<Vec<u8>, String> {
    let mut out_msg: Option<Vec<u8>> = None;
    let stop = AtomicBool::new(false);
    grpc_call_streaming(
        grpc_addr,
        method_path,
        req_pb,
        Some(timeout),
        &stop,
        |msg| {
            if out_msg.is_none() {
                out_msg = Some(msg);
            }
            true
        },
    )?;
    Ok(out_msg.unwrap_or_default())
}

pub fn grpc_call_streaming<F>(
    grpc_addr: &str,
    method_path: &str,
    req_pb: &[u8],
    timeout: Option<Duration>,
    stop: &AtomicBool,
    mut on_message: F,
) -> Result<(), String>
where
    F: FnMut(Vec<u8>) -> bool,
{
    let connect_to = timeout.unwrap_or(Duration::from_secs(5)).min(Duration::from_secs(10));
    let read_to = timeout.or(Some(Duration::from_millis(800)));
    let mut stream = connect_h2c_stream(grpc_addr, method_path, req_pb, connect_to, read_to)?;

    let mut dyn_table: Vec<(String, String)> = Vec::new();
    let mut hdr_accum: Vec<u8> = Vec::new();
    let mut data_buf: VecDeque<u8> = VecDeque::new();
    let mut grpc_status: Option<String> = None;
    let mut grpc_message: String = String::new();
    let deadline = timeout.map(|d| Instant::now() + d);

    while !stop.load(Ordering::Acquire) {
        if let Some(dl) = deadline {
            if Instant::now() >= dl {
                return Err("deadline exceeded".into());
            }
        }
        let mut fh = [0u8; 9];
        match stream.read_exact(&mut fh) {
            Ok(()) => {}
            Err(e)
                if timeout.is_none()
                    && matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) =>
            {
                continue;
            }
            Err(e) => return Err(e.to_string()),
        }

        let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
        let ftype = fh[3];
        let flags = fh[4];
        let sid = u32::from_be_bytes([fh[5] & 0x7f, fh[6], fh[7], fh[8]]);

        let mut payload = vec![0u8; len];
        if len > 0 {
            stream.read_exact(&mut payload).map_err(|e| e.to_string())?;
        }

        match ftype {
            H2_SETTINGS => {
                if (flags & FLAG_ACK) == 0 {
                    let _ = write_h2_frame(&mut stream, H2_SETTINGS, FLAG_ACK, 0, &[]);
                    let _ = stream.flush();
                }
            }
            H2_PING => {
                if (flags & FLAG_ACK) == 0 && payload.len() == 8 {
                    let _ = write_h2_frame(&mut stream, H2_PING, FLAG_ACK, 0, &payload);
                    let _ = stream.flush();
                }
            }
            H2_GOAWAY => break,
            H2_RST_STREAM if sid == 1 => {
                return Err("gRPC stream reset by peer".into());
            }
            H2_HEADERS if sid == 1 => {
                let mut slice = &payload[..];
                if (flags & FLAG_PADDED) != 0 && !slice.is_empty() {
                    let pad = slice[0] as usize;
                    slice = &slice[1..slice.len().saturating_sub(pad)];
                }
                if (flags & FLAG_PRIORITY) != 0 && slice.len() >= 5 {
                    slice = &slice[5..];
                }
                hdr_accum.extend_from_slice(slice);
                if (flags & FLAG_END_HEADERS) != 0 {
                    if let Ok(hdrs) = decode_hpack_headers_stateful(&hdr_accum, &mut dyn_table) {
                        for (k, v) in hdrs {
                            if k == "grpc-status" {
                                grpc_status = Some(v);
                            } else if k == "grpc-message" {
                                grpc_message = percent_decode_str(&v).decode_utf8_lossy().into_owned();
                            }
                        }
                    }
                    hdr_accum.clear();
                }
                if (flags & FLAG_END_STREAM) != 0 {
                    break;
                }
            }
            H2_CONTINUATION if sid == 1 => {
                hdr_accum.extend_from_slice(&payload);
                if (flags & FLAG_END_HEADERS) != 0 {
                    if let Ok(hdrs) = decode_hpack_headers_stateful(&hdr_accum, &mut dyn_table) {
                        for (k, v) in hdrs {
                            if k == "grpc-status" {
                                grpc_status = Some(v);
                            } else if k == "grpc-message" {
                                grpc_message = percent_decode_str(&v).decode_utf8_lossy().into_owned();
                            }
                        }
                    }
                    hdr_accum.clear();
                }
            }
            H2_DATA if sid == 1 => {
                let mut slice = &payload[..];
                if (flags & FLAG_PADDED) != 0 && !slice.is_empty() {
                    let pad = slice[0] as usize;
                    slice = &slice[1..slice.len().saturating_sub(pad)];
                }
                if len > 0 {
                    let inc = (len as u32) & 0x7fff_ffff;
                    let _ = write_h2_frame(&mut stream, H2_WINDOW_UPDATE, 0, 0, &inc.to_be_bytes());
                    let _ = write_h2_frame(&mut stream, H2_WINDOW_UPDATE, 0, 1, &inc.to_be_bytes());
                    let _ = stream.flush();
                }
                data_buf.extend(slice.iter().copied());
                while data_buf.len() >= 5 {
                    let compressed = data_buf[0];
                    if compressed != 0 {
                        return Err("compressed gRPC message unsupported".into());
                    }
                    let msg_len = u32::from_be_bytes([
                        data_buf[1],
                        data_buf[2],
                        data_buf[3],
                        data_buf[4],
                    ]) as usize;
                    if data_buf.len() < 5 + msg_len {
                        break;
                    }
                    for _ in 0..5 {
                        data_buf.pop_front();
                    }
                    let mut msg = Vec::with_capacity(msg_len);
                    for _ in 0..msg_len {
                        msg.push(data_buf.pop_front().unwrap());
                    }
                    if !on_message(msg) {
                        return Ok(());
                    }
                }
                if (flags & FLAG_END_STREAM) != 0 {
                    break;
                }
            }
            _ => {}
        }
    }

    if let Some(code) = grpc_status {
        if code != "0" {
            if grpc_message.is_empty() {
                return Err(format!("grpc status {code}"));
            }
            return Err(grpc_message);
        }
    }
    Ok(())
}

// ============================================================================
// Bounded Subscriber Queue ("drop oldest, keep newest")
// ============================================================================

struct DropOldestQueue<T> {
    cap: usize,
    inner: Mutex<(VecDeque<T>, bool)>,
    cv: Condvar,
}

impl<T> DropOldestQueue<T> {
    fn new(cap: usize) -> Arc<Self> {
        Arc::new(Self {
            cap,
            inner: Mutex::new((VecDeque::with_capacity(cap), false)),
            cv: Condvar::new(),
        })
    }

    fn send(&self, item: T) {
        if let Ok(mut g) = self.inner.lock() {
            if g.1 {
                return;
            }
            if g.0.len() >= self.cap {
                g.0.pop_front();
            }
            g.0.push_back(item);
            self.cv.notify_one();
        }
    }

    fn recv_timeout(&self, timeout: Duration) -> Option<T> {
        let mut g = self.inner.lock().ok()?;
        if let Some(v) = g.0.pop_front() {
            return Some(v);
        }
        if g.1 {
            return None;
        }
        let (mut g, _) = self.cv.wait_timeout(g, timeout).ok()?;
        g.0.pop_front()
    }

    fn close(&self) {
        if let Ok(mut g) = self.inner.lock() {
            g.1 = true;
            self.cv.notify_all();
        }
    }

    fn is_closed(&self) -> bool {
        self.inner.lock().map(|g| g.1).unwrap_or(true)
    }
}

// ============================================================================
// Config Input Loader (`server.go:647-709`)
// ============================================================================

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ResolveResult {
    kind: String,
    source: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    user_agent: String,
    raw: String,
    parsed: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    parse_error: String,
}

fn looks_like_path(s: &str) -> bool {
    if s.contains('\n') || s.contains('\r') {
        return false;
    }
    if s.starts_with('/') || s.starts_with("./") || s.starts_with("../") || s.starts_with("~/") {
        return true;
    }
    Path::new(s).exists()
}

fn load_config_input(input_raw: &str) -> Result<(String, String, String), String> {
    let input = input_raw.trim();
    if input.is_empty() {
        return Err("config is empty (path, URL, JSON, or share links)".into());
    }
    if input.starts_with("http://") || input.starts_with("https://") {
        let url_line = input.lines().next().unwrap_or("").trim().to_string();
        let outcome = fetch_url(&FetchUrlRequest {
            url: url_line.clone(),
            user_agent: grpcweb_user_agent(),
            timeout_ms: 45_000,
        })?;
        if outcome.error != FetchUrlError::None {
            return Err(format!("fetch {url_line}: {}", outcome.error_detail));
        }
        if !(200..300).contains(&outcome.status_code) {
            return Err(format!("fetch {url_line}: HTTP {}", outcome.status_code));
        }
        return Ok((
            String::from_utf8_lossy(&outcome.body).into_owned(),
            "url".into(),
            url_line,
        ));
    }
    if looks_like_path(input) {
        let path = if let Some(rest) = input.strip_prefix("~/") {
            let home = env::var("HOME")
                .or_else(|_| env::var("USERPROFILE"))
                .unwrap_or_default();
            PathBuf::from(home).join(rest)
        } else {
            PathBuf::from(input)
        };
        let path_str = path.to_string_lossy().into_owned();
        let data = fs::read_to_string(&path).map_err(|e| format!("{path_str}: {e}"))?;
        return Ok((data, "path".into(), path_str));
    }
    Ok((input.to_string(), "content".into(), "inline".into()))
}

// ============================================================================
// Gateway State & Background Watchers (`server.go` + `bus.go`)
// ============================================================================

struct MutableGatewayState {
    last_core: Option<Value>,
    last_groups: Option<Value>,
    last_main: Option<Value>,
    last_system: Option<Value>,
    last_config: String,
    settings: UiSettings,
    core_listeners: HashMap<u64, Arc<DropOldestQueue<Value>>>,
}

pub struct GrpcWebState {
    listen: String,
    grpc_addr: String,
    default_config: String,
    clash_api_port: u16,
    connect_only: bool,
    stop: AtomicBool,
    next_sub_id: AtomicU64,
    mu: Mutex<MutableGatewayState>,
    rpc_stats: RpcStatsHub,
}

impl GrpcWebState {
    fn new(
        listen: String,
        grpc_addr: String,
        default_config: String,
        mixed_port: u16,
        clash_api_port: u16,
        connect_only: bool,
    ) -> Arc<Self> {
        Arc::new(Self {
            listen,
            grpc_addr,
            default_config,
            clash_api_port,
            connect_only,
            stop: AtomicBool::new(false),
            next_sub_id: AtomicU64::new(1),
            mu: Mutex::new(MutableGatewayState {
                last_core: None,
                last_groups: None,
                last_main: None,
                last_system: None,
                last_config: String::new(),
                settings: UiSettings {
                    mixed_port,
                    service_mode: "proxy".into(),
                    chain: "off".into(),
                    enable_tun: false,
                    set_system_proxy: false,
                    router_mode: false,
                },
                core_listeners: HashMap::new(),
            }),
            rpc_stats: RpcStatsHub::new(),
        })
    }

    fn subscribe_core(&self) -> (u64, Arc<DropOldestQueue<Value>>) {
        let id = self.next_sub_id.fetch_add(1, Ordering::Relaxed);
        let q = DropOldestQueue::new(128);
        if let Ok(mut g) = self.mu.lock() {
            g.core_listeners.insert(id, q.clone());
        }
        (id, q)
    }

    fn unsubscribe_core(&self, id: u64) {
        if let Ok(mut g) = self.mu.lock() {
            if let Some(q) = g.core_listeners.remove(&id) {
                q.close();
            }
        }
    }

    fn core_running(&self) -> bool {
        let Ok(g) = self.mu.lock() else {
            return false;
        };
        let Some(core) = g.last_core.as_ref() else {
            return false;
        };
        matches!(
            core.get("coreState").and_then(Value::as_str),
            Some("WAITING" | "STARTED" | "NO_AVAILABLE_PROXIES" | "HOT_RELOADING")
        )
    }

    fn clear_proxies(&self) {
        if let Ok(mut g) = self.mu.lock() {
            g.last_groups = None;
            g.last_main = None;
        }
    }

    fn settings_json(&self) -> String {
        let g = self.mu.lock().unwrap();
        build_settings_json(&g.settings, self.clash_api_port)
    }

    fn apply_hiddify_settings(&self) -> Result<(), String> {
        let js = self.settings_json();
        let req = pb::encode_change_settings_request(&js);
        let _ = grpc_call_unary(
            &self.grpc_addr,
            "/hcore.Core/ChangeHiddifySettings",
            &req,
            Duration::from_secs(15),
        )?;
        Ok(())
    }

    fn need_admin_check(&self) -> Result<(Value, bool), String> {
        let js = self.settings_json();
        let mode = self.mu.lock().unwrap().settings.service_mode.clone();
        let req = pb::encode_need_admin_request(&mode, &js);
        let out = grpc_call_unary(
            &self.grpc_addr,
            "/hcore.Core/NeedAdminBgService",
            &req,
            Duration::from_secs(15),
        )?;
        let (decision, val) = pb::decode_need_admin_response(&out)?;
        let blocked = decision != 0; // ADMIN_BG_SERVICE_NO == 0
        Ok((val, blocked))
    }

    fn resolve_and_parse(&self, input: &str) -> Result<ResolveResult, String> {
        let (raw, kind, source) = load_config_input(input)?;
        let mut res = ResolveResult {
            kind,
            source,
            user_agent: grpcweb_user_agent(),
            raw: raw.clone(),
            parsed: String::new(),
            parse_error: String::new(),
        };
        let req = pb::encode_parse_request(&raw, true);
        match grpc_call_unary(
            &self.grpc_addr,
            "/hcore.Core/Parse",
            &req,
            Duration::from_secs(60),
        ) {
            Ok(bytes) => match pb::decode_parse_response(&bytes) {
                Ok((code, content, message, _)) => {
                    if code != 0 {
                        res.parse_error = message;
                    } else {
                        res.parsed = content;
                    }
                }
                Err(e) => res.parse_error = e,
            },
            Err(e) => res.parse_error = e,
        }
        Ok(res)
    }

    fn resolve_config_body(&self, config: &str) -> Result<(String, Option<ResolveResult>), String> {
        if config.trim().is_empty() {
            let last = self.mu.lock().unwrap().last_config.clone();
            if last.is_empty() {
                return Err("no config (start once, or pass config)".into());
            }
            return Ok((last, None));
        }
        let resolved = self.resolve_and_parse(config)?;
        let content = if !resolved.parsed.is_empty() {
            resolved.parsed.clone()
        } else {
            resolved.raw.clone()
        };
        Ok((content, Some(resolved)))
    }
}

fn spawn_watchers(state: &Arc<GrpcWebState>) -> Vec<JoinHandle<()>> {
    let mut handles = Vec::with_capacity(4);

    // 1. watchCore
    {
        let st = state.clone();
        handles.push(thread::spawn(move || {
            while !st.stop.load(Ordering::Acquire) {
                let res = grpc_call_streaming(
                    &st.grpc_addr,
                    "/hcore.Core/CoreInfoListener",
                    &[],
                    None,
                    &st.stop,
                    |bytes| {
                        if let Ok(info) = pb::decode_core_info(&bytes) {
                            if let Ok(mut g) = st.mu.lock() {
                                g.last_core = Some(info.clone());
                                for q in g.core_listeners.values() {
                                    q.send(info.clone());
                                }
                            }
                        }
                        !st.stop.load(Ordering::Acquire)
                    },
                );
                if st.stop.load(Ordering::Acquire) {
                    break;
                }
                thread::sleep(if res.is_err() {
                    Duration::from_millis(500)
                } else {
                    Duration::from_millis(200)
                });
            }
        }));
    }

    // 2 & 3. watchProxies(false) & watchProxies(true)
    for main_only in [false, true] {
        let st = state.clone();
        let rpc_path = if main_only {
            "/hcore.Core/MainOutboundsInfo"
        } else {
            "/hcore.Core/OutboundsInfo"
        };
        handles.push(thread::spawn(move || {
            while !st.stop.load(Ordering::Acquire) {
                if !st.core_running() {
                    st.clear_proxies();
                    thread::sleep(Duration::from_millis(250));
                    continue;
                }
                let _ = grpc_call_streaming(&st.grpc_addr, rpc_path, &[], None, &st.stop, |bytes| {
                    if let Ok(list) = pb::decode_outbound_group_list(&bytes) {
                        if let Ok(mut g) = st.mu.lock() {
                            if main_only {
                                g.last_main = Some(list);
                            } else {
                                g.last_groups = Some(list);
                            }
                        }
                    }
                    !st.stop.load(Ordering::Acquire) && st.core_running()
                });
                thread::sleep(Duration::from_millis(250));
            }
        }));
    }

    // 4. watchSystemInfo
    {
        let st = state.clone();
        handles.push(thread::spawn(move || {
            while !st.stop.load(Ordering::Acquire) {
                if !st.core_running() {
                    thread::sleep(Duration::from_millis(300));
                    continue;
                }
                let _ = grpc_call_streaming(
                    &st.grpc_addr,
                    "/hcore.Core/GetSystemInfoStream",
                    &[],
                    None,
                    &st.stop,
                    |bytes| {
                        if let Ok(info) = pb::decode_system_info(&bytes) {
                            if let Ok(mut g) = st.mu.lock() {
                                g.last_system = Some(info);
                            }
                        }
                        !st.stop.load(Ordering::Acquire) && st.core_running()
                    },
                );
                thread::sleep(Duration::from_millis(250));
            }
        }));
    }

    handles
}

// ============================================================================
// HTTP / REST / SSE / WebSocket / h2c Request Dispatch
// ============================================================================

struct HttpPlainResponse {
    status: u16,
    content_type: &'static str,
    cache_control: Option<&'static str>,
    body: Vec<u8>,
}

impl HttpPlainResponse {
    fn json_val(status: u16, val: &Value) -> Self {
        Self {
            status,
            content_type: "application/json",
            cache_control: None,
            body: serde_json::to_vec(val).unwrap_or_else(|_| b"{}".to_vec()),
        }
    }

    fn json_method(state: &GrpcWebState, method: &str, val: &Value) -> Self {
        let body = serde_json::to_vec(val).unwrap_or_else(|_| b"{}".to_vec());
        state.rpc_stats.note(method, body.len());
        Self {
            status: 200,
            content_type: "application/json",
            cache_control: None,
            body,
        }
    }

    fn error_json(status: u16, msg: impl Into<String>) -> Self {
        Self::json_val(status, &json!({ "error": msg.into() }))
    }
}

fn split_path_query(raw: &str) -> (&str, BTreeMap<String, String>) {
    let (path, qs) = raw.split_once('?').unwrap_or((raw, ""));
    let mut params = BTreeMap::new();
    for pair in qs.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        params.insert(
            percent_decode_str(k).decode_utf8_lossy().into_owned(),
            percent_decode_str(v).decode_utf8_lossy().into_owned(),
        );
    }
    (path, params)
}

fn handle_rest_endpoint(
    state: &GrpcWebState,
    method: &str,
    raw_target: &str,
    body: &[u8],
) -> HttpPlainResponse {
    if method.eq_ignore_ascii_case("OPTIONS") {
        return HttpPlainResponse {
            status: 204,
            content_type: "text/plain",
            cache_control: None,
            body: Vec::new(),
        };
    }

    let (path, _query) = split_path_query(raw_target);
    match path {
        "/" => HttpPlainResponse {
            status: 200,
            content_type: "text/html; charset=utf-8",
            cache_control: Some("no-store"),
            body: INDEX_HTML.as_bytes().to_vec(),
        },
        "/api/status" => {
            let stats = state.rpc_stats.snapshot();
            let g = state.mu.lock().unwrap();
            HttpPlainResponse::json_val(
                200,
                &json!({
                    "grpc": state.grpc_addr,
                    "http": state.listen,
                    "listen": state.listen,
                    "samePort": true,
                    "userAgent": grpcweb_user_agent(),
                    "defaultConfig": state.default_config,
                    "core": g.last_core,
                    "proxies": g.last_groups,
                    "main": g.last_main,
                    "openURL": display_url(&state.listen),
                    "settings": g.settings,
                    "grpcStats": stats,
                    "system": g.last_system,
                    "rpcCatalog": CORE_RPC_CATALOG,
                }),
            )
        }
        "/api/settings" => match method {
            "GET" => {
                let st = state.mu.lock().unwrap().settings.clone();
                HttpPlainResponse::json_val(200, &serde_json::to_value(st).unwrap_or_default())
            }
            "POST" => {
                let req: UiSettings = match serde_json::from_slice(body) {
                    Ok(r) => r,
                    Err(e) => return HttpPlainResponse::error_json(400, e.to_string()),
                };
                let copy = {
                    let mut g = state.mu.lock().unwrap();
                    if req.mixed_port > 0 {
                        g.settings.mixed_port = req.mixed_port;
                    }
                    if !req.service_mode.is_empty() {
                        g.settings.service_mode = req.service_mode;
                    }
                    if !req.chain.is_empty() {
                        g.settings.chain = req.chain;
                    }
                    normalize_service_mode(&mut g.settings);
                    g.settings.clone()
                };
                if let Err(e) = state.apply_hiddify_settings() {
                    return HttpPlainResponse::error_json(500, e);
                }
                HttpPlainResponse::json_method(
                    state,
                    "ChangeHiddifySettings",
                    &serde_json::to_value(copy).unwrap_or_default(),
                )
            }
            _ => HttpPlainResponse::error_json(405, "method not allowed"),
        },
        "/api/resolve" => {
            let cfg = extract_string_field(body, "config");
            match state.resolve_and_parse(&cfg) {
                Ok(out) => HttpPlainResponse::json_method(
                    state,
                    "Parse",
                    &serde_json::to_value(out).unwrap_or_default(),
                ),
                Err(e) => HttpPlainResponse::error_json(500, e),
            }
        }
        "/api/start" => handle_lifecycle_action(state, "Start", &extract_string_field(body, "config")),
        "/api/restart" => handle_lifecycle_action(state, "Restart", &extract_string_field(body, "config")),
        "/api/hotreload" => handle_lifecycle_action(state, "HotReload", &extract_string_field(body, "config")),
        "/api/stop" => match grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/Stop",
            &[],
            Duration::from_secs(15),
        )
        .and_then(|b| pb::decode_core_info(&b))
        {
            Ok(val) => HttpPlainResponse::json_method(state, "Stop", &val),
            Err(e) => HttpPlainResponse::error_json(500, e),
        },
        "/api/select" => {
            let v: Value = match serde_json::from_slice(body) {
                Ok(v) => v,
                Err(e) => return HttpPlainResponse::error_json(400, e.to_string()),
            };
            let group_tag = v.get("groupTag").and_then(Value::as_str).unwrap_or("");
            let outbound_tag = v.get("outboundTag").and_then(Value::as_str).unwrap_or("");
            let req = pb::encode_select_outbound_request(group_tag, outbound_tag);
            match grpc_call_unary(
                &state.grpc_addr,
                "/hcore.Core/SelectOutbound",
                &req,
                Duration::from_secs(10),
            )
            .and_then(|b| pb::decode_common_response(&b))
            {
                Ok(val) => HttpPlainResponse::json_method(state, "SelectOutbound", &val),
                Err(e) => HttpPlainResponse::error_json(500, e),
            }
        }
        "/api/urltest-active" => match grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/UrlTestActive",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_common_response(&b))
        {
            Ok(val) => HttpPlainResponse::json_method(state, "UrlTestActive", &val),
            Err(e) => HttpPlainResponse::error_json(500, e),
        },
        "/api/urltest" => {
            let tag = extract_string_field(body, "tag");
            let req = pb::encode_urltest_request(&tag);
            match grpc_call_unary(
                &state.grpc_addr,
                "/hcore.Core/UrlTest",
                &req,
                Duration::from_secs(60),
            )
            .and_then(|b| pb::decode_common_response(&b))
            {
                Ok(val) => HttpPlainResponse::json_method(state, "UrlTest", &val),
                Err(e) => HttpPlainResponse::error_json(500, e),
            }
        }
        "/api/rpc" => handle_generic_rpc(state, method, body),
        _ => HttpPlainResponse {
            status: 404,
            content_type: "text/plain; charset=utf-8",
            cache_control: None,
            body: b"404 page not found\n".to_vec(),
        },
    }
}

fn extract_string_field(body: &[u8], key: &str) -> String {
    if body.is_empty() {
        return String::new();
    }
    serde_json::from_slice::<Value>(body)
        .ok()
        .and_then(|v| v.get(key).and_then(Value::as_str).map(str::to_string))
        .unwrap_or_default()
}

fn handle_lifecycle_action(state: &GrpcWebState, action: &str, config_input: &str) -> HttpPlainResponse {
    if let Err(e) = state.apply_hiddify_settings() {
        return HttpPlainResponse::error_json(500, e);
    }
    let (need, blocked) = match state.need_admin_check() {
        Ok(r) => r,
        Err(e) => return HttpPlainResponse::error_json(500, e),
    };
    if blocked {
        return HttpPlainResponse::json_method(
            state,
            "NeedAdminBgService",
            &json!({
                "blocked": true,
                "reason": "NeedAdminBgService",
                "needAdmin": need,
            }),
        );
    }

    let (content, resolved) = if action == "Start" {
        match state.resolve_and_parse(config_input) {
            Ok(r) => {
                let c = if !r.parsed.is_empty() { r.parsed.clone() } else { r.raw.clone() };
                (c, Some(r))
            }
            Err(e) => return HttpPlainResponse::error_json(500, e),
        }
    } else {
        match state.resolve_config_body(config_input) {
            Ok(r) => r,
            Err(e) => return HttpPlainResponse::error_json(500, e),
        }
    };

    let req_pb = pb::encode_start_request(&content, "grpcweb");
    match action {
        "Start" => match grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/Start",
            &req_pb,
            Duration::from_secs(90),
        )
        .and_then(|b| pb::decode_core_info(&b))
        {
            Ok(out) => {
                state.mu.lock().unwrap().last_config = content;
                HttpPlainResponse::json_method(
                    state,
                    "Start",
                    &json!({ "start": out, "resolved": resolved, "needAdmin": need }),
                )
            }
            Err(e) => HttpPlainResponse::error_json(500, e),
        },
        "Restart" => match grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/Restart",
            &req_pb,
            Duration::from_secs(120),
        )
        .and_then(|b| pb::decode_core_info(&b))
        {
            Ok(out) => {
                state.mu.lock().unwrap().last_config = content;
                HttpPlainResponse::json_method(
                    state,
                    "Restart",
                    &json!({ "restart": out, "resolved": resolved, "needAdmin": need }),
                )
            }
            Err(e) => HttpPlainResponse::error_json(500, e),
        },
        "HotReload" => match grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/HotReload",
            &req_pb,
            Duration::from_secs(120),
        )
        .and_then(|b| pb::decode_core_info(&b))
        {
            Ok(out) => {
                state.mu.lock().unwrap().last_config = content;
                HttpPlainResponse::json_method(
                    state,
                    "HotReload",
                    &json!({
                        "hotReload": out,
                        "resolved": resolved,
                        "fallback": "none",
                        "needAdmin": need,
                    }),
                )
            }
            Err(hot_err) => match grpc_call_unary(
                &state.grpc_addr,
                "/hcore.Core/Restart",
                &req_pb,
                Duration::from_secs(120),
            )
            .and_then(|b| pb::decode_core_info(&b))
            {
                Ok(restart_out) => {
                    state.mu.lock().unwrap().last_config = content;
                    HttpPlainResponse::json_method(
                        state,
                        "Restart",
                        &json!({
                            "hotReloadError": hot_err,
                            "fallback": "restart",
                            "restart": restart_out,
                            "resolved": resolved,
                            "needAdmin": need,
                        }),
                    )
                }
                Err(restart_err) => HttpPlainResponse::error_json(
                    500,
                    format!("hot reload failed ({hot_err}); restart also failed: {restart_err}"),
                ),
            },
        },
        _ => HttpPlainResponse::error_json(400, format!("unknown action {action}")),
    }
}

fn handle_generic_rpc(state: &GrpcWebState, http_method: &str, body: &[u8]) -> HttpPlainResponse {
    if http_method != "POST" {
        return HttpPlainResponse::error_json(405, "method not allowed");
    }
    let env_val: Value = match serde_json::from_slice(body) {
        Ok(v) => v,
        Err(e) => return HttpPlainResponse::error_json(400, e.to_string()),
    };
    let rpc_method = env_val.get("method").and_then(Value::as_str).unwrap_or("");
    let inner_body = env_val.get("body").cloned().unwrap_or(Value::Null);
    let raw_body_len = if inner_body.is_null() {
        0
    } else {
        serde_json::to_vec(&inner_body).map(|b| b.len()).unwrap_or(0)
    };
    state.rpc_stats.note(rpc_method, raw_body_len);

    match rpc_method {
        "GetSystemInfo" => grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/GetSystemInfo",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_system_info(&b))
        .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
        .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "GetSystemProxyStatus" => grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/GetSystemProxyStatus",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_system_proxy_status(&b))
        .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
        .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "GetLANIP" => grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/GetLANIP",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_lan_ip(&b))
        .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
        .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "UrlTestActive" => grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/UrlTestActive",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_common_response(&b))
        .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
        .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "Stop" => grpc_call_unary(
            &state.grpc_addr,
            "/hcore.Core/Stop",
            &[],
            Duration::from_secs(60),
        )
        .and_then(|b| pb::decode_core_info(&b))
        .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
        .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "Start" | "StartService" | "Restart" | "HotReload" => {
            let cfg = inner_body
                .get("config")
                .and_then(Value::as_str)
                .unwrap_or("");
            if let Err(e) = state.apply_hiddify_settings() {
                return HttpPlainResponse::error_json(500, e);
            }
            let (need, blocked) = match state.need_admin_check() {
                Ok(r) => r,
                Err(e) => return HttpPlainResponse::error_json(500, e),
            };
            if blocked {
                return HttpPlainResponse::json_method(
                    state,
                    "NeedAdminBgService",
                    &json!({ "blocked": true, "reason": "NeedAdminBgService", "needAdmin": need }),
                );
            }
            let (content, resolved) = match state.resolve_config_body(cfg) {
                Ok(r) => r,
                Err(e) => return HttpPlainResponse::error_json(500, e),
            };
            let req_pb = pb::encode_start_request(&content, "grpcweb");
            let path = format!("/hcore.Core/{rpc_method}");
            match grpc_call_unary(&state.grpc_addr, &path, &req_pb, Duration::from_secs(60))
                .and_then(|b| pb::decode_core_info(&b))
            {
                Ok(out) => {
                    state.mu.lock().unwrap().last_config = content;
                    HttpPlainResponse::json_method(
                        state,
                        rpc_method,
                        &json!({ "result": out, "resolved": resolved, "needAdmin": need }),
                    )
                }
                Err(err) if rpc_method == "HotReload" => match grpc_call_unary(
                    &state.grpc_addr,
                    "/hcore.Core/Restart",
                    &req_pb,
                    Duration::from_secs(60),
                )
                .and_then(|b| pb::decode_core_info(&b))
                {
                    Ok(restart_out) => {
                        state.mu.lock().unwrap().last_config = content;
                        HttpPlainResponse::json_method(
                            state,
                            "Restart",
                            &json!({
                                "hotReloadError": err,
                                "fallback": "restart",
                                "restart": restart_out,
                                "resolved": resolved,
                                "needAdmin": need,
                            }),
                        )
                    }
                    Err(re) => HttpPlainResponse::error_json(
                        500,
                        format!("hot reload failed ({err}); restart also failed: {re}"),
                    ),
                },
                Err(e) => HttpPlainResponse::error_json(500, e),
            }
        }
        "SelectOutbound" => {
            let gt = inner_body.get("groupTag").and_then(Value::as_str).unwrap_or("");
            let ot = inner_body.get("outboundTag").and_then(Value::as_str).unwrap_or("");
            let req = pb::encode_select_outbound_request(gt, ot);
            grpc_call_unary(&state.grpc_addr, "/hcore.Core/SelectOutbound", &req, Duration::from_secs(60))
                .and_then(|b| pb::decode_common_response(&b))
                .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
                .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "UrlTest" => {
            let tag = inner_body.get("tag").and_then(Value::as_str).unwrap_or("");
            let req = pb::encode_urltest_request(tag);
            grpc_call_unary(&state.grpc_addr, "/hcore.Core/UrlTest", &req, Duration::from_secs(60))
                .and_then(|b| pb::decode_common_response(&b))
                .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
                .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "SetSystemProxyEnabled" => {
            let en = inner_body
                .get("isEnabled")
                .or_else(|| inner_body.get("is_enabled"))
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let addr = inner_body.get("address").and_then(Value::as_str).unwrap_or("");
            let socks = inner_body
                .get("supportSocks")
                .or_else(|| inner_body.get("support_socks"))
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let req = pb::encode_set_system_proxy_request(en, addr, socks);
            grpc_call_unary(
                &state.grpc_addr,
                "/hcore.Core/SetSystemProxyEnabled",
                &req,
                Duration::from_secs(60),
            )
            .and_then(|b| pb::decode_common_response(&b))
            .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
            .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "GenerateWarpConfig" => {
            let lk = inner_body
                .get("licenseKey")
                .or_else(|| inner_body.get("license_key"))
                .and_then(Value::as_str)
                .unwrap_or("");
            let aid = inner_body
                .get("accountId")
                .or_else(|| inner_body.get("account_id"))
                .and_then(Value::as_str)
                .unwrap_or("");
            let tok = inner_body
                .get("accessToken")
                .or_else(|| inner_body.get("access_token"))
                .and_then(Value::as_str)
                .unwrap_or("");
            let req = pb::encode_warp_request(lk, aid, tok);
            grpc_call_unary(
                &state.grpc_addr,
                "/hcore.Core/GenerateWarpConfig",
                &req,
                Duration::from_secs(60),
            )
            .and_then(|b| pb::decode_warp_response(&b))
            .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
            .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "NeedAdminBgService" => state
            .need_admin_check()
            .map(|(need, _)| HttpPlainResponse::json_method(state, rpc_method, &need))
            .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e)),

        "Parse" => {
            let mut content = inner_body
                .get("content")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let debug = inner_body.get("debug").and_then(Value::as_bool).unwrap_or(false);
            if content.is_empty() {
                content = state.mu.lock().unwrap().last_config.clone();
            }
            let req = pb::encode_parse_request(&content, debug);
            grpc_call_unary(&state.grpc_addr, "/hcore.Core/Parse", &req, Duration::from_secs(60))
                .and_then(|b| pb::decode_parse_response(&b).map(|(_, _, _, v)| v))
                .map(|v| HttpPlainResponse::json_method(state, rpc_method, &v))
                .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "Setup" => HttpPlainResponse::json_method(
            state,
            rpc_method,
            &json!({
                "skipped": true,
                "message": "Setup already ran at harness boot; pass body only for inspection",
                "body": inner_body,
            }),
        ),
        "Close" => {
            let mode = inner_body.get("mode").and_then(Value::as_i64).unwrap_or(0) as i32;
            let req = pb::encode_close_request(mode);
            grpc_call_unary(&state.grpc_addr, "/hcore.Core/Close", &req, Duration::from_secs(60))
                .map(|_| HttpPlainResponse::json_method(state, rpc_method, &json!({})))
                .unwrap_or_else(|e| HttpPlainResponse::error_json(500, e))
        }
        "ChangeHiddifySettings" => match state.apply_hiddify_settings() {
            Ok(()) => {
                let st = state.mu.lock().unwrap().settings.clone();
                HttpPlainResponse::json_method(state, rpc_method, &json!({ "ok": true, "settings": st }))
            }
            Err(e) => HttpPlainResponse::error_json(500, e),
        },
        "EnsureAdminBgService" => HttpPlainResponse::json_method(
            state,
            rpc_method,
            &json!({
                "blocked": true,
                "message": "EnsureAdminBgService is not run from this harness (see NeedAdminBgService)",
            }),
        ),
        other => HttpPlainResponse::error_json(400, format!("unknown method {other:?}")),
    }
}

// ============================================================================
// SSE Streaming & WebSocket `/api/bus`
// ============================================================================

fn write_sse_headers<W: Write>(w: &mut W) -> io::Result<()> {
    w.write_all(
        b"HTTP/1.1 200 OK\r\n\
          Content-Type: text/event-stream; charset=utf-8\r\n\
          Cache-Control: no-cache, no-store, must-revalidate\r\n\
          Connection: keep-alive\r\n\
          X-Accel-Buffering: no\r\n\
          Access-Control-Allow-Origin: *\r\n\
          Access-Control-Allow-Headers: Content-Type\r\n\
          Access-Control-Allow-Methods: GET,POST,OPTIONS\r\n\
          Access-Control-Allow-Private-Network: true\r\n\r\n",
    )?;
    w.flush()
}

fn serve_sse_stream(mut stream: TcpStream, state: &Arc<GrpcWebState>, target: &str) {
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
    if write_sse_headers(&mut stream).is_err() {
        return;
    }
    let (path, query) = split_path_query(target);
    match path {
        "/api/stream/core" => {
            let (sub_id, q) = state.subscribe_core();
            if let Some(cur) = state.mu.lock().unwrap().last_core.clone() {
                if write_sse_event(&mut stream, state, Some("CoreInfoListener"), &cur).is_err() {
                    state.unsubscribe_core(sub_id);
                    return;
                }
            }
            while !state.stop.load(Ordering::Acquire) {
                if let Some(info) = q.recv_timeout(Duration::from_millis(500)) {
                    if write_sse_event(&mut stream, state, Some("CoreInfoListener"), &info).is_err() {
                        break;
                    }
                }
            }
            state.unsubscribe_core(sub_id);
        }
        "/api/stream/proxies" | "/api/stream/main" => {
            let main_only = path == "/api/stream/main";
            let method = if main_only { "MainOutboundsInfo" } else { "OutboundsInfo" };
            let mut last = String::new();
            while !state.stop.load(Ordering::Acquire) {
                let cur = {
                    let g = state.mu.lock().unwrap();
                    if main_only { g.last_main.clone() } else { g.last_groups.clone() }
                };
                if let Some(val) = cur {
                    let s = val.to_string();
                    if s != last {
                        last = s.clone();
                        state.rpc_stats.note(method, s.len());
                        if write!(stream, "data: {s}\n\n").and_then(|_| stream.flush()).is_err() {
                            break;
                        }
                    }
                }
                thread::sleep(Duration::from_millis(300));
            }
        }
        "/api/stream/system" => {
            let mut last = String::new();
            while !state.stop.load(Ordering::Acquire) {
                let cur = state.mu.lock().unwrap().last_system.clone();
                if let Some(val) = cur {
                    let s = val.to_string();
                    if s != last {
                        last = s.clone();
                        state.rpc_stats.note("GetSystemInfoStream", s.len());
                        if write!(stream, "data: {s}\n\n").and_then(|_| stream.flush()).is_err() {
                            break;
                        }
                    }
                }
                thread::sleep(Duration::from_millis(400));
            }
        }
        "/api/stream/grpc-stats" => {
            let mut last = String::new();
            while !state.stop.load(Ordering::Acquire) {
                let s = state.rpc_stats.snapshot().to_string();
                if s != last {
                    last = s.clone();
                    if write!(stream, "data: {s}\n\n").and_then(|_| stream.flush()).is_err() {
                        break;
                    }
                }
                thread::sleep(Duration::from_millis(500));
            }
        }
        "/api/stream/logs" => {
            let lvl = query
                .get("level")
                .and_then(|s| pb::log_level_from_str(s))
                .unwrap_or(2);
            let req = pb::encode_log_request(lvl);
            let _ = grpc_call_streaming(
                &state.grpc_addr,
                "/hcore.Core/LogListener",
                &req,
                None,
                &state.stop,
                |bytes| match pb::decode_log_message(&bytes) {
                    Ok(msg) => write_sse_event(&mut stream, state, Some("LogListener"), &msg).is_ok(),
                    Err(_) => true,
                },
            );
        }
        _ => {}
    }
}

fn write_sse_event<W: Write>(
    w: &mut W,
    state: &GrpcWebState,
    method: Option<&str>,
    val: &Value,
) -> io::Result<()> {
    let s = val.to_string();
    if let Some(m) = method {
        state.rpc_stats.note(m, s.len());
    }
    write!(w, "data: {s}\n\n")?;
    w.flush()
}

fn serve_websocket_bus(mut stream: TcpStream, state: &Arc<GrpcWebState>, ws_key: &str) {
    let accept = websocket_accept_key(ws_key);
    let handshake = format!(
        "HTTP/1.1 101 Switching Protocols\r\n\
         Upgrade: websocket\r\n\
         Connection: Upgrade\r\n\
         Sec-WebSocket-Accept: {accept}\r\n\
         Access-Control-Allow-Origin: *\r\n\r\n"
    );
    if stream.write_all(handshake.as_bytes()).and_then(|_| stream.flush()).is_err() {
        return;
    }

    let Ok(mut writer_stream) = stream.try_clone() else {
        return;
    };
    let _ = writer_stream.set_write_timeout(Some(Duration::from_secs(5)));
    let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));

    let out_q: Arc<DropOldestQueue<Vec<u8>>> = DropOldestQueue::new(256);
    let sess_stop = Arc::new(AtomicBool::new(false));
    let subs: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>> = Arc::new(Mutex::new(HashMap::new()));

    // Writer thread
    let out_q_writer = out_q.clone();
    let sess_stop_writer = sess_stop.clone();
    let state_stop_ref = state.clone();
    let writer_handle = thread::spawn(move || {
        while !sess_stop_writer.load(Ordering::Acquire) && !state_stop_ref.stop.load(Ordering::Acquire) {
            if let Some(frame) = out_q_writer.recv_timeout(Duration::from_millis(300)) {
                if writer_stream.write_all(&frame).and_then(|_| writer_stream.flush()).is_err() {
                    sess_stop_writer.store(true, Ordering::Release);
                    break;
                }
            } else if out_q_writer.is_closed() {
                break;
            }
        }
    });

    let send_envelope = |q: &DropOldestQueue<Vec<u8>>, env_json: Value| {
        if let Ok(bytes) = serde_json::to_vec(&env_json) {
            q.send(ws_encode_frame(0x1, &bytes));
        }
    };

    // Always-on channels (`bus.go:78-82`)
    let _ = start_bus_sub(state, &subs, &out_q, &sess_stop, "CoreInfoListener", &Value::Null);
    let _ = start_bus_sub(state, &subs, &out_q, &sess_stop, "OutboundsInfo", &Value::Null);
    let _ = start_bus_sub(state, &subs, &out_q, &sess_stop, "GrpcStats", &Value::Null);
    send_envelope(&out_q, json!({ "method": "__hello", "data": { "ok": true } }));

    while !sess_stop.load(Ordering::Acquire) && !state.stop.load(Ordering::Acquire) {
        match ws_read_message(&mut stream) {
            Ok(WsInbound::Close) => break,
            Ok(WsInbound::Ping(payload)) => {
                out_q.send(ws_encode_frame(0xA, &payload));
            }
            Ok(WsInbound::Text(txt)) => {
                let Ok(cmd) = serde_json::from_str::<Value>(&txt) else {
                    continue;
                };
                let op = cmd
                    .get("op")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_ascii_lowercase();
                let method = cmd
                    .get("method")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim()
                    .to_string();
                let params = cmd.get("params").cloned().unwrap_or(Value::Null);
                match op.as_str() {
                    "sub" | "subscribe" => {
                        if let Err(e) = start_bus_sub(state, &subs, &out_q, &sess_stop, &method, &params) {
                            send_envelope(&out_q, json!({ "method": method, "error": e }));
                        }
                    }
                    "unsub" | "unsubscribe" => {
                        if let Ok(mut g) = subs.lock() {
                            if let Some(flag) = g.remove(&method) {
                                flag.store(true, Ordering::Release);
                            }
                        }
                    }
                    "ping" => {
                        send_envelope(&out_q, json!({ "method": "__pong", "data": {} }));
                    }
                    other => {
                        send_envelope(&out_q, json!({ "error": format!("unknown op: {other}") }));
                    }
                }
            }
            Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => {
                continue;
            }
            Err(_) => break,
        }
    }

    sess_stop.store(true, Ordering::Release);
    if let Ok(mut g) = subs.lock() {
        for (_, f) in g.drain() {
            f.store(true, Ordering::Release);
        }
    }
    out_q.close();
    let _ = writer_handle.join();
}

fn start_bus_sub(
    state: &Arc<GrpcWebState>,
    subs: &Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    out_q: &Arc<DropOldestQueue<Vec<u8>>>,
    sess_stop: &Arc<AtomicBool>,
    method: &str,
    params: &Value,
) -> Result<(), String> {
    if method.is_empty() {
        return Err("method required".into());
    }
    match method {
        "CoreInfoListener"
        | "OutboundsInfo"
        | "MainOutboundsInfo"
        | "GetSystemInfoStream"
        | "LogListener"
        | "GrpcStats" => {}
        other => return Err(format!("unsupported bus method: {other}")),
    }

    let cancel = Arc::new(AtomicBool::new(false));
    if let Ok(mut g) = subs.lock() {
        if let Some(old) = g.insert(method.to_string(), cancel.clone()) {
            old.store(true, Ordering::Release);
        }
    }

    let st = state.clone();
    let q = out_q.clone();
    let sstop = sess_stop.clone();
    let mname = method.to_string();
    let pcopy = params.clone();

    thread::spawn(move || {
        let stopped = || {
            cancel.load(Ordering::Acquire)
                || sstop.load(Ordering::Acquire)
                || st.stop.load(Ordering::Acquire)
        };
        let push_data = |method_name: &str, data: Value, count_stats: bool| {
            let raw = data.to_string();
            if count_stats {
                st.rpc_stats.note(method_name, raw.len());
            }
            if let Ok(env_bytes) = serde_json::to_vec(&json!({ "method": method_name, "data": data })) {
                q.send(ws_encode_frame(0x1, &env_bytes));
            }
        };

        match mname.as_str() {
            "CoreInfoListener" => {
                let (sub_id, cq) = st.subscribe_core();
                if let Some(cur) = st.mu.lock().unwrap().last_core.clone() {
                    push_data("CoreInfoListener", cur, true);
                }
                while !stopped() {
                    if let Some(info) = cq.recv_timeout(Duration::from_millis(300)) {
                        push_data("CoreInfoListener", info, true);
                    }
                }
                st.unsubscribe_core(sub_id);
            }
            "OutboundsInfo" | "MainOutboundsInfo" => {
                let main_only = mname == "MainOutboundsInfo";
                let mut last = String::new();
                while !stopped() {
                    let cur = {
                        let g = st.mu.lock().unwrap();
                        if main_only { g.last_main.clone() } else { g.last_groups.clone() }
                    };
                    if let Some(val) = cur {
                        let s = val.to_string();
                        if s != last {
                            last = s;
                            push_data(&mname, val, true);
                        }
                    }
                    thread::sleep(Duration::from_millis(300));
                }
            }
            "GetSystemInfoStream" => {
                let mut last = String::new();
                while !stopped() {
                    let cur = st.mu.lock().unwrap().last_system.clone();
                    if let Some(val) = cur {
                        let s = val.to_string();
                        if s != last {
                            last = s;
                            push_data("GetSystemInfoStream", val, true);
                        }
                    }
                    thread::sleep(Duration::from_millis(400));
                }
            }
            "GrpcStats" => {
                let mut last = String::new();
                while !stopped() {
                    let val = st.rpc_stats.snapshot();
                    let s = val.to_string();
                    if s != last {
                        last = s;
                        push_data("GrpcStats", val, false);
                    }
                    thread::sleep(Duration::from_millis(500));
                }
            }
            "LogListener" => {
                let lvl = pcopy
                    .get("level")
                    .and_then(Value::as_str)
                    .and_then(pb::log_level_from_str)
                    .unwrap_or(2);
                let req = pb::encode_log_request(lvl);
                if let Err(err) = grpc_call_streaming(
                    &st.grpc_addr,
                    "/hcore.Core/LogListener",
                    &req,
                    None,
                    &cancel,
                    |bytes| {
                        if let Ok(msg) = pb::decode_log_message(&bytes) {
                            push_data("LogListener", msg, true);
                        }
                        !stopped()
                    },
                ) {
                    if !stopped() {
                        if let Ok(env_bytes) =
                            serde_json::to_vec(&json!({ "method": "LogListener", "error": err }))
                        {
                            q.send(ws_encode_frame(0x1, &env_bytes));
                        }
                    }
                }
            }
            _ => {}
        }
    });

    Ok(())
}

// ============================================================================
// Single-Port Connection Handler (`h2c` gRPC + HTTP/1.1 + WebSocket)
// ============================================================================

#[derive(Default)]
struct H2MuxStream {
    method: String,
    path: String,
    content_type: String,
    header_block: Vec<u8>,
    data: Vec<u8>,
    headers_done: bool,
}

fn handle_client_connection(stream: TcpStream, state: Arc<GrpcWebState>) {
    let _ = stream.set_nodelay(true);
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));

    let mut peek_buf = [0u8; 24];
    if let Ok(n) = stream.peek(&mut peek_buf) {
        if n >= 6 && peek_buf[..n.min(24)].starts_with(b"PRI * ") {
            let _ = serve_h2c_multiplex(stream, state);
            return;
        }
    }
    serve_http1_connection(stream, state);
}

fn serve_h2c_multiplex(mut stream: TcpStream, state: Arc<GrpcWebState>) -> io::Result<()> {
    let mut preface = [0u8; 24];
    stream.read_exact(&mut preface)?;
    if &preface != H2_CLIENT_PREFACE {
        return Ok(());
    }
    write_h2_frame(&mut stream, H2_SETTINGS, 0, 0, &[])?;
    write_h2_frame(&mut stream, H2_WINDOW_UPDATE, 0, 0, &(16u32 << 20).to_be_bytes())?;
    stream.flush()?;
    let _ = stream.set_read_timeout(Some(Duration::from_millis(800)));

    let writer = Arc::new(Mutex::new(stream.try_clone()?));
    let mut dyn_table: Vec<(String, String)> = Vec::new();
    let mut streams: HashMap<u32, H2MuxStream> = HashMap::new();

    while !state.stop.load(Ordering::Acquire) {
        let mut fh = [0u8; 9];
        match stream.read_exact(&mut fh) {
            Ok(()) => {}
            Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => continue,
            Err(_) => break,
        }
        let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
        let ftype = fh[3];
        let flags = fh[4];
        let sid = u32::from_be_bytes([fh[5] & 0x7f, fh[6], fh[7], fh[8]]);
        let mut payload = vec![0u8; len];
        if len > 0 {
            stream.read_exact(&mut payload)?;
        }

        match ftype {
            H2_SETTINGS => {
                if (flags & FLAG_ACK) == 0 {
                    if let Ok(mut w) = writer.lock() {
                        let _ = write_h2_frame(&mut *w, H2_SETTINGS, FLAG_ACK, 0, &[]);
                        let _ = w.flush();
                    }
                }
            }
            H2_PING => {
                if (flags & FLAG_ACK) == 0 && payload.len() == 8 {
                    if let Ok(mut w) = writer.lock() {
                        let _ = write_h2_frame(&mut *w, H2_PING, FLAG_ACK, 0, &payload);
                        let _ = w.flush();
                    }
                }
            }
            H2_GOAWAY => break,
            H2_RST_STREAM => {
                streams.remove(&sid);
            }
            H2_HEADERS if sid > 0 => {
                let mut slice = &payload[..];
                if (flags & FLAG_PADDED) != 0 && !slice.is_empty() {
                    let pad = slice[0] as usize;
                    slice = &slice[1..slice.len().saturating_sub(pad)];
                }
                if (flags & FLAG_PRIORITY) != 0 && slice.len() >= 5 {
                    slice = &slice[5..];
                }
                let entry = streams.entry(sid).or_default();
                entry.header_block.extend_from_slice(slice);
                if (flags & FLAG_END_HEADERS) != 0 {
                    finalize_h2_mux_headers(entry, &mut dyn_table);
                }
                if (flags & FLAG_END_STREAM) != 0 && entry.headers_done {
                    if let Some(done) = streams.remove(&sid) {
                        dispatch_h2_mux_stream(writer.clone(), sid, done, state.clone());
                    }
                }
            }
            H2_CONTINUATION if sid > 0 => {
                if let Some(entry) = streams.get_mut(&sid) {
                    entry.header_block.extend_from_slice(&payload);
                    if (flags & FLAG_END_HEADERS) != 0 {
                        finalize_h2_mux_headers(entry, &mut dyn_table);
                    }
                }
            }
            H2_DATA if sid > 0 => {
                let mut slice = &payload[..];
                if (flags & FLAG_PADDED) != 0 && !slice.is_empty() {
                    let pad = slice[0] as usize;
                    slice = &slice[1..slice.len().saturating_sub(pad)];
                }
                if len > 0 {
                    let inc = (len as u32) & 0x7fff_ffff;
                    if let Ok(mut w) = writer.lock() {
                        let _ = write_h2_frame(&mut *w, H2_WINDOW_UPDATE, 0, 0, &inc.to_be_bytes());
                        let _ = write_h2_frame(&mut *w, H2_WINDOW_UPDATE, 0, sid, &inc.to_be_bytes());
                        let _ = w.flush();
                    }
                }
                if let Some(entry) = streams.get_mut(&sid) {
                    entry.data.extend_from_slice(slice);
                }
                if (flags & FLAG_END_STREAM) != 0 {
                    if let Some(done) = streams.remove(&sid) {
                        dispatch_h2_mux_stream(writer.clone(), sid, done, state.clone());
                    }
                }
            }
            _ => {}
        }
    }
    Ok(())
}

fn finalize_h2_mux_headers(entry: &mut H2MuxStream, dyn_table: &mut Vec<(String, String)>) {
    entry.headers_done = true;
    if let Ok(hdrs) = decode_hpack_headers_stateful(&entry.header_block, dyn_table) {
        for (k, v) in hdrs {
            match k.as_str() {
                ":method" => entry.method = v,
                ":path" => entry.path = v,
                "content-type" => entry.content_type = v,
                _ => {}
            }
        }
    }
    entry.header_block.clear();
}

fn dispatch_h2_mux_stream(
    writer: Arc<Mutex<TcpStream>>,
    sid: u32,
    req: H2MuxStream,
    state: Arc<GrpcWebState>,
) {
    thread::spawn(move || {
        if req.content_type.starts_with("application/grpc") {
            proxy_h2_grpc_stream(&writer, sid, &req, &state);
        } else {
            let resp = handle_rest_endpoint(&state, &req.method, &req.path, &req.data);
            if let Ok(mut w) = writer.lock() {
                let mut hdr = Vec::new();
                encode_hpack_literal(&mut hdr, ":status", &resp.status.to_string());
                encode_hpack_literal(&mut hdr, "content-type", resp.content_type);
                encode_hpack_literal(&mut hdr, "access-control-allow-origin", "*");
                encode_hpack_literal(&mut hdr, "access-control-allow-private-network", "true");
                let end_on_hdr = resp.body.is_empty();
                let _ = write_h2_frame(
                    &mut *w,
                    H2_HEADERS,
                    FLAG_END_HEADERS | if end_on_hdr { FLAG_END_STREAM } else { 0 },
                    sid,
                    &hdr,
                );
                if !end_on_hdr {
                    let chunks: Vec<&[u8]> = resp.body.chunks(16_384).collect();
                    for (i, ch) in chunks.iter().enumerate() {
                        let f = if i + 1 == chunks.len() { FLAG_END_STREAM } else { 0 };
                        let _ = write_h2_frame(&mut *w, H2_DATA, f, sid, ch);
                    }
                }
                let _ = w.flush();
            }
        }
    });
}

fn proxy_h2_grpc_stream(
    writer: &Arc<Mutex<TcpStream>>,
    sid: u32,
    req: &H2MuxStream,
    state: &Arc<GrpcWebState>,
) {
    let pb_in = if req.data.len() >= 5 && req.data[0] == 0 {
        let mlen = u32::from_be_bytes([req.data[1], req.data[2], req.data[3], req.data[4]]) as usize;
        if req.data.len() >= 5 + mlen {
            &req.data[5..5 + mlen]
        } else {
            &[][..]
        }
    } else {
        &[][..]
    };

    let mut sent_headers = false;
    let res = grpc_call_streaming(&state.grpc_addr, &req.path, pb_in, None, &state.stop, |msg| {
        if let Ok(mut w) = writer.lock() {
            if !sent_headers {
                let mut hdr = vec![0x88]; // :status = 200
                encode_hpack_literal(&mut hdr, "content-type", "application/grpc");
                if write_h2_frame(&mut *w, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr).is_err() {
                    return false;
                }
                sent_headers = true;
            }
            let mut framed = Vec::with_capacity(5 + msg.len());
            framed.push(0);
            framed.extend_from_slice(&(msg.len() as u32).to_be_bytes());
            framed.extend_from_slice(&msg);
            for chunk in framed.chunks(16_384) {
                if write_h2_frame(&mut *w, H2_DATA, 0, sid, chunk).is_err() {
                    return false;
                }
            }
            let _ = w.flush();
            true
        } else {
            false
        }
    });

    if let Ok(mut w) = writer.lock() {
        let mut tr = Vec::new();
        if !sent_headers {
            tr.push(0x88);
            encode_hpack_literal(&mut tr, "content-type", "application/grpc");
        }
        match res {
            Ok(()) => encode_hpack_literal(&mut tr, "grpc-status", "0"),
            Err(err) => {
                encode_hpack_literal(&mut tr, "grpc-status", "2");
                let enc = utf8_percent_encode(&err, GRPC_PERCENT_SET).to_string();
                encode_hpack_literal(&mut tr, "grpc-message", &enc);
            }
        }
        let _ = write_h2_frame(&mut *w, H2_HEADERS, FLAG_END_STREAM | FLAG_END_HEADERS, sid, &tr);
        let _ = w.flush();
    }
}

fn serve_http1_connection(stream: TcpStream, state: Arc<GrpcWebState>) {
    let mut reader = BufReader::new(stream);
    let mut req_line = String::new();
    if reader.read_line(&mut req_line).unwrap_or(0) == 0 {
        return;
    }
    let mut parts = req_line.split_whitespace();
    let method = parts.next().unwrap_or("").to_ascii_uppercase();
    let target = parts.next().unwrap_or("/").to_string();

    let mut content_length = 0usize;
    let mut upgrade_ws = false;
    let mut ws_key = String::new();

    loop {
        let mut line = String::new();
        let Ok(n) = reader.read_line(&mut line) else {
            return;
        };
        if n == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            let kt = k.trim();
            let vt = v.trim();
            if kt.eq_ignore_ascii_case("content-length") {
                content_length = vt.parse::<usize>().unwrap_or(0);
            } else if kt.eq_ignore_ascii_case("upgrade") && vt.eq_ignore_ascii_case("websocket") {
                upgrade_ws = true;
            } else if kt.eq_ignore_ascii_case("sec-websocket-key") {
                ws_key = vt.to_string();
            }
        }
    }

    if content_length > (32 << 20) {
        return;
    }
    let mut body = vec![0u8; content_length];
    if content_length > 0 && reader.read_exact(&mut body).is_err() {
        return;
    }

    let mut raw_stream = reader.into_inner();
    let (path, _) = split_path_query(&target);

    if upgrade_ws && path == "/api/bus" && !ws_key.is_empty() {
        serve_websocket_bus(raw_stream, &state, &ws_key);
        return;
    }
    if path.starts_with("/api/stream/") && method == "GET" {
        serve_sse_stream(raw_stream, &state, &target);
        return;
    }

    let resp = handle_rest_endpoint(&state, &method, &target, &body);
    let status_text = match resp.status {
        200 => "OK",
        204 => "No Content",
        400 => "Bad Request",
        404 => "Not Found",
        405 => "Method Not Allowed",
        _ => "Internal Server Error",
    };
    let mut hdr = format!(
        "HTTP/1.1 {} {}\r\n\
         Content-Type: {}\r\n\
         Content-Length: {}\r\n\
         Connection: close\r\n\
         Access-Control-Allow-Origin: *\r\n\
         Access-Control-Allow-Headers: Content-Type\r\n\
         Access-Control-Allow-Methods: GET,POST,OPTIONS\r\n\
         Access-Control-Allow-Private-Network: true\r\n",
        resp.status,
        status_text,
        resp.content_type,
        resp.body.len()
    );
    if let Some(cc) = resp.cache_control {
        hdr.push_str(&format!("Cache-Control: {cc}\r\n"));
    }
    hdr.push_str("\r\n");
    let _ = raw_stream.write_all(hdr.as_bytes());
    if !resp.body.is_empty() {
        let _ = raw_stream.write_all(&resp.body);
    }
    let _ = raw_stream.flush();
}

// ============================================================================
// Server Handle & Local Core Child Process Lifecycle
// ============================================================================

struct LocalCoreChild {
    child: Child,
    _stdin_hold: ChildStdin,
    temp_dir_to_clean: Option<PathBuf>,
}

impl Drop for LocalCoreChild {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        if let Some(dir) = self.temp_dir_to_clean.take() {
            let _ = fs::remove_dir_all(dir);
        }
    }
}

pub struct RunningGrpcWebServer {
    pub listen_addr: SocketAddr,
    pub grpc_addr: String,
    state: Arc<GrpcWebState>,
    accept_handle: Option<JoinHandle<()>>,
    watcher_handles: Vec<JoinHandle<()>>,
    local_core: Option<LocalCoreChild>,
}

impl RunningGrpcWebServer {
    pub fn open_url(&self) -> String {
        display_url(&self.listen_addr.to_string())
    }

    pub fn stop(&mut self) {
        if !self.state.stop.swap(true, Ordering::AcqRel) {
            if !self.state.connect_only {
                let _ = grpc_call_unary(
                    &self.state.grpc_addr,
                    "/hcore.Core/Stop",
                    &[],
                    Duration::from_secs(2),
                );
            }
            let _ = TcpStream::connect_timeout(
                &SocketAddr::from(([127, 0, 0, 1], self.listen_addr.port())),
                Duration::from_millis(150),
            );
        }
        if let Some(h) = self.accept_handle.take() {
            let _ = h.join();
        }
        for h in self.watcher_handles.drain(..) {
            let _ = h.join();
        }
        self.local_core.take();
    }
}

impl Drop for RunningGrpcWebServer {
    fn drop(&mut self) {
        self.stop();
    }
}

fn discover_core_binary(explicit: &str) -> Result<PathBuf, String> {
    if !explicit.trim().is_empty() {
        let p = PathBuf::from(explicit.trim());
        if p.exists() {
            return Ok(p);
        }
        return Err(format!("core binary not found at {}", p.display()));
    }
    if let Ok(env_bin) = env::var("HIDDIFY_CLI_BIN") {
        let p = PathBuf::from(env_bin.trim());
        if p.exists() {
            return Ok(p);
        }
    }
    let names: &[&str] = if cfg!(windows) {
        &["HiddifyCore.exe", "HiddifyCli.exe"]
    } else {
        &["HiddifyCli", "hiddify-core"]
    };
    if let Ok(exe) = env::current_exe() {
        if let Some(dir) = exe.parent() {
            for n in names {
                let c = dir.join(n);
                if c.exists() {
                    return Ok(c);
                }
            }
        }
    }
    for n in names {
        let b = Path::new("bin").join(n);
        if b.exists() {
            return Ok(b);
        }
    }
    Err("local HiddifyCli binary not found (build `make cli`, set --core-bin, or use --connect --grpc host:port)".into())
}

fn spawn_local_core(
    workdir_opt: &str,
    core_bin_opt: &str,
    mixed_port: u16,
    clash_api_port: u16,
) -> Result<(String, LocalCoreChild), String> {
    let (dir, clean_on_drop) = if workdir_opt.trim().is_empty() {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let d = env::temp_dir().join(format!("hiddify-grpcweb-{nanos}-{}", std::process::id()));
        fs::create_dir_all(&d).map_err(|e| e.to_string())?;
        (d, Some(d_clone_path(&env::temp_dir(), nanos)))
    } else {
        let d = PathBuf::from(workdir_opt.trim());
        fs::create_dir_all(&d).map_err(|e| e.to_string())?;
        (d, None)
    };
    let clean_path = if clean_on_drop.is_some() {
        Some(dir.clone())
    } else {
        None
    };

    for sub in ["data", "configs"] {
        fs::create_dir_all(dir.join(sub)).map_err(|e| e.to_string())?;
    }

    let core_bin = discover_core_binary(core_bin_opt)?;
    let core_port = free_loopback_port(17078);
    let grpc_addr = format!("127.0.0.1:{core_port}");
    let dir_str = dir.to_string_lossy().into_owned();

    let mut child = Command::new(&core_bin)
        .args([
            "core",
            "--base-dir",
            &dir_str,
            "--working-dir",
            &dir_str,
            "--temp-dir",
            &dir_str,
            "--listen",
            &grpc_addr,
            "--mode",
            "3", // SetupMode_GRPC_NORMAL_INSECURE
            "--owner-pid",
            &std::process::id().to_string(),
            "--debug",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .map_err(|e| format!("spawn {}: {e}", core_bin.display()))?;

    let stdin_hold = child.stdin.take().ok_or("missing child stdin")?;
    if let Some(stdout) = child.stdout.take() {
        let mut br = BufReader::new(stdout);
        let mut first_line = String::new();
        let _ = br.read_line(&mut first_line);
        if let Some(reason) = first_line.strip_prefix("HIDDIFY_CORE_ERROR ") {
            let _ = child.kill();
            return Err(format!("setup local core: {}", reason.trim()));
        }
    }

    let init_settings = format!(
        r#"{{"mixed-port":{mixed_port},"tproxy-port":0,"redirect-port":0,"direct-port":0,"clash-api-port":{clash_api_port},"enable-clash-api":true,"log-level":"warn"}}"#
    );
    let req = pb::encode_change_settings_request(&init_settings);
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        match grpc_call_unary(
            &grpc_addr,
            "/hcore.Core/ChangeHiddifySettings",
            &req,
            Duration::from_secs(3),
        ) {
            Ok(_) => break,
            Err(e) if Instant::now() >= deadline => {
                let _ = child.kill();
                return Err(format!("setup local core ChangeHiddifySettings: {e}"));
            }
            Err(_) => thread::sleep(Duration::from_millis(50)),
        }
    }

    Ok((
        grpc_addr,
        LocalCoreChild {
            child,
            _stdin_hold: stdin_hold,
            temp_dir_to_clean: clean_path,
        },
    ))
}

fn d_clone_path(base: &Path, nanos: u128) -> PathBuf {
    base.join(format!("hiddify-grpcweb-{nanos}-{}", std::process::id()))
}

pub fn start_grpcweb_server(opts: &GrpcWebOptions) -> Result<RunningGrpcWebServer, String> {
    let listen_str = if opts.listen.trim().is_empty() {
        "0.0.0.0:18088".to_string()
    } else {
        opts.listen.trim().to_string()
    };
    let mixed_port = if opts.mixed_port == 0 { 12334 } else { opts.mixed_port };
    let clash_api_port = free_loopback_port(16756);

    let (grpc_addr, local_core) = if opts.connect_only {
        if opts.grpc_addr.trim().is_empty() {
            return Err("--connect requires --grpc host:port".into());
        }
        (opts.grpc_addr.trim().to_string(), None)
    } else {
        let (addr, child) = spawn_local_core(
            &opts.workdir,
            &opts.core_bin,
            mixed_port,
            clash_api_port,
        )?;
        (addr, Some(child))
    };

    let listener = TcpListener::bind(&listen_str)
        .map_err(|e| format!("listen {listen_str}: {e}"))?;
    let bound_addr = listener.local_addr().map_err(|e| e.to_string())?;
    let _ = listener.set_nonblocking(true);

    let state = GrpcWebState::new(
        bound_addr.to_string(),
        grpc_addr.clone(),
        opts.config_path.clone(),
        mixed_port,
        clash_api_port,
        opts.connect_only,
    );

    let watcher_handles = spawn_watchers(&state);
    let accept_state = state.clone();
    let accept_handle = thread::spawn(move || {
        while !accept_state.stop.load(Ordering::Acquire) {
            match listener.accept() {
                Ok((stream, _)) => {
                    let _ = stream.set_nonblocking(false);
                    let st = accept_state.clone();
                    thread::spawn(move || handle_client_connection(stream, st));
                }
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(25));
                }
                Err(_) => break,
            }
        }
    });

    Ok(RunningGrpcWebServer {
        listen_addr: bound_addr,
        grpc_addr,
        state,
        accept_handle: Some(accept_handle),
        watcher_handles,
        local_core,
    })
}

// Global C-ABI handle registry (`hiddify_net_grpcweb_start_json` / `hiddify_net_grpcweb_stop`)
static GRPCWEB_REGISTRY: Mutex<Option<HashMap<u64, RunningGrpcWebServer>>> = Mutex::new(None);
static NEXT_GRPCWEB_HANDLE: AtomicU64 = AtomicU64::new(1);

pub fn start_grpcweb_handle(opts: &GrpcWebOptions) -> Result<(u64, String, String), String> {
    let srv = start_grpcweb_server(opts)?;
    let listen = srv.listen_addr.to_string();
    let open = srv.open_url();
    let id = NEXT_GRPCWEB_HANDLE.fetch_add(1, Ordering::Relaxed);
    let mut reg = GRPCWEB_REGISTRY.lock().unwrap();
    reg.get_or_insert_with(HashMap::new).insert(id, srv);
    Ok((id, listen, open))
}

pub fn stop_grpcweb_handle(handle: u64) -> bool {
    let mut reg = GRPCWEB_REGISTRY.lock().unwrap();
    if let Some(map) = reg.as_mut() {
        if let Some(mut srv) = map.remove(&handle) {
            srv.stop();
            return true;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    fn frame_grpc_msg(pb_payload: &[u8]) -> Vec<u8> {
        let mut f = Vec::with_capacity(5 + pb_payload.len());
        f.push(0);
        f.extend_from_slice(&(pb_payload.len() as u32).to_be_bytes());
        f.extend_from_slice(pb_payload);
        f
    }

    fn encode_core_info_pb(state_code: i32, msg_type: i32, msg: &str) -> Vec<u8> {
        let mut out = Vec::new();
        pb::encode_i32(1, state_code, &mut out);
        pb::encode_i32(2, msg_type, &mut out);
        pb::encode_string(3, msg, &mut out);
        out
    }

    fn spawn_mock_core_grpc_server(fail_hotreload: bool) -> (SocketAddr, Arc<AtomicBool>, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let restart_calls = Arc::new(AtomicUsize::new(0));
        let stop_clone = stop.clone();
        let restarts_clone = restart_calls.clone();

        let _ = listener.set_nonblocking(true);
        thread::spawn(move || {
            while !stop_clone.load(Ordering::Acquire) {
                let Ok((mut stream, _)) = listener.accept() else {
                    thread::sleep(Duration::from_millis(15));
                    continue;
                };
                let _ = stream.set_nonblocking(false);
                let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
                let stop_conn = stop_clone.clone();
                let rc = restarts_clone.clone();
                thread::spawn(move || {
                    let mut pref = [0u8; 24];
                    if stream.read_exact(&mut pref).is_err() || &pref != H2_CLIENT_PREFACE {
                        return;
                    }
                    let _ = write_h2_frame(&mut stream, H2_SETTINGS, 0, 0, &[]);
                    let _ = stream.flush();

                    let mut dyn_table: Vec<(String, String)> = Vec::new();
                    let mut path = String::new();
                    let mut req_data: Vec<u8> = Vec::new();

                    while !stop_conn.load(Ordering::Acquire) {
                        let mut fh = [0u8; 9];
                        if stream.read_exact(&mut fh).is_err() {
                            break;
                        }
                        let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
                        let ftype = fh[3];
                        let flags = fh[4];
                        let sid = u32::from_be_bytes([fh[5] & 0x7f, fh[6], fh[7], fh[8]]);
                        let mut payload = vec![0u8; len];
                        if len > 0 && stream.read_exact(&mut payload).is_err() {
                            break;
                        }
                        match ftype {
                            H2_SETTINGS if (flags & FLAG_ACK) == 0 => {
                                let _ = write_h2_frame(&mut stream, H2_SETTINGS, FLAG_ACK, 0, &[]);
                                let _ = stream.flush();
                            }
                            H2_HEADERS if sid > 0 => {
                                if let Ok(hdrs) = decode_hpack_headers_stateful(&payload, &mut dyn_table) {
                                    for (k, v) in hdrs {
                                        if k == ":path" {
                                            path = v;
                                        }
                                    }
                                }
                            }
                            H2_DATA if sid > 0 => {
                                req_data.extend_from_slice(&payload);
                                if (flags & FLAG_END_STREAM) != 0 {
                                    let mut hdr = vec![0x88];
                                    encode_hpack_literal(&mut hdr, "content-type", "application/grpc");

                                    if path == "/hcore.Core/HotReload" && fail_hotreload {
                                        encode_hpack_literal(&mut hdr, "grpc-status", "2");
                                        encode_hpack_literal(&mut hdr, "grpc-message", "TUN%20immutable");
                                        let _ = write_h2_frame(
                                            &mut stream,
                                            H2_HEADERS,
                                            FLAG_END_STREAM | FLAG_END_HEADERS,
                                            sid,
                                            &hdr,
                                        );
                                        let _ = stream.flush();
                                        let _ = stream.shutdown(std::net::Shutdown::Write);
                                        let mut drain = [0u8; 64];
                                        let _ = stream.read(&mut drain);
                                        break;
                                    }

                                    let resp_pb = match path.as_str() {
                                        "/hcore.Core/CoreInfoListener" => {
                                            let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                            let d = frame_grpc_msg(&encode_core_info_pb(2, 0, "ok"));
                                            let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &d);
                                            let _ = stream.flush();
                                            while !stop_conn.load(Ordering::Acquire) {
                                                thread::sleep(Duration::from_millis(100));
                                            }
                                            break;
                                        }
                                        "/hcore.Core/OutboundsInfo"
                                        | "/hcore.Core/MainOutboundsInfo"
                                        | "/hcore.Core/GetSystemInfoStream" => {
                                            let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                            let d = frame_grpc_msg(&[]);
                                            let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &d);
                                            let _ = stream.flush();
                                            while !stop_conn.load(Ordering::Acquire) {
                                                thread::sleep(Duration::from_millis(100));
                                            }
                                            break;
                                        }
                                        "/hcore.Core/Parse" => {
                                            let mut p = Vec::new();
                                            pb::encode_i32(1, 0, &mut p); // ResponseCode_OK
                                            pb::encode_string(2, r#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#, &mut p);
                                            p
                                        }
                                        "/hcore.Core/Restart" => {
                                            rc.fetch_add(1, Ordering::SeqCst);
                                            encode_core_info_pb(2, 0, "restarted")
                                        }
                                        "/hcore.Core/Start" | "/hcore.Core/ChangeHiddifySettings" | "/hcore.Core/Stop" => {
                                            encode_core_info_pb(2, 0, "")
                                        }
                                        "/hcore.Core/NeedAdminBgService" => Vec::new(), // decision = 0 (NO)
                                        "/hcore.Core/GetLANIP" => {
                                            let mut p = Vec::new();
                                            pb::encode_string(1, "192.168.1.50", &mut p);
                                            p
                                        }
                                        _ => Vec::new(),
                                    };

                                    let _ = write_h2_frame(&mut stream, H2_HEADERS, FLAG_END_HEADERS, sid, &hdr);
                                    let framed = frame_grpc_msg(&resp_pb);
                                    let _ = write_h2_frame(&mut stream, H2_DATA, 0, sid, &framed);
                                    let mut tr = Vec::new();
                                    encode_hpack_literal(&mut tr, "grpc-status", "0");
                                    let _ = write_h2_frame(
                                        &mut stream,
                                        H2_HEADERS,
                                        FLAG_END_STREAM | FLAG_END_HEADERS,
                                        sid,
                                        &tr,
                                    );
                                    let _ = stream.flush();
                                    let _ = stream.shutdown(std::net::Shutdown::Write);
                                    let mut drain = [0u8; 64];
                                    let _ = stream.read(&mut drain);
                                    break;
                                }
                            }
                            _ => {}
                        }
                    }
                });
            }
        });

        (addr, stop, restart_calls)
    }

    fn http_exchange(addr: SocketAddr, raw_req: &str) -> (String, String) {
        let mut s = TcpStream::connect(addr).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        s.write_all(raw_req.as_bytes()).unwrap();
        s.flush().unwrap();
        let mut out = Vec::new();
        let _ = s.read_to_end(&mut out);
        let text = String::from_utf8_lossy(&out).into_owned();
        let (hdr, body) = text.split_once("\r\n\r\n").unwrap_or((&text, ""));
        (hdr.to_string(), body.to_string())
    }

    #[test]
    fn sha1_and_rfc6455_websocket_accept_match_spec_vectors() {
        let abc = sha1_digest(b"abc");
        assert_eq!(
            abc,
            [
                0xa9, 0x99, 0x3e, 0x36, 0x47, 0x06, 0x81, 0x6a, 0xba, 0x3e, 0x25, 0x71, 0x78, 0x50,
                0xc2, 0x6c, 0x9c, 0xd0, 0xd8, 0x9d
            ]
        );
        assert_eq!(
            websocket_accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        );
    }

    #[test]
    fn connect_only_requires_grpc_flag() {
        let err = match start_grpcweb_server(&GrpcWebOptions {
            connect_only: true,
            grpc_addr: String::new(),
            ..Default::default()
        }) {
            Ok(_) => panic!("expected error when --grpc is omitted"),
            Err(e) => e,
        };
        assert_eq!(err, "--connect requires --grpc host:port");
    }

    #[test]
    fn end_to_end_http_ws_h2c_passthrough_and_hotreload_fallback() {
        let (mock_grpc, mock_stop, restart_calls) = spawn_mock_core_grpc_server(true);
        let mut gw = start_grpcweb_server(&GrpcWebOptions {
            listen: "127.0.0.1:0".into(),
            grpc_addr: mock_grpc.to_string(),
            connect_only: true,
            config_path: "/tmp/demo.json".into(),
            mixed_port: 12334,
            ..Default::default()
        })
        .unwrap();

        // Wait briefly for CoreInfoListener watcher to populate `STARTED`.
        let wait_dl = Instant::now() + Duration::from_secs(3);
        while Instant::now() < wait_dl {
            let (_, body) = http_exchange(
                gw.listen_addr,
                "GET /api/status HTTP/1.1\r\nHost: localhost\r\n\r\n",
            );
            if body.contains(r#""coreState":"STARTED""#) {
                break;
            }
            thread::sleep(Duration::from_millis(40));
        }

        // 1. Embedded HTML + Cache-Control: no-store + CORS preflight
        let (hdr, html) = http_exchange(gw.listen_addr, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
        assert!(hdr.contains("200 OK"));
        assert!(hdr.to_ascii_lowercase().contains("cache-control: no-store"));
        assert!(html.contains("<html") || html.contains("<!doctype html") || html.contains("<!DOCTYPE html"));

        let (opt_hdr, _) = http_exchange(
            gw.listen_addr,
            "OPTIONS /api/start HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        assert!(opt_hdr.contains("204 No Content"));
        assert!(opt_hdr.to_ascii_lowercase().contains("access-control-allow-private-network: true"));

        // 2. Settings mode & chain normalization
        let settings_body = r#"{"mixedPort":15555,"serviceMode":"vpn","chain":"extra_security_warp_auto"}"#;
        let (_, st_resp) = http_exchange(
            gw.listen_addr,
            &format!(
                "POST /api/settings HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
                settings_body.len(),
                settings_body
            ),
        );
        let st_json: Value = serde_json::from_str(&st_resp).unwrap();
        assert_eq!(st_json["enableTun"], json!(true));
        assert_eq!(st_json["mixedPort"], json!(15555));

        // 3. HotReload failure automatically falls back to Restart
        let hr_body = r#"{"config":"vless://example"}"#;
        let (_, hr_resp) = http_exchange(
            gw.listen_addr,
            &format!(
                "POST /api/hotreload HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
                hr_body.len(),
                hr_body
            ),
        );
        let hr_json: Value = serde_json::from_str(&hr_resp).unwrap();
        assert_eq!(hr_json["fallback"], json!("restart"));
        assert_eq!(hr_json["hotReloadError"], json!("TUN immutable"));
        assert_eq!(restart_calls.load(Ordering::SeqCst), 1);

        // 4. Single-port `h2c` gRPC passthrough on the SAME `gw.listen_addr`!
        let lan_pb = grpc_call_unary(
            &gw.listen_addr.to_string(),
            "/hcore.Core/GetLANIP",
            &[],
            Duration::from_secs(3),
        )
        .unwrap();
        assert_eq!(pb::decode_lan_ip(&lan_pb).unwrap()["ip"], json!("192.168.1.50"));

        // 5. WebSocket `/api/bus` handshake + `__hello` + `ping -> __pong`
        let mut ws = TcpStream::connect(gw.listen_addr).unwrap();
        ws.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        ws.write_all(
            b"GET /api/bus HTTP/1.1\r\n\
              Host: localhost\r\n\
              Upgrade: websocket\r\n\
              Connection: Upgrade\r\n\
              Sec-WebSocket-Version: 13\r\n\
              Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
        )
        .unwrap();
        let mut br = BufReader::new(ws);
        let mut hs = String::new();
        loop {
            let mut l = String::new();
            br.read_line(&mut l).unwrap();
            hs.push_str(&l);
            if l == "\r\n" {
                break;
            }
        }
        assert!(hs.contains("101 Switching Protocols"));

        // Send masked client text frame: `{"op":"ping"}`
        let ping_json = br#"{"op":"ping"}"#;
        let mask = [0x12u8, 0x34, 0x56, 0x78];
        let mut client_frame = vec![0x81, 0x80 | (ping_json.len() as u8)];
        client_frame.extend_from_slice(&mask);
        for (i, b) in ping_json.iter().enumerate() {
            client_frame.push(b ^ mask[i & 3]);
        }
        br.get_mut().write_all(&client_frame).unwrap();
        br.get_mut().flush().unwrap();

        let mut saw_hello = false;
        let mut saw_pong = false;
        for _ in 0..8 {
            if let Ok(WsInbound::Text(msg)) = ws_read_message(&mut br) {
                if msg.contains(r#""method":"__hello""#) {
                    saw_hello = true;
                }
                if msg.contains(r#""method":"__pong""#) {
                    saw_pong = true;
                }
                if saw_hello && saw_pong {
                    break;
                }
            }
        }
        assert!(saw_hello, "expected __hello on /api/bus");
        assert!(saw_pong, "expected __pong on /api/bus");

        gw.stop();
        mock_stop.store(true, Ordering::Release);
    }
}
