//! Thin adapter delegating Xray JSON -> share-link conversion to `hiddify-config-conv::xray`.

use hiddify_config_conv::xray_json_value_to_share_links;
use serde_json::Value;

pub fn xray_json_share_links(parsed: &Value) -> Option<String> {
    let (links, matched) = xray_json_value_to_share_links(parsed);
    if matched && !links.trim().is_empty() {
        Some(links)
    } else {
        None
    }
}
