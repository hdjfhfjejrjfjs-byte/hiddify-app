//! `hiddify-crypto` C-ABI exports used by the Hiddify app.

use std::ffi::c_char;
use std::path::Path;
use std::slice;

use hiddify_crypto::MtlsIdentity;
use serde_json::json;

use crate::{cstr_to_str, ffi_bool, ffi_string};

/// Generates a new RSA-2048 mTLS identity and returns JSON `{"certificatePem": "...", "privateKeyPem": "..."}`.
#[no_mangle]
pub extern "C" fn hiddify_crypto_generate_identity_json() -> *mut c_char {
    ffi_string(|| {
        let id = MtlsIdentity::generate().ok()?;
        Some(
            json!({
                "certificatePem": id.certificate_pem,
                "privateKeyPem": id.private_key_pem,
            })
            .to_string(),
        )
    })
}

/// Loads or atomically creates an mTLS client identity in `directory_path`, returning JSON.
#[no_mangle]
pub unsafe extern "C" fn hiddify_crypto_load_or_create_identity_json(
    directory_path: *const c_char,
) -> *mut c_char {
    ffi_string(|| {
        let dir = cstr_to_str(directory_path)?;
        let id = MtlsIdentity::load_or_create(Path::new(dir)).ok()?;
        Some(
            json!({
                "certificatePem": id.certificate_pem,
                "privateKeyPem": id.private_key_pem,
            })
            .to_string(),
        )
    })
}

/// Verifies a presented server certificate (`presented_der` + `presented_pem`) against `expected_server_pem` and `host`.
#[no_mangle]
pub unsafe extern "C" fn hiddify_crypto_verify_pinned_cert(
    presented_der_ptr: *const u8,
    presented_der_len: usize,
    presented_pem: *const c_char,
    expected_server_pem: *const c_char,
    host: *const c_char,
) -> i32 {
    ffi_bool(|| {
        let der = if presented_der_ptr.is_null() || presented_der_len == 0 {
            &[]
        } else {
            slice::from_raw_parts(presented_der_ptr, presented_der_len)
        };
        let p_pem = cstr_to_str(presented_pem).unwrap_or("");
        let e_pem = cstr_to_str(expected_server_pem)?;
        let h = cstr_to_str(host)?;
        Some(hiddify_crypto::verify_pinned_certificate(
            der, p_pem, e_pem, h,
        ))
    })
}

/// Generates an unambiguous dash-grouped proxy secret of `length` characters.
#[no_mangle]
pub extern "C" fn hiddify_crypto_generate_proxy_secret(length: usize) -> *mut c_char {
    ffi_string(|| Some(hiddify_crypto::generate_proxy_secret(length)))
}

/// Validates a `sha256:<64 hex chars>` release asset digest string.
#[no_mangle]
pub unsafe extern "C" fn hiddify_crypto_is_valid_sha256_digest(digest: *const c_char) -> i32 {
    ffi_bool(|| Some(hiddify_crypto::is_valid_sha256_digest(cstr_to_str(digest)?)))
}

/// Streams `file_path` and verifies both `expected_size` (`0` = ignore) and `expected_digest`.
#[no_mangle]
pub unsafe extern "C" fn hiddify_crypto_verify_file_sha256(
    file_path: *const c_char,
    expected_size: u64,
    expected_digest: *const c_char,
) -> i32 {
    ffi_bool(|| {
        let path = cstr_to_str(file_path)?;
        let digest = cstr_to_str(expected_digest)?;
        Some(hiddify_crypto::verify_file_sha256(
            Path::new(path),
            expected_size,
            digest,
        ))
    })
}

/// Generates a CSPRNG alphanumeric secret of `length` characters.
#[no_mangle]
pub extern "C" fn hiddify_crypto_generate_alphanumeric_secret(length: usize) -> *mut c_char {
    ffi_string(|| Some(hiddify_crypto::generate_alphanumeric_secret(length)))
}
