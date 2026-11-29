import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/hiddifycore/core_interface/mtls_channel_cred.dart';

String _selfSignedServerCert() {
  final pair = hiddifyRust.require(hiddifyRust.generateLoopbackCertPair(), 'generateLoopbackCertPair');
  return pair.certificatePem;
}

void main() {
  test('MTLSChannelCredentials.generate builds pinned context and client cert PEM via Rust', () {
    final serverCertPem = _selfSignedServerCert();
    expect(serverCertPem.contains('BEGIN CERTIFICATE'), isTrue);

    final creds = MTLSChannelCredentials.generate(
      serverCertificatePem: Uint8List.fromList(utf8.encode(serverCertPem)),
    );

    expect(creds.isSecure, isTrue);
    expect(creds.authority, '127.0.0.1');
    expect(creds.clientCertificatePem.contains('BEGIN CERTIFICATE'), isTrue);
    expect(creds.securityContext, isNotNull);
  });

  test('MTLSChannelCredentials rejects non-PEM server cert', () {
    expect(
      () => MTLSChannelCredentials.generate(
        serverCertificatePem: Uint8List.fromList(utf8.encode('not-a-cert')),
      ),
      throwsArgumentError,
    );
  });
}
