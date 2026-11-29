#![allow(unused_imports)]

use hiddify_standalone_tests::prelude::*;
use rustls::quic::{self, KeyChange, Keys, Version};
use rustls::Side;
use hiddify_net::health_check::*;
use std::net::{TcpListener, UdpSocket};
use std::thread;

use hiddify_crypto::MtlsIdentity;
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::ServerConfig;

fn test_cert_and_roots() -> (
    Vec<CertificateDer<'static>>,
    PrivateKeyDer<'static>,
    Arc<RootCertStore>,
) {
    let id = MtlsIdentity::generate_with_options(
        "127.0.0.1",
        365,
        true,
        &["127.0.0.1", "::1", "localhost"],
    )
    .expect("cert");
    let cert = CertificateDer::from_pem_slice(id.certificate_pem.as_bytes()).expect("pem cert");
    let key = PrivateKeyDer::from_pem_slice(id.private_key_pem.as_bytes()).expect("pem key");
    let mut roots = RootCertStore::empty();
    roots.add(cert.clone()).expect("add root");
    (vec![cert], key, Arc::new(roots))
}

/// Minimal loopback SOCKS5 server supporting both TCP `CONNECT` and UDP `UDP ASSOCIATE`!
fn spawn_socks5_server() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            thread::spawn(move || {
                let mut s = stream;
                let mut greet = [0u8; 2];
                if s.read_exact(&mut greet).is_err() {
                    return;
                }
                let mut methods = vec![0u8; greet[1] as usize];
                let _ = s.read_exact(&mut methods);
                let _ = s.write_all(&[0x05, 0x00]); // No auth

                let mut hdr = [0u8; 4];
                if s.read_exact(&mut hdr).is_err() {
                    return;
                }
                let target_host = match hdr[3] {
                    0x01 => {
                        let mut ip = [0u8; 4];
                        s.read_exact(&mut ip).unwrap();
                        std::net::Ipv4Addr::from(ip).to_string()
                    }
                    0x03 => {
                        let mut len = [0u8; 1];
                        s.read_exact(&mut len).unwrap();
                        let mut d = vec![0u8; len[0] as usize];
                        s.read_exact(&mut d).unwrap();
                        String::from_utf8(d).unwrap()
                    }
                    _ => return,
                };
                let mut pbytes = [0u8; 2];
                s.read_exact(&mut pbytes).unwrap();
                let target_port = u16::from_be_bytes(pbytes);

                if hdr[1] == 0x01 {
                    // TCP CONNECT
                    let mut up = TcpStream::connect((target_host.as_str(), target_port)).unwrap();
                    s.write_all(&[0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0])
                        .unwrap();
                    let mut s_clone = s.try_clone().unwrap();
                    let mut up_clone = up.try_clone().unwrap();
                    let t = thread::spawn(move || {
                        let _ = io::copy(&mut s_clone, &mut up_clone);
                    });
                    let _ = io::copy(&mut up, &mut s);
                    let _ = t.join();
                } else if hdr[1] == 0x03 {
                    // UDP ASSOCIATE
                    let relay = UdpSocket::bind("127.0.0.1:0").unwrap();
                    let rport = relay.local_addr().unwrap().port();
                    let mut reply = vec![0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1];
                    reply.extend_from_slice(&rport.to_be_bytes());
                    s.write_all(&reply).unwrap();

                    let _ = relay.set_read_timeout(Some(Duration::from_secs(3)));
                    let mut client_udp_addr: Option<std::net::SocketAddr> = None;
                    let mut buf = [0u8; 65_535];
                    while let Ok((n, src)) = relay.recv_from(&mut buf) {
                        if client_udp_addr.is_none() || Some(src) == client_udp_addr {
                            client_udp_addr = Some(src);
                            // Unwrap SOCKS5 UDP header -> forward to target
                            let (dst_addr, hdr_len) = match buf[3] {
                                0x01 => {
                                    let ip = std::net::Ipv4Addr::new(
                                        buf[4], buf[5], buf[6], buf[7],
                                    );
                                    let port = u16::from_be_bytes([buf[8], buf[9]]);
                                    (format!("{ip}:{port}"), 10usize)
                                }
                                0x03 => {
                                    let dlen = buf[4] as usize;
                                    let dom =
                                        std::str::from_utf8(&buf[5..5 + dlen]).unwrap();
                                    let port =
                                        u16::from_be_bytes([buf[5 + dlen], buf[6 + dlen]]);
                                    (format!("{dom}:{port}"), 7 + dlen)
                                }
                                _ => continue,
                            };
                            let _ = relay.send_to(&buf[hdr_len..n], &dst_addr);
                        } else if let Some(caddr) = client_udp_addr {
                            // Wrap response in SOCKS5 UDP header back to client
                            let mut out = vec![0x00, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0];
                            out.extend_from_slice(&buf[..n]);
                            let _ = relay.send_to(&out, caddr);
                        }
                    }
                }
            });
        }
    });
    format!("socks://127.0.0.1:{}", addr.port())
}

