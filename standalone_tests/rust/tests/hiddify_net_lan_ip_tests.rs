#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::lan_ip::*;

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
