//! Thin adapter delegating Clash YAML -> sing-box conversion to `hiddify-config-conv::clash`.

use hiddify_config_conv::{clash_yaml_to_singbox_json, ClashParseResult};
use serde_json::Value;

pub enum ClashParseOutcome {
    NotClash,
    Parsed(Value),
    Error(String),
}

pub fn parse_clash_content(content: &str) -> ClashParseOutcome {
    match clash_yaml_to_singbox_json(content.as_bytes()) {
        ClashParseResult::NotClash => ClashParseOutcome::NotClash,
        ClashParseResult::Error(err) => ClashParseOutcome::Error(err),
        ClashParseResult::Converted(raw_json) => match serde_json::from_str::<Value>(&raw_json) {
            Ok(val) => ClashParseOutcome::Parsed(val),
            Err(e) => ClashParseOutcome::Error(format!("[ClashParser] {e}")),
        },
    }
}
