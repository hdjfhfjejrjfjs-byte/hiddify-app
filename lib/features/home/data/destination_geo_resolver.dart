import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/core/utils/ip_network_utils.dart'
    show
        geoCacheKeyToSubnetCidr,
        ipGeoCacheKey,
        isFakeIp,
        isPrivateOrReservedIp,
        normalizeDestinationIp;
export 'package:hiddify/features/home/model/live_connection_aggregation.dart';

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
    final v4 = normIp.isNotEmpty ? tryParseIpv4Int(normIp) : null;

    if (v4 != null) {
      final fake = dnsIsFake || isIpv4FakeInt(v4);
      if (!fake) {
        if (isIpv4PrivateOrReservedInt(v4)) {
          return DestinationGeo.local;
        }
        final cached = _getCached(ipv4GeoCacheKeyFromInt(v4));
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
  final cache = ref.watch(blocklistCacheServiceProvider);
  resolver.hydrateFromDisk(cache.exportWarmGeoPrefixes());
  resolver.onResolvedCacheEntry = cache.recordGeoPrefix;
  ref.onDispose(() {
    if (resolver.onResolvedCacheEntry == cache.recordGeoPrefix) {
      resolver.onResolvedCacheEntry = null;
    }
    resolver.dispose();
  });
  return resolver;
});

Future<DestinationGeo?> fetchRemoteDestinationGeo(
  String ip, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
  TunnelUrlTextFetcher? coreTunnelGet,
}) async {
  if (kIsWeb) return null;
  final normIp = normalizeDestinationIp(ip);
  if (normIp.isEmpty || isPrivateOrReservedIp(normIp)) return null;

  final HttpClient? client = coreTunnelGet != null
      ? null
      : SharedTunnelHttpClientPool.acquire(
          useSystemProxy: useSystemProxy,
          mixedPort: mixedPort,
          localProxyAuth: localProxyAuth,
          proxyPassword: proxyPassword,
          timeout: const Duration(seconds: 4),
        );

  final encodedIp = Uri.encodeComponent(normIp);
  final sources = <(String url, String format)>[
    ('https://api.ip.sb/geoip/$encodedIp', 'ipsb'),
    ('https://ipwho.is/$encodedIp', 'ipwhois'),
  ];

  for (final (url, format) in sources) {
    try {
      final String body;
      if (coreTunnelGet != null) {
        final fetched = await coreTunnelGet(
          url,
          accept: 'application/json',
          timeout: const Duration(seconds: 4),
        );
        if (fetched == null) continue;
        body = fetched;
      } else {
        final req = await client!.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.userAgentHeader, 'Hiddify');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final res = await req.close().timeout(const Duration(seconds: 4));
        if (res.statusCode != HttpStatus.ok) {
          await res.drain<void>();
          continue;
        }
        body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 4));
      }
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
    } catch (_) {}
  }
  return null;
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
            coreTunnelGet: (!kIsWeb && Platform.isAndroid && !useSystemProxy)
                ? (url, {accept = 'application/json', timeout = const Duration(seconds: 4)}) =>
                    fetchUrlTextOverBgCore(ref, url, accept: accept, timeout: timeout)
                : null,
          );
});
