#![allow(unused_imports)]

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_profile::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    #[test]
    fn content_disposition_and_base64_title() {
        assert_eq!(
            filename_from_content_disposition("attachment; filename=\"MyProfile.txt\""),
            "MyProfile.txt"
        );
        assert_eq!(
            filename_from_content_disposition(
                "attachment; filename=\"fallback.txt\"; filename*=UTF-8''%D9%BE%D8%B1%D9%88%D9%81%D8%A7%DB%8C%D9%84"
            ),
            "پروفایل"
        );
        assert_eq!(
            filename_from_content_disposition(
                "attachment; filename=\"safe.txt\"; filename*=UTF-8''%zz%zz"
            ),
            "safe.txt"
        );

        assert_eq!(decode_base64_title("U3RvY2tob2xtIDE"), "Stockholm 1");
        assert_eq!(decode_base64_title("not base64!"), "");
    }

    #[test]
    fn subscription_userinfo_matches_all_dart_edge_cases() {
        let normal =
            parse_subscription_info("upload=0;download=1024;total=10240.5;expire=1704054600.55")
                .unwrap();
        assert_eq!(normal.total, 10240);
        assert_eq!(normal.expire_secs, 1704054600);

        let unlimited =
            parse_subscription_info("upload=100;download=200;total=1e999;expire=99999999999999999999")
                .unwrap();
        assert_eq!(unlimited.total, INFINITE_TRAFFIC_THRESHOLD + 1);
        assert_eq!(unlimited.expire_secs, INFINITE_TIME_THRESHOLD);

        for bad_upload in ["NaN", "-1", "-Infinity"] {
            assert!(parse_subscription_info(&format!(
                "upload={bad_upload};download=200;total=1000;expire=1704054600"
            ))
            .is_none());
        }
        assert!(parse_subscription_info("upload=100;download=200").is_none());
    }

    #[test]
    fn deep_links_and_protocol_detection() {
        let link = parse_link("hiddify://install-config?url=https%3A%2F%2Fsub.com%2Fx#MyProfile")
            .expect("deep link");
        assert_eq!(link.url, "https://sub.com/x");
        assert_eq!(link.name, "MyProfile");

        assert_eq!(
            generate_sub_share_link("https://panel.example.com:2053/sub/abc", Some("My Profile")),
            "https://panel.example.com:2053/sub/abc#My%20Profile"
        );
        assert_eq!(
            generate_sub_share_link("https://example.com/sub#Old", None),
            "https://example.com/sub#Old"
        );

        assert_eq!(detect_protocol("vless://uuid@1.2.3.4:443#My%20Server"), "My Server");
        assert_eq!(detect_protocol("naive+https://u:p@1.2.3.4:443"), "Naive");
        assert_eq!(detect_protocol("psiphon://"), "Psiphon");
        assert_eq!(
            detect_protocol("client\ndev tun\nremote vpn.example.com 1194\n<ca>\ncert\n</ca>"),
            "OpenVPN"
        );
    }

    #[test]
    fn zip_extraction_filters_macos_junk_and_oversized_files() {
        let mut buf = Cursor::new(Vec::new());
        {
            let mut zip = ZipWriter::new(&mut buf);
            let opts = SimpleFileOptions::default();
            zip.add_directory("export/", opts).unwrap();
            zip.start_file("export/. 🇳🇱 Free-1.conf", opts).unwrap();
            zip.write_all(&[0xEF, 0xBB, 0xBF, b'k', b'e', b'p', b't'])
                .unwrap();
            zip.start_file("__MACOSX/export/._junk.conf", opts).unwrap();
            zip.write_all(b"junk").unwrap();
            zip.start_file("export/._other.conf", opts).unwrap();
            zip.write_all(b"junk").unwrap();
            zip.start_file("export/big.conf", opts).unwrap();
            zip.write_all(&vec![b'x'; 256 * 1024 + 1]).unwrap();
            zip.start_file("export/.hidden", opts).unwrap();
            zip.write_all(b"kept too").unwrap();
            zip.finish().unwrap();
        }
        assert_eq!(read_zip_text(buf.get_ref()), "kept\n#===\nkept too");
    }

    #[test]
    fn download_problem_and_link_expansion() {
        use download::*;

        assert_eq!(DownloadProblemKind::of_core(0, 200), None);
        assert_eq!(
            DownloadProblemKind::of_core(4, 0),
            Some(DownloadProblemKind::Reset)
        );
        assert_eq!(
            DownloadProblemKind::classify_dio(None, "unknown", false, false, "Connection refused"),
            DownloadProblemKind::Refused
        );
        assert_eq!(
            DownloadProblemKind::most_telling(&[
                DownloadProblemKind::Reset,
                DownloadProblemKind::Denied
            ]),
            DownloadProblemKind::Denied
        );
        assert!(!DownloadProblemKind::Denied.may_pass());
        assert!(DownloadProblemKind::ServerError.may_pass());

        let plan = plan_link_expansion(
            "vless://a\nhttps://sub.example.com/path \ntrojan://b",
            false,
        );
        assert_eq!(plan.targets.len(), 1);
        assert_eq!(plan.targets[0].index, 1);
        assert_eq!(plan.targets[0].url, "https://sub.example.com/path");

        let merged = merge_expanded_links(&plan.decoded_text, &[(1, "  ss://expanded  ".to_string())]);
        assert_eq!(merged, "vless://a\nss://expanded\ntrojan://b");
    }
}