/// Minimal loopback QUIC v1 TLS 1.3 Server using `rustls::quic::ServerConnection`!
fn spawn_quic_v1_server(
    certs: Vec<CertificateDer<'static>>,
    key: PrivateKeyDer<'static>,
) -> String {
    let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
    let addr = sock.local_addr().unwrap();
    thread::spawn(move || {
        let _ = sock.set_read_timeout(Some(Duration::from_secs(5)));
        let provider = Arc::new(quic_crypto_provider());
        let mut scfg = ServerConfig::builder_with_provider(provider)
            .with_protocol_versions(&[&rustls::version::TLS13])
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .unwrap();
        scfg.alpn_protocols = vec![b"h3".to_vec()];
        let scfg = Arc::new(scfg);

        let mut buf = [0u8; 65_535];
        let Ok((n, peer)) = sock.recv_from(&mut buf) else {
            return;
        };
        // Parse client's initial DCID (at byte 6..6+dcid_len) & SCID
        let dcid_len = buf[5] as usize;
        let client_dcid = buf[6..6 + dcid_len].to_vec();
        let scid_len = buf[6 + dcid_len] as usize;
        let client_scid = buf[7 + dcid_len..7 + dcid_len + scid_len].to_vec();

        let server_scid = *b"srv_scid";
        // Server transport params: original_destination_connection_id (0x00) + initial_source_connection_id (0x0f)
        let mut tp = Vec::new();
        encode_quic_varint(&mut tp, 0x00);
        encode_quic_varint(&mut tp, client_dcid.len() as u64);
        tp.extend_from_slice(&client_dcid);
        encode_quic_varint(&mut tp, 0x0f);
        encode_quic_varint(&mut tp, server_scid.len() as u64);
        tp.extend_from_slice(&server_scid);

        let mut srv_tls =
            quic::ServerConnection::new(scfg, Version::V1, tp).expect("quic server conn");
        let initial_keys = Keys::initial(
            Version::V1,
            quic_initial_tls13_suite(),
            &Aes128QuicAlg,
            &client_dcid,
            Side::Server,
        );
        let mut hs_keys: Option<Keys> = None;
        let mut init_reasm = CryptoReassembler::default();
        let mut hs_reasm = CryptoReassembler::default();
        let mut init_off = 0u64;
        let mut hs_off = 0u64;
        let mut init_pn = 0u32;
        let mut hs_pn = 0u32;

        let (_, _, _, c_pn, plain) =
            open_long_header_packet(&buf[..n], &initial_keys, None).expect("open client init");
        extract_crypto_frames(&plain, &mut init_reasm).unwrap();
        srv_tls.read_hs(&init_reasm.drain_contiguous()).unwrap();

        // Write ServerHello (Initial) + EncryptedExtensions/Cert/CertVerify/Finished (Handshake)
        let mut sh_buf = Vec::new();
        if let Some(KeyChange::Handshake { keys }) = srv_tls.write_hs(&mut sh_buf) {
            hs_keys = Some(keys);
        }
        let mut hs_flight = Vec::new();
        let _ = srv_tls.write_hs(&mut hs_flight);

        let mut out_dgram = Vec::new();
        let init_frames = encode_crypto_and_ack_frames(Some(c_pn), &mut init_off, &sh_buf);
        out_dgram.extend_from_slice(
            &seal_long_header_packet(
                0,
                &client_scid,
                &server_scid,
                init_pn,
                &init_frames,
                false,
                &initial_keys,
            )
            .unwrap(),
        );
        init_pn += 1;
        if let Some(ref hk) = hs_keys {
            let hs_frames = encode_crypto_and_ack_frames(None, &mut hs_off, &hs_flight);
            out_dgram.extend_from_slice(
                &seal_long_header_packet(
                    2,
                    &client_scid,
                    &server_scid,
                    hs_pn,
                    &hs_frames,
                    false,
                    hk,
                )
                .unwrap(),
            );
            hs_pn += 1;
        }
        let _ = sock.send_to(&out_dgram, peer);

        // Receive client's Finished
        if let Ok((n2, _)) = sock.recv_from(&mut buf) {
            let mut off = 0usize;
            while off < n2 && (buf[off] & 0x80) != 0 {
                if let Ok((used, ptype, _, pn2, pl)) =
                    open_long_header_packet(&buf[off..n2], &initial_keys, hs_keys.as_ref())
                {
                    off += used;
                    if ptype == 2 {
                        let _ = extract_crypto_frames(&pl, &mut hs_reasm);
                        let contig = hs_reasm.drain_contiguous();
                        if !contig.is_empty() {
                            let _ = srv_tls.read_hs(&contig);
                        }
                        if let Some(ref hk) = hs_keys {
                            let ack = encode_crypto_and_ack_frames(Some(pn2), &mut hs_off, &[]);
                            if let Ok(pkt) = seal_long_header_packet(
                                2,
                                &client_scid,
                                &server_scid,
                                hs_pn,
                                &ack,
                                false,
                                hk,
                            ) {
                                let _ = sock.send_to(&pkt, peer);
                            }
                        }
                    }
                } else {
                    break;
                }
            }
        }
        let _ = init_pn;
    });
    addr.to_string()
}

