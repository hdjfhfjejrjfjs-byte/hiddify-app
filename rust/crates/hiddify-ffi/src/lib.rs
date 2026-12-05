//! Unified C-ABI FFI facade (`libhiddify_rust`) for iOS, Android, macOS, Windows, and Linux.
//!
//! Safety invariants:
//! - Every `extern "C"` function catches panics via `std::panic::catch_unwind` so no Rust unwind
//!   can ever cross the C ABI boundary.
//! - Every caller-supplied raw pointer (`*const c_char`, `*const u8`, `*const i32`) must be either
//!   null or valid for reads across its NUL-terminated string or `(ptr, len)` slice for the duration
//!   of the call.
//! - Every returned `char*` is allocated via `CString::into_raw` and MUST be freed by calling
//!   `hiddify_rust_free_string`.
//! - Boolean predicates return `1` (`true`), `0` (`false`), or `-1` on invalid pointer/UTF-8/panic.

#![allow(clippy::missing_safety_doc)]

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

mod config;
mod crypto;
mod diagnostics;
mod firewall;
mod net;
mod profile;

pub use config::*;
pub use crypto::*;
pub use diagnostics::*;
pub use firewall::*;
pub use net::*;
pub use profile::*;

const ABI_VERSION: u32 = 11;

pub(crate) unsafe fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok()
}

pub(crate) fn into_c_string(s: String) -> *mut c_char {
    // Replace any interior NUL byte defensively so CString never fails
    let sanitized = if s.as_bytes().contains(&0) {
        s.replace('\0', "")
    } else {
        s
    };
    CString::new(sanitized)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

pub(crate) fn ffi_bool<F: FnOnce() -> Option<bool>>(f: F) -> i32 {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Some(true)) => 1,
        Ok(Some(false)) => 0,
        _ => -1,
    }
}

pub(crate) fn ffi_string<F: FnOnce() -> Option<String>>(f: F) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Some(s)) => into_c_string(s),
        _ => std::ptr::null_mut(),
    }
}

/// Returns the C-ABI contract version (`11`).
#[no_mangle]
pub extern "C" fn hiddify_rust_abi_version() -> u32 {
    ABI_VERSION
}

/// Frees a NUL-terminated string previously returned by any `hiddify_*` function.
#[no_mangle]
pub unsafe extern "C" fn hiddify_rust_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(CString::from_raw(ptr));
        }));
    }
}
