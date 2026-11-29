import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/router/deep_linking/url_protocol/windows_protocol.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/core/utils/process_cpu_time.dart';
import 'package:hiddify/features/proxy/model/ip_info_entity.dart';

Future<Map<String, dynamic>> _lookupIpInIsolate(Map<String, dynamic> request) =>
    Isolate.run(() => hiddifyRust.require(hiddifyRust.lookupIpInfo(request), 'lookupIpInfo'));

Future<Map<String, dynamic>> _fetchReleaseInIsolate(Map<String, dynamic> request) =>
    Isolate.run(() => hiddifyRust.require(hiddifyRust.fetchLatestRelease(request), 'fetchLatestRelease'));

Future<Map<String, dynamic>> _fetchAutoSelectionInIsolate(Map<String, dynamic> request) =>
    Isolate.run(() => hiddifyRust.require(hiddifyRust.fetchAutoSelection(request), 'fetchAutoSelection'));

void main() {
  test('processCpuTime reads monotonic non-negative CPU duration via Rust FFI', () {
    final first = processCpuTime();
    expect(first, isNotNull);
    expect(first!.inMicroseconds, greaterThanOrEqualTo(0));
    var acc = 0;
    for (var i = 0; i < 50000; i++) {
      acc = (acc + i * 31) & 0x7fffffff;
    }
    expect(acc, isNonNegative);
    final second = processCpuTime();
    expect(second, isNotNull);
    expect(second!.inMicroseconds, greaterThanOrEqualTo(first.inMicroseconds));
  });

  test('WindowsProtocolHandler & Rust URL protocol FFI safely no-op on non-Windows', () {
    if (Platform.isWindows) return;
    final reg = hiddifyRust.require(
      hiddifyRust.registerUrlProtocol(scheme: 'hiddify', executable: '/usr/bin/hiddify', arguments: ['%s']),
      'registerUrlProtocol',
    );
    expect(reg.ok, isTrue);
    expect(reg.skipped, isTrue);

    final unreg = hiddifyRust.require(hiddifyRust.unregisterUrlProtocol('hiddify'), 'unregisterUrlProtocol');
    expect(unreg.ok, isTrue);
    expect(unreg.skipped, isTrue);

    // Calling the Dart wrapper on macOS/Linux should not throw.
    WindowsProtocolHandler().register('hiddify');
    WindowsProtocolHandler().unregister('hiddify');
  });

  test('lookupIpInfo falls back across local HTTP sources via Rust FFI', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (req.uri.path == '/bad') {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'success': false, 'message': 'rate limited'}));
      } else {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'ip': '203.0.113.7',
              'country_code': 'JP',
              'region': 'Tokyo',
              'city': 'Shibuya',
              'asn': 2516,
              'asn_organization': 'KDDI',
            }),
          );
      }
      await req.response.close();
    });

    final base = 'http://127.0.0.1:${server.port}';
    final outcome = await _lookupIpInIsolate({
      'customUrl': '$base/bad',
      'sources': [
        {'url': '$base/good', 'format': 'ipsb'},
      ],
      'userAgent': 'HiddifyTest/1.0',
      'timeoutMs': 5000,
    });
    expect(outcome['ok'], isTrue);
    final info = IpInfo.fromRustMap(outcome['info'] as Map<String, dynamic>);
    expect(info.ip, '203.0.113.7');
    expect(info.countryCode, 'JP');
    expect(info.asn, 'AS2516');
    expect(info.org, 'KDDI');
  });

  test('fetchLatestRelease selects highest eligible release via Rust FFI', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode([
            {
              'tag_name': 'v6.0.0-beta.1',
              'draft': false,
              'prerelease': true,
              'html_url': 'https://example.com/6.0.0-beta.1',
              'published_at': '2026-11-28T00:00:00Z',
              'assets': <Object>[],
            },
            {
              'tag_name': 'v5.9.20',
              'draft': false,
              'prerelease': false,
              'html_url': 'https://example.com/5.9.20',
              'published_at': '2026-11-27T00:00:00Z',
              'body': '# Change Logs\n- Rust phase 8',
              'assets': [
                {
                  'name': 'Hiddify-MacOS.dmg',
                  'browser_download_url': 'https://example.com/Hiddify-MacOS.dmg',
                  'size': 1024,
                  'digest': 'sha256:deadbeef',
                },
              ],
            },
          ]),
        );
      await req.response.close();
    });

    final url = 'http://127.0.0.1:${server.port}/releases';
    final stable = await _fetchReleaseInIsolate({'url': url, 'includePreReleases': false, 'timeoutMs': 5000});
    expect(stable['ok'], isTrue);
    final rel = stable['release'] as Map<String, dynamic>;
    expect(rel['version'], '5.9.20');
    expect(rel['changelog'], '- Rust phase 8');
    expect((rel['assets'] as List).length, 1);

    final beta = await _fetchReleaseInIsolate({'url': url, 'includePreReleases': true, 'timeoutMs': 5000});
    expect(beta['ok'], isTrue);
    expect((beta['release'] as Map<String, dynamic>)['version'], '6.0.0');
  });

  test('fetchAutoSelection parses packages and maps 404/empty to not_found via Rust FFI', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (req.uri.path == '/proxy_cn') {
        req.response
          ..statusCode = 200
          ..write('com.example.b\ncom.example.a\ncom.example.b\n');
      } else if (req.uri.path == '/direct_cn') {
        req.response
          ..statusCode = 200
          ..write('\n  \n');
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${server.port}/';
    final ok = await _fetchAutoSelectionInIsolate({
      'mode': 'include',
      'region': 'cn',
      'baseUrl': baseUrl,
      'timeoutMs': 5000,
    });
    expect(ok['status'], 'success');
    expect(ok['packages'], ['com.example.a', 'com.example.b']);

    final empty = await _fetchAutoSelectionInIsolate({
      'mode': 'exclude',
      'region': 'cn',
      'baseUrl': baseUrl,
      'timeoutMs': 5000,
    });
    expect(empty['status'], 'not_found');

    final missing = await _fetchAutoSelectionInIsolate({
      'mode': 'include',
      'region': 'ir',
      'baseUrl': baseUrl,
      'timeoutMs': 5000,
    });
    expect(missing['status'], 'not_found');
  });
}
