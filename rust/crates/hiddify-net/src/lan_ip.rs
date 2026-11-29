//! Cross-platform physical LAN IPv4 discovery replacing Go `CoreService.GetLANIP`
//! (`hiddify-core/v2/hcore/commands.go`).
//!
//! Uses POSIX `getifaddrs` on Unix (including macOS, iOS, Linux, and Android 11+ without
//! triggering SELinux Netlink socket restrictions) and Win32 `GetAdaptersAddresses` on Windows.

use std::net::Ipv4Addr;

/// A candidate network interface and its IPv4 addresses used for LAN IP selection.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LanInterfaceCandidate {
    pub name: String,
    pub is_up: bool,
    pub is_loopback: bool,
    pub is_point_to_point: bool,
    pub ipv4_addrs: Vec<Ipv4Addr>,
}

/// Returns `true` when an interface name matches typical VPN/TUN/TAP/PPP virtual adapters.
pub fn is_excluded_interface_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.contains("tun")
        || lower.contains("tap")
        || lower.contains("wintun")
        || lower.contains("utun")
        || lower.contains("vpn")
        || lower.contains("ppp")
}

/// Returns `true` when `ip` is an RFC 1918 private IPv4 address (`10/8`, `172.16/12`, `192.168/16`).
pub fn is_rfc1918_ipv4(ip: Ipv4Addr) -> bool {
    if ip.is_loopback() {
        return false;
    }
    let o = ip.octets();
    o[0] == 10 || (o[0] == 172 && (16..=31).contains(&o[1])) || (o[0] == 192 && o[1] == 168)
}

/// Pure deterministic LAN IPv4 selection matching Go `CoreService.GetLANIP` exactly.
pub fn select_lan_ip(interfaces: &[LanInterfaceCandidate]) -> String {
    for iface in interfaces {
        if !iface.is_up || iface.is_loopback || iface.is_point_to_point {
            continue;
        }
        if is_excluded_interface_name(&iface.name) {
            continue;
        }
        for &ip in &iface.ipv4_addrs {
            if is_rfc1918_ipv4(ip) {
                return ip.to_string();
            }
        }
    }
    "127.0.0.1".to_string()
}

/// Discovers this device's physical RFC 1918 LAN IPv4 address, falling back to `"127.0.0.1"`.
pub fn get_lan_ip() -> String {
    match list_system_interfaces() {
        Ok(ifaces) => select_lan_ip(&ifaces),
        Err(_) => "127.0.0.1".to_string(),
    }
}

#[cfg(unix)]
fn list_system_interfaces() -> Result<Vec<LanInterfaceCandidate>, String> {
    use std::collections::HashMap;
    use std::ffi::CStr;

    struct IfAddrsGuard(*mut libc::ifaddrs);
    impl Drop for IfAddrsGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    libc::freeifaddrs(self.0);
                }
            }
        }
    }

    let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
    let rc = unsafe { libc::getifaddrs(&mut head) };
    if rc != 0 || head.is_null() {
        return Err(format!("getifaddrs failed: {}", std::io::Error::last_os_error()));
    }
    let _guard = IfAddrsGuard(head);

    let mut order: Vec<String> = Vec::new();
    let mut map: HashMap<String, LanInterfaceCandidate> = HashMap::new();

    let mut cur = head;
    while !cur.is_null() {
        let ifa = unsafe { &*cur };
        if !ifa.ifa_name.is_null() {
            let name = unsafe { CStr::from_ptr(ifa.ifa_name) }
                .to_string_lossy()
                .into_owned();
            let flags = ifa.ifa_flags as i32;
            let is_up = (flags & libc::IFF_UP) != 0;
            let is_loopback = (flags & libc::IFF_LOOPBACK) != 0;
            let is_point_to_point = (flags & libc::IFF_POINTOPOINT) != 0;

            let entry = map.entry(name.clone()).or_insert_with(|| {
                order.push(name.clone());
                LanInterfaceCandidate {
                    name,
                    is_up,
                    is_loopback,
                    is_point_to_point,
                    ipv4_addrs: Vec::new(),
                }
            });
            entry.is_up |= is_up;
            entry.is_loopback |= is_loopback;
            entry.is_point_to_point |= is_point_to_point;

            if !ifa.ifa_addr.is_null() {
                let sa = unsafe { &*ifa.ifa_addr };
                if sa.sa_family as i32 == libc::AF_INET {
                    let sin = unsafe { &*(ifa.ifa_addr as *const libc::sockaddr_in) };
                    let ip = Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr));
                    entry.ipv4_addrs.push(ip);
                }
            }
        }
        cur = ifa.ifa_next;
    }

    let mut out = Vec::with_capacity(order.len());
    for name in order {
        if let Some(item) = map.remove(&name) {
            out.push(item);
        }
    }
    Ok(out)
}