#[test]
fn health_checks_dns_http_and_quic_over_socks5_match_go_behavior() {
    let (certs, key, roots) = test_cert_and_roots();
    let socks_url = spawn_socks5_server();

    // 1. UDP DNS server on loopback
    let dns_udp = UdpSocket::bind("127.0.0.1:0").unwrap();
    let dns_addr = dns_udp.local_addr().unwrap();
    thread::spawn(move || {
        let mut b = [0u8; 512];
        if let Ok((n, peer)) = dns_udp.recv_from(&mut b) {
            assert!(n >= 12);
            assert_eq!(&b[0..2], &[0xab, 0xcd]);
            let mut resp = b[..n].to_vec();
            resp[2] = 0x81;
            resp[3] = 0x80; // QR=1, RCODE=0
            let _ = dns_udp.send_to(&resp, peer);
        }
    });

    // 2. HTTP 204 server on loopback
    let http_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let http_addr = http_listener.local_addr().unwrap();
    thread::spawn(move || {
        if let Ok((mut s, _)) = http_listener.accept() {
            let mut r = BufReader::new(&mut s);
            let mut line = String::new();
            let _ = r.read_line(&mut line);
            assert!(line.starts_with("HEAD /generate_204"));
            loop {
                let mut h = String::new();
                if r.read_line(&mut h).unwrap_or(0) == 0 || h == "\r\n" {
                    break;
                }
            }
            let _ = s.write_all(b"HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n");
        }
    });

    // 3. QUIC v1 server on loopback
    let quic_addr = spawn_quic_v1_server(certs, key);

    let opts = HealthCheckOptions {
        target: format!("http://{http_addr}/generate_204"),
        proxy_addr: socks_url,
        check_dns: true,
        check_http: true,
        check_quic: true,
        dns_server: dns_addr.to_string(),
        timeout_ms: 5_000,
        verbose: 0,
        quic_endpoint_override: Some((quic_addr, "localhost".to_string())),
    };

    let report = run_health_checks_with_roots(&opts, Some(roots));
    assert!(report.ok, "report failed: {report:?}");
    assert_eq!(report.results.len(), 3);
    assert_eq!(report.results[0].name, "dns");
    assert_eq!(report.results[1].name, "http");
    assert_eq!(report.results[2].name, "quic");
    assert!(report.results.iter().all(|r| r.ok));
}
