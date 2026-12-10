import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/core/utils/ip_network_utils.dart'
    show OriginGeoInfo, normalizeAsnTag, parseOriginGeoPayload;

const _kOriginGeoCacheKey = 'home_origin_geo_cache_v1';
const _kDisconnectSettleDelay = Duration(milliseconds: 1200);

const List<(String url, String format)> _directOriginGeoSources = [
  ('https://api.ip.sb/geoip/', 'ipsb'),
  ('https://ipwho.is/', 'ipwhois'),
  ('https://ipinfo.io/json', 'ipinfo'),
  ('https://ipapi.co/json/', 'ipapi'),
  ('https://ifconfig.co/json', 'ifconfig'),
];

typedef OriginGeoFetcher = Future<OriginGeoInfo?> Function();

/// Fetches the user's real public IP and GeoIP coordinates strictly over a direct socket
/// (`findProxy = DIRECT`), executed only while disconnected and outside Strict Lockdown.
Future<OriginGeoInfo?> fetchDirectOriginGeo() async {
  if (kIsWeb) return null;
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..findProxy = (_) => 'DIRECT';
  try {
    for (final (url, format) in _directOriginGeoSources) {
      try {
        final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.userAgentHeader, 'Hiddify');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final res = await req.close().timeout(const Duration(seconds: 4));
        if (res.statusCode != 200) {
          await res.drain<void>();
          continue;
        }
        final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 4));
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          final parsed = parseOriginGeoPayload(format, decoded);
          if (parsed != null) return parsed;
        }
      } catch (_) {}
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

final originGeoFetcherProvider = Provider<OriginGeoFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return () async => null;
  }
  return fetchDirectOriginGeo;
});

final originGeoNotifierProvider = NotifierProvider<OriginGeoNotifier, OriginGeoInfo?>(OriginGeoNotifier.new);

class OriginGeoNotifier extends Notifier<OriginGeoInfo?> with AppLogger {
  bool _inFlight = false;
  bool? _wasRunning;
  Timer? _settleTimer;

  @override
  OriginGeoInfo? build() {
    ref.onDispose(() {
      _settleTimer?.cancel();
      _settleTimer = null;
    });

    final autoCheckIp = ref.watch(Preferences.autoCheckIp);
    if (!autoCheckIp) {
      _settleTimer?.cancel();
      return null;
    }

    final serviceRunning = ref.watch(serviceRunningProvider);
    final strictLockdown = ref.watch(firewallNotifierProvider.select((s) => s.strictLockdown));
    final canProbeNow = !serviceRunning && !strictLockdown;
    final justDisconnected = _wasRunning == true && !serviceRunning;
    _wasRunning = serviceRunning;

    final cached = _loadCached();
    if (canProbeNow && (cached == null || !cached.isFresh || justDisconnected)) {
      _settleTimer?.cancel();
      if (justDisconnected) {
        _settleTimer = Timer(_kDisconnectSettleDelay, () => unawaited(refresh(force: true)));
      } else {
        Future<void>.microtask(() => unawaited(refresh(force: cached == null)));
      }
    }

    return cached;
  }

  OriginGeoInfo? _loadCached() {
    final prefs = ref.read(sharedPreferencesProvider).value;
    final raw = prefs?.getString(_kOriginGeoCacheKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return OriginGeoInfo.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  bool get canProbeDirect {
    if (!ref.read(Preferences.autoCheckIp)) return false;
    if (ref.read(serviceRunningProvider)) return false;
    if (ref.read(firewallNotifierProvider).strictLockdown) return false;
    return true;
  }

  Future<void> refresh({bool force = false}) async {
    if (_inFlight) return;
    if (!canProbeDirect) return;
    final current = state;
    if (!force && current != null && current.isFresh) return;

    _inFlight = true;
    try {
      final fetcher = ref.read(originGeoFetcherProvider);
      final info = await fetcher();
      if (!ref.mounted || !canProbeDirect || info == null) return;
      state = info;
      final prefs = ref.read(sharedPreferencesProvider).value;
      if (prefs != null) {
        await prefs.setString(_kOriginGeoCacheKey, jsonEncode(info.toJson()));
      }
    } catch (e, st) {
      loggy.debug('origin GeoIP lookup failed', e, st);
    } finally {
      _inFlight = false;
    }
  }
}
