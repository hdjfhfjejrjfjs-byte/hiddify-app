#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use hiddify_net::ezytel::*;
use hiddify_net::fetch_url::encode_hpack_literal;
use hiddify_net::grpcweb::{write_h2_frame, FLAG_END_HEADERS, FLAG_END_STREAM, H2_CLIENT_PREFACE, H2_DATA, H2_HEADERS, H2_SETTINGS};

#[test]
fn md5_jalali_parse_channels_and_e2e_fronting_and_grpc_match_go() {
    // RFC 1321 MD5 vectors
    assert_eq!(md5sum(b""), "d41d8cd98f00b204e9800998ecf8427e");
    assert_eq!(md5sum(b"abc"), "900150983cd24fb0d6963f7d28e17f72");

    // ParseChannels parity
    let parsed = parse_channels_raw(
        "  @Durov \nhttps://t.me/s/Hiddify\n\"HTTP://t.me/durov/\"\n  \n'telegram'\n",
    );
    assert_eq!(
        parsed.channel_ids,
        vec![
            "durov".to_string(),
            "hiddify".to_string(),
            "telegram".to_string()
        ]
    );

    // Jalali date conversion parity: 2024-03-20T00:00:00Z -> 2024-03-20 03:30 IRST -> 1403-01-01 03:30 (Nowruz!)
    let ts = parse_rfc3339_unix("2024-03-20T00:00:00+00:00").unwrap();
    assert_eq!(date_convert(ts), "1403-01-01 03:30");
    assert_eq!(date_easy_read(ts, ts + 60), "Today 03:30");
    assert_eq!(date_easy_read(ts, ts + 86_400), "Yesterday 03:30");

    // Loopback domain-fronted upstream + image server
    let upstream = TcpListener::bind("127.0.0.1:0").unwrap();
    let up_addr = upstream.local_addr().unwrap();
    let serve_ok = Arc::new(AtomicBool::new(true));
    let serve_ok_bg = serve_ok.clone();
    thread::spawn(move || {
        for stream in upstream.incoming().flatten() {
            let ok_mode = serve_ok_bg.load(Ordering::Acquire);
            thread::spawn(move || {
                let mut s = stream;
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut req_line = String::new();
                if r.read_line(&mut req_line).unwrap_or(0) == 0 {
                    return;
                }
                let mut host_hdr = String::new();
                loop {
                    let mut h = String::new();
                    if r.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                        break;
                    }
                    if let Some((k, v)) = h.split_once(':') {
                        if k.trim().eq_ignore_ascii_case("host") {
                            host_hdr = v.trim().to_string();
                        }
                    }
                }
                let path = req_line.split_whitespace().nth(1).unwrap_or("/");
                if !ok_mode {
                    let _ = s.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 4\r\n\r\nfail");
                    return;
                }
                if host_hdr == "t-me.translate.goog" && path.starts_with("/s/durov") {
                    let html = concat!(
                        r#"<html><head><meta property="og:title" content="Pavel Durov">"#,
                        r#"<meta property="og:image" content="https://cdn4.telesco.pe/avatar.jpg"></head>"#,
                        r#"<body><header><div class="tgme_header_title"><span>Pavel Durov</span></div>"#,
                        r#"<div class="tgme_header_counter">10M subscribers</div>"#,
                        r#"<img class="tgme_page_photo_image" src="https://cdn4.telesco.pe/avatar.jpg"></header>"#,
                        r#"<main><div class="messages_more_wrap"><a data-before="40">More</a></div>"#,
                        r#"<div data-post="durov/42"><div class="tgme_widget_message_text">Hello <b>World</b></div>"#,
                        r#"<img src="https://cdn4.telesco.pe/post1.jpg">"#,
                        r#"<time datetime="2024-03-20T00:00:00+00:00">Mar 20</time></div></main></body></html>"#
                    );
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{html}",
                        html.len()
                    );
                    let _ = s.write_all(resp.as_bytes());
                } else if host_hdr == "cdn4-telesco-pe.translate.goog" {
                    let img = b"\xff\xd8\xff\xe0MOCKJPEG";
                    let hdr = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n", img.len());
                    let _ = s.write_all(hdr.as_bytes());
                    let _ = s.write_all(img);
                } else {
                    let _ = s.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
                }
            });
        }
    });

    let cache = tempfile::tempdir().unwrap();
    let svc = Arc::new(EzytelService::with_base_url(
        &cache.path().to_string_lossy(),
        &format!("http://{up_addr}"),
    ));

    let info = svc
        .get_channel_info(&ChannelInfoRequest {
            channel_id: "durov".to_string(),
            last_read: 40,
            disable_inline_images: false,
        })
        .unwrap();
    assert!(info.ok);
    assert_eq!(info.name, "Pavel Durov");
    assert_eq!(info.description, "Hello World");
    assert_eq!(info.last_post_id, 42);
    assert_eq!(info.newmsg, "+2");
    assert_eq!(info.date_str, "01-01 03:30");
    assert!(info.avatar_path.starts_with("data:image/jpeg;base64,"));

    let msgs = svc
        .get_channel_messages(&ChannelMessagesRequest {
            channel_id: "durov".to_string(),
            before: 0,
            disable_inline_images: false,
        })
        .unwrap();
    assert_eq!(msgs.last_post_id, 42);
    assert!(msgs.html.contains("load_more(40,'durov',this)"));
    assert!(msgs.html.contains("data:image/jpeg;base64,"));
    assert!(msgs.html.contains("1403-01-01 03:30"));

    // Offline fallback from cached `<chid>.json` snapshot
    serve_ok.store(false, Ordering::Release);
    let stale = svc
        .get_channel_info(&ChannelInfoRequest {
            channel_id: "durov".to_string(),
            last_read: 40,
            disable_inline_images: false,
        })
        .unwrap();
    assert!(!stale.ok);
    assert_eq!(stale.newmsg, "OFF");
    assert!(stale.avatar_path.starts_with("data:image/jpeg;base64,"));
    serve_ok.store(true, Ordering::Release);

    // End-to-end h2c gRPC server test (`/ezytel.Ezytel/ParseChannels` & `GetChannelInfo`)
    let grpc_lis = TcpListener::bind("127.0.0.1:0").unwrap();
    let grpc_addr = grpc_lis.local_addr().unwrap();
    let stop = Arc::new(AtomicBool::new(false));
    let stop_bg = stop.clone();
    let svc_bg = svc.clone();
    let server_join =
        thread::spawn(move || serve_ezytel_grpc_on_listener(grpc_lis, svc_bg, stop_bg));

    let mut client = TcpStream::connect(grpc_addr).unwrap();
    client.write_all(H2_CLIENT_PREFACE).unwrap();
    write_h2_frame(&mut client, H2_SETTINGS, 0, 0, &[]).unwrap();

    let mut hpack = Vec::new();
    hpack.push(0x83); // :method = POST
    hpack.push(0x86); // :scheme = http
    encode_hpack_literal(&mut hpack, ":path", "/ezytel.Ezytel/ParseChannels");
    encode_hpack_literal(&mut hpack, "content-type", "application/grpc");
    write_h2_frame(&mut client, H2_HEADERS, FLAG_END_HEADERS, 1, &hpack).unwrap();

    let pb_req = pb::encode_parse_channels_req(&ParseChannelsRequest {
        raw: "@hiddify\nt.me/durov".to_string(),
    });
    let mut grpc_body = vec![0u8];
    grpc_body.extend_from_slice(&(pb_req.len() as u32).to_be_bytes());
    grpc_body.extend_from_slice(&pb_req);
    write_h2_frame(&mut client, H2_DATA, FLAG_END_STREAM, 1, &grpc_body).unwrap();
    client.flush().unwrap();

    let mut resp_data = Vec::new();
    loop {
        let mut fh = [0u8; 9];
        client.read_exact(&mut fh).unwrap();
        let len = ((fh[0] as usize) << 16) | ((fh[1] as usize) << 8) | (fh[2] as usize);
        let ftype = fh[3];
        let flags = fh[4];
        let sid = u32::from_be_bytes([fh[5] & 0x7f, fh[6], fh[7], fh[8]]);
        let mut payload = vec![0u8; len];
        if len > 0 {
            client.read_exact(&mut payload).unwrap();
        }
        if ftype == H2_DATA && sid == 1 {
            resp_data.extend_from_slice(&payload);
        }
        if sid == 1 && (flags & FLAG_END_STREAM) != 0 {
            break;
        }
    }
    assert!(resp_data.len() > 5);
    let decoded = pb::decode_parse_channels_resp(&resp_data[5..]).unwrap();
    assert_eq!(
        decoded.channel_ids,
        vec!["hiddify".to_string(), "durov".to_string()]
    );

    stop.store(true, Ordering::Release);
    drop(client);
    let _ = server_join.join();
}
