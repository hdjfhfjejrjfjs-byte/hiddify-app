#![allow(unused_imports)]

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_diagnostics::*;

    #[test]
    fn telegram_report_link_matches_dart_vectors() {
        assert_eq!(
            telegram_report_payload(&TelegramReportInput {
                os: "android",
                ov: "14",
                v: "50901",
                pm: Some("play"),
                t: "c",
                l: None,
                a: None,
            }),
            "b3M9YW5kcm9pZDtvdj0xNDt2PTUwOTAxO3BtPXBsYXk7dD1j"
        );
        assert_eq!(
            telegram_report_url(
                DEFAULT_TELEGRAM_BOT,
                &TelegramReportInput {
                    os: "win",
                    ov: "11",
                    v: "50901",
                    pm: Some("msix"),
                    t: "c",
                    l: None,
                    a: None,
                }
            ),
            "https://t.me/hiddify_issues_bot?start=b3M9d2luO292PTExO3Y9NTA5MDE7cG09bXNpeDt0PWM"
        );

        let over = telegram_report_payload(&TelegramReportInput {
            os: "linux",
            ov: "6.8.12-300",
            v: "50901",
            pm: Some("appimage"),
            t: "b",
            l: Some("fa"),
            a: Some("x64"),
        });
        assert!(over.len() <= 64);
        let decoded = String::from_utf8(BASE64_URL_SAFE_NO_PAD.decode(over).unwrap()).unwrap();
        assert_eq!(decoded, "os=linux;ov=6.8.12-300;v=50901;pm=appimage;t=b");
    }

    #[test]
    fn os_version_and_distro_detection() {
        assert_eq!(windows_version("\"Windows 10 Pro\" 10.0 (Build 22631)"), "11");
        assert_eq!(windows_version("\"Windows 10 Pro\" 10.0 (Build 19045)"), "10");
        assert_eq!(windows_version("something else"), "");

        assert_eq!(
            linux_distro("NAME=\"Ubuntu\"\nID=ubuntu\nVERSION_ID=\"24.04\"\n"),
            ("ubu".to_string(), "24.04".to_string())
        );
        assert_eq!(
            linux_distro("ID=\"opensuse-tumbleweed\"\nVERSION_ID=\"20261101\"\n"),
            ("sus".to_string(), "20261101".to_string())
        );
        assert_eq!(
            linux_distro("ID='someos'\nVERSION_ID='3'\n"),
            ("linux".to_string(), "3".to_string())
        );
    }

    #[test]
    fn crash_excerpt_and_filename_metadata() {
        let log = "info: starting\npanic: runtime error: index out of range\ngoroutine 1 [running]:\nmain.main()\n";
        let ex = extract_crash_excerpt(log, true).expect("excerpt");
        assert_eq!(ex.headline, "panic: runtime error: index out of range");
        assert!(ex.text.starts_with("panic: runtime error:"));

        assert_eq!(crash_file_kind("2026-11-13T19-48-43-2-android.txt"), "android");
        assert_eq!(crash_file_time("2026-11-13T19-48-43-android.txt"), "2026-11-13T19:48:43Z");
    }

    #[test]
    fn changelog_extraction_handles_persian_and_boundaries() {
        let md = "<!-- comment -->\r\n## تغییرات\r\n- Fix A\r\n- Fix B\r\n## Downloads\r\n| OS | Link |";
        assert_eq!(extract_changelog(md).as_deref(), Some("- Fix A\n- Fix B"));
    }

    #[test]
    fn log_sink_stack_origin_crash_store_and_windows_crash() {
        use core_guard::*;
        use log_crash_store::*;

        let dir = tempfile::tempdir().expect("tempdir");
        let log_path = dir.path().join("nested/app.log");
        assert!(open_log_file(log_path.to_str().unwrap()));
        write_log_line("SEVERE broke");
        assert_eq!(
            std::fs::read_to_string(&log_path).unwrap(),
            "SEVERE broke\n"
        );
        close_log_file();

        let stack = "#0      appLogger.error (package:hiddify/core/logger/custom.dart:10:5)\n#1      ProfileRepository.save.<anonymous closure> (package:hiddify/features/profile/repo.dart:88:12)";
        assert_eq!(
            origin_of_stack(stack, "package:hiddify/", "package:hiddify/core/logger/").as_deref(),
            Some("ProfileRepository.save (repo.dart:88)")
        );

        assert!(open_app_crash_store(dir.path().to_str().unwrap()));
        record_app_crash("dart", "same");
        record_app_crash("dart", "same");
        assert_eq!(list_app_crash_files(dir.path().to_str().unwrap()).len(), 1);
        for i in 0..15 {
            record_app_crash("native", &format!("err {i}"));
        }
        assert_eq!(list_app_crash_files(dir.path().to_str().unwrap()).len(), 10);

        assert_eq!(
            describe_windows_exit_code(-1073741819).as_deref(),
            Some("ended by Windows: access violation (0xc0000005)")
        );
        assert_eq!(
            core_crash_headline("Exception 0xc0000005 0x0 0x7ff8\nPC=0x1").as_deref(),
            Some("Exception 0xc0000005 0x0 0x7ff8")
        );
        assert!(is_core_gone_grpc_error(14, None));
        assert!(is_core_gone_grpc_error(
            2,
            Some("HTTP/2 error: Connection is being forcefully terminated.")
        ));
        assert!(!is_core_gone_grpc_error(2, Some("other")));

        // AUDIT-14: Firewall custom CIDR / DNS lists must be scrubbed from diagnostics reports
        let mut prefs = serde_json::Map::new();
        prefs.insert("kill_switch_mode".to_string(), serde_json::json!("soft"));
        prefs.insert(
            "kill_switch_allowed_cidrs".to_string(),
            serde_json::json!(["203.0.113.10", "198.51.100.0/24"]),
        );
        prefs.insert(
            "kill_switch_blocked_cidrs".to_string(),
            serde_json::json!(["192.0.2.0/24"]),
        );
        prefs.insert(
            "kill_switch_allowed_dns".to_string(),
            serde_json::json!(["9.9.9.9", "1.1.1.1", "8.8.8.8"]),
        );
        let scrubbed = scrub_preferences_map(&prefs);
        assert_eq!(scrubbed["kill_switch_mode"], serde_json::json!("soft"));
        assert_eq!(
            scrubbed["kill_switch_allowed_cidrs"],
            serde_json::json!("<2 entries>")
        );
        assert_eq!(
            scrubbed["kill_switch_blocked_cidrs"],
            serde_json::json!("<1 entries>")
        );
        assert_eq!(
            scrubbed["kill_switch_allowed_dns"],
            serde_json::json!("<3 entries>")
        );
    }
}

