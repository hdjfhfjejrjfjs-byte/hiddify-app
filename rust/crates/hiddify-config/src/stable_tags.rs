//! Exact port of `hiddify-core/v2/config/stable_tags.go`.
//!
//! Keeps proxy tags stable across subscription/profile updates by fingerprinting each user proxy's
//! options (excluding `tag` and `detour`) with SHA-256 over canonical sorted-key JSON, matching
//! Go's `encoding/json.Marshal` byte-for-byte.

use std::collections::{BTreeMap, HashMap, HashSet};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};

use crate::duplicate_names::free_name;

const PREDEFINED_OUTBOUND_TAGS: &[&str] = &[
    "direct §hide§",
    "bypass §hide§",
    "select",
    "lowest",
    "direct-fragment §hide§",
    "extra-security §hide§",
    "unblocker §hide§",
    "direct",
    "bypass",
    "block",
];

const REFERENCE_KEYS: &[&str] = &["detour", "outbounds", "default", "outbound", "final"];

/// A proxy of a profile: its tag and its SHA-256 fingerprint (excluding `tag` and `detour`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProxyItem {
    pub tag: String,
    pub fingerprint: String,
}

/// Result of applying `stable_proxy_tags`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StableTagsResult {
    pub config: Value,
    pub items: Vec<ProxyItem>,
    pub renamed_count: usize,
}

/// Reports whether `(tag, typ)` is a user proxy (exact port of `keep_top.go:isUserProxy`).
pub fn is_user_proxy(tag: &str, typ: &str) -> bool {
    if PREDEFINED_OUTBOUND_TAGS.contains(&tag) {
        return false;
    }
    if tag.contains("§hide§") {
        return false;
    }
    !matches!(typ, "block" | "selector" | "urltest" | "custom" | "dns")
}

/// Extracts `ProxyItem` entries from a sing-box JSON tree (`outbounds` then `endpoints`).
pub fn proxy_items(tree: &Map<String, Value>) -> Vec<ProxyItem> {
    let mut items = Vec::new();
    for key in ["outbounds", "endpoints"] {
        let Some(Value::Array(list)) = tree.get(key) else {
            continue;
        };
        for entry in list {
            let Some(object) = entry.as_object() else {
                continue;
            };
            let tag = object.get("tag").and_then(|v| v.as_str()).unwrap_or("");
            let typ = object.get("type").and_then(|v| v.as_str()).unwrap_or("");
            if tag.is_empty() || !is_user_proxy(tag, typ) {
                continue;
            }
            let mut copied = Map::new();
            for (k, v) in object {
                if k != "tag" && k != "detour" {
                    copied.insert(k.clone(), v.clone());
                }
            }
            let canonical = canonical_go_json(&Value::Object(copied));
            let digest = Sha256::digest(canonical.as_bytes());
            items.push(ProxyItem {
                tag: tag.to_string(),
                fingerprint: hex_lower(&digest),
            });
        }
    }
    items
}

/// Extracts `ProxyItem` entries from a JSON string.
pub fn proxy_items_from_json(config_json: &str) -> Result<Vec<ProxyItem>, String> {
    let val: Value = serde_json::from_str(config_json).map_err(|e| e.to_string())?;
    let Some(obj) = val.as_object() else {
        return Ok(Vec::new());
    };
    Ok(proxy_items(obj))
}

/// Renames proxies in `input` to the tags they had in `previous` when their fingerprints match,
/// updating all references across the config tree (`detour`, `outbounds`, `default`, `outbound`,
/// `final`).
pub fn stable_proxy_tags(mut input: Value, previous: &[ProxyItem]) -> Result<StableTagsResult, String> {
    let Some(tree) = input.as_object_mut() else {
        return Ok(StableTagsResult {
            config: input,
            items: Vec::new(),
            renamed_count: 0,
        });
    };
    let mut items = proxy_items(tree);
    let rename = stable_renaming(previous, &items);
    if rename.is_empty() {
        return Ok(StableTagsResult {
            config: input,
            items,
            renamed_count: 0,
        });
    }
    rename_references(tree, &rename);
    for item in &mut items {
        if let Some(to) = rename.get(&item.tag) {
            item.tag = to.clone();
        }
    }
    let renamed_count = rename.len();
    Ok(StableTagsResult {
        config: input,
        items,
        renamed_count,
    })
}

