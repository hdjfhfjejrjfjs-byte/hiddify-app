import 'dart:ui';

import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';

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
