import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Supported user-selectable refresh intervals (in seconds) for live map updates.
const List<int> kLiveMapRefreshIntervalPresets = [1, 2, 3, 5, 10];

/// Coarse routing disposition of a live connection for map visual encoding.
enum LiveRouteKind {
  /// Traffic routed through a proxy outbound (single-hop or multi-hop chain).
  proxy,

  /// Traffic bypassing the proxy directly from the user's origin.
  direct,

  /// Traffic rejected/blocked by routing rules.
  block,
}

/// Typed status for Clash API live-connection fetching so UI renders localized messages
/// cleanly without masking core/API failures.
enum LiveConnectionsError {
  none,
  clashApiDisabled,
  unauthorized,
  unreachable,
}

/// Resolved destination geolocation metadata for a connection or IP prefix.
@immutable
class DestinationGeo {
  const DestinationGeo({
    this.countryCode = '',
    this.city = '',
    this.latitude,
    this.longitude,
    this.asn = '',
    this.org = '',
    this.isEstimated = false,
    this.isLocal = false,
  });

  static const local = DestinationGeo(isLocal: true);
  static const unknown = DestinationGeo();

  final String countryCode;
  final String city;
  final double? latitude;
  final double? longitude;
  final String asn;
  final String org;
  final bool isEstimated;
  final bool isLocal;

  bool get hasCoordinates =>
      latitude != null &&
      longitude != null &&
      latitude!.isFinite &&
      longitude!.isFinite &&
      latitude!.abs() <= 90.0 &&
      longitude!.abs() <= 180.0 &&
      (latitude!.abs() > 0.01 || longitude!.abs() > 0.01);

  bool get isResolved => !isLocal && (countryCode.isNotEmpty || hasCoordinates || asn.isNotEmpty || org.isNotEmpty);

  Map<String, dynamic> toJson() => {
        if (countryCode.isNotEmpty) 'cc': countryCode,
        if (city.isNotEmpty) 'city': city,
        if (hasCoordinates) 'lat': latitude,
        if (hasCoordinates) 'lon': longitude,
        if (asn.isNotEmpty) 'asn': asn,
        if (org.isNotEmpty) 'org': org,
      };

  static DestinationGeo? fromJson(Map<String, dynamic> json) {
    final cc = _asString(json['cc']).toUpperCase();
    final city = _asString(json['city']);
    final lat = (json['lat'] is num) ? (json['lat'] as num).toDouble() : double.tryParse(_asString(json['lat']));
    final lon = (json['lon'] is num) ? (json['lon'] as num).toDouble() : double.tryParse(_asString(json['lon']));
    final asn = _asString(json['asn']).toUpperCase();
    final org = _asString(json['org']);
    final geo = DestinationGeo(
      countryCode: cc,
      city: city,
      latitude: (lat != null && lat.isFinite) ? lat : null,
      longitude: (lon != null && lon.isFinite) ? lon : null,
      asn: asn,
      org: org,
    );
    return geo.isResolved ? geo : null;
  }

  @override
  bool operator ==(Object other) =>
      other is DestinationGeo &&
      other.countryCode == countryCode &&
      other.city == city &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.asn == asn &&
      other.org == org &&
      other.isEstimated == isEstimated &&
      other.isLocal == isLocal;

  @override
  int get hashCode => Object.hash(countryCode, city, latitude, longitude, asn, org, isEstimated, isLocal);
}

/// Raw connection item decoded from Clash API `GET /connections`.
@immutable
class RawClashConnection {
  const RawClashConnection({
    required this.id,
    required this.network,
    required this.inboundType,
    required this.sourceIp,
    this.sourcePort = 0,
    required this.destinationIp,
    required this.destinationPort,
    required this.host,
    required this.dnsMode,
    required this.processPath,
    this.processName = '',
    this.processId,
    this.uid,
    required this.chains,
    required this.rule,
    required this.rulePayload,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.startedAt,
  });