mod report_export_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_diagnostics::report_export::*;
    use std::io::{Cursor, Read};
    use zip::ZipArchive;

    fn write_test_file(path: &Path, content: &str) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }

    fn read_zip_entries(bytes: &[u8]) -> BTreeMap<String, Vec<u8>> {
        let mut archive = ZipArchive::new(Cursor::new(bytes)).unwrap();
        let mut map = BTreeMap::new();
        for i in 0..archive.len() {
            let mut file = archive.by_index(i).unwrap();
            if file.name().ends_with('/') {
                continue;
            }
            let mut buf = Vec::new();
            file.read_to_end(&mut buf).unwrap();
            let stripped = file
                .name()
                .split_once('/')
                .map(|(_, rest)| rest.to_string())
                .unwrap_or_else(|| file.name().to_string());
            map.insert(stripped, buf);
        }
        map
    }

    #[test]
    fn sanitize_report_text_matches_all_libbox_vectors() {
        let time_and_ip_cases = [
            (
                "[2026-11-09 10:01:22 +0000] (packet-tunnel) starting",
                "[2026-11-09 10:01:22 +0000] (packet-tunnel) starting",
            ),
            (
                "10:01:22.534989 [DEBUG] dns: exchange",
                "10:01:22.534989 [DEBUG] dns: exchange",
            ),
            (
                "+0330 2026-11-09 13:32:04 INFO[0004] started",
                "+0330 2026-11-09 13:32:04 INFO[0004] started",
            ),
            ("connect to 2001:db8::1 failed", "connect to <ipv6> failed"),
            (
                "connect to [2001:db8:0:0:1:2:3:4]:443",
                "connect to [<ipv6>]:443",
            ),
            ("from fe80::1%en0: refused", "from <ipv6>: refused"),
            (
                "lookup succeed: 2606:4700:4700::1111 2606:4700:4700::1001",
                "lookup succeed: <ipv6> <ipv6>",
            ),
            ("std::vector, Foo::Bar", "std::vector, Foo::Bar"),
            ("dial ::1 and ::", "dial <ipv6> and <ipv6>"),
            (
                "WIFI state changed: SSID=home, BSSID=a4:2b:b0:1c:9e:7f",
                "WIFI state changed: SSID=home, BSSID=<mac>",
            ),
            (
                "inbound connection from 192.0.2.4:52862 to 198.51.100.7:443",
                "inbound connection from <ipv4>:52862 to <ipv4>:443",
            ),
        ];
        for (input, expected) in time_and_ip_cases {
            let got = String::from_utf8(sanitize_report_text(input.as_bytes())).unwrap();
            assert_eq!(got, expected, "input: {input}");
        }

        let domain_cases = [
            (
                "connection download closed: remote error: resolve error: lookup ire-oneid.shalltry.com on 10.0.0.1:53: no such host",
                "connection download closed: remote error: resolve error: lookup <domain>.com on <ipv4>:53: no such host",
            ),
            (
                "dns: exchanged A www.digikala.ir. 60 IN A 192.0.2.1",
                "dns: exchanged A <domain>.ir. 60 IN A <ipv4>",
            ),
            (
                "outbound/vless[proxy]: outbound connection to Example.CO.uk:443",
                "outbound/vless[proxy]: outbound connection to <domain>.uk:443",
            ),
            (
                "sniffed domain=api.telegram.org protocol=tls",
                "sniffed domain=<domain>.org protocol=tls",
            ),
            (
                "open configuration.json and libbox.so failed",
                "open configuration.json and libbox.so failed",
            ),
            (
                "github.com/sagernet/sing-box/route.(*Router).Start",
                "github.com/sagernet/sing-box/route.(*Router).Start",
            ),
            (
                "/Applications/Hiddify.app/Contents/MacOS/Hiddify",
                "/Applications/Hiddify.app/Contents/MacOS/Hiddify",
            ),
            (
                "#0 ref.read (package:hiddify/main.dart:12)",
                "#0 ref.read (package:hiddify/main.dart:12)",
            ),
            ("version 5.9.2 build 1.2.3", "version 5.9.2 build 1.2.3"),
            ("send to bug@hiddify.com", "send to <email>"),
            ("fetch https://sub.example.com/x?token=1", "fetch https://<host>"),
        ];
        for (input, expected) in domain_cases {
            let got = String::from_utf8(sanitize_report_text(input.as_bytes())).unwrap();
            assert_eq!(got, expected, "input: {input}");
        }
    }

    #[test]
    fn list_crash_reports_and_export_with_age_encryption_match_go_tests() {
        let working = tempfile::tempdir().unwrap();
        let temp = tempfile::tempdir().unwrap();

        write_test_file(
            &working.path().join("crash_reports/2026-10-30T10-00-00/go.log"),
            "panic: boom at 1.2.3.4\n\ngoroutine 1 [running]:\nmain.main()\n",
        );
        write_test_file(
            &working.path().join("crash_reports/2026-10-31T10-00-00/go.log"),
            "some library warning\n",
        );
        write_test_file(
            &working.path().join("oom_reports/2026-10-29T10-00-00/metadata.json"),
            "{}",
        );
        write_test_file(
            &working.path().join("data/stderrGRPC_BACKGROUND.log"),
            "fatal error: concurrent map writes\n",
        );
        write_test_file(&working.path().join("data/stderrGRPC_NORMAL.log"), "   \n");

        let reports = list_core_crash_reports(working.path());
        let by_name: BTreeMap<String, bool> =
            reports.iter().map(|r| (r.name.clone(), r.is_crash)).collect();
        assert_eq!(by_name.get("2026-10-29T10-00-00"), Some(&true));
        assert_eq!(by_name.get("2026-10-30T10-00-00"), Some(&true));
        assert_eq!(by_name.get("2026-10-31T10-00-00"), Some(&false));
        assert_eq!(by_name.get("data/stderrGRPC_BACKGROUND.log"), Some(&true));
        assert!(!by_name.contains_key("data/stderrGRPC_NORMAL.log"));
        assert_eq!(reports[0].crashed_at, "2026-10-29T10:00:00Z");
        assert_eq!(reports[0].source, "oom_reports");

        // Prepare sensitive config + goroutine + logs and verify age X25519 encryption roundtrip
        write_test_file(
            &working.path().join("data/box.log"),
            "INFO a secret log line from 5.6.7.8\n",
        );
        write_test_file(
            &working.path().join("data/goroutines-grpc_normal.previous.txt"),
            "goroutine 1 [running]:\nmain.main()\n",
        );
        write_test_file(
            &working.path().join("data/current-config.json"),
            r#"{"outbounds":[{"type":"vless","tag":"p","server":"my.server.example","server_port":443,"uuid":"0a1b2c3d-1111-2222-3333-444455556666"}]}"#,
        );

        #[allow(deprecated)]
        let identity = age::x25519::Identity::generate();
        #[allow(deprecated)]
        let pub_key = identity.to_public().to_string();

        let mut extra = BTreeMap::new();
        let app_info = br#"{"app":{"version":"5.9.3"},"settings":{"mode":"tun","window_size":"<set>"}}"#.to_vec();
        extra.insert("app-info.json".to_string(), app_info.clone());
        extra.insert(
            "app-logs.txt".to_string(),
            b"app log line password=hunter2\n".to_vec(),
        );
        let mut generic = BTreeMap::new();
        let app_crash = b"StateError: boom\n#0 main (package:hiddify/main.dart:10)\n".to_vec();
        generic.insert("app-crash-1.txt".to_string(), app_crash.clone());

        let outcome = export_diagnostics_report(&ExportDiagnosticsOptions {
            working_dir: working.path(),
            temp_dir: temp.path(),
            unencrypted: false,
            inline: false,
            public_key_override: Some(&pub_key),
            extra_files: extra,
            generic_files: generic,
            mode: Some("GRPC_NORMAL"),
            core_version: Some("5.9.3"),
            core_commit: Some("abc1234"),
            core_state: Some("STOPPED"),
            destination_path: None,
        })
        .unwrap();

        assert!(outcome.encrypted);
        assert!(outcome.path.ends_with("hiddify-001.zip"));
        // Staging dir must be removed, leaving only hiddify-001.zip
        assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 1);

        let outer_bytes = fs::read(&outcome.path).unwrap();
        let outer_files = read_zip_entries(&outer_bytes);
        assert!(outer_files.contains_key("metadata.json"));
        assert!(outer_files.contains_key("README.txt"));
        assert!(outer_files.contains_key("sensitive.encrypted.age"));
        assert!(outer_files.contains_key("goroutines/goroutines-grpc_normal.previous.txt"));
        assert_eq!(outer_files.get("app/app-crash-1.txt"), Some(&app_crash));
        assert!(!String::from_utf8_lossy(&outer_bytes).contains("secret log line"));

        let meta_str = String::from_utf8(outer_files["metadata.json"].clone()).unwrap();
        assert!(meta_str.contains(r#""version": "5.9.3""#));
        assert!(meta_str.contains(r#""encrypted": true"#));
        assert!(meta_str.contains(r#""window_size": "<set>""#));

        let readme_str = String::from_utf8(outer_files["README.txt"].clone()).unwrap();
        assert!(readme_str.contains("    logs/box.log\n"));

        // Decrypt sensitive.encrypted.age with the X25519 identity
        let decryptor = age::Decryptor::new(Cursor::new(&outer_files["sensitive.encrypted.age"])).unwrap();
        let mut reader = decryptor
            .decrypt(std::iter::once(&identity as &dyn age::Identity))
            .unwrap();
        let mut inner_zip_bytes = Vec::new();
        reader.read_to_end(&mut inner_zip_bytes).unwrap();
        let inner_files = read_zip_entries(&inner_zip_bytes);

        let box_log = String::from_utf8(inner_files["logs/box.log"].clone()).unwrap();
        assert!(box_log.contains("secret log line from <ipv4>"));
        let app_logs = String::from_utf8(inner_files["app/app-logs.txt"].clone()).unwrap();
        assert!(!app_logs.contains("hunter2"));
        assert!(app_logs.contains("password=<redacted>"));
        let cfg_str = String::from_utf8(inner_files["config.json"].clone()).unwrap();
        assert!(!cfg_str.contains("my.server.example"));
        assert!(!cfg_str.contains("0a1b2c3d"));
        assert!(cfg_str.contains(r#""server_port": 443"#));

        // Unencrypted copy keeps report number 001 (`hiddify-001-unencrypted.zip`)
        let clear = export_diagnostics_report(&ExportDiagnosticsOptions {
            working_dir: working.path(),
            temp_dir: temp.path(),
            unencrypted: true,
            inline: false,
            public_key_override: Some(&pub_key),
            ..Default::default()
        })
        .unwrap();
        assert!(!clear.encrypted);
        assert!(clear.path.ends_with("hiddify-001-unencrypted.zip"));

        // Invalid non-age key must refuse export
        let bad_key = export_diagnostics_report(&ExportDiagnosticsOptions {
            working_dir: working.path(),
            temp_dir: temp.path(),
            public_key_override: Some("not-an-age-key"),
            ..Default::default()
        });
        assert!(bad_key.is_err());
    }

    #[test]
    fn app_relative_path_and_report_numbering_match_go() {
        assert_eq!(
            app_relative_path("/Users/someone/Library/Application Support/apple.hiddify.com"),
            "apple.hiddify.com"
        );
        assert_eq!(
            app_relative_path("/data/user/0/app.hiddify.com/files"),
            "app.hiddify.com/files"
        );
        assert_eq!(
            app_relative_path("/home/someone/apps/Hiddify/portable_data"),
            "Hiddify/portable_data"
        );
        assert_eq!(app_relative_path("/home/someone/data"), "data");

        let dir = tempfile::tempdir().unwrap();
        assert_eq!(report_name(dir.path(), "stamp", false, false), "hiddify-001.zip");
        assert_eq!(
            report_name(dir.path(), "stamp", false, true),
            "hiddify-001-unencrypted.zip"
        );
        assert_eq!(report_name(dir.path(), "stamp", false, false), "hiddify-002.zip");
        assert_eq!(report_name(dir.path(), "stamp", true, false), "hiddify-stamp.zip");
        assert_eq!(report_name(dir.path(), "stamp", false, false), "hiddify-003.zip");
    }

    #[test]
    fn windows_interface_aggregation_matches_go_diagnostics_network() {
        let ip_rows = vec![
            RawIpInterfaceEntry {
                luid: 100,
                index: 1,
                name: "Loopback Pseudo-Interface 1".to_string(),
                if_type: IF_TYPE_SOFTWARE_LOOPBACK,
                up: true,
                is_ipv6: false,
                connected: true,
                disable_default_routes: false,
                metric: 75,
                automatic_metric: true,
                forwarding: false,
                weak_host_send: false,
            },
            RawIpInterfaceEntry {
                luid: 200,
                index: 12,
                name: "Wi-Fi".to_string(),
                if_type: 71,
                up: true,
                is_ipv6: false,
                connected: true,
                disable_default_routes: true,
                metric: 35,
                automatic_metric: true,
                forwarding: false,
                weak_host_send: false,
            },
            RawIpInterfaceEntry {
                luid: 200,
                index: 12,
                name: "Wi-Fi".to_string(),
                if_type: 71,
                up: true,
                is_ipv6: true,
                connected: true,
                disable_default_routes: false,
                metric: 35,
                automatic_metric: true,
                forwarding: false,
                weak_host_send: false,
            },
            RawIpInterfaceEntry {
                luid: 300,
                index: 5,
                name: "Ethernet".to_string(),
                if_type: 6,
                up: false,
                is_ipv6: false,
                connected: false,
                disable_default_routes: false,
                metric: 25,
                automatic_metric: true,
                forwarding: false,
                weak_host_send: false,
            },
        ];
        let unicast = vec![(200, false), (200, false), (200, true)];
        let routes = vec![(200, 0, 50, false), (200, 0, 20, false), (200, 24, 5, false)];

        let list = aggregate_windows_interfaces(&ip_rows, &unicast, &routes);
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].index, 12);
        assert_eq!(list[0].name, "Wi-Fi");
        let ipv4 = list[0].ipv4.as_ref().unwrap();
        assert!(ipv4.disable_default_routes);
        assert_eq!(ipv4.addresses, 2);
        assert_eq!(ipv4.default_route_metric, Some(20));
        let ipv6 = list[0].ipv6.as_ref().unwrap();
        assert_eq!(ipv6.addresses, 1);
        assert_eq!(ipv6.default_route_metric, None);

        let val = serde_json::to_value(&list[0]).unwrap();
        assert_eq!(val["type"], 71);
        assert_eq!(val["ipv4"]["disableDefaultRoutes"], true);
        assert_eq!(val["ipv4"]["defaultRouteMetric"], 20);
        assert!(val["ipv6"].get("defaultRouteMetric").is_none());
    }
}