/// Convenience wrapper accepting raw JSON strings for current config and optional previous config.
pub fn stable_proxy_tags_json(
    config_json: &str,
    previous_config_json: Option<&str>,
) -> Result<StableTagsResult, String> {
    let current: Value = serde_json::from_str(config_json).map_err(|e| e.to_string())?;
    let previous = match previous_config_json {
        Some(prev) if !prev.trim().is_empty() => proxy_items_from_json(prev).unwrap_or_default(),
        _ => Vec::new(),
    };
    stable_proxy_tags(current, &previous)
}

fn stable_renaming(old_items: &[ProxyItem], new_items: &[ProxyItem]) -> HashMap<String, String> {
    let mut old_by_fp: HashMap<&str, Vec<&str>> = HashMap::new();
    for item in old_items {
        old_by_fp
            .entry(item.fingerprint.as_str())
            .or_default()
            .push(item.tag.as_str());
    }
    let mut rename: HashMap<String, String> = HashMap::new();
    let mut taken: HashSet<String> = HashSet::new();
    let mut unmatched: Vec<&str> = Vec::new();

    for item in new_items {
        if let Some(tags) = old_by_fp.get_mut(item.fingerprint.as_str()) {
            if !tags.is_empty() {
                let old_tag = tags.remove(0);
                taken.insert(old_tag.to_string());
                if old_tag != item.tag {
                    rename.insert(item.tag.clone(), old_tag.to_string());
                }
                continue;
            }
        }
        unmatched.push(item.tag.as_str());
    }
    if rename.is_empty() {
        return rename;
    }

    let mut highest = highest_tag_number(&[old_items, new_items]);
    for tag in unmatched {
        if !taken.contains(tag) {
            taken.insert(tag.to_string());
            continue;
        }
        let (base, _, _) = split_numbered_tag(tag);
        let candidate = free_name(base, (highest + 1) as usize, |name| taken.contains(name));
        let (_, new_n, _) = split_numbered_tag(&candidate);
        highest = new_n;
        taken.insert(candidate.clone());
        rename.insert(tag.to_string(), candidate);
    }
    rename
}

fn split_numbered_tag(tag: &str) -> (&str, i64, bool) {
    let Some((base, rest)) = tag.split_once(" § ") else {
        return (tag, 0, false);
    };
    match rest.trim().parse::<i64>() {
        Ok(n) => (base, n, true),
        Err(_) => (base, 0, false),
    }
}

fn highest_tag_number(lists: &[&[ProxyItem]]) -> i64 {
    let mut highest = 0i64;
    for items in lists {
        for item in *items {
            let (_, n, numbered) = split_numbered_tag(&item.tag);
            if numbered && n > highest {
                highest = n;
            }
        }
    }
    highest
}

fn rename_references(tree: &mut Map<String, Value>, rename: &HashMap<String, String>) {
    for key in ["outbounds", "endpoints"] {
        if let Some(Value::Array(list)) = tree.get_mut(key) {
            for entry in list {
                if let Some(obj) = entry.as_object_mut() {
                    if let Some(tag) = obj.get("tag").and_then(|v| v.as_str()) {
                        if let Some(to) = rename.get(tag) {
                            obj.insert("tag".into(), Value::String(to.clone()));
                        }
                    }
                }
            }
        }
    }
    walk_and_rename(tree, rename);
}