  final String id;
  final String network;
  final String inboundType;
  final String sourceIp;
  final int sourcePort;
  final String destinationIp;
  final int destinationPort;
  final String host;
  final String dnsMode;
  final String processPath;
  final String processName;
  final int? processId;
  final int? uid;
  final List<String> chains;
  final String rule;
  final String rulePayload;
  final int uploadBytes;
  final int downloadBytes;
  final DateTime startedAt;

  static RawClashConnection? fromJson(Map<String, dynamic> json, {DateTime? fallbackNow}) {
    final id = _asString(json['id']);
    if (id.isEmpty) return null;

    final meta = json['metadata'] is Map<String, dynamic>
        ? json['metadata'] as Map<String, dynamic>
        : (json['metadata'] is Map ? Map<String, dynamic>.from(json['metadata'] as Map) : const <String, dynamic>{});

    final rawDestIp = _asString(meta['destinationIP']).isNotEmpty
        ? _asString(meta['destinationIP'])
        : _asString(meta['remoteDestination']);

    final rawChains = json['chains'];
    final chains = <String>[];
    if (rawChains is List) {
      for (final item in rawChains) {
        final s = _asString(item);
        if (s.isNotEmpty) chains.add(s);
      }
    }

    // Dual-runtime timestamp: Rust hiddify-sing-box emits `startTimeUnixMs`,
    // whereas Go sing-box emits RFC3339 `start`.
    DateTime startedAt;
    final unixMs = _asIntOrNull(json['startTimeUnixMs']);
    if (unixMs != null && unixMs > 0) {
      startedAt = DateTime.fromMillisecondsSinceEpoch(unixMs, isUtc: true);
    } else {
      startedAt = DateTime.tryParse(_asString(json['start']))?.toUtc() ?? (fallbackNow ?? DateTime.now()).toUtc();
    }

    final rawPid = _asIntOrNull(meta['processID'] ?? meta['processId'] ?? meta['pid'] ?? meta['process_id']);
    final processId = (rawPid != null && rawPid > 0) ? rawPid : null;

    // Preserve uid == 0 (root on Unix/macOS/Android), reject negative sentinel values.
    final rawUid = _asIntOrNull(meta['uid'] ?? meta['userId'] ?? meta['user_id']);
    final uid = (rawUid != null && rawUid >= 0) ? rawUid : null;

    final metaProcessName = _asString(meta['process']).isNotEmpty
        ? _asString(meta['process'])
        : _asString(meta['processName']);

    return RawClashConnection(
      id: id,
      network: _asString(meta['network']).toLowerCase(),
      inboundType: _asString(meta['type']),
      sourceIp: _stripBrackets(_asString(meta['sourceIP'])),
      sourcePort: _asInt(meta['sourcePort']),
      destinationIp: _stripBrackets(rawDestIp),
      destinationPort: _asInt(meta['destinationPort']),
      host: _asString(meta['host']),
      dnsMode: _asString(meta['dnsMode']),
      processPath: _asString(meta['processPath']),
      processName: metaProcessName,
      processId: processId,
      uid: uid,
      chains: List.unmodifiable(chains),
      rule: _asString(json['rule']),
      rulePayload: _asString(json['rulePayload']),
      uploadBytes: _asInt(json['upload']),
      downloadBytes: _asInt(json['download']),
      startedAt: startedAt,
    );
  }
}

/// Top-level decoded payload of Clash API `GET /connections`.
@immutable
class RawClashConnectionsResponse {
  const RawClashConnectionsResponse({
    this.downloadTotal = 0,
    this.uploadTotal = 0,
    this.connections = const [],
    this.blockedTotal = 0,
    this.blockedConnections = const [],
  });

  static const empty = RawClashConnectionsResponse();

  final int downloadTotal;
  final int uploadTotal;
  final List<RawClashConnection> connections;
  final int blockedTotal;
  final List<RawClashConnection> blockedConnections;

