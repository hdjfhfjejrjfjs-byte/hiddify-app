//! Exact port of `hiddify-core/v2/config/duplicate_names.go` and the sing-box / Clash
//! duplicate-numbering helpers from `parser.go`.

use std::collections::HashMap;

use serde_json::{Map, Value};

/// Tracks repeated names and computes deterministic numbered replacements (`"name § 2"`, ...).
pub struct DuplicateNames {
    renamed: HashMap<String, Vec<String>>,
    ordinal: Vec<usize>,
    names: Vec<String>,
}

/// Numbers repeated names in `names` in order of appearance.
pub fn number_duplicates(names: &[String]) -> (Vec<String>, DuplicateNames) {
    let mut d = DuplicateNames {
        renamed: HashMap::new(),
        ordinal: vec![0; names.len()],
        names: names.to_vec(),
    };
    let mut count: HashMap<String, usize> = HashMap::new();
    for name in names {
        *count.entry(name.clone()).or_insert(0) += 1;
    }
    let mut seen: HashMap<String, usize> = HashMap::new();
    let mut result = vec![String::new(); names.len()];
    for (i, name) in names.iter().enumerate() {
        let n = *seen.get(name).unwrap_or(&0);
        seen.insert(name.clone(), n + 1);
        d.ordinal[i] = n;
        result[i] = name.clone();
        if name.is_empty() || *count.get(name).unwrap_or(&0) < 2 {
            continue;
        }
        if n > 0 {
            let candidate = free_name(name, n + 1, |c| *count.get(c).unwrap_or(&0) != 0);
            count.insert(candidate.clone(), 1);
            result[i] = candidate;
        }
        d.renamed
            .entry(name.clone())
            .or_default()
            .push(result[i].clone());
    }
    (result, d)
}

/// Numbers `name` (`"name § n"`), incrementing from `start` until `!taken(candidate)`.
pub fn free_name<F>(name: &str, mut n: usize, mut taken: F) -> String
where
    F: FnMut(&str) -> bool,
{
    let trimmed = name.trim();
    loop {
        let candidate = format!("{trimmed} § {n}");
        if !taken(&candidate) {
            return candidate;
        }
        n += 1;
    }
}

impl DuplicateNames {
    pub fn has(&self) -> bool {
        !self.renamed.is_empty()
    }

    /// Resolves a detour reference from item `i`.
    pub fn detour(&self, i: usize, r: &str) -> String {
        let Some(items) = self.renamed.get(r) else {
            return r.to_string();
        };
        if r == self.names[i] {
            if self.ordinal[i] > 0 {
                return items[self.ordinal[i] - 1].clone();
            }
            return items[1].clone();
        }
        items[0].clone()
    }

    /// Resolves a group's member list for item `i`.
    pub fn members(&self, i: usize, list: &[String]) -> Vec<String> {
        let mut mentions: HashMap<&str, usize> = HashMap::new();
        for r in list {
            *mentions.entry(r.as_str()).or_insert(0) += 1;
        }
        let mut seen: HashMap<&str, usize> = HashMap::new();
        let mut result = Vec::with_capacity(list.len());
        for r in list {
            let Some(items) = self.renamed.get(r.as_str()) else {
                result.push(r.clone());
                continue;
            };
            let mut n = self.ordinal[i];
            if *mentions.get(r.as_str()).unwrap_or(&0) > 1 {
                n = *seen.get(r.as_str()).unwrap_or(&0);
                seen.insert(r.as_str(), n + 1);
            }
            let idx = n.min(items.len() - 1);
            result.push(items[idx].clone());
        }
        result
    }
}

/// Numbers repeated tags across sing-box `endpoints` and `outbounds` (in that exact order,
/// matching `parser.go:numberSingboxDuplicates(endpoints, outbounds)`).
pub fn number_singbox_duplicates(endpoints: &mut [Value], outbounds: &mut [Value]) {
    let mut names: Vec<String> = Vec::new();
    let mut indices: Vec<(bool, usize)> = Vec::new(); // (is_endpoint, idx)

    for (idx, item) in endpoints.iter().enumerate() {
        if let Some(obj) = item.as_object() {
            names.push(
                obj.get("tag")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string(),
            );
            indices.push((true, idx));
        }
    }
    for (idx, item) in outbounds.iter().enumerate() {
        if let Some(obj) = item.as_object() {
            names.push(
                obj.get("tag")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string(),
            );
            indices.push((false, idx));
        }
    }

    let (renamed, duplicates) = number_duplicates(&names);
    if !duplicates.has() {
        return;
    }

    for (i, (is_ep, idx)) in indices.into_iter().enumerate() {
        let item_val = if is_ep {
            &mut endpoints[idx]
        } else {
            &mut outbounds[idx]
        };
        let Some(obj) = item_val.as_object_mut() else {
            continue;
        };
        apply_singbox_rename(obj, i, &names[i], &renamed[i], &duplicates);
    }
}

fn apply_singbox_rename(
    obj: &mut Map<String, Value>,
    i: usize,
    orig_name: &str,
    new_name: &str,
    duplicates: &DuplicateNames,
) {
    if !orig_name.is_empty() {
        obj.insert("tag".into(), Value::String(new_name.to_string()));
    }
    if let Some(detour) = obj
        .get("detour")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
    {
        let resolved = duplicates.detour(i, &detour);
        obj.insert("detour".into(), Value::String(resolved));
    }
    if let Some(Value::Array(list)) = obj.get_mut("outbounds") {
        let members: Vec<String> = list
            .iter()
            .map(|m| m.as_str().unwrap_or("").to_string())
            .collect();
        let resolved = duplicates.members(i, &members);
        for (slot, member) in list.iter_mut().zip(resolved.into_iter()) {
            *slot = Value::String(member);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn duplicate_detour_and_group_members() {
        let mut endpoints: Vec<Value> = vec![];
        let mut outbounds: Vec<Value> = vec![
            json!({"type": "vless", "tag": "X"}),
            json!({"type": "vless", "tag": "X", "detour": "X"}),
            json!({"type": "selector", "tag": "G", "outbounds": ["X"]}),
            json!({"type": "selector", "tag": "G", "outbounds": ["X"]}),
        ];
        number_singbox_duplicates(&mut endpoints, &mut outbounds);
        assert_eq!(outbounds[0]["tag"], "X");
        assert_eq!(outbounds[1]["tag"], "X § 2");
        assert_eq!(outbounds[1]["detour"], "X");
        assert_eq!(outbounds[2]["tag"], "G");
        assert_eq!(outbounds[2]["outbounds"][0], "X");
        assert_eq!(outbounds[3]["tag"], "G § 2");
        assert_eq!(outbounds[3]["outbounds"][0], "X § 2");
    }
}