fn walk_and_rename(obj: &mut Map<String, Value>, rename: &HashMap<String, String>) {
    let keys: Vec<String> = obj.keys().cloned().collect();
    for key in keys {
        let is_ref = REFERENCE_KEYS.contains(&key.as_str());
        if let Some(field) = obj.get_mut(&key) {
            if is_ref {
                if let Value::String(tag) = field {
                    if let Some(to) = rename.get(tag.as_str()) {
                        *tag = to.clone();
                    }
                    continue;
                }
                if rename_members(field, rename) {
                    continue;
                }
            }
            walk_value_and_rename(field, rename);
        }
    }
}

fn walk_value_and_rename(val: &mut Value, rename: &HashMap<String, String>) {
    match val {
        Value::Object(map) => walk_and_rename(map, rename),
        Value::Array(arr) => {
            for item in arr {
                walk_value_and_rename(item, rename);
            }
        }
        _ => {}
    }
}

fn rename_members(field: &mut Value, rename: &HashMap<String, String>) -> bool {
    let Value::Array(list) = field else {
        return false;
    };
    let mut has_tags = false;
    for item in list {
        if let Value::String(tag) = item {
            has_tags = true;
            if let Some(to) = rename.get(tag.as_str()) {
                *tag = to.clone();
            }
        }
    }
    has_tags
}

/// Serializes `value` identically to Go's `encoding/json.Marshal`:
/// - Object keys sorted lexicographically (UTF-8 byte order)
/// - `<`, `>`, `&` escaped as `\u003c`, `\u003e`, `\u0026`
/// - Compact (no spaces)
fn canonical_go_json(value: &Value) -> String {
    let sorted = sort_value_keys(value);
    let raw = serde_json::to_string(&sorted).unwrap_or_default();
    escape_go_html_json(&raw)
}

fn sort_value_keys(value: &Value) -> Value {
    match value {
        Value::Object(map) => {
            let mut btree: BTreeMap<&String, Value> = BTreeMap::new();
            for (k, v) in map {
                btree.insert(k, sort_value_keys(v));
            }
            let mut out = Map::new();
            for (k, v) in btree {
                out.insert(k.clone(), v);
            }
            Value::Object(out)
        }
        Value::Array(arr) => Value::Array(arr.iter().map(sort_value_keys).collect()),
        other => other.clone(),
    }
}

fn escape_go_html_json(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '<' => out.push_str("\\u003c"),
            '>' => out.push_str("\\u003e"),
            '&' => out.push_str("\\u0026"),
            '\u{2028}' => out.push_str("\\u2028"),
            '\u{2029}' => out.push_str("\\u2029"),
            _ => out.push(ch),
        }
    }
    out
}

fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn keeps_tags_when_reordered_and_assigns_free_number_for_new() {
        let prev = json!({
            "outbounds": [
                {"type": "vless", "tag": "A § 0", "server": "a.example", "server_port": 443},
                {"type": "vless", "tag": "B § 1", "server": "b.example", "server_port": 443}
            ]
        });
        let prev_items = proxy_items(prev.as_object().unwrap());

        let next = json!({
            "outbounds": [
                {"type": "vless", "tag": "New § 0", "server": "new.example", "server_port": 443},
                {"type": "vless", "tag": "A § 1", "server": "a.example", "server_port": 443},
                {"type": "vless", "tag": "B § 2", "server": "b.example", "server_port": 443},
                {"type": "selector", "tag": "select", "outbounds": ["New § 0", "A § 1", "B § 2"]}
            ]
        });

        let res = stable_proxy_tags(next, &prev_items).unwrap();
        let outs = res.config["outbounds"].as_array().unwrap();
        // A keeps "A § 0", B keeps "B § 1", New (whose tag wasn't taken since "New § 0" != "A § 0") keeps "New § 0"
        assert_eq!(outs[0]["tag"], "New § 0");
        assert_eq!(outs[1]["tag"], "A § 0");
        assert_eq!(outs[2]["tag"], "B § 1");
        assert_eq!(outs[3]["outbounds"], json!(["New § 0", "A § 0", "B § 1"]));
    }
}
