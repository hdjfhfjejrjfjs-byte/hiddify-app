//! Input splitting and preprocessing matching `ray2sing/spliter.go`.

use std::sync::OnceLock;

use regex::Regex;

use crate::util::decode_base64_if_needed;

const KNOWN_PREFIXES: &[&str] = &[
    "naive+https://",
    "slipnet-enc://",
    "naive+quic://",
    "hysteria2://",
    "wireguard://",
    "masterdns://",
    "hysteria://",
    "[Interface]",
    "shadowsocks://",
    "shadowquic://",
    "gooserelay://",
    "psiphon://",
    "xtrojan://",
    "xdirect://",
    "strojan://",
    "slipnet://",
    "trojan://",
    "svmess://",
    "svless://",
    "ssconf://",
    "phttps://",
    "mierus://",
    "masque://",
    "direct://",
    "anytls://",
    "juicity://",
    "shadowquic://",
    "aether://",
    "xvmess://",
    "xvless://",
    "vmess://",
    "vless://",
    "socks://",
    "snell://",
    "phttp://",
    "naive://",
    "mieru://",
    "https://",
    "dnstt://",
    "warp://",
    "tuic://",
    "soar://",
    "ovpn://",
    "http://",
    "dnst://",
    "tor://",
    "ssh://",
    "hy2://",
    "awg://",
    "wg://",
    "sq://",
    "ss://",
];

fn split_pattern() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        let mut prefixes: Vec<String> = KNOWN_PREFIXES.iter().map(|p| regex::escape(p)).collect();
        prefixes.sort_by_key(|a| std::cmp::Reverse(a.len()));
        let pat = format!(
            r"(?m)^(?:{}|[a-zA-Z][a-zA-Z0-9+.\-]*://)",
            prefixes.join("|")
        );
        Regex::new(&pat).expect("valid split regex")
    })
}

fn separator_pattern() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(?m)^[ \t]*#?[ \t]*={3,}[ \t]*\r?$").unwrap())
}

fn box_separator_pattern() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"[─━]{3,}").unwrap())
}

fn conf_name_pattern() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?m)^[ \t]*#[ \t]*Name[ \t]*=[ \t]*(.*?)[ \t]*\r?\n[ \t]*\[Interface\]")
            .unwrap()
    })
}

fn is_separator_line(line: &str) -> bool {
    separator_pattern().is_match(line)
}

fn remove_comment_lines(text: &str) -> String {
    text.split('\n')
        .filter(|line| {
            let trimmed = line.trim();
            !trimmed.starts_with('#') && !trimmed.starts_with("//")
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn split_segment_by_prefix(text: &str) -> Vec<String> {
    let re = split_pattern();
    let starts: Vec<usize> = re.find_iter(text).map(|m| m.start()).collect();
    if starts.is_empty() {
        return vec![text.to_string()];
    }
    let mut out = Vec::with_capacity(starts.len());
    for i in 0..starts.len() {
        let start = starts[i];
        let end = if i + 1 < starts.len() {
            starts[i + 1]
        } else {
            text.len()
        };
        out.push(text[start..end].to_string());
    }
    out
}

pub fn split_by_prefix(text: &str) -> Vec<String> {
    let mut result = Vec::new();
    for segment in separator_pattern().split(text) {
        let cleaned = remove_comment_lines(segment);
        result.extend(split_segment_by_prefix(&cleaned));
    }
    result
}

/// Exact port of `spliter.go:expandDecodedConfig`.
pub fn expand_decoded_config(configs: &str) -> Vec<String> {
    let step1 = box_separator_pattern().replace_all(configs, "\n");
    let step2 = conf_name_pattern().replace_all(&step1, "[Interface]\nName = $1");

    let mut configs2: Vec<String> = Vec::new();
    for line in step2.split('\n') {
        if is_separator_line(line) {
            configs2.push(line.to_string());
            continue;
        }
        let (decoded, ok) = decode_base64_if_needed(line);
        let chosen = if ok { decoded } else { line.to_string() };
        for sub in chosen.replace('\r', "\n").split('\n') {
            configs2.push(sub.to_string());
        }
    }

    let joined = configs2.join("\n");
    let new_configs = split_by_prefix(&joined);

    let mut res = Vec::new();
    for c in new_configs {
        let tc = c.trim();
        if tc.is_empty() || tc.starts_with('#') || tc.starts_with('/') {
            continue;
        }
        res.push(tc.to_string());
    }
    res
}