mod pipeline_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_profile::pipeline::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    #[test]
    fn remote_pipeline_fetches_expands_inner_links_concurrently_and_writes_once() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();

        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                thread::spawn(move || {
                    let mut s = stream;
                    let mut r = BufReader::new(s.try_clone().unwrap());
                    let mut req_line = String::new();
                    let _ = r.read_line(&mut req_line);
                    loop {
                        let mut h = String::new();
                        if r.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                            break;
                        }
                    }
                    let path = req_line.split_whitespace().nth(1).unwrap_or("/");
                    match path {
                        "/main" => {
                            let body = format!(
                                "# profile-update-interval: 6\nhttp://{addr}/sub1\nhttp://{addr}/sub2"
                            );
                            let resp = format!(
                                "HTTP/1.1 200 OK\r\nProfile-Title: base64:TXkgVmlw\r\nSubscription-Userinfo: upload=10;download=20;total=100;expire=1800000000\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            );
                            let _ = s.write_all(resp.as_bytes());
                        }
                        "/sub1" => {
                            let body = "vless://node1@1.1.1.1:443#Node1";
                            let resp = format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            );
                            let _ = s.write_all(resp.as_bytes());
                        }
                        "/sub2" => {
                            let body = "trojan://node2@2.2.2.2:443#Node2";
                            let resp = format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}",
                                body.len()
                            );
                            let _ = s.write_all(resp.as_bytes());
                        }
                        _ => {
                            let _ = s.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
                        }
                    }
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let tmp = dir.path().join("sub.txt");
        let res = fetch_and_prepare_remote_attempt(&RemoteProfileAttemptRequest {
            url: format!("http://{addr}/main"),
            temp_file_path: tmp.to_string_lossy().into_owned(),
            user_agent: "HiddifyTest/5".to_string(),
            hwid_base: None,
            hwid_per_host: true,
            proxy_port: 0,
            proxy_secret: String::new(),
            core_timeout_ms: 5_000,
            app_timeout_ms: 5_000,
            skip_core_direct: false,
            prior_core_failure: None,
            cancel_task_id: 0,
            metadata: ProfileMetadataInput {
                remote_url: Some(format!("http://{addr}/main")),
                ..Default::default()
            },
        });

        assert_eq!(res.status, "ok", "{res:?}");
        let meta = res.resolved.expect("resolved");
        assert_eq!(meta.name, "My Vip");
        assert_eq!(meta.update_interval_hours, Some(6));
        assert_eq!(meta.sub_info.unwrap().download, 20);

        let written = fs::read_to_string(&tmp).unwrap();
        assert!(written.contains("vless://node1@1.1.1.1:443#Node1"));
        assert!(written.contains("trojan://node2@2.2.2.2:443#Node2"));
        assert!(!written.contains("/sub1"));
    }
}

