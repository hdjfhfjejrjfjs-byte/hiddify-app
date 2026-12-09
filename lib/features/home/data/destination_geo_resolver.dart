import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// ccTLDs widely repurposed for generic/global tech domains — excluded from offline country inference.
const Set<String> _kGenericRepurposedCcTlds = {
  'io',
  'ai',
  'tv',
  'me',
  'co',
  'gg',
  'sh',
  'to',
  'ly',
  'so',
  'is',
  'cc',
  'ws',
  'fm',
  'am',
  'im',
  'nu',
  'la',
  'ms',
  'sc',
  'vc',
  'ag',
  'bz',
  'gl',
  'st',
  'sx',
  'tk',
  'ml',
  'ga',
  'cf',
  'gq',
};

/// Normalizes raw IP strings: strips brackets, IPv6 zone IDs (`%en0`), and unwraps
/// IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`).
String normalizeDestinationIp(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  if (s.codeUnitAt(0) == 0x5B && s.codeUnitAt(s.length - 1) == 0x5D && s.length > 2) {
    s = s.substring(1, s.length - 1);
  }
  final zoneIdx = s.indexOf('%');
  if (zoneIdx >= 0) {
    s = s.substring(0, zoneIdx);
  }
  if (s.length > 7 && s.codeUnitAt(0) == 0x3A && s.codeUnitAt(1) == 0x3A) {
    final lower = s.toLowerCase();
    if (lower.startsWith('::ffff:')) {
      final mapped = s.substring(7);
      if (_tryParseIpv4Int(mapped) != null) {
        return mapped;
      }
    }
  }
  return s;
}

/// Zero-allocation pure-ASCII IPv4 parser returning a packed 32-bit unsigned int, or `null`.
int? _tryParseIpv4Int(String ip) {
  final len = ip.length;
  if (len < 7 || len > 15) return null;
  var result = 0;
  var octets = 0;
  var octet = 0;
  var digits = 0;

  for (var i = 0; i <= len; i++) {
    final isEnd = i == len;
    final ch = isEnd ? 0x2E : ip.codeUnitAt(i);
    if (ch == 0x2E) {
      if (digits == 0 || octet > 255) return null;
      result = (result << 8) | octet;
      octets++;
      if (octets > 4) return null;
      octet = 0;
      digits = 0;
      continue;
    }
    if (ch < 0x30 || ch > 0x39) return null;
    octet = octet * 10 + (ch - 0x30);
    digits++;
    if (digits > 3) return null;
  }
  return octets == 4 ? result : null;
}

bool _isIpv4FakeInt(int v4) {
  final a = (v4 >> 24) & 0xFF;
  final b = (v4 >> 16) & 0xFF;
  return a == 198 && (b == 18 || b == 19);
}

bool _isIpv4PrivateOrReservedInt(int v4) {
  final a = (v4 >> 24) & 0xFF;
  final b = (v4 >> 16) & 0xFF;
  final c = (v4 >> 8) & 0xFF;
  if (a == 0) return true; // 0.0.0.0/8
  if (a == 10) return true; // 10.0.0.0/8
  if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 CGNAT
  if (a == 127) return true; // 127.0.0.0/8 loopback
  if (a == 169 && b == 254) return true; // 169.254.0.0/16 link-local
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
  if (a == 192 && b == 0 && c == 0) return true; // 192.0.0.0/24 IETF
  if (a == 192 && b == 0 && c == 2) return true; // TEST-NET-1
  if (a == 192 && b == 168) return true; // 192.168.0.0/16
  if (a == 198 && (b == 18 || b == 19)) return true; // 198.18.0.0/15 benchmark / FakeIP
  if (a == 198 && b == 51 && c == 100) return true; // TEST-NET-2
  if (a == 203 && b == 0 && c == 113) return true; // TEST-NET-3
  if (a >= 224) return true; // multicast + reserved + broadcast
  return false;
}

String _ipv4GeoCacheKeyFromInt(int v4) =>
    'v4:${(v4 >> 24) & 0xFF}.${(v4 >> 16) & 0xFF}.${(v4 >> 8) & 0xFF}';

/// Returns true if [ip] or [dnsMode] indicates a sing-box FakeIP (`198.18.0.0/15` or `fake-ip`).
bool isFakeIp(String ip, {String dnsMode = ''}) {
  if (dnsMode.isNotEmpty && dnsMode.trim().toLowerCase() == 'fake-ip') return true;
  final norm = normalizeDestinationIp(ip);
  final v4 = _tryParseIpv4Int(norm);
  if (v4 != null) return _isIpv4FakeInt(v4);
  // sing-box default IPv6 FakeIP range: fc00::/18 (handled safely by private/ULA check as well)
  return false;
}

