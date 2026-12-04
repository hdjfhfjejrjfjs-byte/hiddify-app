#![allow(unused_imports)]

mod lib_tests {
    use hiddify_standalone_tests::prelude::*;
    use hiddify_crypto::*;

    #[test]
    fn identity_is_created_once_and_reused_until_corrupted() {
        let dir = tempfile::tempdir().expect("tempdir");
        let first = MtlsIdentity::load_or_create(dir.path()).expect("first load_or_create");
        let second = MtlsIdentity::load_or_create(dir.path()).expect("second load_or_create");

        assert!(first.certificate_pem.contains("-----BEGIN CERTIFICATE-----"));
        assert!(first.private_key_pem.contains("-----BEGIN PRIVATE KEY-----"));
        assert_eq!(first, second);
        assert!(dir.path().join(CERTIFICATE_FILE).exists());
        assert!(dir.path().join(PRIVATE_KEY_FILE).exists());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let key_mode = fs::metadata(dir.path().join(PRIVATE_KEY_FILE))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(key_mode, 0o600);
        }
        // Verify no leftover temp files remain
        let entries: Vec<_> = fs::read_dir(dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert!(!entries.iter().any(|n| n.contains(".tmp")));

        // Corrupting the private key triggers automatic replacement
        fs::write(dir.path().join(PRIVATE_KEY_FILE), "garbage").expect("write garbage");
        let third = MtlsIdentity::load_or_create(dir.path()).expect("third load_or_create");
        assert_ne!(first.certificate_pem, third.certificate_pem);
        assert!(third.is_usable(DEFAULT_RENEW_BEFORE_SECS));
    }

    #[test]
    fn pinned_certificate_verification_matches_mtls_rules() {
        let server = MtlsIdentity::generate_with_options(
            "127.0.0.1",
            365,
            true,
            &["127.0.0.1", "localhost"],
        )
        .expect("server cert");
        let der = pem_to_der(&server.certificate_pem).expect("der");

        assert!(verify_pinned_certificate(
            &der,
            &server.certificate_pem,
            &server.certificate_pem,
            "127.0.0.1:17078"
        ));
        // Even if DER bytes differ due to OS re-encoding, matching PEM body succeeds
        assert!(verify_pinned_certificate(
            b"re-encoded-der",
            &server.certificate_pem,
            &server.certificate_pem,
            "localhost"
        ));
        // Non-loopback host is rejected
        assert!(!verify_pinned_certificate(
            &der,
            &server.certificate_pem,
            &server.certificate_pem,
            "example.com:443"
        ));
    }

    #[test]
    fn proxy_secret_format_and_alphabet() {
        let s8 = generate_proxy_secret(8);
        assert_eq!(s8.len(), 9);
        assert_eq!(&s8[4..5], "-");

        let s10 = generate_proxy_secret(10);
        assert_eq!(s10.len(), 12);
        assert_eq!(&s10[4..5], "-");
        assert_eq!(&s10[9..10], "-");

        for _ in 0..200 {
            let s = generate_proxy_secret(8);
            assert!(!s.chars().any(|c| matches!(c, '0' | '1' | 'O' | 'I' | 'l')));
        }
    }

    #[test]
    fn sha256_digest_verification() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("payload.bin");
        fs::write(&file, b"trusted update").expect("write");
        let valid = "sha256:3e815a6f9d8c44b0c2fc5d26f77545bb0d4378f1693d3dc425e654261f8780fc";