  factory RawClashConnectionsResponse.fromJson(Map<String, dynamic> json, {DateTime? now}) {
    List<RawClashConnection> parseList(Object? rawList) {
      final parsed = <RawClashConnection>[];
      if (rawList is List) {
        for (final item in rawList) {
          if (item is Map<String, dynamic>) {
            final conn = RawClashConnection.fromJson(item, fallbackNow: now);
            if (conn != null) parsed.add(conn);
          } else if (item is Map) {
            final conn = RawClashConnection.fromJson(Map<String, dynamic>.from(item), fallbackNow: now);
            if (conn != null) parsed.add(conn);
          }
        }
      }
      return List.unmodifiable(parsed);
    }

    return RawClashConnectionsResponse(
      downloadTotal: _asInt(json['downloadTotal']),
      uploadTotal: _asInt(json['uploadTotal']),
      connections: parseList(json['connections']),
      blockedTotal: _asInt(json['blockedTotal']),
      blockedConnections: parseList(json['blockedConnections']),
    );
  }
}

/// Enriched individual active connection displayed in the Live Connections Inspector.
@immutable
class LiveConnectionEntry {
  const LiveConnectionEntry({
    required this.id,
    required this.host,
    required this.destinationIp,
    required this.destinationPort,
    this.sourceIp = '',
    this.sourcePort = 0,
    this.inboundType = '',
    this.dnsMode = '',
    required this.network,
    required this.processName,
    required this.processPath,
    this.processId,
    this.uid,
    required this.routeKind,
    required this.chains,
    required this.cleanChains,
    required this.outboundTag,
    required this.rule,
    this.rulePayload = '',
    required this.countryCode,
    required this.city,
    this.asn = '',
    this.org = '',
    this.cachedDomain = '',
    required this.isLocal,
    this.isFakeIp = false,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.uploadBps,
    required this.downloadBps,
    required this.startedAt,
  });

  final String id;
  final String host;
  final String destinationIp;
  final int destinationPort;
  final String sourceIp;
  final int sourcePort;
  final String inboundType;
  final String dnsMode;
  final String network;
  final String processName;
  final String processPath;
  final int? processId;
  final int? uid;
  final LiveRouteKind routeKind;
  final List<String> chains;
  final List<String> cleanChains;
  final String outboundTag;
  final String rule;
  final String rulePayload;
  final String countryCode;
  final String city;
  final String asn;
  final String org;
  final String cachedDomain;
  final bool isLocal;
  final bool isFakeIp;
  final int uploadBytes;
  final int downloadBytes;
  final int uploadBps;
  final int downloadBps;
  final DateTime startedAt;

  int get totalBytes => uploadBytes + downloadBytes;
  int get totalBps => uploadBps + downloadBps;

  String get destinationEndpoint => _formatEndpoint(destinationIp, destinationPort);

  String get sourceEndpoint => _formatEndpoint(sourceIp, sourcePort);

  String get displayTarget {
    if (host.isNotEmpty) return host;
    if (cachedDomain.isNotEmpty) return cachedDomain;
    return destinationEndpoint;
  }

  /// Human-readable company / ASN label (`"Cloudflare, Inc. (AS13335)"`, `"Tencent"`, or `"AS45090"`).
  String get companyLabel {
    if (org.isNotEmpty && asn.isNotEmpty) {
      return org.toUpperCase().contains(asn.toUpperCase()) ? org : '$org ($asn)';
    }
    return org.isNotEmpty ? org : asn;
  }

  /// Human-readable process identity (`Safari (PID 4821)`, `Safari`, `PID 4821`, or `UID 0`).
  String get processLabel {
    if (processName.isNotEmpty && processId != null) return '$processName (PID $processId)';
    if (processName.isNotEmpty) return processName;
    if (processId != null) return 'PID $processId';
    if (uid != null) return 'UID $uid';
    return '';
  }

  static String _formatEndpoint(String ip, int port) {
    if (ip.isEmpty) return '';
    if (port <= 0) return ip;
    return ip.contains(':') ? '[$ip]:$port' : '$ip:$port';
  }
}

/// Aggregated destination cluster rendered as a single live arc + node on the world map.
@immutable
class LiveDestinationHub {
  const LiveDestinationHub({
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
    required this.connectionCount,
    required this.uploadBps,
    required this.downloadBps,
    required this.totalBytes,
    required this.topHosts,
    required this.topApps,
  });