/// Returns true if [ip] is loopback, private/LAN (RFC1918 / ULA), CGNAT, link-local,
/// multicast, broadcast, or otherwise non-routable on the public internet.
bool isPrivateOrReservedIp(String ip) {
  final norm = normalizeDestinationIp(ip);
  if (norm.isEmpty) return false;

  final v4 = _tryParseIpv4Int(norm);
  if (v4 != null) return _isIpv4PrivateOrReservedInt(v4);

  final addr = InternetAddress.tryParse(norm);
  if (addr == null || addr.type != InternetAddressType.IPv6) return false;
  final bytes = addr.rawAddress;
  if (bytes.length != 16) return false;

  // :: unspecified or ::1 loopback
  var allZeroPrefix = true;
  for (var i = 0; i < 15; i++) {
    if (bytes[i] != 0) {
      allZeroPrefix = false;
      break;
    }
  }
  if (allZeroPrefix && (bytes[15] == 0 || bytes[15] == 1)) return true;

  // IPv4-mapped ::ffff:0:0/96
  var isV4Mapped = true;
  for (var i = 0; i < 10; i++) {
    if (bytes[i] != 0) {
      isV4Mapped = false;
      break;
    }
  }
  if (isV4Mapped && bytes[10] == 0xff && bytes[11] == 0xff) {
    final mappedInt = (bytes[12] << 24) | (bytes[13] << 16) | (bytes[14] << 8) | bytes[15];
    return _isIpv4PrivateOrReservedInt(mappedInt);
  }

  final b0 = bytes[0];
  final b1 = bytes[1];
  if ((b0 & 0xfe) == 0xfc) return true; // fc00::/7 ULA (also covers sing-box IPv6 FakeIP)
  if (b0 == 0xfe && (b1 & 0xc0) == 0x80) return true; // fe80::/10 link-local
  if (b0 == 0xff) return true; // ff00::/8 multicast
  if (b0 == 0x20 && b1 == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) return true; // 2001:db8::/32
  return false;
}

/// Computes a coalesced GeoIP cache prefix key:
/// - Public IPv4 -> `/24` (`"v4:a.b.c"`)
/// - Public IPv6 -> `/48` (`"v6:hhhh:hhhh:hhhh"`)
/// Returns `null` if [ip] is invalid, FakeIP, or private/reserved.
String? ipGeoCacheKey(String ip, {String dnsMode = ''}) {
  if (dnsMode.isNotEmpty && dnsMode.trim().toLowerCase() == 'fake-ip') return null;
  final norm = normalizeDestinationIp(ip);
  if (norm.isEmpty) return null;

  final v4 = _tryParseIpv4Int(norm);
  if (v4 != null) {
    if (_isIpv4FakeInt(v4) || _isIpv4PrivateOrReservedInt(v4)) return null;
    return _ipv4GeoCacheKeyFromInt(v4);
  }

  if (isPrivateOrReservedIp(norm)) return null;
  final addr = InternetAddress.tryParse(norm);
  if (addr != null && addr.type == InternetAddressType.IPv6) {
    final b = addr.rawAddress;
    if (b.length == 16) {
      final h0 = ((b[0] << 8) | b[1]).toRadixString(16);
      final h1 = ((b[2] << 8) | b[3]).toRadixString(16);
      final h2 = ((b[4] << 8) | b[5]).toRadixString(16);
      return 'v6:$h0:$h1:$h2';
    }
  }
  return null;
}

/// Converts a GeoIP prefix cache key (`"v4:a.b.c"` or `"v6:hhhh:hhhh:hhhh"`) back into a
/// canonical CIDR subnet (`"a.b.c.0/24"` or `"hhhh:hhhh:hhhh::/48"`), or `null` if malformed.
String? geoCacheKeyToSubnetCidr(String key) {
  if (key.startsWith('v4:')) {
    final prefix = key.substring(3).trim();
    if (_tryParseIpv4Int('$prefix.0') != null) {
      return '$prefix.0/24';
    }
    return null;
  }
  if (key.startsWith('v6:')) {
    final prefix = key.substring(3).trim();
    final candidate = '$prefix::';
    final parsed = InternetAddress.tryParse(candidate);
    if (parsed != null && parsed.type == InternetAddressType.IPv6) {
      return '${parsed.address.toLowerCase()}/48';
    }
  }
  return null;
}

/// Offline Tier-2 country heuristic from country-code TLDs (excluding generic/repurposed ccTLDs).
String? inferCountryCodeFromHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.isEmpty) return null;
  // Strip trailing dot and port if present.
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  final colonIdx = h.lastIndexOf(':');
  if (colonIdx > 0 && !h.contains(']')) {
    h = h.substring(0, colonIdx);
  }
  if (!h.contains('.')) return null;
  final tld = h.split('.').last;
  if (tld.length != 2) return null;
  if (_kGenericRepurposedCcTlds.contains(tld)) return null;
  final iso2 = tld == 'uk' ? 'GB' : tld.toUpperCase();
  if (!countryRepresentativeCoords.containsKey(iso2)) return null;
  return iso2;
}

/// Resolves world-space map coordinates `[0..2048, 0..1024]` for a [DestinationGeo],
/// returning `null` if neither exact coordinates nor a known country centroid is available.
Offset? resolveDestinationWorldPos(DestinationGeo geo, {WorldVectorMapData? mapData}) {
  if (geo.isLocal) return null;
  if (geo.hasCoordinates) {
    return latLonToWorldPoint(geo.latitude!, geo.longitude!);
  }
  final code = geo.countryCode.trim().toUpperCase();
  if (code.isEmpty) return null;
  if (countryRepresentativeCoords[code] case (final lat, final lon)) {
    return latLonToWorldPoint(lat, lon);
  }
  if (mapData != null) {
    for (final c in mapData.countries) {
      if (c.iso2 == code) return c.worldPos;
    }
  }
  return null;
}

