import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/router/deep_linking/url_protocol/protocol.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';

/// Windows custom URL protocol handler backed by Rust (`hiddify-net::sys_util`).
class WindowsProtocolHandler extends ProtocolHandler {
  @override
  void register(String scheme, {String? executable, List<String>? arguments}) {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    hiddifyRust.registerUrlProtocol(
      scheme: scheme,
      executable: executable ?? Platform.resolvedExecutable,
      arguments: getArguments(arguments),
    );
  }

  @override
  void unregister(String scheme) {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    hiddifyRust.unregisterUrlProtocol(scheme);
  }
}
