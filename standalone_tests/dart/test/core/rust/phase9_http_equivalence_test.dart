import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/analytics/analytics_filter.dart' as analytics_filter;
import 'package:hiddify/core/analytics/analytics_filter.dart' as sentry_utils;
import 'package:hiddify/core/http_client/native_http_client.dart';
import 'package:hiddify/core/model/failures.dart';
import 'package:hiddify/gen/translations.g.dart';

void main() {
  group('Phase 9A Rust NativeHttpClient equivalence', () {
    late HttpServer server;
    late String base;
    late List<({String path, String? ua, String? auth})> requests;

    setUp(() async {
      requests = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      unawaited(
        server.forEach((req) async {
          requests.add((
            path: req.uri.path,
            ua: req.headers.value(HttpHeaders.userAgentHeader),
            auth: req.headers.value(HttpHeaders.authorizationHeader),
          ));
          switch (req.uri.path) {
            case '/bytes':
              req.response.add([1, 2, 3, 4, 255]);
            case '/forbidden':
              req.response.statusCode = HttpStatus.forbidden;
              req.response.write('denied');
            case '/flaky':
              if (requests.where((r) => r.path == '/flaky').length == 1) {
                req.response.statusCode = HttpStatus.serviceUnavailable;
              } else {
                req.response.write('recovered');
              }
            default:
              req.response.write('hello');
          }
          await req.response.close();
        }),
      );
    });

    tearDown(() => server.close(force: true));

    NativeHttpClient makeClient() =>
        NativeHttpClient(timeout: const Duration(seconds: 5), userAgent: 'HiddifyNext/9.9.9 (test)', debug: false);

    test('isPortOpen accurately probes open and closed loopback ports via Rust', () async {
      final client = makeClient();
      expect(await client.isPortOpen('127.0.0.1', server.port), isTrue);
      expect(await client.isPortOpen('127.0.0.1', 0), isFalse);
    });

    test('Basic Auth from explicit credentials or URL userInfo is sent and bytes response works', () async {
      final client = makeClient();

      final res1 = await client.get<String>('$base/auth', credentials: (username: 'alice', password: 'secret'));
      expect(res1.statusCode, 200);
      expect(res1.data, 'hello');

      final res2 = await client.get<Uint8List>(
        'http://bob:pass@127.0.0.1:${server.port}/bytes',
        responseType: NativeResponseType.bytes,
      );
      expect(res2.statusCode, 200);
      expect(res2.data, Uint8List.fromList([1, 2, 3, 4, 255]));

      expect(requests[0].auth, 'Basic ${base64.encode(utf8.encode('alice:secret'))}');
      expect(requests[1].auth, 'Basic ${base64.encode(utf8.encode('bob:pass'))}');
    });

    test('non-2xx status throws NativeHttpException(badResponse) and retries 503 when retry=true', () async {
      final client = makeClient();

      await expectLater(
        client.get<String>('$base/forbidden'),
        throwsA(
          isA<NativeHttpException>()
              .having((e) => e.type, 'type', NativeHttpErrorType.badResponse)
              .having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
      expect(requests.where((r) => r.path == '/forbidden').length, 1);

      final recovered = await client.get<String>('$base/flaky');
      expect(recovered.data, 'recovered');
      expect(requests.where((r) => r.path == '/flaky').length, 2);
    });

    test('NativeCancelToken aborts before network I/O and satisfies NativeCancelToken.isCancel', () async {
      final client = makeClient();
      final token = NativeCancelToken()..cancel('user aborted');

      expect(token.isCancelled, isTrue);
      expect(NativeCancelToken.isCancel(token.cancelError), isTrue);

      await expectLater(
        client.get<String>('$base/plain', cancelToken: token),
        throwsA(isA<NativeHttpException>().having((e) => e.isCancelled, 'isCancelled', isTrue)),
      );
      expect(requests, isEmpty);
    });

    test('NativeHttpException matches DioExceptionPresenter messages and telemetry filters', () {
      final t = AppLocale.en.buildSync();

      const timeout = NativeHttpException(type: NativeHttpErrorType.timeout, message: 'slow');
      expect(t.errorToPair(timeout), (type: t.errors.connection.timeout, message: null));

      const badCert = NativeHttpException(type: NativeHttpErrorType.badCertificate, message: 'cert');
      expect(t.errorToPair(badCert), (type: t.errors.connection.badCertificate, message: 'cert'));

      const badResp = NativeHttpException(type: NativeHttpErrorType.badResponse, statusCode: 500, message: 'HTTP 500');
      expect(t.errorToPair(badResp), (type: t.errors.connection.badResponse, message: 'HTTP 500'));

      const connErr = NativeHttpException(type: NativeHttpErrorType.connectionError, message: 'refused');
      expect(t.errorToPair(connErr), (type: t.errors.connection.connectionError, message: 'refused'));

      const unexpected = NativeHttpException(type: NativeHttpErrorType.unexpected, message: 'other');
      expect(t.errorToPair(unexpected), (type: t.errors.connection.unexpected, message: 'other'));

      expect(analytics_filter.canSendEvent(timeout), isFalse);
      expect(sentry_utils.canSendEvent(connErr), isFalse);
    });
  });
}