typedef DestinationGeoFetcher = Future<DestinationGeo?> Function(String ip);

class _GeoCacheEntry {
  _GeoCacheEntry({
    required this.geo,
    required this.expiresAt,
    required this.isNegative,
  });

  final DestinationGeo? geo;
  final DateTime expiresAt;
  final bool isNegative;
}

/// 4-tier hybrid destination GeoIP resolver:
/// - Tier 0: Private/LAN/FakeIP short-circuit (0ms, 0 network)
/// - Tier 1: Bounded LRU cache (512 entries, 30m positive TTL, 5m negative TTL, `/24` & `/48` coalescing)
/// - Tier 2: Offline ccTLD heuristic (0ms, 0 network)
/// - Tier 3: Throttled HTTPS lookup (max 2 concurrent, 400ms spacing, 12/min budget, queue cap 16)
class DestinationGeoResolver {
  DestinationGeoResolver({
    this.maxEntries = 512,
    this.positiveTtl = const Duration(minutes: 30),
    this.negativeTtl = const Duration(minutes: 5),
    this.maxConcurrent = 2,
    this.minSpacing = const Duration(milliseconds: 400),
    this.maxPerMinute = 12,
    this.maxQueueSize = 16,
    this.onResolvedCacheEntry,
    DateTime Function()? clockFn,
  }) : _clock = clockFn ?? DateTime.now;

  final int maxEntries;
  final Duration positiveTtl;
  final Duration negativeTtl;
  final int maxConcurrent;
  final Duration minSpacing;
  final int maxPerMinute;
  final int maxQueueSize;
  void Function(String key, DestinationGeo geo)? onResolvedCacheEntry;
  final DateTime Function() _clock;

  final LinkedHashMap<String, _GeoCacheEntry> _cache = LinkedHashMap();
  final Queue<({String key, String ip})> _queue = Queue();
  final Set<String> _queuedKeys = {};
  final Set<String> _inFlightKeys = {};
  final Queue<DateTime> _recentRequests = Queue();

  int _inFlightCount = 0;
  DateTime? _lastRequestAt;
  Timer? _pumpTimer;
  Timer? _notifyDebounce;
  bool _paused = false;
  bool _disposed = false;

  int get cacheSize => _cache.length;
  bool get isPaused => _paused;
  bool get hasPendingTimers => (_pumpTimer?.isActive ?? false) || (_notifyDebounce?.isActive ?? false);

  /// Synchronous Tiers 0–2 resolution. Never blocks and never hits the network.
  DestinationGeo resolveSync({
    required String ip,
    required String host,
    String dnsMode = '',
  }) {
    final normIp = normalizeDestinationIp(ip);
    final dnsIsFake = dnsMode.isNotEmpty && dnsMode.trim().toLowerCase() == 'fake-ip';
    final v4 = normIp.isNotEmpty ? _tryParseIpv4Int(normIp) : null;

    if (v4 != null) {
      final fake = dnsIsFake || _isIpv4FakeInt(v4);
      if (!fake) {
        if (_isIpv4PrivateOrReservedInt(v4)) {
          return DestinationGeo.local;
        }
        final cached = _getCached(_ipv4GeoCacheKeyFromInt(v4));
        if (cached != null && !cached.isNegative && cached.geo != null) {
          return cached.geo!;
        }
      }
    } else if (normIp.isNotEmpty && !dnsIsFake) {
      if (isPrivateOrReservedIp(normIp)) {
        return DestinationGeo.local;
      }
      final key = ipGeoCacheKey(normIp, dnsMode: dnsMode);
      if (key != null) {
        final cached = _getCached(key);
        if (cached != null && !cached.isNegative && cached.geo != null) {
          return cached.geo!;
        }
      }
    }

    // Tier 2: Offline ccTLD heuristic (marked estimated so Tier 3 upgrades when available).
    final cc = inferCountryCodeFromHost(host);
    if (cc != null) {
      return DestinationGeo(countryCode: cc, isEstimated: true);
    }

    return DestinationGeo.unknown;
  }