        assert!(verify_file_sha256(&file, 14, valid));
        assert!(verify_file_sha256(&file, 0, &valid.to_uppercase().replace("SHA256:", "sha256:")));
        assert!(!verify_file_sha256(&file, 15, valid));
        assert!(!verify_file_sha256(&file, 14, "md5:3e815a6f9d8c44b0c2fc5d26f77545bb0d4378f1693d3dc425e654261f8780fc"));
    }

    #[test]
    fn tokens_and_constant_time_secret_path() {
        let pin = generate_numeric_pin(6);
        assert_eq!(pin.len(), 6);
        assert!(pin.bytes().all(|b| b.is_ascii_digit()));

        let url_tok = generate_url_token(18);
        assert_eq!(url_tok.len(), 24);

        let alpha = generate_alphanumeric_secret(100);
        assert_eq!(alpha.len(), 100);
        assert!(alpha.bytes().all(|b| b.is_ascii_alphanumeric()));

        assert!(verify_secret_path(&format!("/{pin}"), &pin));
        assert!(!verify_secret_path("/000000x", "000000"));
        assert!(!verify_secret_path("/", &pin));
    }

    #[test]
    fn vless_encryption_pair_matches_rfc7748_and_go_vlessenc() {
        // RFC 7748 Section 6.1 test vector scalar:
        let seed: [u8; 32] = [
            0x77, 0x07, 0x6d, 0x0a, 0x73, 0x18, 0xa5, 0x7d, 0x3c, 0x16, 0xc1, 0x72, 0x51, 0xb2,
            0x66, 0x45, 0xdf, 0x4c, 0x2f, 0x87, 0xeb, 0xc0, 0x99, 0x2a, 0xb1, 0x77, 0xfb, 0xa5,
            0x1d, 0xb9, 0x2c, 0x2a,
        ];
        let pair = generate_vless_encryption_from_seed(seed);
        assert!(pair.decryption.starts_with("mlkem768x25519plus.native.600s."));
        assert!(pair.encryption.starts_with("mlkem768x25519plus.native.0rtt."));
        let pub_b64 = pair
            .encryption
            .strip_prefix("mlkem768x25519plus.native.0rtt.")
            .unwrap();
        let pub_bytes = BASE64_URL_SAFE_NO_PAD.decode(pub_b64).unwrap();
        // RFC 7748 expected public key for scalar above:
        let expected_pub: [u8; 32] = [
            0x85, 0x20, 0xf0, 0x09, 0x89, 0x30, 0xa7, 0x54, 0x74, 0x8b, 0x7d, 0xdc, 0xb4, 0x3e,
            0xf7, 0x5a, 0x0d, 0xbf, 0x3a, 0x0d, 0x26, 0x38, 0x1a, 0xf4, 0xeb, 0xa4, 0xa9, 0x8e,
            0xaa, 0x9b, 0x4e, 0x6a,
        ];
        assert_eq!(pub_bytes.as_slice(), &expected_pub);

        let random_pair = generate_vless_encryption_pair();
        assert_ne!(random_pair.decryption, random_pair.encryption);
    }

    #[test]
    fn henc_config_encryption_and_loopback_cert_match_go_rules() {
        let mut raw_key = [0u8; 32];
        OsRng.fill(&mut raw_key);
        let key_b64 = BASE64_STANDARD.encode(raw_key);

        let encrypted = encrypt_henc_config(&key_b64, r#"{"SponsorId":"X"}"#).expect("encrypt");
        assert!(!encrypted.starts_with("henc:"));
        let decrypted = try_decrypt_henc_config(&key_b64, &encrypted).expect("decrypt");
        assert_eq!(decrypted, br#"{"SponsorId":"X"}"#);

        let b64_json = BASE64_STANDARD.encode(br#"{"SponsorId":"Y"}"#);
        let encrypted2 = encrypt_henc_config(&key_b64, &b64_json).expect("encrypt b64");
        assert_ne!(encrypted, encrypted2);
        assert_eq!(
            try_decrypt_henc_config(&key_b64, &encrypted2).as_deref(),
            Some(&br#"{"SponsorId":"Y"}"#[..])
        );

        assert!(try_decrypt_henc_config("", &encrypted).is_none());
        assert!(try_decrypt_henc_config(&key_b64, &b64_json).is_none());
        assert!(encrypt_henc_config(&key_b64, "not-json!").is_err());

        let pair = generate_loopback_certificate_pair().expect("loopback pair");
        assert!(pair.certificate_pem.contains("-----BEGIN CERTIFICATE-----"));
        assert!(pair
            .private_key_pem
            .contains("-----BEGIN RSA PRIVATE KEY-----"));
        assert!(certificate_has_loopback_san(&pair.certificate_pem));

        let non_loopback =
            MtlsIdentity::generate_with_options("example.com", 365, true, &["example.com"])
                .expect("example cert");
        assert!(!certificate_has_loopback_san(&non_loopback.certificate_pem));

        let dir = tempfile::tempdir().expect("tempdir");
        let cert_path = dir.path().join("data/cert/server-cert.pem");
        let key_path = dir.path().join("data/cert/server-key.pem");
        generate_certificate_file(&cert_path, &key_path, true).expect("gen cert file");
        let first_cert = fs::read_to_string(&cert_path).unwrap();
        // skip_if_exist = true keeps existing files untouched
        generate_certificate_file(&cert_path, &key_path, true).expect("skip existing");
        assert_eq!(fs::read_to_string(&cert_path).unwrap(), first_cert);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&key_path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }
    }
}