#[cfg(windows)]
fn list_system_interfaces() -> Result<Vec<LanInterfaceCandidate>, String> {
    const AF_INET: u32 = 2;
    const GAA_FLAG_SKIP_ANYCAST: u32 = 0x0002;
    const GAA_FLAG_SKIP_MULTICAST: u32 = 0x0004;
    const GAA_FLAG_SKIP_DNS_SERVER: u32 = 0x0008;
    const ERROR_BUFFER_OVERFLOW: u32 = 111;
    const ERROR_SUCCESS: u32 = 0;
    const IF_OPER_STATUS_UP: u32 = 1;
    const IF_TYPE_PPP: u32 = 23;
    const IF_TYPE_SOFTWARE_LOOPBACK: u32 = 24;
    const IF_TYPE_TUNNEL: u32 = 131;

    #[repr(C)]
    struct SocketAddress {
        lp_sockaddr: *const SockAddrIn,
        i_sockaddr_length: i32,
    }

    #[repr(C)]
    struct SockAddrIn {
        sin_family: u16,
        sin_port: u16,
        sin_addr: [u8; 4],
        sin_zero: [u8; 8],
    }

    #[repr(C)]
    struct IpAdapterUnicastAddress {
        length: u32,
        flags: u32,
        next: *const IpAdapterUnicastAddress,
        address: SocketAddress,
    }

    #[repr(C)]
    struct IpAdapterAddresses {
        length: u32,
        if_index: u32,
        next: *const IpAdapterAddresses,
        adapter_name: *const u8,
        first_unicast_address: *const IpAdapterUnicastAddress,
        first_anycast_address: *const std::ffi::c_void,
        first_multicast_address: *const std::ffi::c_void,
        first_dns_server_address: *const std::ffi::c_void,
        dns_suffix: *const u16,
        description: *const u16,
        friendly_name: *const u16,
        physical_address: [u8; 8],
        physical_address_length: u32,
        flags: u32,
        mtu: u32,
        if_type: u32,
        oper_status: u32,
    }

    #[link(name = "iphlpapi")]
    extern "system" {
        fn GetAdaptersAddresses(
            family: u32,
            flags: u32,
            reserved: *mut std::ffi::c_void,
            adapter_addresses: *mut IpAdapterAddresses,
            size_pointer: *mut u32,
        ) -> u32;
    }

    let flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
    let mut size: u32 = 16 * 1024;
    let mut buf: Vec<u8> = vec![0; size as usize];

    for _ in 0..4 {
        let rc = unsafe {
            GetAdaptersAddresses(
                AF_INET,
                flags,
                std::ptr::null_mut(),
                buf.as_mut_ptr() as *mut IpAdapterAddresses,
                &mut size,
            )
        };
        if rc == ERROR_BUFFER_OVERFLOW {
            buf.resize(size as usize, 0);
            continue;
        }
        if rc != ERROR_SUCCESS {
            return Err(format!("GetAdaptersAddresses failed with code {rc}"));
        }

        let mut out = Vec::new();
        let mut cur = buf.as_ptr() as *const IpAdapterAddresses;
        while !cur.is_null() {
            let adapter = unsafe { &*cur };
            let name = unsafe { wide_ptr_to_string(adapter.friendly_name) };
            let is_up = adapter.oper_status == IF_OPER_STATUS_UP;
            let is_loopback = adapter.if_type == IF_TYPE_SOFTWARE_LOOPBACK;
            let is_point_to_point =
                adapter.if_type == IF_TYPE_PPP || adapter.if_type == IF_TYPE_TUNNEL;

            let mut ipv4_addrs = Vec::new();
            let mut ucur = adapter.first_unicast_address;
            while !ucur.is_null() {
                let uni = unsafe { &*ucur };
                if !uni.address.lp_sockaddr.is_null() {
                    let sin = unsafe { &*uni.address.lp_sockaddr };
                    if sin.sin_family as u32 == AF_INET {
                        ipv4_addrs.push(Ipv4Addr::from(sin.sin_addr));
                    }
                }
                ucur = uni.next;
            }

            out.push(LanInterfaceCandidate {
                name,
                is_up,
                is_loopback,
                is_point_to_point,
                ipv4_addrs,
            });
            cur = adapter.next;
        }
        return Ok(out);
    }
    Err("GetAdaptersAddresses buffer overflow after retries".to_string())
}

