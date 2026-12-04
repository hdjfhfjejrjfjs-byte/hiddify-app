#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::sys_util::*;

#[test]
fn cpu_time_is_non_negative_on_unix_and_windows() {
    let first = process_cpu_time_us().expect("cpu time available on host");
    assert!(first >= 0);
    // Perform a tiny bit of work and confirm monotonicity.
    let mut acc: u64 = 0;
    for i in 0..10_000u64 {
        acc = acc.wrapping_add(i.wrapping_mul(31));
    }
    std::hint::black_box(acc);
    let second = process_cpu_time_us().expect("cpu time available on host");
    assert!(second >= first);
}

#[test]
fn protocol_helpers_match_windows_handler_semantics() {
    assert_eq!(protocol_registry_key("hiddify"), r"SOFTWARE\Classes\hiddify");
    assert_eq!(sanitize_protocol_arg("%s"), "\"%1\"");
    assert_eq!(sanitize_protocol_arg("a\"b"), "\"a\\\"b\"");
    assert_eq!(
        build_protocol_command(r"C:\App\Hiddify.exe", None),
        r#""C:\App\Hiddify.exe" "%1""#
    );
    assert_eq!(
        build_protocol_command(r"C:\Program Files\Hiddify\Hiddify.exe", None),
        r#""C:\Program Files\Hiddify\Hiddify.exe" "%1""#
    );
    assert_eq!(
        build_protocol_command(r#""C:\Program Files\Hiddify\Hiddify.exe""#, None),
        r#""C:\Program Files\Hiddify\Hiddify.exe" "%1""#
    );
    assert_eq!(
        build_protocol_command(
            r"C:\App\Hiddify.exe",
            Some(&["--url".to_string(), "%s".to_string()])
        ),
        r#""C:\App\Hiddify.exe" "--url" "%1""#
    );

    assert!(is_in_temp_dir(
        r"C:\Users\Alice\AppData\Local\Temp\Hiddify.exe",
        &[r"C:\Windows\Temp"]
    ));
    assert!(is_in_temp_dir(
        r"D:\CustomTemp\Hiddify.exe",
        &[r"D:\CustomTemp\"]
    ));
    assert!(!is_in_temp_dir(
        r"C:\Program Files\Hiddify\Hiddify.exe",
        &[r"C:\Users\Alice\AppData\Local\Temp"]
    ));
}

#[cfg(not(windows))]
#[test]
fn url_protocol_registration_is_safe_noop_on_non_windows() {
    let reg = register_url_protocol(&RegisterUrlProtocolRequest {
        scheme: "hiddify".to_string(),
        executable: None,
        arguments: None,
    });
    assert!(reg.ok && reg.skipped);

    let unreg = unregister_url_protocol("hiddify");
    assert!(unreg.ok && unreg.skipped);
}