  /// Inserts a resolved result directly into the LRU cache (useful for tests & remote completions).
  void putCache(String key, DestinationGeo? geo, {bool notifyPersistence = true}) {
    final now = _clock();
    final isNeg = geo == null || !geo.isResolved;
    _cache.remove(key);
    _cache[key] = _GeoCacheEntry(
      geo: isNeg ? null : geo,
      expiresAt: now.add(isNeg ? negativeTtl : positiveTtl),
      isNegative: isNeg,
    );
    while (_cache.length > maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    if (!isNeg && notifyPersistence) {
      onResolvedCacheEntry?.call(key, geo);
    }
  }

  /// Hydrates warm positive GeoIP / ASN / Org entries from persistent disk cache without triggering
  /// redundant disk write-backs.
  void hydrateFromDisk(Map<String, DestinationGeo> persisted) {
    if (persisted.isEmpty || _disposed) return;
    for (final entry in persisted.entries) {
      if (_cache.containsKey(entry.key)) continue;
      putCache(entry.key, entry.value, notifyPersistence: false);
    }
  }

  /// Schedules Tier-3 remote GeoIP lookups for prioritized uncached public IPs.
  void scheduleLookups(
    Iterable<String> prioritizedPublicIps, {
    required bool allowRemote,
    required DestinationGeoFetcher fetcher,
    required VoidCallback onResolved,
  }) {
    if (_disposed || _paused || !allowRemote) return;

    var added = false;
    for (final rawIp in prioritizedPublicIps) {
      if (_queue.length >= maxQueueSize) break;
      final ip = normalizeDestinationIp(rawIp);
      final key = ipGeoCacheKey(ip);
      if (key == null) continue;
      if (_getCached(key) != null) continue;
      if (_queuedKeys.contains(key) || _inFlightKeys.contains(key)) continue;

      _queuedKeys.add(key);
      _queue.add((key: key, ip: ip));
      added = true;
    }

    if (added || _queue.isNotEmpty) {
      _pumpQueue(fetcher: fetcher, onResolved: onResolved);
    }
  }

  _GeoCacheEntry? _getCached(String key) {
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (_clock().isAfter(entry.expiresAt)) {
      return null;
    }
    // Refresh MRU order.
    _cache[key] = entry;
    return entry;
  }

  void _pumpQueue({
    required DestinationGeoFetcher fetcher,
    required VoidCallback onResolved,
  }) {
    if (_disposed || _paused || _queue.isEmpty) return;

    while (_inFlightCount < maxConcurrent && _queue.isNotEmpty) {
      final now = _clock();
      final cutoff = now.subtract(const Duration(minutes: 1));
      while (_recentRequests.isNotEmpty && _recentRequests.first.isBefore(cutoff)) {
        _recentRequests.removeFirst();
      }

      if (_recentRequests.length >= maxPerMinute) {
        final waitUntil = _recentRequests.first.add(const Duration(minutes: 1));
        final delay = waitUntil.difference(now) + const Duration(milliseconds: 50);
        _schedulePump(delay, fetcher: fetcher, onResolved: onResolved);
        return;
      }

      if (_lastRequestAt != null) {
        final sinceLast = now.difference(_lastRequestAt!);
        if (sinceLast < minSpacing) {
          _schedulePump(minSpacing - sinceLast, fetcher: fetcher, onResolved: onResolved);
          return;
        }
      }

      final job = _queue.removeFirst();
      _queuedKeys.remove(job.key);
      _inFlightKeys.add(job.key);
      _inFlightCount++;
      _lastRequestAt = now;
      _recentRequests.addLast(now);

      unawaited(_runJob(job, fetcher: fetcher, onResolved: onResolved));
    }
  }

  Future<void> _runJob(
    ({String key, String ip}) job, {
    required DestinationGeoFetcher fetcher,
    required VoidCallback onResolved,
  }) async {
    DestinationGeo? result;
    try {
      result = await fetcher(job.ip);
    } catch (_) {
      result = null;
    } finally {
      _inFlightCount--;
      _inFlightKeys.remove(job.key);
      if (!_disposed) {
        // Always retain completed GeoIP result in the warm LRU cache so work isn't wasted.
        putCache(job.key, result);
        // Never re-arm timers or launch follow-up HTTPS lookups while paused/off-tab/unfocused.
        if (!_paused) {
          if (result != null && result.isResolved) {
            _scheduleNotify(onResolved);
          }
          _pumpQueue(fetcher: fetcher, onResolved: onResolved);
        }
      }
    }
  }

  void _schedulePump(
    Duration delay, {
    required DestinationGeoFetcher fetcher,
    required VoidCallback onResolved,
  }) {
    if (_disposed || _paused || _pumpTimer?.isActive == true) return;
    final safeDelay = delay.isNegative ? const Duration(milliseconds: 50) : delay;
    _pumpTimer = Timer(safeDelay, () {
      _pumpTimer = null;
      _pumpQueue(fetcher: fetcher, onResolved: onResolved);
    });
  }

  void _scheduleNotify(VoidCallback onResolved) {
    if (_disposed || _paused || _notifyDebounce?.isActive == true) return;
    _notifyDebounce = Timer(const Duration(milliseconds: 250), () {
      _notifyDebounce = null;
      if (!_disposed && !_paused) onResolved();
    });
  }

  /// Pauses all scheduled GeoIP lookups & cancels timers without wiping the warm LRU cache.
  /// Prevents in-flight completions from re-arming timers or spawning follow-up HTTPS lookups.
  void pause() {
    _paused = true;
    cancelPendingTimers();
    _queue.clear();
    _queuedKeys.clear();
  }

  /// Re-enables scheduling of Tier-3 GeoIP lookups when the map becomes active again.
  void resume() {
    if (!_disposed) {
      _paused = false;
    }
  }

  void cancelPendingTimers() {
    _pumpTimer?.cancel();
    _pumpTimer = null;
    _notifyDebounce?.cancel();
    _notifyDebounce = null;
  }

  void dispose() {
    _disposed = true;
    _paused = true;
    cancelPendingTimers();
    _queue.clear();
    _queuedKeys.clear();
    _inFlightKeys.clear();
  }
}

/// App-session bounded GeoIP LRU resolver (max 512 entries, ~40 KB) preserved across tab switches
/// so returning to Home renders destination hubs immediately without redundant HTTPS GeoIP calls.
final destinationGeoResolverProvider = Provider<DestinationGeoResolver>((ref) {
  final resolver = DestinationGeoResolver();
  ref.onDispose(resolver.dispose);
  return resolver;
});

/// Fetches HTTPS GeoIP metadata for a public destination [ip] without leaking to the ISP:
/// - In TUN/Router mode (`!useSystemProxy`), uses normal socket routing (traverses TUN).
/// - In System Proxy mode (`useSystemProxy && mixedPort > 0`), routes explicitly through
///   `127.0.0.1:<mixedPort>` (with Basic auth when `localProxyAuth` is enabled).
Future<DestinationGeo?> fetchRemoteDestinationGeo(
  String ip, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
}) async {
  if (kIsWeb) return null;
  final normIp = normalizeDestinationIp(ip);
  if (normIp.isEmpty || isPrivateOrReservedIp(normIp)) return null;

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  if (useSystemProxy && mixedPort > 0) {
    client.findProxy = (_) => 'PROXY 127.0.0.1:$mixedPort';
    if (localProxyAuth && proxyPassword.isNotEmpty) {
      client.addProxyCredentials(
        '127.0.0.1',
        mixedPort,
        '',
        HttpClientBasicCredentials('hiddify', proxyPassword),
      );
    }
  }

  final encodedIp = Uri.encodeComponent(normIp);
  final sources = <(String url, String format)>[
    ('https://api.ip.sb/geoip/$encodedIp', 'ipsb'),
    ('https://ipwho.is/$encodedIp', 'ipwhois'),
  ];

  try {
    for (final (url, format) in sources) {
      try {
        final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.userAgentHeader, 'Hiddify');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final res = await req.close().timeout(const Duration(seconds: 4));
        if (res.statusCode != HttpStatus.ok) {
          await res.drain<void>();
          continue;
        }
        final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 4));
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final map = decoded is Map<String, dynamic> ? decoded : Map<String, dynamic>.from(decoded);
          final parsed = parseOriginGeoPayload(format, map);
          if (parsed != null) {
            return DestinationGeo(
              countryCode: parsed.countryCode,
              city: parsed.city,
              latitude: parsed.latitude,
              longitude: parsed.longitude,
              asn: parsed.asn,
              org: parsed.org,
            );
          }
        }
      } catch (_) {
        // Try next HTTPS GeoIP source.
      }
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

