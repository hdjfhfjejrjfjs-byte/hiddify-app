use std::ffi::{c_char, CStr, CString};
use std::fs;
use std::thread;
use std::time::Duration;

use hiddify_firewall::backends::linux_iptables::LinuxIptablesBackend;
use hiddify_firewall::backends::linux_nft::LinuxNftBackend;
use hiddify_firewall::backends::macos_pf::MacosPfBackend;
use hiddify_firewall::backends::windows_wfp::{WfpAction, WfpConditionSpec, WfpLayer, WindowsWfpBackend};
use hiddify_firewall::daemon::{
    endpoint_file_path, generate_hex_secret, run_daemon_from_file, stop_session_daemon,
    try_send_daemon_rpc, DaemonCommand, DaemonHandshakeRequest,
};
use hiddify_firewall::validate::{parse_bypass_list, parse_ip_or_cidr, ValidatedInterface};
use hiddify_firewall::{
    apply_policy, emergency_reset, extract_endpoint_domains_from_config_json,
    extract_endpoints_from_config_json, preview_rules, quote_windows_argv, reconcile_startup,
    resolve_endpoints_from_config_json, FirewallBackendKind, FirewallConnectionPhase,
    FirewallPolicy, FirewallServiceMode, KillSwitchMode, ReconcileStartupRequest,
};
use hiddify_rust::{
    hiddify_firewall_apply_policy_json, hiddify_firewall_emergency_reset_json,
    hiddify_firewall_extract_endpoints_json, hiddify_firewall_preview_rules_json,
    hiddify_firewall_reconcile_startup_json, hiddify_firewall_resolve_endpoints_json,
    hiddify_firewall_status_json, hiddify_firewall_stop_daemon_json, hiddify_rust_free_string,
};
use tempfile::TempDir;

#[test]
fn soft_vs_strict_state_machine_activation() {
    let mut p = FirewallPolicy::default();
    assert!(!p.should_activate());

    // Soft mode: active during Connecting, Connected, Reconnecting, and unexpected Disconnected
    p.mode = KillSwitchMode::Soft;
    for phase in [
        FirewallConnectionPhase::Connecting,
        FirewallConnectionPhase::Connected,
        FirewallConnectionPhase::Reconnecting,
    ] {
        p.phase = phase;
        assert!(p.should_activate(), "Soft mode must be active in {phase:?}");
    }

    p.phase = FirewallConnectionPhase::Disconnected;
    p.user_initiated_disconnect = false;
    assert!(
        p.should_activate(),
        "Soft mode must remain active after unexpected disconnect"
    );

    p.user_initiated_disconnect = true;
    assert!(
        !p.should_activate(),
        "Soft mode must deactivate on user-initiated disconnect"
    );

    // Strict mode: active even on user-initiated disconnect (Always-On lockdown)
    p.mode = KillSwitchMode::Strict;
    p.phase = FirewallConnectionPhase::Disconnected;
    p.user_initiated_disconnect = true;
    assert!(p.should_activate());
    assert!(p.is_strict_lockdown());
    assert!(p.is_enforced_strict_lockdown(FirewallBackendKind::MacosPf, true));
    assert!(!p.is_enforced_strict_lockdown(FirewallBackendKind::IosNetworkExtension, true));
    assert!(!p.is_enforced_strict_lockdown(FirewallBackendKind::AndroidVpnLockdown, true));
}

