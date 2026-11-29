import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:grpc/grpc.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';

/// mTLS credentials for the local hiddify-core gRPC server.
///
/// Trusts only [serverCertificatePem] (pinned), presents a self-signed client
/// certificate, and sets authority to `127.0.0.1` to match the server SAN.
class MTLSChannelCredentials extends ChannelCredentials {
  MTLSChannelCredentials._({
    required SecurityContext context,
    required this.clientCertificatePem,
    required String serverCertificatePem,
  }) : _ctx = context,
       super.secure(
         authority: '127.0.0.1',
         onBadCertificate: (X509Certificate cert, String host) => hiddifyRust.require(
           hiddifyRust.verifyPinnedCert(cert.der, cert.pem, serverCertificatePem, host),
           'verifyPinnedCert',
         ),
       );

  final SecurityContext _ctx;

  /// PEM of the client certificate that must be registered with the Go core
  /// via `add_grpc_client_public_key` before connecting.
  final String clientCertificatePem;

  /// Generates a fresh RSA-2048 client identity via Rust (`hiddify-crypto`) and builds pinned mTLS credentials.
  factory MTLSChannelCredentials.generate({required Uint8List serverCertificatePem}) {
    final identity = hiddifyRust.require(hiddifyRust.generateIdentity(), 'generateIdentity');
    return MTLSChannelCredentials.fromPem(
      serverCertificatePem: serverCertificatePem,
      clientCertificatePem: identity.certificatePem,
      clientPrivateKeyPem: identity.privateKeyPem,
    );
  }

  /// Credentials for a client identity that already exists (see GrpcClientIdentity).
  factory MTLSChannelCredentials.fromPem({
    required Uint8List serverCertificatePem,
    required String clientCertificatePem,
    required String clientPrivateKeyPem,
  }) {
    final serverPem = utf8.decode(serverCertificatePem);
    if (!serverPem.contains('-----BEGIN CERTIFICATE-----')) {
      throw ArgumentError('Server certificate must be PEM.');
    }
    if (!clientCertificatePem.contains('-----BEGIN CERTIFICATE-----')) {
      throw ArgumentError('Client certificate must be PEM.');
    }

    final ctx = SecurityContext();
    ctx.setAlpnProtocols(supportedAlpnProtocols, false);
    // PEM works across Android/desktop; DER triggers BAD_PKCS12_DATA on macOS desktop.
    ctx.setTrustedCertificatesBytes(utf8.encode(serverPem));
    ctx.useCertificateChainBytes(utf8.encode(clientCertificatePem));
    ctx.usePrivateKeyBytes(utf8.encode(clientPrivateKeyPem));

    return MTLSChannelCredentials._(
      context: ctx,
      clientCertificatePem: clientCertificatePem,
      serverCertificatePem: serverPem,
    );
  }

  @override
  SecurityContext get securityContext => _ctx;

  @override
  String? get authority => '127.0.0.1';

  @override
  bool get isSecure => true;
}