typedef DestinationGeoLookupFactory = DestinationGeoFetcher Function({
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
});

/// Injectable Tier-3 GeoIP lookup factory. Auto-stubbed during `FLUTTER_TEST`.
final destinationGeoLookupFactoryProvider = Provider<DestinationGeoLookupFactory>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return ({
      required bool useSystemProxy,
      required int mixedPort,
      required bool localProxyAuth,
      required String proxyPassword,
    }) =>
        (_) async => null;
  }
  return ({
    required bool useSystemProxy,
    required int mixedPort,
    required bool localProxyAuth,
    required String proxyPassword,
  }) =>
      (ip) => fetchRemoteDestinationGeo(
            ip,
            useSystemProxy: useSystemProxy,
            mixedPort: mixedPort,
            localProxyAuth: localProxyAuth,
            proxyPassword: proxyPassword,
          );
});

/// Per-connection previous traffic sample used to compute live B/s deltas.
class TrafficSample {
  const TrafficSample({
    required this.uploadBytes,
    required this.downloadBytes,
    required this.at,
  });

  final int uploadBytes;
  final int downloadBytes;
  final DateTime at;
}

/// Pure snapshot aggregator that turns a raw Clash `/connections` response into:
/// - delta-calculated `LiveConnectionEntry` list (capped to [maxEntries])
/// - geo-clustered `LiveDestinationHub` list (capped to [maxHubs], preserving up to 2 Direct slots)
/// - prioritized unresolved public IPs for optional Tier-3 GeoIP lookup
({
  LiveConnectionsSnapshot snapshot,
  List<String> unresolvedPublicIps,
}) aggregateLiveConnections({
  required RawClashConnectionsResponse response,
  required Map<String, TrafficSample> prevTraffic,
  Map<String, ({int upBps, int downBps})>? lastSpeeds,
  bool isFreshPoll = true,
  required DestinationGeoResolver geoResolver,
  required WorldVectorMapData? mapData,
  required String activeExitTag,
  required bool globalChainActive,
  required int clashApiPort,
  required int mixedPort,
  String? Function(String ip)? reverseIpDomainLookup,
  DateTime? now,
  int maxHubs = 16,
  int maxEntries = 80,
}) {
  final ts = (now ?? DateTime.now()).toUtc();
  final activeIds = <String>{};
  final entries = <LiveConnectionEntry>[];
  final unresolvedWeighted = <String, int>{};

  var proxyCount = 0;
  var directCount = 0;
  var blockCount = 0;
  var localCount = 0;
  var totalUpBps = 0;
  var totalDownBps = 0;

  final hubBuckets = <String, _HubAccumulator>{};
  final procNameCache = <String, String>{};
  final chainMetaCache = <String, ({
    LiveRouteKind routeKind,
    bool isChained,
    String outboundTag,
    List<String> cleanChains,
  })>{};
  final geoWorldPosCache = <DestinationGeo, Offset?>{};

  for (final conn in response.connections) {
    if (isInternalDnsConnection(conn)) continue;
    if (isSelfManagementConnection(conn, clashApiPort: clashApiPort, mixedPort: mixedPort)) continue;

    activeIds.add(conn.id);

    var upBps = 0;
    var downBps = 0;
    if (isFreshPoll) {
      final prev = prevTraffic[conn.id];
      if (prev != null) {
        final elapsedMs = ts.difference(prev.at).inMilliseconds;
        if (elapsedMs > 50) {
          final dUp = conn.uploadBytes - prev.uploadBytes;
          final dDown = conn.downloadBytes - prev.downloadBytes;
          if (dUp > 0) upBps = (dUp * 1000) ~/ elapsedMs;
          if (dDown > 0) downBps = (dDown * 1000) ~/ elapsedMs;
        }
      }
      prevTraffic[conn.id] = TrafficSample(
        uploadBytes: conn.uploadBytes,
        downloadBytes: conn.downloadBytes,
        at: ts,
      );
      if (lastSpeeds != null) {
        lastSpeeds[conn.id] = (upBps: upBps, downBps: downBps);
      }
    } else if (lastSpeeds != null && lastSpeeds[conn.id] != null) {
      final cached = lastSpeeds[conn.id]!;
      upBps = cached.upBps;
      downBps = cached.downBps;
    }

    final chainKey = conn.chains.length == 1
        ? conn.chains[0]
        : (conn.chains.isEmpty ? '' : conn.chains.join('\x00'));
    final chainMeta = chainMetaCache.putIfAbsent(chainKey, () {
      final kind = classifyRouteFromChains(conn.chains);
      final chained = kind == LiveRouteKind.proxy &&
          isConnectionChained(conn.chains, globalChainActive: globalChainActive);
      final outTag = resolveNormalizedOutboundTag(
        conn.chains,
        routeKind: kind,
        activeExitTag: activeExitTag,
      );
      final cleaned = conn.chains.map(cleanChainTag).where((s) => s.isNotEmpty).toList(growable: false);
      return (routeKind: kind, isChained: chained, outboundTag: outTag, cleanChains: cleaned);
    });
    final routeKind = chainMeta.routeKind;
    final isChained = chainMeta.isChained;
    final outboundTag = chainMeta.outboundTag;
    final cleanChains = chainMeta.cleanChains;

    final extractedName = conn.processPath.isEmpty
        ? ''
        : procNameCache.putIfAbsent(conn.processPath, () => extractProcessName(conn.processPath));
    final processName = extractedName.isNotEmpty ? extractedName : conn.processName;
    final fakeIp = isFakeIp(conn.destinationIp, dnsMode: conn.dnsMode);

    final geo = geoResolver.resolveSync(
      ip: conn.destinationIp,
      host: conn.host,
      dnsMode: conn.dnsMode,
    );

    // Queue public IPs whose GeoIP is still unknown or only ccTLD-estimated.
    if (!geo.isLocal && (!geo.isResolved || geo.isEstimated)) {
      final normIp = normalizeDestinationIp(conn.destinationIp);
      final cacheKey = ipGeoCacheKey(normIp, dnsMode: conn.dnsMode);
      if (cacheKey != null) {
        final weight = (upBps + downBps) * 4 + conn.uploadBytes + conn.downloadBytes + 1;
        final existing = unresolvedWeighted[normIp] ?? 0;
        if (weight > existing) unresolvedWeighted[normIp] = weight;
      }
    }

    switch (routeKind) {
      case LiveRouteKind.proxy:
        proxyCount++;
      case LiveRouteKind.direct:
        directCount++;
      case LiveRouteKind.block:
        blockCount++;
    }
    if (geo.isLocal) localCount++;

    totalUpBps += upBps;
    totalDownBps += downBps;

    final cachedDomain = (conn.host.isEmpty && !fakeIp && !geo.isLocal && reverseIpDomainLookup != null)
        ? (reverseIpDomainLookup(conn.destinationIp) ?? '')
        : '';

    final entry = LiveConnectionEntry(
      id: conn.id,
      host: conn.host,
      destinationIp: conn.destinationIp,
      destinationPort: conn.destinationPort,
      sourceIp: conn.sourceIp,
      sourcePort: conn.sourcePort,
      inboundType: conn.inboundType,
      dnsMode: conn.dnsMode,
      network: conn.network,
      processName: processName,
      processPath: conn.processPath,
      processId: conn.processId,
      uid: conn.uid,
      routeKind: routeKind,
      chains: conn.chains,
      cleanChains: cleanChains,
      outboundTag: outboundTag,
      rule: conn.rulePayload.isNotEmpty ? '${conn.rule}(${conn.rulePayload})' : conn.rule,
      rulePayload: conn.rulePayload,
      countryCode: geo.countryCode,
      city: geo.city,
      asn: geo.asn,
      org: geo.org,
      cachedDomain: cachedDomain,
      isLocal: geo.isLocal,
      isFakeIp: fakeIp,
      uploadBytes: conn.uploadBytes,
      downloadBytes: conn.downloadBytes,
      uploadBps: upBps,
      downloadBps: downBps,
      startedAt: conn.startedAt,
    );
    entries.add(entry);

    // Omit private/LAN traffic from world-map hubs (never emit (0,0) coordinates).
    if (geo.isLocal) continue;

    final cc = geo.countryCode.toUpperCase();
    final cityKey = geo.city.trim().toLowerCase();
    final hubId = '${routeKind.name}:$cc:$cityKey:$outboundTag';
    final worldPos = geoWorldPosCache.putIfAbsent(
      geo,
      () => resolveDestinationWorldPos(geo, mapData: mapData),
    );

    final bucket = hubBuckets.putIfAbsent(
      hubId,
      () => _HubAccumulator(
        id: hubId,
        routeKind: routeKind,
        isChained: isChained,
        countryCode: cc,
        city: geo.city.trim(),
        latitude: geo.hasCoordinates ? geo.latitude : null,
        longitude: geo.hasCoordinates ? geo.longitude : null,
        worldPos: worldPos,
        outboundTag: outboundTag,
        chainTags: cleanChains,
      ),
    );
    bucket.add(
      entry: entry,
      isChained: isChained,
      lat: geo.hasCoordinates ? geo.latitude : null,
      lon: geo.hasCoordinates ? geo.longitude : null,
      worldPos: worldPos,
    );
  }

  final activeEntryCount = entries.length;

  // Append recent blocked connection/DNS attempts from core ring buffer so the red
  // `LiveRouteKind.block` tab, badges, and map hubs surface real blocked attempts.
  final blockedEntries = <LiveConnectionEntry>[];
  for (final conn in response.blockedConnections) {
    if (activeIds.contains(conn.id)) continue;
    final cleanChains = conn.chains.map(cleanChainTag).where((s) => s.isNotEmpty).toList(growable: false);
    final extractedName = extractProcessName(conn.processPath);
    final processName = extractedName.isNotEmpty ? extractedName : conn.processName;
    final fakeIp = isFakeIp(conn.destinationIp, dnsMode: conn.dnsMode);
    final geo = geoResolver.resolveSync(
      ip: conn.destinationIp,
      host: conn.host,
      dnsMode: conn.dnsMode,
    );

    blockCount++;
    final blockedCachedDomain = (conn.host.isEmpty && !fakeIp && !geo.isLocal && reverseIpDomainLookup != null)
        ? (reverseIpDomainLookup(conn.destinationIp) ?? '')
        : '';
    final entry = LiveConnectionEntry(
      id: conn.id,
      host: conn.host,
      destinationIp: conn.destinationIp,
      destinationPort: conn.destinationPort,
      sourceIp: conn.sourceIp,
      sourcePort: conn.sourcePort,
      inboundType: conn.inboundType,
      dnsMode: conn.dnsMode,
      network: conn.network,
      processName: processName,
      processPath: conn.processPath,
      processId: conn.processId,
      uid: conn.uid,
      routeKind: LiveRouteKind.block,
      chains: conn.chains,
      cleanChains: cleanChains,
      outboundTag: 'block',
      rule: conn.rulePayload.isNotEmpty ? '${conn.rule}(${conn.rulePayload})' : conn.rule,
      rulePayload: conn.rulePayload,
      countryCode: geo.countryCode,
      city: geo.city,
      asn: geo.asn,
      org: geo.org,
      cachedDomain: blockedCachedDomain,
      isLocal: geo.isLocal,
      isFakeIp: fakeIp,
      uploadBytes: 0,
      downloadBytes: 0,
      uploadBps: 0,
      downloadBps: 0,
      startedAt: conn.startedAt,
    );
    blockedEntries.add(entry);

    if (!geo.isLocal && geo.isResolved) {
      final cc = geo.countryCode.toUpperCase();
      final cityKey = geo.city.trim().toLowerCase();
      final hubId = '${LiveRouteKind.block.name}:$cc:$cityKey:block';
      final worldPos = resolveDestinationWorldPos(geo, mapData: mapData);
      final bucket = hubBuckets.putIfAbsent(
        hubId,
        () => _HubAccumulator(
          id: hubId,
          routeKind: LiveRouteKind.block,
          isChained: false,
          countryCode: cc,
          city: geo.city.trim(),
          latitude: geo.hasCoordinates ? geo.latitude : null,
          longitude: geo.hasCoordinates ? geo.longitude : null,
          worldPos: worldPos,
          outboundTag: 'block',
          chainTags: cleanChains,
        ),
      );
      bucket.add(
        entry: entry,
        isChained: false,
        lat: geo.hasCoordinates ? geo.latitude : null,
        lon: geo.hasCoordinates ? geo.longitude : null,
        worldPos: worldPos,
      );
    }
  }

  // Prune closed connection samples so _prevTraffic and lastSpeeds stay strictly bounded.
  if (isFreshPoll) {
    prevTraffic.removeWhere((id, _) => !activeIds.contains(id));
    lastSpeeds?.removeWhere((id, _) => !activeIds.contains(id));
  }

  // Rank individual active connections by live throughput desc, then total bytes desc.
  entries.sort((a, b) {
    final bpsCmp = b.totalBps.compareTo(a.totalBps);
    if (bpsCmp != 0) return bpsCmp;
    final bytesCmp = b.totalBytes.compareTo(a.totalBytes);
    if (bytesCmp != 0) return bytesCmp;
    return b.startedAt.compareTo(a.startedAt);
  });
  blockedEntries.sort((a, b) => b.startedAt.compareTo(a.startedAt));
  final cappedActive = entries.length > maxEntries ? entries.sublist(0, maxEntries) : entries;
  final cappedBlocked = blockedEntries.length > 60 ? blockedEntries.sublist(0, 60) : blockedEntries;
  final cappedEntries = <LiveConnectionEntry>[...cappedActive, ...cappedBlocked];

  // Rank hubs: active throughput desc, then connection count desc, then total bytes desc.
  final allHubs = hubBuckets.values.map((b) => b.build()).toList()
    ..sort((a, b) {
      final bpsCmp = b.totalBps.compareTo(a.totalBps);
      if (bpsCmp != 0) return bpsCmp;
      final cntCmp = b.connectionCount.compareTo(a.connectionCount);
      if (cntCmp != 0) return cntCmp;
      return b.totalBytes.compareTo(a.totalBytes);
    });

  // Cap to [maxHubs], reserving up to 2 slots for Direct hubs when Direct traffic exists
  // so bypass connections stay visible alongside Proxy traffic.
  final selectedHubs = <LiveDestinationHub>[];
  if (allHubs.length <= maxHubs) {
    selectedHubs.addAll(allHubs);
  } else {
    final directCandidates = allHubs.where((h) => h.routeKind == LiveRouteKind.direct && h.hasWorldPos).take(2).toList();
    final reservedIds = directCandidates.map((h) => h.id).toSet();
    final remainingSlots = maxHubs - reservedIds.length;
    for (final h in allHubs) {
      if (reservedIds.contains(h.id)) continue;
      if (selectedHubs.length >= remainingSlots) break;
      selectedHubs.add(h);
    }
    selectedHubs.addAll(directCandidates);
    selectedHubs.sort((a, b) {
      final bpsCmp = b.totalBps.compareTo(a.totalBps);
      if (bpsCmp != 0) return bpsCmp;
      return b.connectionCount.compareTo(a.connectionCount);
    });
  }

  final unresolvedIps = unresolvedWeighted.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return (
    snapshot: LiveConnectionsSnapshot(
      updatedAt: ts,
      totalActiveCount: activeEntryCount,
      proxyCount: proxyCount,
      directCount: directCount,
      blockCount: blockCount,
      localCount: localCount,
      totalUploadBps: totalUpBps,
      totalDownloadBps: totalDownBps,
      hubs: List.unmodifiable(selectedHubs),
      connections: List.unmodifiable(cappedEntries),
    ),
    unresolvedPublicIps: unresolvedIps.map((e) => e.key).toList(growable: false),
  );
}

