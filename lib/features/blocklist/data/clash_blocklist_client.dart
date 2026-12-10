import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

typedef ClashBlocklistFetcher = Future<Map<String, dynamic>?> Function({
  required int port,
  required String secret,
});

typedef ClashBlocklistPusher = Future<Map<String, dynamic>?> Function({
  required int port,
  required String secret,
  required Map<String, dynamic> payload,
});

typedef ClashBlockedEventsClearer = Future<bool> Function({
  required int port,
  required String secret,
});

class ClashBlocklistClient {
  ClashBlocklistClient();

  static const Duration _kConnectTimeout = Duration(seconds: 2);
  static const Duration _kIdleTimeout = Duration(seconds: 15);
  static const Duration _kRequestTimeout = Duration(milliseconds: 1500);

  HttpClient? _client;
  bool _closed = false;

  HttpClient _ensureClient() {
    var c = _client;
    if (c == null) {
      c = HttpClient()
        ..connectionTimeout = _kConnectTimeout
        ..idleTimeout = _kIdleTimeout
        ..maxConnectionsPerHost = 2
        ..findProxy = (_) => 'DIRECT';
      _client = c;
    }
    return c;
  }

  Future<Map<String, dynamic>?> fetchBlocklist({
    required int port,
    required String secret,
  }) async {
    if (_closed || kIsWeb || port <= 0 || port > 65535) return null;
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/blocklist');
    try {
      final client = _ensureClient();
      final req = await client.getUrl(uri).timeout(_kRequestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      final res = await req.close().timeout(_kRequestTimeout);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final body = await res.transform(utf8.decoder).join().timeout(_kRequestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> pushBlocklist({
    required int port,
    required String secret,
    required Map<String, dynamic> payload,
  }) async {
    if (_closed || kIsWeb || port <= 0 || port > 65535) return null;
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/blocklist');
    try {
      final client = _ensureClient();
      final req = await client.putUrl(uri).timeout(_kRequestTimeout);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      req.add(utf8.encode(jsonEncode(payload)));
      final res = await req.close().timeout(_kRequestTimeout);
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final body = await res.transform(utf8.decoder).join().timeout(_kRequestTimeout);
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> clearBlockedEvents({
    required int port,
    required String secret,
  }) async {
    if (_closed || kIsWeb || port <= 0 || port > 65535) return false;
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/blocklist/events');
    try {
      final client = _ensureClient();
      final req = await client.deleteUrl(uri).timeout(_kRequestTimeout);
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      final res = await req.close().timeout(_kRequestTimeout);
      await res.drain<void>();
      return res.statusCode == HttpStatus.noContent || res.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    }
  }

  void close() {
    _closed = true;
    _client?.close(force: true);
    _client = null;
  }
}

final clashBlocklistClientProvider = Provider.autoDispose<ClashBlocklistClient>((ref) {
  final client = ClashBlocklistClient();
  ref.onDispose(client.close);
  return client;
});

final clashBlocklistFetcherProvider = Provider.autoDispose<ClashBlocklistFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async => null;
  }
  final client = ref.watch(clashBlocklistClientProvider);
  return ({required int port, required String secret}) => client.fetchBlocklist(port: port, secret: secret);
});

final clashBlocklistPusherProvider = Provider.autoDispose<ClashBlocklistPusher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret, required Map<String, dynamic> payload}) async =>
        <String, dynamic>{
          'rejectMode': payload['reject_mode'] ?? 'default',
          'totalHits': 0,
          'entries': const <dynamic>[],
        };
  }
  final client = ref.watch(clashBlocklistClientProvider);
  return ({required int port, required String secret, required Map<String, dynamic> payload}) =>
      client.pushBlocklist(port: port, secret: secret, payload: payload);
});

final clashBlockedEventsClearerProvider = Provider.autoDispose<ClashBlockedEventsClearer>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async => true;
  }
  final client = ref.watch(clashBlocklistClientProvider);
  return ({required int port, required String secret}) => client.clearBlockedEvents(port: port, secret: secret);
});
