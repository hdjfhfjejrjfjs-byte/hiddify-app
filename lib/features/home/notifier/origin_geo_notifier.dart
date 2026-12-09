import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _kOriginGeoCacheKey = 'home_origin_geo_cache_v1';
const _kOriginCacheTtl = Duration(minutes: 20);
const _kDisconnectSettleDelay = Duration(milliseconds: 1200);

const List<(String url, String format)> _directOriginGeoSources = [
  ('https://api.ip.sb/geoip/', 'ipsb'),
  ('https://ipwho.is/', 'ipwhois'),
  ('https://ipinfo.io/json', 'ipinfo'),
  ('https://ipapi.co/json/', 'ipapi'),
  ('https://ifconfig.co/json', 'ifconfig'),
];

/// The user's real (pre-proxy) origin geolocation fetched directly outside the tunnel.
@immutable
class OriginGeoInfo {
  const OriginGeoInfo({
    required this.ip,
    required this.countryCode,
    this.region = '',
    this.city = '',
    this.asn = '',
    this.org = '',
    this.latitude,
    this.longitude,
    this.fetchedAt,
  });

  final String ip;
  final String countryCode;
  final String region;
  final String city;
  final String asn;
  final String org;
  final double? latitude;
  final double? longitude;
  final DateTime? fetchedAt;

  bool get hasCoordinates =>
      latitude != null &&
      longitude != null &&
      latitude!.isFinite &&
      longitude!.isFinite &&
      latitude!.abs() <= 90.0 &&
      longitude!.abs() <= 180.0 &&
      (latitude!.abs() > 0.01 || longitude!.abs() > 0.01);

  bool get isFresh {
    final ts = fetchedAt;
    if (ts == null) return false;
    return DateTime.now().difference(ts) < _kOriginCacheTtl;
  }

  Map<String, dynamic> toJson() => {
    'ip': ip,
    'countryCode': countryCode,
    if (region.isNotEmpty) 'region': region,
    if (city.isNotEmpty) 'city': city,
    if (asn.isNotEmpty) 'asn': asn,
    if (org.isNotEmpty) 'org': org,
    if (hasCoordinates) 'latitude': latitude,
    if (hasCoordinates) 'longitude': longitude,
    if (fetchedAt != null) 'fetchedAt': fetchedAt!.toUtc().toIso8601String(),
  };

