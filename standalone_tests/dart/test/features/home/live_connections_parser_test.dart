import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/quick_ip_blocklist_controller.dart';
import 'package:hiddify/features/home/widget/live_map_controls.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('RawClashConnectionsResponse parsing', () {
    test('parses both Rust startTimeUnixMs and Go RFC3339 start payloads', () {
      final payload = <String, dynamic>{
        'downloadTotal': 40960,
        'uploadTotal': 10240,
        'connections': [
          {
            'id': 'conn-rust',
            'metadata': {
              'network': 'TCP',
              'type': 'tun/tun-in',
              'sourceIP': '172.19.0.1',
              'destinationIP': '142.250.190.78',
              'destinationPort': '443',
              'host': 'www.google.com',
              'dnsMode': 'normal',
              'processPath': '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
            },
            'upload': 2048,
            'download': 8192,
            'startTimeUnixMs': 1733451591000,
            'chains': ['🇯🇵 Tokyo 01 §1§', 'select'],
            'rule': 'final',
            'rulePayload': '',
          },
          {
            'id': 'conn-go',
            'metadata': {
              'network': 'udp',
              'type': 'mixed/mixed-in',
              'sourceIP': '127.0.0.1',
              'remoteDestination': '[2606:4700:4700::1111]',
              'destinationPort': 443,
              'host': 'cloudflare.jp',
              'processPath': r'C:\Program Files\App\browser.exe',
            },
            'upload': 512,
            'download': 1024,
            'start': '2026-12-06T02:00:00Z',
            'chains': ['direct §hide§'],
            'rule': 'domain_suffix',
            'rulePayload': 'jp',
          },
        ],
      };

      final parsed = RawClashConnectionsResponse.fromJson(payload);
      expect(parsed.downloadTotal, 40960);
      expect(parsed.uploadTotal, 10240);
      expect(parsed.connections.length, 2);

      final rustConn = parsed.connections[0];
      expect(rustConn.id, 'conn-rust');
      expect(rustConn.network, 'tcp');
      expect(rustConn.destinationIp, '142.250.190.78');
      expect(rustConn.destinationPort, 443);
      expect(rustConn.startedAt.millisecondsSinceEpoch, 1733451591000);
      expect(extractProcessName(rustConn.processPath), 'Google Chrome');

      final goConn = parsed.connections[1];
      expect(goConn.destinationIp, '2606:4700:4700::1111');
      expect(goConn.startedAt, DateTime.utc(2026, 12, 6, 2));
      expect(extractProcessName(goConn.processPath), 'browser');
    });
  });

  group('Route classification & normalization', () {
    test('classifies proxy, direct, block and unwraps group tags cleanly', () {
      expect(classifyRouteFromChains(['🇯🇵 Tokyo §0§', 'select']), LiveRouteKind.proxy);
      expect(classifyRouteFromChains(['direct §hide§']), LiveRouteKind.direct);
      expect(classifyRouteFromChains(['bypass §hide§']), LiveRouteKind.direct);
      expect(classifyRouteFromChains(['direct-fragment §hide§']), LiveRouteKind.direct);
      expect(classifyRouteFromChains(['block']), LiveRouteKind.block);
      expect(classifyRouteFromChains(['reject']), LiveRouteKind.block);

      expect(
        resolveNormalizedOutboundTag(
          ['balance', 'select'],
          routeKind: LiveRouteKind.proxy,
          activeExitTag: '🇩🇪 DE-01 §2§',
        ),
        '🇩🇪 DE-01',
      );
      expect(
        resolveNormalizedOutboundTag(
          ['🇯🇵 Tokyo 01 §0§', 'select'],
          routeKind: LiveRouteKind.proxy,
          activeExitTag: '🇩🇪 DE-01 §2§',
        ),
        '🇯🇵 Tokyo 01',
      );
      expect(
        resolveNormalizedOutboundTag(['direct §hide§'], routeKind: LiveRouteKind.direct),
        'direct',
      );
    });

    test('filters internal dns-out and self-management loopback connections', () {
      final dnsConn = RawClashConnection(
        id: 'dns',
        network: 'udp',
        inboundType: 'tun',
        sourceIp: '172.19.0.1',
        destinationIp: '172.19.0.2',
        destinationPort: 53,
        host: '',
        dnsMode: '',
        processPath: '',
        chains: const ['dns-out'],
        rule: 'protocol(dns)',
        rulePayload: '',
        uploadBytes: 100,
        downloadBytes: 100,
        startedAt: DateTime.utc(2026, 12, 6),
      );
      expect(isInternalDnsConnection(dnsConn), isTrue);

      final selfPoll = RawClashConnection(
        id: 'self',
        network: 'tcp',
        inboundType: 'tun',
        sourceIp: '127.0.0.1',
        destinationIp: '127.0.0.1',
        destinationPort: 16756,
        host: '127.0.0.1',
        dnsMode: '',
        processPath: '',
        chains: const ['direct'],
        rule: '',
        rulePayload: '',
        uploadBytes: 100,
        downloadBytes: 100,
        startedAt: DateTime.utc(2026, 12, 6),
      );
      expect(
        isSelfManagementConnection(selfPoll, clashApiPort: 16756, mixedPort: 12334),
        isTrue,
      );
    });
  });

  group('IP filtering, coalescing & ccTLD heuristics', () {
    test('detects FakeIP, RFC1918, loopback, IPv4-mapped IPv6, and ULA', () {
      expect(isFakeIp('198.18.0.5'), isTrue);
      expect(isFakeIp('198.19.255.1'), isTrue);
      expect(isFakeIp('1.1.1.1', dnsMode: 'fake-ip'), isTrue);
      expect(isFakeIp('142.250.190.78'), isFalse);

      expect(isPrivateOrReservedIp('127.0.0.1'), isTrue);
      expect(isPrivateOrReservedIp('10.0.0.1'), isTrue);
      expect(isPrivateOrReservedIp('172.16.0.1'), isTrue);
      expect(isPrivateOrReservedIp('192.168.1.50'), isTrue);
      expect(isPrivateOrReservedIp('100.64.0.1'), isTrue);
      expect(isPrivateOrReservedIp('::1'), isTrue);
      expect(isPrivateOrReservedIp('fc00::1'), isTrue);
      expect(isPrivateOrReservedIp('fe80::1'), isTrue);
      expect(isPrivateOrReservedIp('::ffff:192.168.1.1'), isTrue);

      expect(isPrivateOrReservedIp('8.8.8.8'), isFalse);
      expect(isPrivateOrReservedIp('2606:4700:4700::1111'), isFalse);
    });

    test('coalesces public IPv4 to /24 and IPv6 to /48', () {
      expect(ipGeoCacheKey('142.250.190.78'), 'v4:142.250.190');
      expect(ipGeoCacheKey('142.250.190.12'), 'v4:142.250.190');
      expect(ipGeoCacheKey('2606:4700:4700::1111'), 'v6:2606:4700:4700');
      expect(ipGeoCacheKey('192.168.1.1'), isNull);
      expect(ipGeoCacheKey('198.18.0.10'), isNull);
    });

    test('infers valid ccTLDs while excluding generic repurposed ccTLDs', () {
      expect(inferCountryCodeFromHost('www.yahoo.co.jp'), 'JP');
      expect(inferCountryCodeFromHost('bbc.co.uk'), 'GB');
      expect(inferCountryCodeFromHost('example.de'), 'DE');
      expect(inferCountryCodeFromHost('openai.ai'), isNull);
      expect(inferCountryCodeFromHost('github.io'), isNull);
      expect(inferCountryCodeFromHost('twitch.tv'), isNull);
      expect(inferCountryCodeFromHost('t.co'), isNull);
      expect(inferCountryCodeFromHost('discord.gg'), isNull);
    });
  });

  group('DestinationGeoResolver LRU & aggregation', () {
    test('evicts oldest entry beyond maxEntries and expires negative cache', () {
      var now = DateTime.utc(2026, 12, 6, 12);
      final resolver = DestinationGeoResolver(
        maxEntries: 2,
        clockFn: () => now,
      );
      addTearDown(resolver.dispose);

      resolver.putCache('v4:1.1.1', const DestinationGeo(countryCode: 'US', city: 'San Jose'));
      resolver.putCache('v4:8.8.8', const DestinationGeo(countryCode: 'US', city: 'Mountain View'));
      expect(resolver.cacheSize, 2);

      // Access 1.1.1 so 8.8.8 becomes LRU.
      expect(resolver.resolveSync(ip: '1.1.1.9', host: '').city, 'San Jose');

      // Inserting a 3rd evicts 8.8.8, preserving 1.1.1.
      resolver.putCache('v4:9.9.9', const DestinationGeo(countryCode: 'CH', city: 'Zurich'));
      expect(resolver.cacheSize, 2);
      expect(resolver.resolveSync(ip: '1.1.1.2', host: '').city, 'San Jose');
      expect(resolver.resolveSync(ip: '8.8.8.8', host: '').isResolved, isFalse);

      // Advance beyond positive TTL -> cache entry expires.
      now = now.add(const Duration(minutes: 31));
      expect(resolver.resolveSync(ip: '1.1.1.2', host: '').isResolved, isFalse);
    });

    test('aggregates speeds, reserves direct hub slots, and caps hubs cleanly', () {
      final resolver = DestinationGeoResolver();
      addTearDown(resolver.dispose);

      // Pre-populate 18 distinct countries in cache (16 proxy + 2 direct).
      final countries = [
        'US', 'JP', 'SG', 'DE', 'GB', 'FR', 'NL', 'CA', 'AU', 'KR',
        'HK', 'TW', 'SE', 'CH', 'IT', 'ES', 'CN', 'BR',
      ];
      final rawConns = <RawClashConnection>[];
      for (var i = 0; i < countries.length; i++) {
        final ip = '198.52.$i.10';
        resolver.putCache(
          ipGeoCacheKey(ip)!,
          DestinationGeo(countryCode: countries[i], city: 'City$i'),
        );
        final isDirect = i >= 16;
        rawConns.add(
          RawClashConnection(
            id: 'c-$i',
            network: 'tcp',
            inboundType: 'tun',
            sourceIp: '172.19.0.1',
            destinationIp: ip,
            destinationPort: 443,
            host: 'svc$i.example.com',
            dnsMode: 'normal',
            processPath: '/usr/bin/curl',
            chains: isDirect ? const ['direct §hide§'] : const ['🇯🇵 Tokyo §0§', 'select'],
            rule: 'final',
            rulePayload: '',
            uploadBytes: (20 - i) * 1000,
            downloadBytes: (20 - i) * 5000,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
        );
      }

      // Also include one LAN connection that must not become a world map hub.
      rawConns.add(
        RawClashConnection(
          id: 'lan-1',
          network: 'tcp',
          inboundType: 'tun',
          sourceIp: '172.19.0.1',
          destinationIp: '192.168.1.20',
          destinationPort: 8080,
          host: 'nas.local',
          dnsMode: 'normal',
          processPath: '/usr/bin/curl',
          chains: const ['direct'],
          rule: 'ip_is_private',
          rulePayload: '',
          uploadBytes: 99999,
          downloadBytes: 99999,
          startedAt: DateTime.utc(2026, 12, 6, 12),
        ),
      );

      final prevTraffic = <String, TrafficSample>{};
      final lastSpeeds = <String, ({int upBps, int downBps})>{};

      final t0 = DateTime.utc(2026, 12, 6, 12);
      final first = aggregateLiveConnections(
        response: RawClashConnectionsResponse(connections: rawConns),
        prevTraffic: prevTraffic,
        lastSpeeds: lastSpeeds,
        geoResolver: resolver,
        mapData: null,
        activeExitTag: '🇯🇵 Tokyo',
        globalChainActive: false,
        clashApiPort: 16756,
        mixedPort: 12334,
        now: t0,
        maxHubs: 12,
      );

      expect(first.snapshot.totalActiveCount, 19);
      expect(first.snapshot.localCount, 1);
      expect(first.snapshot.hubs.length, 12);
      // Both Direct hubs are preserved despite lower bytes thanks to Direct slot reservation.
      final directHubs = first.snapshot.hubs.where((h) => h.routeKind == LiveRouteKind.direct).toList();
      expect(directHubs.length, 2);
      expect(first.snapshot.hubs.every((h) => h.worldPos != null), isTrue);

      // Second poll 2 seconds later with +4000 download bytes on c-0 -> 2000 B/s.
      final bumped = [
        RawClashConnection(
          id: 'c-0',
          network: 'tcp',
          inboundType: 'tun',
          sourceIp: '172.19.0.1',
          destinationIp: '198.52.0.10',
          destinationPort: 443,
          host: 'svc0.example.com',
          dnsMode: 'normal',
          processPath: '/usr/bin/curl',
          chains: const ['🇯🇵 Tokyo §0§', 'select'],
          rule: 'final',
          rulePayload: '',
          uploadBytes: 21000,
          downloadBytes: 104000,
          startedAt: DateTime.utc(2026, 12, 6, 12),
        ),
      ];
      final second = aggregateLiveConnections(
        response: RawClashConnectionsResponse(connections: bumped),
        prevTraffic: prevTraffic,
        lastSpeeds: lastSpeeds,
        geoResolver: resolver,
        mapData: null,
        activeExitTag: '🇯🇵 Tokyo',
        globalChainActive: false,
        clashApiPort: 16756,
        mixedPort: 12334,
        now: t0.add(const Duration(seconds: 2)),
      );
      expect(second.snapshot.connections.single.downloadBps, 2000);
      expect(second.snapshot.connections.single.uploadBps, 500);

      // Re-aggregating on GeoIP callback (isFreshPoll: false) must preserve computed speed!
      final reagg = aggregateLiveConnections(
        response: RawClashConnectionsResponse(connections: bumped),
        prevTraffic: prevTraffic,
        lastSpeeds: lastSpeeds,
        isFreshPoll: false,
        geoResolver: resolver,
        mapData: null,
        activeExitTag: '🇯🇵 Tokyo',
        globalChainActive: false,
        clashApiPort: 16756,
        mixedPort: 12334,
        now: t0.add(const Duration(seconds: 2)),
      );
      expect(reagg.snapshot.connections.single.downloadBps, 2000);
      expect(reagg.snapshot.connections.single.uploadBps, 500);
    });
  });

  group('Clash API secret persistence & SingboxConfigOption serialization', () {
    test('persists generated clash_api_secret and serializes as web-secret', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sharedPreferencesProvider.future);
      final secret1 = container.read(ConfigOptions.clashApiSecret);
      expect(secret1.length, greaterThanOrEqualTo(16));

      // Wait a microtask for unawaited persist to settle.
      await Future<void>.delayed(Duration.zero);
      expect(prefs.getString('clash_api_secret'), secret1);

      // A fresh container reads the exact same persisted secret.
      final container2 = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        ],
      );
      addTearDown(container2.dispose);
      await container2.read(sharedPreferencesProvider.future);
      expect(container2.read(ConfigOptions.clashApiSecret), secret1);

      // Must be excluded from public export & marked private.
      expect(ConfigOptions.privatePreferencesKeys.contains('web-secret'), isTrue);
      expect(ConfigOptions.preferences.containsKey('web-secret'), isFalse);
    });
  });

  group('Process PID/UID, endpoint formatting & duration helpers', () {
    test('normalizes PID <= 0 to null while preserving root UID 0 and IPv6 brackets', () {
      final resp = RawClashConnectionsResponse.fromJson(const {
        'connections': [
          {
            'id': 'pid-ok',
            'metadata': {
              'network': 'tcp',
              'type': 'tun/tun-in',
              'sourceIP': '[::1]',
              'sourcePort': '54321',
              'destinationIP': '198.18.0.42',
              'destinationPort': '443',
              'host': 'api.github.com',
              'dnsMode': 'normal',
              'processPath': '/Applications/Safari.app/Contents/MacOS/Safari',
              'processID': 4821,
              'uid': 0,
            },
            'upload': 1024,
            'download': 4096,
            'startTimeUnixMs': 1733451591000,
            'chains': ['🇯🇵 Tokyo 01 §0§', 'select'],
            'rule': 'domain_suffix',
            'rulePayload': 'github.com',
          },
          {
            'id': 'pid-zero',
            'metadata': {
              'network': 'udp',
              'type': 'mixed/mixed-in',
              'sourceIP': '127.0.0.1',
              'sourcePort': 0,
              'destinationIP': '2606:4700:4700::1111',
              'destinationPort': 443,
              'host': '',
              'process': 'curl',
              'processID': 0,
              'uid': -1,
            },
            'upload': 0,
            'download': 0,
            'startTimeUnixMs': 1733451591000,
            'chains': ['direct §hide§'],
            'rule': 'final',
            'rulePayload': '',
          },
        ],
      });

      final c1 = resp.connections[0];
      expect(c1.processId, 4821);
      expect(c1.uid, 0);
      expect(c1.sourceIp, '::1');
      expect(c1.sourcePort, 54321);

      final c2 = resp.connections[1];
      expect(c2.processId, isNull);
      expect(c2.uid, isNull);
      expect(c2.processName, 'curl');

      final resolver = DestinationGeoResolver();
      addTearDown(resolver.dispose);
      resolver.putCache(
        ipGeoCacheKey('2606:4700:4700::1111')!,
        const DestinationGeo(countryCode: 'US', city: 'San Jose', org: 'Cloudflare, Inc.'),
      );

      final agg = aggregateLiveConnections(
        response: resp,
        prevTraffic: {},
        geoResolver: resolver,
        mapData: null,
        activeExitTag: '🇯🇵 Tokyo 01',
        globalChainActive: false,
        clashApiPort: 16756,
        mixedPort: 12334,
      );

      final e1 = agg.snapshot.connections.firstWhere((e) => e.id == 'pid-ok');
      expect(e1.processLabel, 'Safari (PID 4821)');
      expect(e1.uid, 0);
      expect(e1.sourceEndpoint, '[::1]:54321');
      expect(e1.isFakeIp, isTrue);

      final e2 = agg.snapshot.connections.firstWhere((e) => e.id == 'pid-zero');
      expect(e2.processLabel, 'curl');
      expect(e2.sourceEndpoint, '127.0.0.1');
      expect(e2.destinationEndpoint, '[2606:4700:4700::1111]:443');
      expect(e2.org, 'Cloudflare, Inc.');
    });

    test('formats connection durations cleanly and clamps negative skew to 0s', () {
      final now = DateTime.utc(2026, 12, 6, 12);
      expect(formatConnectionDuration(now.add(const Duration(seconds: 5)), now: now), '0s');
      expect(formatConnectionDuration(now.subtract(const Duration(seconds: 42)), now: now), '42s');
      expect(formatConnectionDuration(now.subtract(const Duration(minutes: 4, seconds: 5)), now: now), '04:05');
      expect(formatConnectionDuration(now.subtract(const Duration(hours: 2, minutes: 15)), now: now), '2h 15m');
    });

    test('DestinationGeoResolver.pause stops queued lookups and prevents in-flight completion from re-arming timers', () async {
      final resolver = DestinationGeoResolver(
        maxConcurrent: 1,
        minSpacing: Duration.zero,
      );
      addTearDown(resolver.dispose);

      final completer = Completer<DestinationGeo?>();
      final requestedIps = <String>[];
      var notifyCount = 0;

      resolver.scheduleLookups(
        const ['198.52.1.10', '198.52.2.10'],
        allowRemote: true,
        fetcher: (ip) {
          requestedIps.add(ip);
          return completer.future;
        },
        onResolved: () => notifyCount++,
      );

      expect(requestedIps, ['198.52.1.10']);

      // Pause while first lookup is in flight and second is queued.
      resolver.pause();
      expect(resolver.isPaused, isTrue);

      // Complete first lookup while paused: result is cached, but second lookup is NOT started and no timers arm.
      completer.complete(const DestinationGeo(countryCode: 'DE', city: 'Frankfurt'));
      await Future<void>.delayed(Duration.zero);

      expect(requestedIps, ['198.52.1.10']);
      expect(notifyCount, 0);
      expect(resolver.hasPendingTimers, isFalse);
      expect(resolver.resolveSync(ip: '198.52.1.25', host: '').city, 'Frankfurt');
    });
  });

  group('Parallel arc separation & curve hit-testing', () {
    LiveDestinationHub makeHub({
      required String id,
      required LiveRouteKind kind,
      required Offset pos,
      required String outboundTag,
    }) {
      return LiveDestinationHub(
        id: id,
        routeKind: kind,
        isChained: false,
        countryCode: 'DE',
        city: 'Frankfurt',
        latitude: 50.11,
        longitude: 8.68,
        worldPos: pos,
        outboundTag: outboundTag,
        chainTags: [outboundTag],
        connectionCount: 3,
        uploadBps: 500,
        downloadBps: 2000,
        totalBytes: 10000,
        topHosts: const ['example.de'],
        topApps: const ['Safari'],
      );
    }

    test('separates same-source/same-dest parallel arcs symmetrically and deterministically', () {
      const origin = Offset(1600, 420);
      const exit = Offset(1600, 420);
      const dest = Offset(1080, 320);

      final hubA = makeHub(id: 'proxy:DE:frankfurt:Node-A', kind: LiveRouteKind.proxy, pos: dest, outboundTag: 'Node-A');
      final hubB = makeHub(id: 'proxy:DE:frankfurt:Node-B', kind: LiveRouteKind.proxy, pos: dest, outboundTag: 'Node-B');

      // Order 1: [A, B]
      final g1 = computeLiveArcGeometries(
        hubs: [hubA, hubB],
        originPos: origin,
        exitPos: exit,
        scale: 1.0,
      );
      // Order 2: [B, A] — must produce identical deterministic slots per hub.id!
      final g2 = computeLiveArcGeometries(
        hubs: [hubB, hubA],
        originPos: origin,
        exitPos: exit,
        scale: 1.0,
      );

      final g1A = g1.firstWhere((g) => g.hub.id == hubA.id);
      final g1B = g1.firstWhere((g) => g.hub.id == hubB.id);
      final g2A = g2.firstWhere((g) => g.hub.id == hubA.id);
      final g2B = g2.firstWhere((g) => g.hub.id == hubB.id);

      expect(g1A.bundleSize, 2);
      expect(g1B.bundleSize, 2);
      expect(g1A.clusterSize, 2);
      expect(g1A.controlPoint, g2A.controlPoint);
      expect(g1B.controlPoint, g2B.controlPoint);

      // Control points sit on opposite sides of the chord with wide visual separation.
      expect((g1A.controlPoint - g1B.controlPoint).distance, greaterThan(150.0));
      // Micro-spread destination dots are distinct too.
      expect((g1A.destPos - g1B.destPos).distance, greaterThan(8.0));

      // Independent curve hit-testing at each arc's midpoint selects the exact respective hub.
      final midA = evaluateQuadBezier(g1A.sourcePos, g1A.controlPoint, g1A.destPos, 0.5);
      final midB = evaluateQuadBezier(g1B.sourcePos, g1B.controlPoint, g1B.destPos, 0.5);

      final hitA = hitTestLiveArcs(localPos: midA, geometries: g1, worldToScreen: (p) => p);
      final hitB = hitTestLiveArcs(localPos: midB, geometries: g1, worldToScreen: (p) => p);
      expect(hitA, isNotNull);
      expect(hitA!.isAmbiguous, isFalse);
      expect(hitA.isCurveHit, isTrue);
      expect(hitA.primary.hub.id, hubA.id);

      expect(hitB, isNotNull);
      expect(hitB!.isAmbiguous, isFalse);
      expect(hitB.isCurveHit, isTrue);
      expect(hitB.primary.hub.id, hubB.id);

      // Tapping right on the shared destination cluster returns BOTH overlapping hubs.
      final hitCluster = hitTestLiveArcs(localPos: dest, geometries: g1, worldToScreen: (p) => p);
      expect(hitCluster, isNotNull);
      expect(hitCluster!.isAmbiguous, isTrue);
      expect(hitCluster.matches.map((m) => m.hub.id).toSet(), {hubA.id, hubB.id});
    });

    test('bends pure vertical chords horizontally and shifts live arc away from primary tunnel', () {
      const src = Offset(1500, 300);
      const dst = Offset(1500, 620); // pure vertical chord (dx == 0)

      final hub = makeHub(id: 'proxy:AU::Tokyo-01', kind: LiveRouteKind.proxy, pos: dst, outboundTag: 'Tokyo-01');
      final noOverlap = computeLiveArcGeometries(
        hubs: [hub],
        originPos: src,
        exitPos: src,
        scale: 1.0,
      ).single;
      // Canonical normal for vertical chord points rightward (+1, 0).
      expect(noOverlap.controlPoint.dx, greaterThan(src.dx + 40.0));

      final withPrimary = computeLiveArcGeometries(
        hubs: [hub],
        originPos: src,
        exitPos: src,
        scale: 1.0,
        primaryRouteHops: const [
          MapRouteHop(
            role: MapHopRole.origin,
            stepIndex: 0,
            id: 'origin',
            title: 'Origin',
            placeLabel: 'Origin',
            countryCode: 'JP',
            worldPos: src,
            accentColor: Colors.blue,
          ),
          MapRouteHop(
            role: MapHopRole.exit,
            stepIndex: 1,
            id: 'exit',
            title: 'Exit',
            placeLabel: 'Exit',
            countryCode: 'AU',
            worldPos: dst,
            accentColor: Colors.green,
          ),
        ],
      ).single;
      expect(withPrimary.overlapsPrimaryRoute, isTrue);
      // Bows to opposite (-normal) side when overlapping primary tunnel!
      expect(withPrimary.controlPoint.dx, lessThan(src.dx - 40.0));
    });
  });

  group('Quick IP blocklist validation and rule mutations', () {
    test('normalizes valid IPv4/IPv6/mapped IPs and rejects FakeIP, loopback, unspecified, invalid', () {
      expect(validateBlockableIp('198.52.10.5'), (cidr: '198.52.10.5/32', rejection: null));
      expect(validateBlockableIp(' 192.168.1.50 '), (cidr: '192.168.1.50/32', rejection: null));
      expect(
        validateBlockableIp('[2606:4700:4700::1111%en0]'),
        (cidr: '2606:4700:4700::1111/128', rejection: null),
      );
      expect(
        validateBlockableIp('::ffff:198.52.10.5'),
        (cidr: '198.52.10.5/32', rejection: null),
      );

      // Synthetic FakeIPs must never be blocked by IP.
      expect(validateBlockableIp('198.18.0.12').rejection, QuickBlockIpStatus.fakeIp);
      expect(validateBlockableIp('198.19.255.1').rejection, QuickBlockIpStatus.fakeIp);
      expect(validateBlockableIp('fc00::12').rejection, QuickBlockIpStatus.fakeIp);
      expect(validateBlockableIp('1.1.1.1', isFake: true).rejection, QuickBlockIpStatus.fakeIp);
      expect(validateBlockableIp('1.1.1.1', dnsMode: 'fake-ip').rejection, QuickBlockIpStatus.fakeIp);

      // Loopback and unspecified addresses are rejected.
      expect(validateBlockableIp('127.0.0.1').rejection, QuickBlockIpStatus.loopbackIp);
      expect(validateBlockableIp('::1').rejection, QuickBlockIpStatus.loopbackIp);
      expect(validateBlockableIp('::ffff:127.0.0.1').rejection, QuickBlockIpStatus.loopbackIp);
      expect(validateBlockableIp('0.0.0.0').rejection, QuickBlockIpStatus.loopbackIp);
      expect(validateBlockableIp('::').rejection, QuickBlockIpStatus.loopbackIp);

      // Empty and unparseable values are rejected.
      expect(validateBlockableIp('').rejection, QuickBlockIpStatus.invalidIp);
      expect(validateBlockableIp('example.com').rejection, QuickBlockIpStatus.invalidIp);
    });

    test('normalizeSingleIpCidrEntry matches host CIDRs and ignores wider subnets', () {
      expect(normalizeSingleIpCidrEntry('198.52.10.5'), '198.52.10.5/32');
      expect(normalizeSingleIpCidrEntry('198.52.10.5/32'), '198.52.10.5/32');
      expect(normalizeSingleIpCidrEntry('2606:4700::1'), '2606:4700::1/128');
      expect(normalizeSingleIpCidrEntry('2606:4700::1/128'), '2606:4700::1/128');
      expect(normalizeSingleIpCidrEntry('198.52.10.0/24'), isNull);
      expect(normalizeSingleIpCidrEntry('2606:4700::/48'), isNull);
      expect(normalizeSingleIpCidrEntry('not-an-ip'), isNull);
    });

    test('creates, deduplicates, re-enables, and cleans up the IP Blocklist rule without mutating originals', () {
      final created = buildQuickIpBlocklistRule('198.52.10.5/32');
      expect(created.name, kQuickIpBlocklistRuleName);
      expect(created.outbound, Outbound.block);
      expect(created.enabled, isTrue);
      expect(created.ipCidrs, ['198.52.10.5/32']);

      // Deduplicates bare IP vs /32 and does not mutate existing instance.
      final existingBare = Rule(
        name: kQuickIpBlocklistRuleName,
        enabled: true,
        outbound: Outbound.block,
        network: Network.all,
        ipCidrs: ['198.52.10.5'],
      );
      final dup = addCidrToQuickBlocklistRule(existingBare, '198.52.10.5/32');
      expect(dup.added, isFalse);
      expect(dup.updatedRule.ipCidrs, ['198.52.10.5']);

      // Re-enables a disabled IP Blocklist rule even if the CIDR was already listed.
      final disabled = Rule(
        name: kQuickIpBlocklistRuleName,
        enabled: false,
        outbound: Outbound.block,
        network: Network.all,
        ipCidrs: ['198.52.10.5/32'],
      );
      final reenabled = addCidrToQuickBlocklistRule(disabled, '198.52.10.5/32');
      expect(reenabled.added, isTrue);
      expect(reenabled.updatedRule.enabled, isTrue);
      expect(disabled.enabled, isFalse);

      // Removing last IP from a pure IP Blocklist rule requests deletion.
      final deleted = removeCidrFromQuickBlocklistRule(created, '198.52.10.5/32');
      expect(deleted.removed, isTrue);
      expect(deleted.shouldDelete, isTrue);
      expect(deleted.updatedRule, isNull);
      expect(created.ipCidrs, ['198.52.10.5/32']);

      // Removing an IP when other conditions exist preserves the rule.
      final mixed = Rule(
        name: kQuickIpBlocklistRuleName,
        enabled: true,
        outbound: Outbound.block,
        network: Network.all,
        ipCidrs: ['198.52.10.5/32'],
        domains: ['ads.example.com'],
      );
      final kept = removeCidrFromQuickBlocklistRule(mixed, '198.52.10.5/32');
      expect(kept.removed, isTrue);
      expect(kept.shouldDelete, isFalse);
      expect(kept.updatedRule?.ipCidrs, isEmpty);
      expect(kept.updatedRule?.domains, ['ads.example.com']);
    });

    test('extractQuickBlocklistState separates quick-blocklist from custom block rules and skips disabled/direct', () {
      final state = extractQuickBlocklistState([
        Rule(
          name: kQuickIpBlocklistRuleName,
          enabled: true,
          outbound: Outbound.block,
          ipCidrs: ['198.52.10.5/32', '198.52.10.0/24'],
        ),
        Rule(
          name: 'Custom Block',
          enabled: true,
          outbound: Outbound.block,
          ipCidrs: ['203.0.113.9'],
        ),
        Rule(
          name: 'Disabled Block',
          enabled: false,
          outbound: Outbound.block,
          ipCidrs: ['203.0.113.88/32'],
        ),
        Rule(
          name: 'Direct Rule',
          enabled: true,
          outbound: Outbound.direct,
          ipCidrs: ['203.0.113.77/32'],
        ),
      ]);

      expect(state.isQuickBlocked('198.52.10.5/32'), isTrue);
      expect(state.isBlockedByOtherRule('203.0.113.9/32'), isTrue);
      expect(state.isBlocked('203.0.113.88/32'), isFalse);
      expect(state.isBlocked('203.0.113.77/32'), isFalse);
    });

    test('validates, mutates, and projects quick Domain Blocklist independently of IP Blocklist', () {
      expect(validateBlockableDomain('API.GitHub.COM.').domain, 'api.github.com');
      expect(validateBlockableDomain('198.52.10.5').rejection, QuickBlockDomainStatus.invalidDomain);
      expect(validateBlockableDomain('localhost').rejection, QuickBlockDomainStatus.invalidDomain);
      expect(validateBlockableDomain('').rejection, QuickBlockDomainStatus.invalidDomain);

      final created = buildQuickDomainBlocklistRule('ads.example.com');
      expect(created.name, kQuickDomainBlocklistRuleName);
      expect(created.outbound, Outbound.block);
      expect(created.domains, ['ads.example.com']);
      expect(created.ipCidrs, isEmpty);
      expect(ruleMixesIpAndDomainConditions(created), isFalse);

      final dup = addDomainToQuickBlocklistRule(created, 'ads.example.com');
      expect(dup.added, isFalse);

      final second = addDomainToQuickBlocklistRule(created, 'track.example.com');
      expect(second.added, isTrue);
      expect(second.updatedRule.domains, ['ads.example.com', 'track.example.com']);

      final removedOne = removeDomainFromQuickBlocklistRule(second.updatedRule, 'ads.example.com');
      expect(removedOne.removed, isTrue);
      expect(removedOne.shouldDelete, isFalse);
      expect(removedOne.updatedRule?.domains, ['track.example.com']);

      final removedLast = removeDomainFromQuickBlocklistRule(removedOne.updatedRule!, 'track.example.com');
      expect(removedLast.removed, isTrue);
      expect(removedLast.shouldDelete, isTrue);

      final mixed = Rule(
        name: 'Bad Mixed Rule',
        enabled: true,
        outbound: Outbound.block,
        ipCidrs: ['1.2.3.4/32'],
        domains: ['ads.example.com'],
      );
      expect(ruleMixesIpAndDomainConditions(mixed), isTrue);

      final state = extractQuickBlocklistState([
        created,
        Rule(
          name: 'Other Domain Block',
          enabled: true,
          outbound: Outbound.block,
          domains: ['tracker.org'],
        ),
      ]);
      expect(state.isQuickDomainBlocked('ads.example.com'), isTrue);
      expect(state.isDomainBlockedByOtherRule('tracker.org'), isTrue);
      expect(state.isDomainBlocked('safe.org'), isFalse);
    });
  });
}
