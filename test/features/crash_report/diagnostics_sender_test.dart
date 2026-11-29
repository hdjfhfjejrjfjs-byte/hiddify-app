import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/features/crash_report/data/diagnostics_sender.dart';
import 'package:path/path.dart' as p;

void main() {
  group('DiagnosticsSender (Rust C-ABI v8 Sentry Envelope)', () {
    late Directory tempDir;
    late HttpServer server;
    int responseStatus = 200;
    final capturedBodies = <Uint8List>[];
    final capturedAuthHeaders = <String>[];

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('diag_sender_test_');
      responseStatus = 200;
      capturedBodies.clear();
      capturedAuthHeaders.clear();

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        capturedAuthHeaders.add(req.headers.value('x-sentry-auth') ?? '');
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        capturedBodies.add(builder.takeBytes());
        req.response.statusCode = responseStatus;
        req.response.write('{"id":"ok"}');
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await tempDir.delete(recursive: true);
    });

    test('streams attachment, scrubs user text when encrypted, and rejects 429', () async {
      final zipFile = File(p.join(tempDir.path, 'diagnostics-01.zip'));
      final zipBytes = Uint8List.fromList(List<int>.generate(90000, (i) => i % 253));
      await zipFile.writeAsBytes(zipBytes);

      final sender = DiagnosticsSender(
        dsnOverride: 'http://testpubkey@127.0.0.1:${server.port}/77',
        appInfo: () => const AppInfoEntity(
          name: 'Hiddify',
          version: '5.4.0',
          buildNumber: '540',
          release: Release.general,
          operatingSystem: 'macos',
          operatingSystemVersion: '15.1',
          environment: Environment.prod,
        ),
      );

      final ok = await sender.send(
        (file: zipFile, encrypted: true),
        crashName: '2026-11-29-crash',
        description: 'PRIVATE_DESCRIPTION_MUST_STAY_IN_ZIP',
        crashText: 'PRIVATE_PANIC_TRACE',
      );
      expect(ok, isTrue);
      expect(capturedAuthHeaders.single, contains('sentry_key=testpubkey'));

      final envelopeStr = utf8.decode(capturedBodies.single, allowMalformed: true);
      expect(envelopeStr, isNot(contains('PRIVATE_DESCRIPTION_MUST_STAY_IN_ZIP')));
      expect(envelopeStr, isNot(contains('PRIVATE_PANIC_TRACE')));
      expect(envelopeStr, contains('"encrypted":"true"'));
      expect(envelopeStr, contains('"described":"true"'));

      responseStatus = 429;
      final rateLimited = await sender.send((file: zipFile, encrypted: false), description: 'public note');
      expect(rateLimited, isFalse);
    });
  });
}
