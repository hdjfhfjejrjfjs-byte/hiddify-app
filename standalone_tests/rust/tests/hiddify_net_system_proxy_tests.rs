#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::system_proxy::*;

#[test]
fn darwin_proxy_points_at_and_marker_cleanup_match_go_tests() {
    let sample = "Enabled: Yes\nServer: 127.0.0.1\nPort: 12334\nAuthenticated Proxy Enabled: 0\n";
    assert!(darwin_proxy_points_at(sample, "127.0.0.1", "12334"));
    assert!(!darwin_proxy_points_at(sample, "127.0.0.1", "2334"));
    let disabled = "Enabled: No\nServer: 127.0.0.1\nPort: 12334\n";
    assert!(!darwin_proxy_points_at(disabled, "127.0.0.1", "12334"));

    // Port of TestEngineMarkerFollowsWhatTheEngineRuns & TestStoppedEngineLeftoversAreCleanedOnDisable
    let dir = tempfile::tempdir().unwrap();
    write_system_proxy_marker_list(dir.path(), &["127.0.0.1:2334"]).unwrap();
    assert_eq!(
        read_proxy_marker_addresses(dir.path()),
        vec!["127.0.0.1:2334".to_string()]
    );

    write_system_proxy_marker_list(dir.path(), &["127.0.0.1:2334", "127.0.0.1:2335", "127.0.0.1:2334"]).unwrap();
    assert_eq!(
        read_proxy_marker_addresses(dir.path()),
        vec!["127.0.0.1:2334".to_string(), "127.0.0.1:2335".to_string()]
    );

    // An invalid marker address is removed on cleanup without touching the host's real proxy
    write_system_proxy_marker_list(dir.path(), &["not-an-address"]).unwrap();
    assert!(marker_path(dir.path()).exists());
    cleanup_system_proxy_leftovers(dir.path());
    assert!(!marker_path(dir.path()).exists());
}

#[test]
fn linux_gnome_and_kde_command_sequences_match_sing_box() {
    let enable_cmds = build_linux_enable_commands(
        "127.0.0.1",
        12334,
        true,
        true,
        Some("kwriteconfig6"),
    );
    // 1 (http enabled) + 4*2 (ftp/http/https/socks host+port) + 1 (use-same-proxy) + 1 (mode manual) = 11 gsettings
    // + 1 (ProxyType 1) + 4 (ftp/http/https/socksProxy) + 1 (Authmode 0) + 1 (dbus-send) = 7 kde
    assert_eq!(enable_cmds.len(), 18);
    assert_eq!(
        enable_cmds[0],
        (
            "gsettings".to_string(),
            vec![
                "set".to_string(),
                "org.gnome.system.proxy.http".to_string(),
                "enabled".to_string(),
                "true".to_string()
            ]
        )
    );
    assert!(enable_cmds.iter().any(|(c, a)| c == "kwriteconfig6"
        && a.contains(&"socksProxy".to_string())
        && a.contains(&"socks://127.0.0.1:12334".to_string())));

    let disable_cmds = build_linux_disable_commands(true, Some("kwriteconfig6"));
    assert_eq!(disable_cmds.len(), 3);
}