#[test]
fn validators_reject_injection_and_broad_catchall_bypass() {
    assert!(parse_ip_or_cidr("").is_err());
    for malicious in [
        "0.0.0.0/0",
        "::/0",
        "0.0.0.0",
        "::",
        "0.0.0.1/8",
        "128.0.0.0/1",
        "0.0.0.0/1",
        "64.0.0.0/2",
        "32.0.0.0/3",
        "8000::/1",
        "2000::/3",
        "1.2.3.4; rm -rf /",
        "1.2.3.4\npass all",
        "10.0.0.1/33",
        "2001:db8::1/129",
        "192.168.1.1/08",
    ] {
        let res = parse_bypass_list(&[malicious.to_string()]);
        assert!(res.is_err(), "expected '{malicious}' to be rejected");
    }

    assert!(parse_bypass_list(&["10.0.0.0/8".to_string()]).is_ok());
    let cidr = parse_ip_or_cidr("192.168.10.45/24").unwrap();
    assert_eq!(cidr.format(false), "192.168.10.0/24");

    // XNU PF does not support OpenBSD `ifgroup`; wildcard `utun+` expands to `{ utun0, ..., utun31 }`
    let iface = ValidatedInterface::parse("utun+").unwrap();
    let pf_iface = iface.to_pf();
    assert!(pf_iface.starts_with("{ utun0, utun1,") && pf_iface.contains("utun31"));
    assert_eq!(iface.to_nft(), "utun*");
    assert_eq!(iface.to_iptables(), "utun+");

    let exact = ValidatedInterface::parse("tun0").unwrap();
    assert_eq!(exact.to_pf(), "tun0");
    assert_eq!(exact.to_nft(), "tun0");
    assert_eq!(exact.to_iptables(), "tun0");

    assert!(ValidatedInterface::parse("tun0; echo pwned").is_err());

    // Windows CommandLineToArgvW trailing backslash escaping when quoting paths with spaces
    assert_eq!(
        quote_windows_argv(r"C:\Users\Alice\AppData\"),
        r"C:\Users\Alice\AppData\"
    );
    assert_eq!(
        quote_windows_argv(r"C:\Users\Alice Smith\AppData\"),
        r#""C:\Users\Alice Smith\AppData\\""#
    );
}

#[test]
fn macos_pf_flat_anchor_xnu_sr_repair_and_stateful_rules() {
    // Verify XNU `pfctl -sr` `/*` truncation repair and `scrub-anchor` ordering
    let sample_xnu_sr = "\
scrub-anchor \"/*\" all fragment reassemble\n\
anchor \"/*\" all\n";
    let normalized = MacosPfBackend::normalize_root_sr_output(sample_xnu_sr, true);
    let lines: Vec<&str> = normalized.lines().collect();
    assert_eq!(
        lines,
        vec![
            "scrub-anchor \"com.apple/*\" all fragment reassemble",
            "anchor \"com.apple/*\" all",
            "anchor \"hiddify\"",
        ]
    );
    assert!(!normalized.contains("anchor \"hiddify/*\""));

    let stripped = MacosPfBackend::normalize_root_sr_output(&normalized, false);
    assert!(!stripped.contains("hiddify"));
    assert!(stripped.starts_with("scrub-anchor \"com.apple/*\""));

    let policy = FirewallPolicy {
        working_dir: "/tmp/hiddify-test".to_string(),
        mode: KillSwitchMode::Soft,
        phase: FirewallConnectionPhase::Connected,
        service_mode: FirewallServiceMode::Tun,
        allow_lan: true,
        block_ipv6: false,
        dns_leak_protection: true,
        tun_interface: Some("utun+".to_string()),
        allowed_endpoints: vec!["203.0.113.5".to_string()],
        allowed_cidrs: vec!["198.51.100.0/24".to_string()],
        blocked_cidrs: vec!["192.0.2.0/24".to_string()],
        allowed_dns: vec!["9.9.9.9".to_string()],
        ..FirewallPolicy::default()
    };

    let anchors = MacosPfBackend::generate_anchors(&policy).unwrap();
    let names: Vec<&str> = anchors.iter().map(|a| a.name.as_str()).collect();
    let idx_core = names.iter().position(|&n| n == "400.allowCore").unwrap();
    let idx_dns = names.iter().position(|&n| n == "310.blockDNS").unwrap();
    let idx_lan = names.iter().position(|&n| n == "300.allowLAN").unwrap();
    let idx_block_all = names.iter().position(|&n| n == "100.blockAll").unwrap();

    // TUN mode: root tunnel core exemption MUST precede 310.blockDNS so sing-box upstream DNS/DoH succeeds,
    // while DNS block MUST still precede LAN allow so non-root apps cannot leak to 192.168.1.1:53
    assert!(idx_core < idx_dns);
    assert!(idx_dns < idx_lan);
    assert_eq!(idx_block_all, names.len() - 1);

    let preview = preview_rules(&policy, Some(FirewallBackendKind::MacosPf));
    assert!(preview.ok);
    assert!(preview.rendered_script.contains("user root flags any keep state"));

    // Non-TUN Proxy mode cannot safely isolate user-space proxy cores on macOS PF / Linux netfilter
    let proxy_policy = FirewallPolicy {
        mode: KillSwitchMode::Soft,
        phase: FirewallConnectionPhase::Connected,
        service_mode: FirewallServiceMode::SystemProxy,
        ..FirewallPolicy::default()
    };
    assert!(!proxy_policy.supports_service_mode(FirewallBackendKind::MacosPf));
    assert!(!proxy_policy.supports_service_mode(FirewallBackendKind::LinuxNftables));
    let win_proxy_policy = FirewallPolicy {
        core_executable_paths: vec![r"C:\Program Files\Hiddify\HiddifyCore.exe".to_string()],
        ..proxy_policy
    };
    assert!(win_proxy_policy.supports_service_mode(FirewallBackendKind::WindowsWfp));
    assert!(preview.ok);
    assert!(preview.rendered_script.contains("203.0.113.5/32"));
    assert!(preview.rendered_script.contains("198.51.100.0/24"));
    assert!(preview.rendered_script.contains("utun0, utun1"));
    assert!(preview.rendered_script.contains("pass out quick to <allowNets> flags any keep state"));
    // No stateless inbound allow for remote proxy endpoints!
    assert!(!preview.rendered_script.contains("pass in quick from <allowNets>"));
    // Inbound DHCPv6 + ICMPv6 NDP 133..136 permitted when !block_ipv6
    assert!(preview.rendered_script.contains("port 547 to fe80::/10 port 546"));
    assert!(preview.rendered_script.contains("icmp6-type { 133, 134, 135, 136 }"));
}

#[test]
fn linux_nft_and_iptables_backends_render_valid_rules() {
    let disconnected_strict = FirewallPolicy {
        working_dir: "/tmp/hiddify-test".to_string(),
        mode: KillSwitchMode::Strict,
        phase: FirewallConnectionPhase::Disconnected,
        service_mode: FirewallServiceMode::Tun,
        allow_lan: false,
        block_ipv6: true,
        dns_leak_protection: true,
        allowed_endpoints: vec!["162.159.192.1".to_string()],
        ..FirewallPolicy::default()
    };

    let (_, nft_strict) = LinuxNftBackend::generate_ruleset(&disconnected_strict).unwrap();
    assert!(nft_strict.contains("table inet hiddify_firewall"));
    assert!(nft_strict.contains("162.159.192.1/32"));
    assert!(!nft_strict.contains("192.168.0.0/16")); // allow_lan = false
    assert!(!nft_strict.contains("0x00002024")); // Disconnected Strict lockdown must not allow mark
    assert!(!nft_strict.contains("ip saddr @allow_nets_v4 accept")); // Outbound-only endpoint allow

    let connected_soft = FirewallPolicy {
        working_dir: "/tmp/hiddify-test".to_string(),
        mode: KillSwitchMode::Soft,
        phase: FirewallConnectionPhase::Connected,
        service_mode: FirewallServiceMode::Tun,
        allow_lan: true,
        block_ipv6: false,
        dns_leak_protection: true,
        allowed_endpoints: vec!["162.159.192.1".to_string()],
        ..FirewallPolicy::default()
    };

    let (_, nft_conn) = LinuxNftBackend::generate_ruleset(&connected_soft).unwrap();
    assert!(nft_conn.contains("meta mark 0x00002024 accept"));
    assert!(nft_conn.contains("HiddifyAdminBg"));
    assert!(nft_conn.contains("meta nfproto ipv6 meta l4proto ipv6-icmp"));

    let (_, ipt_cmds) = LinuxIptablesBackend::generate_commands(&connected_soft).unwrap();
    let v4_restore = LinuxIptablesBackend::render_restore_payload(&ipt_cmds, false);
    let v6_restore = LinuxIptablesBackend::render_restore_payload(&ipt_cmds, true);
    assert!(v4_restore.starts_with("*filter\n:HIDDIFY_OUT - [0:0]\n"));
    assert!(v4_restore.ends_with("COMMIT\n"));
    assert!(v4_restore.contains("-m mark --mark 0x2024 -j RETURN"));
    assert!(!v4_restore.contains("-j ACCEPT")); // UFW/firewalld preservation: RETURN, never ACCEPT!
    assert!(v6_restore.contains("--icmpv6-type 134 -j RETURN"));
}

#[test]
fn windows_wfp_abi_layout_and_filter_weights() {
    #[cfg(target_pointer_width = "64")]
    assert_eq!(WindowsWfpBackend::win64_abi_struct_sizes(), (72, 40, 200));

    let policy = FirewallPolicy {
        working_dir: r"C:\ProgramData\Hiddify".to_string(),
        mode: KillSwitchMode::Soft,
        phase: FirewallConnectionPhase::Connected,
        service_mode: FirewallServiceMode::Tun,
        allow_lan: true,
        block_ipv6: true,
        dns_leak_protection: true,
        tun_adapter_luid: Some(0x0006_0000_0100_0000),
        allowed_endpoints: vec!["203.0.113.99".to_string()],
        core_executable_paths: vec![
            r"C:\Program Files\Hiddify\HiddifyCore.exe".to_string(),
            r"C:\Program Files\Hiddify\HiddifyCoreEngine.exe".to_string(),
        ],
        ..FirewallPolicy::default()
    };

    let plan = WindowsWfpBackend::generate_filter_plan(&policy).unwrap();
    let max_weight_for = |anchor: &str| {
        plan.iter()
            .filter(|f| f.anchor == anchor)
            .map(|f| f.weight)
            .max()
            .unwrap()
    };

    let dns_block_weight = plan
        .iter()
        .filter(|f| f.anchor == "310.blockDNS" && f.action == WfpAction::Block)
        .map(|f| f.weight)
        .max()
        .unwrap();

    assert!(max_weight_for("000.allowLoopback") > max_weight_for("290.allowDHCP"));
    assert!(max_weight_for("290.allowDHCP") > max_weight_for("200.allowVPN"));
    assert!(max_weight_for("200.allowVPN") > dns_block_weight);
    assert!(dns_block_weight > max_weight_for("110.allowNets"));
    assert!(max_weight_for("110.allowNets") > max_weight_for("250.blockIPv6"));
    assert!(max_weight_for("250.blockIPv6") > max_weight_for("300.allowLAN"));
    assert!(max_weight_for("300.allowLAN") > max_weight_for("100.blockAll"));

    let block_all = plan.iter().find(|f| f.anchor == "100.blockAll").unwrap();
    assert_eq!(block_all.action, WfpAction::Block);

    // DNS core exemption must be scoped to ports 53/853 (`AppExecutableAndPort`), never blanket `AppExecutable` at Weight 12
    assert!(plan.iter().any(|f| {
        f.anchor == "310.blockDNS"
            && matches!(
                f.condition,
                WfpConditionSpec::AppExecutableAndPort { port: 53 | 853, .. }
            )
    }));
    // No inbound RemoteCidr permits for remote proxy endpoints
    assert!(!plan.iter().any(|f| {
        f.anchor == "110.allowNets" && matches!(f.layer, WfpLayer::InboundV4 | WfpLayer::InboundV6)
    }));
}

#[test]
fn endpoint_resolver_extracts_ips_and_domains() {
    let sample_singbox = r#"{
        "outbounds": [
            { "type": "vless", "tag": "exit-de", "server": "185.220.101.42", "server_port": 443 },
            { "type": "trojan", "tag": "domain-node", "server": "edge.example.com", "server_port": 443 },
            { "type": "socks", "tag": "local-psiphon", "server": "127.0.0.1", "server_port": 1080 },
            { "type": "dns", "tag": "dns-out", "server": "172.19.0.2" }
        ],
        "endpoints": [
            {
                "type": "wireguard",
                "tag": "warp-hop",
                "peers": [
                    { "address": "162.159.192.1:2408" },
                    { "address": "[2606:4700:d0::a29f:c001]:2408" },
                    { "address": "engage.cloudflareclient.com:2408" }
                ]
            }
        ]
    }"#;

    let ips = extract_endpoints_from_config_json(sample_singbox);
    assert_eq!(
        ips,
        vec![
            "162.159.192.1".to_string(),
            "185.220.101.42".to_string(),
            "2606:4700:d0::a29f:c001".to_string(),
        ]
    );

    let domains = extract_endpoint_domains_from_config_json(sample_singbox);
    assert_eq!(
        domains,
        vec![
            "edge.example.com".to_string(),
            "engage.cloudflareclient.com".to_string(),
        ]
    );

    let resolved_fast = resolve_endpoints_from_config_json(
        r#"{"outbounds":[{"type":"vless","server":"185.220.101.42","server_port":443}],"dns":{"servers":[{"address":"https://1.1.1.1/dns-query"},{"address":"tcp://8.8.8.8"}]}}"#,
        50,
    );
    assert_eq!(
        resolved_fast,
        vec![
            "1.1.1.1".to_string(),
            "185.220.101.42".to_string(),
            "8.8.8.8".to_string(),
        ]
    );

    // Non-JSON URI & Clash YAML fallback extraction
    let uri_endpoints = extract_endpoints_from_config_json(
        "vless://uuid@45.33.32.156:443?security=tls#n1\n  - { name: hk, server: 104.16.132.229, port: 443 }\n",
    );
    assert_eq!(
        uri_endpoints,
        vec!["104.16.132.229".to_string(), "45.33.32.156".to_string()]
    );
    let uri_domains = extract_endpoint_domains_from_config_json(
        "trojan://pass@node1.example.org:443#t1\n  server: yaml-node.example.net\n",
    );
    assert_eq!(
        uri_domains,
        vec![
            "node1.example.org".to_string(),
            "yaml-node.example.net".to_string(),
        ]
    );
}

#[test]
fn startup_reconciliation_handles_crash_leftover_and_live_tunnels() {
    let dir = TempDir::new().unwrap();
    let wd = dir.path().to_string_lossy().to_string();

    // Simulate a previous session that activated Soft mode via Apple NE backend then crashed
    let active_soft = apply_policy(&FirewallPolicy {
        working_dir: wd.clone(),
        mode: KillSwitchMode::Soft,
        phase: FirewallConnectionPhase::Connected,
        use_apple_network_extension: true,
        ..FirewallPolicy::default()
    });
    assert!(active_soft.ok);
    assert!(active_soft.active);

    // Case 1: App relaunches while Apple NE tunnel is STILL connected -> keep Soft active, do NOT wipe!
    let live_reconcile = reconcile_startup(&ReconcileStartupRequest {
        working_dir: wd.clone(),
        configured_mode: KillSwitchMode::Soft,
        current_phase: FirewallConnectionPhase::Connected,
        use_apple_network_extension: true,
        ..ReconcileStartupRequest::default()
    });
    assert!(live_reconcile.ok);
    assert!(live_reconcile.active);
    assert!(!live_reconcile.leftover_recovered);

    // Case 2: Next launch when VPN is disconnected, configured_mode is Soft -> leftover cleaned up!
    let recovered = reconcile_startup(&ReconcileStartupRequest {
        working_dir: wd.clone(),
        configured_mode: KillSwitchMode::Soft,
        current_phase: FirewallConnectionPhase::Disconnected,
        use_apple_network_extension: true,
        ..ReconcileStartupRequest::default()
    });
    assert!(recovered.ok);
    assert!(!recovered.active);
    assert!(recovered.leftover_recovered);

    // Case 3: Apple NE backend in Strict mode while disconnected must NOT claim host strict_lockdown;
    // Soft mode enables `include_all_networks` while tunnel is active without Always-On recommendation,
    // whereas Strict enables both `include_all_networks` and Always-On / On-Demand.
    let soft_ne = reconcile_startup(&ReconcileStartupRequest {
        working_dir: wd.clone(),
        configured_mode: KillSwitchMode::Soft,
        current_phase: FirewallConnectionPhase::Connected,
        use_apple_network_extension: true,
        ..ReconcileStartupRequest::default()
    });
    assert!(soft_ne.ok);
    assert!(soft_ne.mobile_policy.include_all_networks);
    assert!(soft_ne.mobile_policy.enforce_routes);
    assert!(!soft_ne.mobile_policy.android_always_on_recommended);

    let strict_ne = reconcile_startup(&ReconcileStartupRequest {
        working_dir: wd.clone(),
        configured_mode: KillSwitchMode::Strict,
        current_phase: FirewallConnectionPhase::Disconnected,
        use_apple_network_extension: true,
        ..ReconcileStartupRequest::default()
    });
    assert!(strict_ne.ok);
    assert!(!strict_ne.strict_lockdown);
    assert!(strict_ne.mobile_policy.include_all_networks);
    assert!(strict_ne.mobile_policy.android_always_on_recommended);

    let reset = emergency_reset(&wd, false, None);
    assert!(reset.ok);
    assert!(!reset.active);
}

#[test]
fn daemon_loopback_authenticated_rpc_roundtrip() {
    let dir = TempDir::new().unwrap();
    let wd = dir.path().to_path_buf();
    let ipc_dir = wd.join("ipc");
    fs::create_dir_all(&ipc_dir).unwrap();
    let req_path = ipc_dir.join("test-daemon-init.json");

    let handshake = DaemonHandshakeRequest {
        working_dir: wd.to_string_lossy().to_string(),
        owner_pid: std::process::id(),
        client_secret: generate_hex_secret(),
    };
    fs::write(&req_path, serde_json::to_vec(&handshake).unwrap()).unwrap();

    let req_path_bg = req_path.clone();
    let handle = thread::spawn(move || run_daemon_from_file(&req_path_bg, false));

    let ep_path = endpoint_file_path(&wd);
    for _ in 0..50 {
        if ep_path.is_file() {
            break;
        }
        thread::sleep(Duration::from_millis(20));
    }
    assert!(ep_path.is_file(), "daemon endpoint file was not created");

    let st = try_send_daemon_rpc(&wd, DaemonCommand::Status)
        .expect("daemon reachable")
        .expect("status ok");
    assert!(st.ok);

    let applied = try_send_daemon_rpc(
        &wd,
        DaemonCommand::Apply(Box::new(FirewallPolicy {
            working_dir: wd.to_string_lossy().to_string(),
            mode: KillSwitchMode::Soft,
            phase: FirewallConnectionPhase::Connected,
            use_apple_network_extension: true,
            ..FirewallPolicy::default()
        })),
    )
    .expect("daemon reachable")
    .expect("apply ok");
    assert!(applied.active);

    stop_session_daemon(&wd);
    let join_res = handle.join().expect("daemon thread panicked");
    assert!(join_res.is_ok());
}

#[test]
fn cabi_ffi_firewall_roundtrip() {
    let dir = TempDir::new().unwrap();
    let wd = dir.path().to_string_lossy().to_string();

    let call_ffi =
        |fn_ptr: unsafe extern "C" fn(*const c_char) -> *mut c_char, arg: &str| -> serde_json::Value {
            let c_arg = CString::new(arg).unwrap();
            let raw_ptr = unsafe { fn_ptr(c_arg.as_ptr()) };
            assert!(!raw_ptr.is_null());
            let text = unsafe { CStr::from_ptr(raw_ptr).to_str().unwrap().to_owned() };
            unsafe { hiddify_rust_free_string(raw_ptr) };
            serde_json::from_str(&text).unwrap()
        };

    let status_val = call_ffi(hiddify_firewall_status_json, &wd);
    assert_eq!(status_val["ok"], true);
    assert_eq!(status_val["active"], false);

    let preview_req = serde_json::json!({
        "workingDir": wd,
        "mode": "soft",
        "phase": "connected",
        "overrideBackend": "linux_nftables",
        "allowedEndpoints": ["1.1.1.1"]
    })
    .to_string();
    let preview_val = call_ffi(hiddify_firewall_preview_rules_json, &preview_req);
    assert_eq!(preview_val["ok"], true);
    assert_eq!(preview_val["backend"], "linux_nftables");
    assert!(preview_val["renderedScript"]
        .as_str()
        .unwrap()
        .contains("1.1.1.1/32"));

    let apply_req = serde_json::json!({
        "workingDir": wd,
        "mode": "soft",
        "phase": "connected",
        "useAppleNetworkExtension": true
    })
    .to_string();
    let applied = call_ffi(hiddify_firewall_apply_policy_json, &apply_req);
    assert_eq!(applied["active"], true);

    let reconcile_req = serde_json::json!({
        "workingDir": wd,
        "configuredMode": "off",
        "useAppleNetworkExtension": true
    })
    .to_string();
    let reconciled = call_ffi(hiddify_firewall_reconcile_startup_json, &reconcile_req);
    assert_eq!(reconciled["leftoverRecovered"], true);

    let endpoints = call_ffi(
        hiddify_firewall_extract_endpoints_json,
        r#"{"outbounds":[{"server":"9.9.9.9"}]}"#,
    );
    assert_eq!(endpoints, serde_json::json!(["9.9.9.9"]));

    let c_cfg = CString::new(r#"{"outbounds":[{"server":"1.0.0.1"}]}"#).unwrap();
    let resolved_ptr = unsafe { hiddify_firewall_resolve_endpoints_json(c_cfg.as_ptr(), 100) };
    assert!(!resolved_ptr.is_null());
    let resolved_str = unsafe { CStr::from_ptr(resolved_ptr).to_str().unwrap().to_owned() };
    unsafe { hiddify_rust_free_string(resolved_ptr) };
    assert_eq!(
        serde_json::from_str::<serde_json::Value>(&resolved_str).unwrap(),
        serde_json::json!(["1.0.0.1"])
    );

    let stop_daemon = call_ffi(hiddify_firewall_stop_daemon_json, &wd);
    assert_eq!(stop_daemon["ok"], true);

    let reset = call_ffi(hiddify_firewall_emergency_reset_json, &wd);
    assert_eq!(reset["active"], false);
}
