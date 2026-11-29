#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::admin_service::*;

#[test]
fn vpn_mode_and_admin_needed_features_match_go_rules() {
    assert!(is_vpn_service_mode("vpn", "{}"));
    assert!(is_vpn_service_mode("TUN", "{}"));
    assert!(is_vpn_service_mode("router", "{}"));
    assert!(!is_vpn_service_mode("proxy", r#"{"enable-tun":true}"#));
    assert!(!is_vpn_service_mode("system-proxy", r#"{"enable-tun":true}"#));
    assert!(is_vpn_service_mode("", r#"{"router-mode":true}"#));
    assert!(is_vpn_service_mode("", r#"{"enable-tun":true}"#));
    assert!(is_vpn_service_mode(
        "",
        r#"{"inbound_options":{"enable_tun":true}}"#
    ));
    assert!(is_vpn_service_mode(
        "",
        r#"{"inbound_options":{"enableTun":true}}"#
    ));
    assert!(!is_vpn_service_mode("", "{}"));

    let features =
        scan_admin_needed_features(r#"{"tls-tricks":{"mixed-sni-case":true}}"#);
    assert_eq!(features.len(), 1);
    assert_eq!(features[0].tag, "tls-tricks");
    assert_eq!(features[0].summary, "Mixed SNI case");

    // NeedAdminBgService matrix
    let req_vpn = NeedAdminBgServiceRequest {
        service_mode: "vpn".to_string(),
        hiddify_settings_json: "{}".to_string(),
        admin_preference: 0,
        privilege_error_remembered: false,
        cli_path: None,
        build_id: None,
    };
    assert_eq!(
        need_admin_bg_service_with(&req_vpn, true, false).decision,
        AdminBgServiceDecision::No.as_i32()
    );
    assert_eq!(
        need_admin_bg_service_with(&req_vpn, false, false).decision,
        AdminBgServiceDecision::NeedsAdmin.as_i32()
    );
    assert_eq!(
        need_admin_bg_service_with(&req_vpn, false, true).decision,
        AdminBgServiceDecision::AlreadyConnected.as_i32()
    );

    let req_opt = NeedAdminBgServiceRequest {
        service_mode: "proxy".to_string(),
        hiddify_settings_json: r#"{"tls-tricks":{"mixedSniCase":true}}"#.to_string(),
        admin_preference: AdminPreference::Unset as i32,
        privilege_error_remembered: false,
        cli_path: None,
        build_id: None,
    };
    let out_unset = need_admin_bg_service_with(&req_opt, false, false);
    assert_eq!(
        out_unset.decision,
        AdminBgServiceDecision::OptionalProxyNeedAdmin.as_i32()
    );
    assert_eq!(out_unset.admin_needed_proxies.len(), 1);
}

#[test]
fn windows_quoting_and_linux_elevation_classifiers_match_go() {
    assert_eq!(quote_windows_arg(""), "\"\"");
    assert_eq!(quote_windows_arg("alice"), "alice");
    assert_eq!(quote_windows_arg("alice smith"), "\"alice smith\"");
    assert_eq!(quote_windows_arg("a\"b"), "\"a\\\"b\"");

    assert_eq!(shell_word("/usr/bin/HiddifyCli"), "/usr/bin/HiddifyCli");
    assert_eq!(
        shell_word("/opt/Hiddify App/HiddifyCli"),
        "'/opt/Hiddify App/HiddifyCli'"
    );

    assert!(pkexec_refused(126, ""));
    assert!(!pkexec_refused(127, ""));
    assert!(pkexec_has_no_agent(
        "Error creating textual authentication agent: Error opening current controlling terminal"
    ));
    assert!(sudo_refused(1, "sudo: no password was provided"));
    assert!(sudo_refused(1, "Sorry, try again.\nsudo: 3 incorrect password attempts"));
    assert!(!sudo_refused(1, "failed to load library"));

    assert!(is_permission_denied_message(ERR_ADMIN_PROMPT_REFUSED_MSG));
    assert!(is_permission_denied_message("Request dismissed by Polkit"));
    assert!(!is_permission_denied_message(ERR_NO_ADMIN_PROMPT_MSG));
    assert!(!is_permission_denied_message(ERR_NO_ADMIN_AGENT_MSG));

    // AppImage early-exit classifier (`appimage_service.dart` parity)
    assert_eq!(
        classify_appimage_early_exit(false, 126, "").0,
        "permission_refused"
    );
    assert_eq!(
        classify_appimage_early_exit(false, 127, "").0,
        "permission_refused"
    );
    assert_eq!(
        classify_appimage_early_exit(false, 127, "pkexec: command not executable").0,
        "service_error"
    );
    assert_eq!(
        classify_appimage_early_exit(
            false,
            127,
            "Error creating textual authentication agent"
        )
        .0,
        "no_admin_agent"
    );
    assert_eq!(
        classify_appimage_early_exit(true, 1, "sudo: a password is required").0,
        "no_admin_prompt"
    );
    assert_eq!(
        classify_appimage_early_exit(true, 1, "sudo: no password was provided").0,
        "permission_refused"
    );
    assert_eq!(generate_appimage_secret().len(), 64);
}
