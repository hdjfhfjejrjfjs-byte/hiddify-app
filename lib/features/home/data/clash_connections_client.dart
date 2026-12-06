import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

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
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const ClashFetchFailure(
          LiveConnectionsError.unreachable,
          detail: 'Unexpected payload type',
        );
      }
      final map = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
      return ClashFetchSuccess(RawClashConnectionsResponse.fromJson(map));
    } on TimeoutException catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.toString());
    } on SocketException catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.message);
    } catch (e) {
      return ClashFetchFailure(LiveConnectionsError.unreachable, detail: e.toString());
    }
  }

  void close() {
    _closed = true;
    _client?.close(force: true);
    _client = null;
  }
}

/// Injectable fetcher provider for live Clash API connections.
/// Auto-stubbed to an empty no-op when `FLUTTER_TEST` is set so existing widget tests never open sockets.
final clashConnectionsFetcherProvider = Provider.autoDispose<ClashConnectionsFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({required int port, required String secret}) async =>
        const ClashFetchSuccess(RawClashConnectionsResponse.empty);
  }
  final client = ClashConnectionsClient();
  ref.onDispose(client.close);
  return ({required int port, required String secret}) => client.fetch(port: port, secret: secret);
});
