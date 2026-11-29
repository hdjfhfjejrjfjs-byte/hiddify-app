import 'package:hiddify/core/rust/hiddify_rust.dart';

/// The CPU time this process has used so far, user and kernel together, or null where it cannot be
/// read. Delegated to Rust `hiddify-net::sys_util::process_cpu_time_us` (`libc::getrusage` on Unix,
/// `GetProcessTimes` on Windows).
Duration? processCpuTime() {
  try {
    final us = hiddifyRust.processCpuTimeUs();
    return us == null ? null : Duration(microseconds: us);
  } catch (_) {
    return null;
  }
}