class _HubAccumulator {
  _HubAccumulator({
    required this.id,
    required this.routeKind,
    required this.isChained,
    required this.countryCode,
    required this.city,
    required this.latitude,
    required this.longitude,
    required this.worldPos,
    required this.outboundTag,
    required this.chainTags,
  });

  final String id;
  final LiveRouteKind routeKind;
  bool isChained;
  final String countryCode;
  final String city;
  double? latitude;
  double? longitude;
  Offset? worldPos;
  final String outboundTag;
  final List<String> chainTags;

  int connectionCount = 0;
  int uploadBps = 0;
  int downloadBps = 0;
  int totalBytes = 0;
  final Map<String, int> _hostScores = {};
  final Map<String, int> _appScores = {};

  void add({
    required LiveConnectionEntry entry,
    required bool isChained,
    required double? lat,
    required double? lon,
    required Offset? worldPos,
  }) {
    connectionCount++;
    if (isChained) this.isChained = true;
    uploadBps += entry.uploadBps;
    downloadBps += entry.downloadBps;
    totalBytes += entry.totalBytes;

    if (latitude == null && lat != null && lon != null) {
      latitude = lat;
      longitude = lon;
    }
    if (this.worldPos == null && worldPos != null) {
      this.worldPos = worldPos;
    }

    final weight = entry.totalBps * 4 + entry.totalBytes + 1;
    final target = entry.displayTarget;
    if (target.isNotEmpty) {
      _hostScores[target] = (_hostScores[target] ?? 0) + weight;
    }
    if (entry.processName.isNotEmpty) {
      _appScores[entry.processName] = (_appScores[entry.processName] ?? 0) + weight;
    }
  }

  LiveDestinationHub build() {
    final topHosts = (_hostScores.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        .take(3)
        .map((e) => e.key)
        .toList(growable: false);
    final topApps = (_appScores.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        .take(3)
        .map((e) => e.key)
        .toList(growable: false);

    return LiveDestinationHub(
      id: id,
      routeKind: routeKind,
      isChained: isChained,
      countryCode: countryCode,
      city: city,
      latitude: latitude,
      longitude: longitude,
      worldPos: worldPos,
      outboundTag: outboundTag,
      chainTags: chainTags,
      connectionCount: connectionCount,
      uploadBps: uploadBps,
      downloadBps: downloadBps,
      totalBytes: totalBytes,
      topHosts: topHosts,
      topApps: topApps,
    );
  }
}