  /// Deterministic across refreshes: `"${routeKind.name}:$countryCode:$cityKey:$outboundTag"`.
  final String id;
  final LiveRouteKind routeKind;
  final bool isChained;
  final String countryCode;
  final String city;
  final double? latitude;
  final double? longitude;

  /// Resolved coordinate in `[0..2048, 0..1024]` world space, or `null` if GeoIP is unresolved.
  /// The map painter skips hubs with `worldPos == null`, while the inspector sheet still lists them.
  final Offset? worldPos;
  final String outboundTag;
  final List<String> chainTags;
  final int connectionCount;
  final int uploadBps;
  final int downloadBps;
  final int totalBytes;
  final List<String> topHosts;
  final List<String> topApps;

  int get totalBps => uploadBps + downloadBps;
  bool get hasWorldPos => worldPos != null;
}

/// Complete immutable snapshot consumed by `HomeGeoIpMap`, `MapLiveTrafficChip`, and `LiveConnectionsSheet`.
@immutable
class LiveConnectionsSnapshot {
  const LiveConnectionsSnapshot({
    this.updatedAt,
    this.isRefreshing = false,
    this.error = LiveConnectionsError.none,
    this.totalActiveCount = 0,
    this.proxyCount = 0,
    this.directCount = 0,
    this.blockCount = 0,
    this.localCount = 0,
    this.totalUploadBps = 0,
    this.totalDownloadBps = 0,
    this.hubs = const [],
    this.connections = const [],
  });

  static const empty = LiveConnectionsSnapshot();

  final DateTime? updatedAt;
  final bool isRefreshing;
  final LiveConnectionsError error;
  final int totalActiveCount;
  final int proxyCount;
  final int directCount;
  final int blockCount;
  final int localCount;
  final int totalUploadBps;
  final int totalDownloadBps;
  final List<LiveDestinationHub> hubs;
  final List<LiveConnectionEntry> connections;

  bool get hasError => error != LiveConnectionsError.none;

  LiveConnectionsSnapshot copyWith({
    DateTime? updatedAt,
    bool clearUpdatedAt = false,
    bool? isRefreshing,
    LiveConnectionsError? error,
    int? totalActiveCount,
    int? proxyCount,
    int? directCount,
    int? blockCount,
    int? localCount,
    int? totalUploadBps,
    int? totalDownloadBps,
    List<LiveDestinationHub>? hubs,
    List<LiveConnectionEntry>? connections,
  }) {
    return LiveConnectionsSnapshot(
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
      isRefreshing: isRefreshing ?? this.isRefreshing,
      error: error ?? this.error,
      totalActiveCount: totalActiveCount ?? this.totalActiveCount,
      proxyCount: proxyCount ?? this.proxyCount,
      directCount: directCount ?? this.directCount,
      blockCount: blockCount ?? this.blockCount,
      localCount: localCount ?? this.localCount,
      totalUploadBps: totalUploadBps ?? this.totalUploadBps,
      totalDownloadBps: totalDownloadBps ?? this.totalDownloadBps,
      hubs: hubs ?? this.hubs,
      connections: connections ?? this.connections,
    );
  }
}

/// Strips Hiddify internal `§...§` metadata suffixes and surrounding whitespace from an outbound tag.
String cleanChainTag(String rawTag) {
  final idx = rawTag.indexOf('§');
  final stripped = idx >= 0 ? rawTag.substring(0, idx) : rawTag;
  return stripped.trim();
}

/// Extracts a concise human-readable app/process name from an OS process path or Android package name.
String extractProcessName(String processPath) {
  final trimmed = processPath.trim();
  if (trimmed.isEmpty) return '';
  final normalized = trimmed.replaceAll('\\', '/');
  final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '';
  var name = parts.last;
  // On macOS `.app/Contents/MacOS/Foo`, prefer the `.app` bundle name when present.
  for (final segment in parts) {
    if (segment.endsWith('.app') && segment.length > 4) {
      name = segment.substring(0, segment.length - 4);
      break;
    }
  }
  if (name.toLowerCase().endsWith('.exe') && name.length > 4) {
    name = name.substring(0, name.length - 4);
  }
  return name;
}

