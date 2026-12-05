//! Strict zero-injection validators and network canonicalizers for firewall rules.

use std::collections::BTreeSet;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::str::FromStr;

use crate::model::FirewallError;

/// Standard RFC 1918, link-local, and multicast IPv4 LAN ranges (mirrors Amnezia `300.allowLAN`).
pub const IPV4_LAN_CIDRS: &[&str] = &[
    "10.0.0.0/8",
    "172.16.0.0/12",
    "192.168.0.0/16",
    "169.254.0.0/16",
    "224.0.0.0/4",
    "255.255.255.255/32",
];

/// Standard IPv6 link-local, unique-local, and multicast LAN ranges (mirrors Amnezia `300.allowLAN`).
pub const IPV6_LAN_CIDRS: &[&str] = &["fe80::/10", "fc00::/7", "ff00::/8"];

/// Default sing-box TUN hijack DNS servers (`172.19.0.2`, `fdfe:dcba:9876::2`).
pub const DEFAULT_TUN_DNS_IPS: &[&str] = &["172.19.0.2", "fdfe:dcba:9876::2"];

/// Validated, normalized IP address with CIDR prefix length (`0..=32` for IPv4, `0..=128` for IPv6).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ParsedCidr {
    pub addr: IpAddr,
    pub prefix_len: u8,
}

impl ParsedCidr {
    pub const fn is_ipv4(&self) -> bool {
        matches!(self.addr, IpAddr::V4(_))
    }

    pub const fn is_ipv6(&self) -> bool {
        matches!(self.addr, IpAddr::V6(_))
    }

    pub const fn max_prefix(&self) -> u8 {
        if self.is_ipv4() {
            32
        } else {
            128
        }
    }

    /// Returns the masked network address (`192.168.1.42/24` -> `192.168.1.0`).
    pub fn network_addr(&self) -> IpAddr {
        match self.addr {
            IpAddr::V4(v4) => {
                let bits = u32::from(v4);
                let mask = if self.prefix_len == 0 {
                    0
                } else {
                    u32::MAX << (32 - self.prefix_len)
                };
                IpAddr::V4(Ipv4Addr::from(bits & mask))
            }
            IpAddr::V6(v6) => {
                let bits = u128::from(v6);
                let mask = if self.prefix_len == 0 {
                    0
                } else {
                    u128::MAX << (128 - self.prefix_len)
                };
                IpAddr::V6(Ipv6Addr::from(bits & mask))
            }
        }
    }

    /// Returns the IPv4 subnet mask (`24` -> `255.255.255.0`), or `None` for IPv6.
    pub fn ipv4_mask(&self) -> Option<Ipv4Addr> {
        if !self.is_ipv4() {
            return None;
        }
        let mask = if self.prefix_len == 0 {
            0
        } else {
            u32::MAX << (32 - self.prefix_len)
        };
        Some(Ipv4Addr::from(mask))
    }

    /// Formats as canonical `addr/prefix` (or bare `addr` when single host and `omit_host_prefix` is true).
    pub fn format(&self, omit_host_prefix: bool) -> String {
        let net = self.network_addr();
        if omit_host_prefix && self.prefix_len == self.max_prefix() {
            net.to_string()
        } else {
            format!("{net}/{}", self.prefix_len)
        }
    }

    /// Rejects `/0..=3` catch-all/split routes (`0.0.0.0/0`, `0.0.0.0/1`, `128.0.0.0/1`, `::/0`,
    /// `8000::/1`, `2000::/3`) and unspecified `0.0.0.0`/`::` hosts in bypass tables, while preserving
    /// `224.0.0.0/4`, `fc00::/7`, `10.0.0.0/8`, `ff00::/8`, and `fe80::/10`.
    pub fn is_unsafe_broad_bypass(&self) -> bool {
        if self.prefix_len < 4 {
            return true;
        }
        match self.network_addr() {
            IpAddr::V4(v4) => v4.is_unspecified(),
            IpAddr::V6(v6) => v6.is_unspecified(),
        }
    }
}

/// Strictly parses an IPv4/IPv6 address or CIDR, rejecting whitespace, shell characters, and invalid prefixes.
pub fn parse_ip_or_cidr(raw: &str) -> Result<ParsedCidr, FirewallError> {
    let s = raw.trim();
    if s.is_empty()
        || s.bytes().any(|b| {
            b.is_ascii_whitespace()
                || b.is_ascii_control()
                || matches!(b, b';' | b'\'' | b'"' | b'`' | b'$' | b'|' | b'&' | b'\\')
        })
    {
        return Err(FirewallError::InvalidIpOrCidr(raw.to_string()));
    }

    let unbracketed = if let Some(inner) = s.strip_prefix('[').and_then(|v| v.strip_suffix(']')) {
        inner
    } else {
        s
    };

    if let Some((ip_part, prefix_part)) = unbracketed.split_once('/') {
        if prefix_part.is_empty()
            || prefix_part.len() > 3
            || !prefix_part.bytes().all(|b| b.is_ascii_digit())
            || (prefix_part.len() > 1 && prefix_part.starts_with('0'))
        {
            return Err(FirewallError::InvalidIpOrCidr(raw.to_string()));
        }
        let addr =
            IpAddr::from_str(ip_part).map_err(|_| FirewallError::InvalidIpOrCidr(raw.to_string()))?;
        let prefix: u8 = prefix_part
            .parse()
            .map_err(|_| FirewallError::InvalidIpOrCidr(raw.to_string()))?;
        let max_prefix = if addr.is_ipv4() { 32 } else { 128 };
        if prefix > max_prefix {
            return Err(FirewallError::InvalidIpOrCidr(raw.to_string()));
        }
        Ok(ParsedCidr {
            addr,
            prefix_len: prefix,
        })
    } else {
        let addr = IpAddr::from_str(unbracketed)
            .map_err(|_| FirewallError::InvalidIpOrCidr(raw.to_string()))?;
        let prefix_len = if addr.is_ipv4() { 32 } else { 128 };
        Ok(ParsedCidr { addr, prefix_len })
    }
}

