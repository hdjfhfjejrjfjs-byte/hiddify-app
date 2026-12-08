import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Threshold (bytes) above which Clash `/connections` JSON decoding + model parsing is offloaded
/// to a background worker isolate via [Isolate.run] so large payloads never drop UI frames.
const int kClashJsonIsolateThresholdBytes = 65536;

/// Pure top-level decoder safe to invoke inside [Isolate.run].
RawClashConnectionsResponse? _decodeClashConnectionsBody(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) return null;
  final map = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
  return RawClashConnectionsResponse.fromJson(map);
}

/// Decodes a raw Clash `/connections` response body, offloading payloads >= [kClashJsonIsolateThresholdBytes]
/// to a background isolate on native platforms to keep the UI isolate jank-free.
Future<RawClashConnectionsResponse?> parseClashConnectionsBodyAsync(String body) async {
  if (!kIsWeb && body.length >= kClashJsonIsolateThresholdBytes) {
    return Isolate.run(() => _decodeClashConnectionsBody(body));
  }
  return _decodeClashConnectionsBody(body);
}

/// Result of a single Clash API `GET /connections` poll.
sealed class ClashFetchResult {
  const ClashFetchResult();
}

@immutable
final class ClashFetchSuccess extends ClashFetchResult {
  const ClashFetchSuccess(this.response);
  final RawClashConnectionsResponse response;
}

@immutable
final class ClashFetchFailure extends ClashFetchResult {
  const ClashFetchFailure(this.error, {this.detail});
  final LiveConnectionsError error;
  final String? detail;
}

typedef ClashConnectionsFetcher = Future<ClashFetchResult> Function({
  required int port,
  required String secret,
});

typedef ClashConnectionCloser = Future<bool> Function({
  required int port,
  required String secret,
  required String connectionId,
});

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

/// Lightweight loopback HTTP client for `GET http://127.0.0.1:<port>/connections`.
///
/// Uses a single reusable `DIRECT` keep-alive `HttpClient` so loopback requests never
/// loop back through TUN/system proxy and never leak sockets across polling intervals.
class ClashConnectionsClient {
  ClashConnectionsClient();

  static const Duration _kConnectTimeout = Duration(seconds: 2);
  static const Duration _kIdleTimeout = Duration(seconds: 15);
  static const Duration _kRequestTimeout = Duration(milliseconds: 1500);

  HttpClient? _client;
  bool _closed = false;

  HttpClient _ensureClient() {
    return _client ??= HttpClient()
      ..connectionTimeout = _kConnectTimeout
      ..idleTimeout = _kIdleTimeout
      ..findProxy = (_) => 'DIRECT';
  }

  Future<ClashFetchResult> fetch({
    required int port,
    required String secret,
  }) async {
    if (_closed || kIsWeb || port <= 0 || port > 65535) {
      return const ClashFetchFailure(LiveConnectionsError.unreachable);
    }

    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      path: '/connections',
    );

    try {
      final client = _ensureClient();
      final req = await client.getUrl(uri).timeout(_kRequestTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }

      final res = await req.close().timeout(_kRequestTimeout);
      if (res.statusCode == HttpStatus.unauthorized || res.statusCode == HttpStatus.forbidden) {
        await res.drain<void>();
        return ClashFetchFailure(
          LiveConnectionsError.unauthorized,
          detail: 'HTTP ${res.statusCode}',
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return ClashFetchFailure(
          LiveConnectionsError.unreachable,
          detail: 'HTTP ${res.statusCode}',
        );
      }

      final body = await res.transform(utf8.decoder).join().timeout(_kRequestTimeout);
      final parsed = await parseClashConnectionsBodyAsync(body);
      if (parsed == null) {
        return const ClashFetchFailure(
          LiveConnectionsError.unreachable,
          detail: 'Unexpected payload type',
        );
      }
      return ClashFetchSuccess(parsed);
    } on TimeoutException catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.toString());
    } on SocketException catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.message);
    } catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.toString());
    }
  }

  /// Closes a single active connection via `DELETE http://127.0.0.1:<port>/connections/<id>`.
  /// Treats `200`, `204`, and `404` (already closed on core) as closed; returns `false` on
  /// authorization failure, server error, or transport error.
  Future<bool> closeConnection({
    required int port,
    required String secret,
    required String connectionId,
  }) async {
    final trimmedId = connectionId.trim();
    if (_closed || kIsWeb || port <= 0 || port > 65535 || trimmedId.isEmpty) {
      return false;
    }

    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      pathSegments: ['connections', trimmedId],
    );

    try {
      final client = _ensureClient();
      final req = await client.deleteUrl(uri).timeout(_kRequestTimeout);
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      final res = await req.close().timeout(_kRequestTimeout);
      await res.drain<void>();
      return res.statusCode == HttpStatus.noContent ||
          res.statusCode == HttpStatus.ok ||
          res.statusCode == HttpStatus.notFound;
    } catch (_) {
      return false;
    }
  }

  /// Fetches live Global Blocklist stats & recent blocked events via `GET /blocklist`.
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

  /// Atomically updates the running core's Global Blocklist via `PUT /blocklist` without reload.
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

  /// Clears recent blocked attempt events via `DELETE /blocklist/events`.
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

/// Shared keep-alive client backing both `GET /connections` and `DELETE /connections/{id}`.
final clashConnectionsClientProvider = Provider.autoDispose<ClashConnectionsClient>((ref) {
  final client = ClashConnectionsClient();
  ref.onDispose(client.close);
  return client;
});

/// Injectable fetcher provider for live Clash API connections.
/// Auto-stubbed to an empty no-op when `FLUTTER_TEST` is set so existing widget tests never open sockets.
final clashConnectionsFetcherProvider = Provider.autoDispose<ClashConnectionsFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async =>
        const ClashFetchSuccess(RawClashConnectionsResponse.empty);
  }
  final client = ref.watch(clashConnectionsClientProvider);
  return ({required int port, required String secret}) => client.fetch(port: port, secret: secret);
});

/// Injectable single-connection closer provider (`DELETE /connections/{id}`).
/// Auto-stubbed during `FLUTTER_TEST`.
final clashConnectionCloserProvider = Provider.autoDispose<ClashConnectionCloser>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret, required String connectionId}) async => true;
  }
  final client = ref.watch(clashConnectionsClientProvider);
  return ({required int port, required String secret, required String connectionId}) =>
      client.closeConnection(port: port, secret: secret, connectionId: connectionId);
});

final clashBlocklistFetcherProvider = Provider.autoDispose<ClashBlocklistFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async => null;
  }
  final client = ref.watch(clashConnectionsClientProvider);
  return ({required int port, required String secret}) =>
      client.fetchBlocklist(port: port, secret: secret);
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
  final client = ref.watch(clashConnectionsClientProvider);
  return ({required int port, required String secret, required Map<String, dynamic> payload}) =>
      client.pushBlocklist(port: port, secret: secret, payload: payload);
});

final clashBlockedEventsClearerProvider = Provider.autoDispose<ClashBlockedEventsClearer>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async => true;
  }
  final client = ref.watch(clashConnectionsClientProvider);
  return ({required int port, required String secret}) =>
      client.clearBlockedEvents(port: port, secret: secret);
});