  static OriginGeoInfo? fromJson(Map<String, dynamic> json) {
    final ip = _normStr(json['ip']);
    final rawCode = _normStr(json['countryCode']).toUpperCase();
    final countryCode = rawCode == 'UK' ? 'GB' : rawCode;
    if (ip.isEmpty && countryCode.length != 2) return null;
    final (lat, lon) = _normalizeCoords(
      _normDouble(json['latitude']),
      _normDouble(json['longitude']),
    );
    return OriginGeoInfo(
      ip: ip,
      countryCode: countryCode,
      region: _normStr(json['region']),
      city: _normStr(json['city']),
      asn: normalizeAsnTag(json['asn']),
      org: _normStr(json['org']),
      latitude: lat,
      longitude: lon,
      fetchedAt: DateTime.tryParse(_normStr(json['fetchedAt'])),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OriginGeoInfo &&
      other.ip == ip &&
      other.countryCode == countryCode &&
      other.region == region &&
      other.city == city &&
      other.asn == asn &&
      other.org == org &&
      other.latitude == latitude &&
      other.longitude == longitude;

  @override
  int get hashCode => Object.hash(ip, countryCode, region, city, asn, org, latitude, longitude);
}

String _normStr(Object? raw) {
  if (raw == null) return '';
  final s = raw.toString().trim();
  return (s.isEmpty || s == 'null') ? '' : s;
}

double? _normDouble(Object? raw) {
  if (raw is num) {
    final v = raw.toDouble();
    return v.isFinite ? v : null;
  }
  if (raw is String) {
    final v = double.tryParse(raw.trim());
    return v != null && v.isFinite ? v : null;
  }
  return null;
}

(double?, double?) _normalizeCoords(double? lat, double? lon) {
  if (lat != null &&
      lon != null &&
      lat.isFinite &&
      lon.isFinite &&
      lat.abs() <= 90.0 &&
      lon.abs() <= 180.0 &&
      (lat.abs() > 0.01 || lon.abs() > 0.01)) {
    return (lat, lon);
  }
  return (null, null);
}

(double?, double?) _extractCoords(Map<String, dynamic> obj) {
  final loc = _normStr(obj['loc']);
  if (loc.contains(',')) {
    final parts = loc.split(',');
    if (parts.length >= 2) {
      final pair = _normalizeCoords(_normDouble(parts[0]), _normDouble(parts[1]));
      if (pair.$1 != null) return pair;
    }
  }
  return _normalizeCoords(
    _normDouble(obj['latitude'] ?? obj['lat']),
    _normDouble(obj['longitude'] ?? obj['lon']),
  );
}

/// Normalizes heterogeneous ASN values (`13335`, `"13335"`, `"as13335"`, `"AS13335 Cloudflare"`)
/// into canonical `"AS13335"`, or `""` when absent/invalid.
String normalizeAsnTag(Object? raw) {
  if (raw == null) return '';
  if (raw is int) return raw > 0 ? 'AS$raw' : '';
  if (raw is num) {
    final v = raw.toInt();
    return v > 0 ? 'AS$v' : '';
  }
  final s = raw.toString().trim();
  if (s.isEmpty || s == 'null') return '';
  final m = RegExp(r'^(?:AS|as)?\s*(\d{1,10})(?:\b|$)').firstMatch(s);
  if (m == null) return '';
  final n = int.tryParse(m.group(1)!);
  if (n == null || n <= 0) return '';
  return 'AS$n';
}

/// Parses heterogeneous GeoIP JSON responses (ipwho.is, api.ip.sb, ipinfo.io, ipapi.co, ifconfig.co)
/// into [OriginGeoInfo], preserving exact latitude/longitude and canonical ASN when reported.
OriginGeoInfo? parseOriginGeoPayload(String format, Map<String, dynamic> obj, {DateTime? now}) {
  if (format == 'ipwhois' && obj['success'] == false) return null;
  final ip = _normStr(obj['ip']);
  if (ip.isEmpty) return null;

  var rawCode = switch (format) {
    'ipinfo' => _normStr(obj['country']).isNotEmpty ? _normStr(obj['country']) : _normStr(obj['country_code']),
    'ifconfig' =>
      _normStr(obj['country_iso']).isNotEmpty ? _normStr(obj['country_iso']) : _normStr(obj['country_code']),
    'ipapi' =>
      _normStr(obj['country_code']).length == 2 ? _normStr(obj['country_code']) : _normStr(obj['country']),
    _ => _normStr(obj['country_code']).isNotEmpty
        ? _normStr(obj['country_code'])
        : (_normStr(obj['country_iso']).isNotEmpty ? _normStr(obj['country_iso']) : _normStr(obj['country'])),
  };
  rawCode = rawCode.toUpperCase();
  if (rawCode == 'UK') rawCode = 'GB';
  if (rawCode.length != 2) return null;

  String asn = '';
  String org = '';
  if (format == 'ipwhois' && obj['connection'] is Map) {
    final conn = obj['connection'] as Map;
    asn = normalizeAsnTag(conn['asn'] ?? obj['asn']);
    org = _normStr(conn['org']).isNotEmpty ? _normStr(conn['org']) : _normStr(conn['isp']);
  } else if (format == 'ipsb') {
    asn = normalizeAsnTag(obj['asn']);
    org = _normStr(obj['asn_organization']).isNotEmpty
        ? _normStr(obj['asn_organization'])
        : _normStr(obj['organization']);
  } else if (format == 'ifconfig') {
    asn = normalizeAsnTag(obj['asn']);
    org = _normStr(obj['asn_org']).isNotEmpty ? _normStr(obj['asn_org']) : _normStr(obj['org']);
  } else if (format == 'ipinfo') {
    final rawOrg = _normStr(obj['org']);
    final m = RegExp(r'^(AS\d+)\s+(.*)$', caseSensitive: false).firstMatch(rawOrg);
    if (m != null) {
      asn = normalizeAsnTag(m.group(1));
      org = m.group(2)!.trim();
    } else {
      asn = normalizeAsnTag(obj['asn'] ?? rawOrg);
      org = rawOrg;
    }
  } else {
    asn = normalizeAsnTag(obj['asn']);
    final rawOrg = _normStr(obj['org']).isNotEmpty ? _normStr(obj['org']) : _normStr(obj['asn_organization']);
    final m = RegExp(r'^(AS\d+)\s+(.*)$', caseSensitive: false).firstMatch(rawOrg);
    if (m != null) {
      if (asn.isEmpty) asn = normalizeAsnTag(m.group(1));
      org = m.group(2)!.trim();
    } else {
      org = rawOrg;
    }
  }

  final region = _normStr(obj['region']).isNotEmpty ? _normStr(obj['region']) : _normStr(obj['region_name']);
  final city = _normStr(obj['city']);
  final (lat, lon) = _extractCoords(obj);

  return OriginGeoInfo(
    ip: ip,
    countryCode: rawCode,
    region: region,
    city: city,
    asn: asn,
    org: org,
    latitude: lat,
    longitude: lon,
    fetchedAt: (now ?? DateTime.now()).toUtc(),
  );
}

typedef OriginGeoFetcher = Future<OriginGeoInfo?> Function();

/// Fetches the user's real public IP and GeoIP coordinates strictly over a direct socket
/// (`findProxy = DIRECT`), bypassing any local HTTP/SOCKS/system proxy.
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
      } catch (_) {
        // Try next GeoIP source.
      }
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
    final serviceMode = ref.watch(ConfigOptions.serviceMode);
    final canProbeDirect = !serviceRunning || !_isTunMode(serviceMode);
    final justDisconnected = _wasRunning == true && !serviceRunning;
    _wasRunning = serviceRunning;

    final cached = _loadCached();
    if (canProbeDirect && (cached == null || !cached.isFresh || justDisconnected)) {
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
    } catch (_) {
      // Ignore corrupt cache entries.
    }
    return null;
  }

  static bool _isTunMode(ServiceMode mode) => mode == ServiceMode.tun || mode == ServiceMode.router;

  bool get canProbeDirect {
    if (!ref.read(Preferences.autoCheckIp)) return false;
    final running = ref.read(serviceRunningProvider);
    final mode = ref.read(ConfigOptions.serviceMode);
    return !running || !_isTunMode(mode);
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
      // Never accept a result if VPN/TUN started while the probe was in flight,
      // because TUN could have routed the socket through the proxy exit.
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