/// Parses, deduplicates, and validates a list of bypass CIDRs/IPs, rejecting unsafe `/0..=3` catch-alls.
pub fn parse_bypass_list(items: &[String]) -> Result<Vec<ParsedCidr>, FirewallError> {
    let mut set = BTreeSet::new();
    for raw in items {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let cidr = parse_ip_or_cidr(trimmed)?;
        if cidr.is_unsafe_broad_bypass() {
            return Err(FirewallError::UnsafeBroadNetwork(trimmed.to_string()));
        }
        set.insert(cidr);
    }
    Ok(set.into_iter().collect())
}

/// Parses and deduplicates explicit blocked CIDRs (`120.blockNets`).
pub fn parse_block_list(items: &[String]) -> Result<Vec<ParsedCidr>, FirewallError> {
    let mut set = BTreeSet::new();
    for raw in items {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        set.insert(parse_ip_or_cidr(trimmed)?);
    }
    Ok(set.into_iter().collect())
}

/// Validated network interface token that renders safely for PF, nftables, and iptables.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ValidatedInterface {
    stem: String,
    wildcard: bool,
}

impl ValidatedInterface {
    /// Parses an interface name or prefix wildcard (`"utun"`, `"utun0"`, `"utun+"`, `"tun*"`).
    pub fn parse(raw: &str) -> Result<Self, FirewallError> {
        let s = raw.trim();
        if s.is_empty() || s.len() > 32 {
            return Err(FirewallError::InvalidInterfaceName(raw.to_string()));
        }
        let (stem, wildcard) =
            if let Some(prefix) = s.strip_suffix('+').or_else(|| s.strip_suffix('*')) {
                (prefix, true)
            } else {
                let has_digit = s.bytes().any(|b| b.is_ascii_digit());
                (
                    s,
                    !has_digit && matches!(s, "utun" | "tun" | "wg" | "ppp" | "tap"),
                )
            };

        if stem.is_empty()
            || stem.len() > 15
            || !stem
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
        {
            return Err(FirewallError::InvalidInterfaceName(raw.to_string()));
        }
        Ok(Self {
            stem: stem.to_string(),
            wildcard,
        })
    }

    pub const fn is_wildcard(&self) -> bool {
        self.wildcard
    }

    /// macOS XNU PF interface or expanded interface list (`utun+` -> `{ utun0, utun1, ..., utun31 }`,
    /// `utun4` -> `utun4`). Darwin/XNU does not support OpenBSD interface groups (`on utun`).
    pub fn to_pf(&self) -> String {
        if !self.wildcard {
            return self.stem.clone();
        }
        #[cfg_attr(not(target_os = "macos"), allow(unused_mut))]
        let mut names: Vec<String> = (0..=31).map(|i| format!("{}{i}", self.stem)).collect();
        #[cfg(target_os = "macos")]
        {
            for extra in enumerate_high_macos_interfaces(&self.stem, 32) {
                if !names.contains(&extra) {
                    names.push(extra);
                }
            }
        }
        format!("{{ {} }}", names.join(", "))
    }

    /// Linux `nftables` `iifname` / `oifname` pattern (`tun+` -> `tun*`, `tun0` -> `tun0`).
    pub fn to_nft(&self) -> String {
        if self.wildcard {
            format!("{}*", self.stem)
        } else {
            self.stem.clone()
        }
    }

    /// Linux `iptables` `-i` / `-o` pattern (`tun*` -> `tun+`, `tun0` -> `tun0`).
    pub fn to_iptables(&self) -> String {
        if self.wildcard {
            format!("{}+", self.stem)
        } else {
            self.stem.clone()
        }
    }
}

#[cfg(target_os = "macos")]
fn enumerate_high_macos_interfaces(stem: &str, min_index: u32) -> Vec<String> {
    use std::ffi::CStr;
    let mut extra = Vec::new();
    unsafe {
        let head = libc::if_nameindex();
        if head.is_null() {
            return extra;
        }
        let mut cur = head;
        while !(*cur).if_name.is_null() {
            if let Ok(name) = CStr::from_ptr((*cur).if_name).to_str() {
                if let Some(rest) = name.strip_prefix(stem) {
                    if let Ok(idx) = rest.parse::<u32>() {
                        if idx >= min_index {
                            extra.push(name.to_string());
                        }
                    }
                }
            }
            cur = cur.add(1);
        }
        libc::if_freenameindex(head);
    }
    extra
}

/// Validates an executable path before passing it to WFP or OS process APIs.
pub fn validate_executable_path(raw: &str) -> Result<String, FirewallError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.bytes().any(|b| b == 0 || b == b'\n' || b == b'\r') {
        return Err(FirewallError::InvalidExecutablePath(raw.to_string()));
    }
    Ok(trimmed.to_string())
}