#[cfg(windows)]
unsafe fn wide_ptr_to_string(ptr: *const u16) -> String {
    if ptr.is_null() {
        return String::new();
    }
    let mut len = 0usize;
    while *ptr.add(len) != 0 {
        len += 1;
    }
    let slice = std::slice::from_raw_parts(ptr, len);
    String::from_utf16_lossy(slice)
}

#[cfg(not(any(unix, windows)))]
fn list_system_interfaces() -> Result<Vec<LanInterfaceCandidate>, String> {
    Ok(Vec::new())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn iface(
        name: &str,
        is_up: bool,
        is_loopback: bool,
        is_point_to_point: bool,
        addrs: &[&str],
    ) -> LanInterfaceCandidate {
        LanInterfaceCandidate {
            name: name.to_string(),
            is_up,
            is_loopback,
            is_point_to_point,
            ipv4_addrs: addrs.iter().map(|s| s.parse().unwrap()).collect(),
        }
    }

    #[test]
    fn skips_virtual_down_loopback_p2p_and_non_rfc1918() {
        let list = vec![
            iface("lo0", true, true, false, &["127.0.0.1", "10.0.0.1"]),
            iface("en0", false, false, false, &["192.168.1.5"]),
            iface("utun3", true, false, true, &["10.0.0.2"]),
            iface("wintun0", true, false, false, &["172.16.0.2"]),
            iface("tap0", true, false, false, &["192.168.99.1"]),
            iface("MyVPN", true, false, false, &["10.8.0.2"]),
            iface("ppp0", true, false, false, &["10.1.1.1"]),
            iface("eth0", true, false, false, &["169.254.1.2", "100.64.0.5", "8.8.8.8", "172.32.0.1"]),
            iface("wlan0", true, false, false, &["192.168.50.12"]),
        ];
        assert_eq!(select_lan_ip(&list), "192.168.50.12");
    }

    #[test]
    fn accepts_all_three_rfc1918_ranges_and_falls_back_to_loopback() {
        assert_eq!(
            select_lan_ip(&[iface("en0", true, false, false, &["10.20.30.40"])]),
            "10.20.30.40"
        );
        assert_eq!(
            select_lan_ip(&[iface("en0", true, false, false, &["172.16.0.1"])]),
            "172.16.0.1"
        );
        assert_eq!(
            select_lan_ip(&[iface("en0", true, false, false, &["172.31.255.254"])]),
            "172.31.255.254"
        );
        assert_eq!(
            select_lan_ip(&[iface("en0", true, false, false, &["172.15.0.1", "172.32.0.1"])]),
            "127.0.0.1"
        );
        assert_eq!(select_lan_ip(&[]), "127.0.0.1");
    }

    #[test]
    fn live_get_lan_ip_returns_valid_ipv4() {
        let ip = get_lan_ip();
        let parsed: Ipv4Addr = ip.parse().expect("must return valid IPv4");
        assert!(parsed == Ipv4Addr::LOCALHOST || is_rfc1918_ipv4(parsed));
    }
}
