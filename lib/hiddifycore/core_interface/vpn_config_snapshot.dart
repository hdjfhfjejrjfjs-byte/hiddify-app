import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hiddify/core/rust/hiddify_rust.dart';

Future<({bool ok, String configJson, Map<String, Uint8List> resources, String? kind, String? message})>
_snapshotVpnConfigInIsolate(String path, String workingDirPath) => Isolate.run(
  () => hiddifyRust.require(
    hiddifyRust.snapshotVpnConfiguration(configPath: path, workingDir: workingDirPath),
    'snapshotVpnConfiguration',
  ),
);

/// Rewrites local file references in a profile into an in-memory resource map for
/// privileged VPN engines that cannot read the app's working directory.
///
/// Delegated natively to `hiddify-config::vpn_snapshot` via `libhiddify_rust` (C-ABI v8).
Future<(String, Map<String, Uint8List>)> snapshotVpnConfiguration(String path, Directory workingDirectory) async {
  hiddifyRust.ensureAvailable('snapshotVpnConfiguration');
  final out = await _snapshotVpnConfigInIsolate(path, workingDirectory.path);
  if (!out.ok) {
    final msg = out.message ?? 'failed to snapshot VPN configuration';
    switch (out.kind) {
      case 'limit_exceeded':
        throw StateError(msg);
      case 'io_error':
        final sep = msg.lastIndexOf(': ');
        final errorPath = sep > 0 ? msg.substring(0, sep) : path;
        final errorMsg = sep > 0 ? msg.substring(sep + 2) : msg;
        throw FileSystemException(errorMsg, errorPath);
      default:
        throw FormatException(msg);
    }
  }
  return (out.configJson, out.resources);
}