const Set<String> _kGroupWrapperTags = {'select', 'balance', 'lowest', 'auto', 'urltest', 'fallback'};
const Set<String> _kDirectTags = {'direct', 'bypass', 'direct-fragment'};
const Set<String> _kBlockTags = {'block', 'reject'};
const Set<String> _kInternalControlTags = {'dns-out', 'dns', 'dns_out'};

/// Returns true for internal DNS-only synthetic outbounds that shouldn't clutter the traffic map.
bool isInternalDnsConnection(RawClashConnection conn) {
  for (final raw in conn.chains) {
    final clean = cleanChainTag(raw).toLowerCase();
    if (_kInternalControlTags.contains(clean)) return true;
  }
  return false;
}

/// Returns true for loopback management traffic targeting Hiddify's own Clash API, local proxy,
/// or gRPC ports so the map never plots its own polling loop.
bool isSelfManagementConnection(
  RawClashConnection conn, {
  required int clashApiPort,
  required int mixedPort,
}) {
  final ip = conn.destinationIp.trim().toLowerCase();
  final host = conn.host.trim().toLowerCase();
  final isLoopback = ip == '127.0.0.1' ||
      ip == '::1' ||
      ip.startsWith('127.') ||
      host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1';
  if (!isLoopback) return false;
  final port = conn.destinationPort;
  if (port == clashApiPort || port == mixedPort) return true;
  if (port >= 17078 && port <= 17080) return true;
  return false;
}

/// Classifies a Clash connection's `chains` into [LiveRouteKind].
LiveRouteKind classifyRouteFromChains(List<String> chains) {
  for (final raw in chains) {
    final clean = cleanChainTag(raw).toLowerCase();
    if (_kBlockTags.contains(clean)) return LiveRouteKind.block;
  }
  for (final raw in chains) {
    final clean = cleanChainTag(raw).toLowerCase();
    if (_kDirectTags.contains(clean)) return LiveRouteKind.direct;
  }
  return LiveRouteKind.proxy;
}

/// Resolves a stable, human-readable egress tag for a connection.
/// Because Rust `tracker.rs` unwraps one group level (so `chains` may be `["balance", "select"]`),
/// wrapper tags fall back to [activeExitTag].
String resolveNormalizedOutboundTag(
  List<String> chains, {
  required LiveRouteKind routeKind,
  String? activeExitTag,
}) {
  if (routeKind == LiveRouteKind.direct) return 'direct';
  if (routeKind == LiveRouteKind.block) return 'block';

  for (final raw in chains) {
    final clean = cleanChainTag(raw);
    if (clean.isEmpty) continue;
    if (_kGroupWrapperTags.contains(clean.toLowerCase())) continue;
    return clean;
  }
  final fallback = cleanChainTag(activeExitTag ?? '');
  if (fallback.isNotEmpty) return fallback;
  return chains.isNotEmpty ? cleanChainTag(chains.first) : 'proxy';
}

/// Returns true if the connection traverses a multi-hop chain (Extra Security / Unblocker / detour).
bool isConnectionChained(List<String> chains, {required bool globalChainActive}) {
  if (globalChainActive) return true;
  for (final raw in chains) {
    final clean = cleanChainTag(raw);
    if (clean.startsWith('🔒') || clean.startsWith('🔓')) return true;
    final lower = clean.toLowerCase();
    if (lower.contains('extra security') || lower.contains('unblocker')) return true;
  }
  return false;
}

String _asString(Object? v) {
  if (v == null) return '';
  final s = v.toString().trim();
  return s == 'null' ? '' : s;
}

int _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? 0;
  return 0;
}

int? _asIntOrNull(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

String _stripBrackets(String raw) {
  final s = raw.trim();
  if (s.startsWith('[') && s.endsWith(']') && s.length > 2) {
    return s.substring(1, s.length - 1);
  }
  return s;
}
