import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';

Future<Map<String, dynamic>> _sendUrlRequestInIsolate(Map<String, dynamic> req) =>
    Isolate.run(() => hiddifyRust.require(hiddifyRust.sendUrlRequest(req), 'sendUrlRequest'));

void main() {
  group('Phase 9 Core Rust port (url_request & grpcweb C-ABI v9)', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((req) async {
          req.response.headers.set('X-Rust-Port', 'ok');
          if (req.method == 'HEAD') {
            req.response.contentLength = 500000;
            await req.response.close();
            return;
          }
          req.response.write('core-url-request-ok');
          await req.response.close();
        }),
      );
    });

    tearDown(() => server.close(force: true));

    test('sendUrlRequest validates inputs and performs GET and HEAD via Rust', () async {
      final port = server.port;
      final emptyMethod = hiddifyRust.require(
        hiddifyRust.sendUrlRequest({'method': '', 'url': ''}),
        'sendUrlRequest',
      );
      expect(emptyMethod['ok'], isFalse);
      expect(emptyMethod['error'], 'empty method');

      final headRes = await _sendUrlRequestInIsolate({
        'method': 'HEAD',
        'url': 'http://127.0.0.1:$port/head',
        'socksPort': 0,
        'timeoutMs': 3000,
      });
      expect(headRes['ok'], isTrue);
      final headData = headRes['response'] as Map<String, dynamic>;
      expect(headData['statusCode'], 200);
      expect(headData['body'], isEmpty);

      final getRes = await _sendUrlRequestInIsolate({
        'method': 'GET',
        'url': 'http://127.0.0.1:$port/get',
        'socksPort': 0,
        'timeoutMs': 3000,
      });
      expect(getRes['ok'], isTrue);
      final getData = getRes['response'] as Map<String, dynamic>;
      expect(getData['statusCode'], 200);
      expect(getData['body'], 'core-url-request-ok');
    });

    test('startGrpcWeb validates --connect without --grpc and starts/stops cleanly', () async {
      final missingGrpc = hiddifyRust.require(
        hiddifyRust.startGrpcWeb({'connectOnly': true}),
        'startGrpcWeb',
      );
      expect(missingGrpc['ok'], isFalse);
      expect(missingGrpc['error'], '--connect requires --grpc host:port');

      final started = hiddifyRust.require(
        hiddifyRust.startGrpcWeb({
          'listen': '127.0.0.1:0',
          'connectOnly': true,
          'grpc': '127.0.0.1:${server.port}',
          'configPath': '/tmp/sample.json',
        }),
        'startGrpcWeb',
      );
      expect(started['ok'], isTrue);
      final handle = (started['handle'] as num).toInt();
      final openUrl = started['openUrl'] as String;
      expect(openUrl, startsWith('http://127.0.0.1:'));

      final httpClient = HttpClient();
      try {
        final req = await httpClient.getUrl(Uri.parse('$openUrl/api/status'));
        final resp = await req.close();
        expect(resp.statusCode, 200);
      } finally {
        httpClient.close(force: true);
        expect(hiddifyRust.stopGrpcWeb(handle), isTrue);
      }
    });
  });
}
