import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hiddify/core/rust/hiddify_rust.dart';

/// Rewrites local file references in a profile into an in-memory resource map for
/// privileged VPN engines that cannot read the app's working directory.
///
/// Delegated natively to `hiddify-config::vpn_snapshot` via `libhiddify_rust` (C-ABI v8).
Future<(String, Map<String, Uint8List>)> snapshotVpnConfiguration(String path, Directory workingDirectory) async {
  hiddifyRust.ensureAvailable('snapshotVpnConfiguration');
  final workingDirPath = workingDirectory.path;
  final out = await Isolate.run(
    () => hiddifyRust.require(
      hiddifyRust.snapshotVpnConfiguration(configPath: path, workingDir: workingDirPath),
      'snapshotVpnConfiguration',
    ),
  );
  if (!out.ok) {
    final msg = out.message ?? 'failed to snapshot VPN configuration';
    switch (out.kind) {
      case 'limit_exceeded':
        throw StateError(msg);
      case 'io_error':
        throw FileSystemException(msg, path);
      default:
        throw FormatException(msg);
    }
  }
  return (out.configJson, out.resources);
}
