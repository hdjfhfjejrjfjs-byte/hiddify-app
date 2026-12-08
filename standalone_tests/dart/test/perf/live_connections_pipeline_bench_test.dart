import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';

import 'bench_utils.dart';

const _sampleHosts = <String>[
  'api.github.com',
  'cdn.cloudflare.net',
  'news.yahoo.co.jp',
  'media.example.de',
  'edge.service.co.uk',
  'stream.video.fr',
  'auth.bank.com.sg',
  'telemetry.corp.au',
  'search.portal.kr',
  'docs.cloud.nl',
];

const _sampleProcesses = <String>[
  '/Applications/Safari.app/Contents/MacOS/Safari',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Visual Studio Code.app/Contents/MacOS/Electron',
  '/usr/bin/curl',
  '/Applications/Telegram.app/Contents/MacOS/Telegram',
];

const _sampleChains = <List<String>>[
  ['🇯🇵 Tokyo 01 § 0', 'select'],
  ['🇸🇬 SG 02 § 1', 'select'],
  ['🇺🇸 LA 03 § 2', 'select'],
  ['direct §hide§'],
  ['block §hide§'],
];

const _sampleCountries = <({String cc, String city, double lat, double lon})>[
  (cc: 'US', city: 'Ashburn', lat: 39.04, lon: -77.49),
  (cc: 'JP', city: 'Tokyo', lat: 35.68, lon: 139.69),
  (cc: 'DE', city: 'Frankfurt', lat: 50.11, lon: 8.68),
  (cc: 'SG', city: 'Singapore', lat: 1.35, lon: 103.82),
  (cc: 'GB', city: 'London', lat: 51.51, lon: -0.13),
  (cc: 'FR', city: 'Paris', lat: 48.86, lon: 2.35),
  (cc: 'NL', city: 'Amsterdam', lat: 52.37, lon: 4.90),
  (cc: 'AU', city: 'Sydney', lat: -33.87, lon: 151.21),
  (cc: 'KR', city: 'Seoul', lat: 37.57, lon: 126.98),
  (cc: 'CA', city: 'Toronto', lat: 43.65, lon: -79.38),
];

String _buildClashConnectionsPayloadJson(int count, {int tick = 1}) {
  final list = List<Map<String, dynamic>>.generate(count, (i) {
    final octet2 = 40 + (i ~/ 250) % 180;
    final octet3 = (i % 250) + 1;
    final octet4 = (i % 200) + 10;
    final chains = _sampleChains[i % _sampleChains.length];
    final host = _sampleHosts[i % _sampleHosts.length];
    final proc = _sampleProcesses[i % _sampleProcesses.length];
    return <String, dynamic>{
      'id': 'conn-$i',
      'metadata': <String, dynamic>{
        'network': i.isEven ? 'tcp' : 'udp',
        'type': 'tun/tun-in',
        'sourceIP': '172.19.0.1',
        'sourcePort': '${40000 + (i % 20000)}',
        'destinationIP': '198.$octet2.$octet3.$octet4',
        'destinationPort': i % 3 == 0 ? '443' : '80',
        'host': 's$i.$host',
        'dnsMode': 'normal',
        'processPath': proc,
        'processID': 1000 + (i % 5000),
        'uid': 501,
      },
      'upload': (i + 1) * 1024 * tick,
      'download': (i + 1) * 8192 * tick,
      'startTimeUnixMs': 1733451591000 + i * 50,
      'chains': chains,
      'rule': 'domain_suffix',
      'rulePayload': host,
    };
  });
  return jsonEncode(<String, dynamic>{
    'downloadTotal': count * 65536 * tick,
    'uploadTotal': count * 8192 * tick,
    'connections': list,
  });
}

DestinationGeoResolver _buildWarmGeoResolver(int count) {
  final resolver = DestinationGeoResolver(
    maxEntries: 1024,
    clockFn: () => DateTime.utc(2026, 12, 8, 12),
  );
  for (var i = 0; i < count; i++) {
    final octet2 = 40 + (i ~/ 250) % 180;
    final octet3 = (i % 250) + 1;
    final ip = '198.$octet2.$octet3.10';
    final key = ipGeoCacheKey(ip);
    if (key != null) {
      final geo = _sampleCountries[i % _sampleCountries.length];
      resolver.putCache(
        key,
        DestinationGeo(
          countryCode: geo.cc,
          city: geo.city,
          latitude: geo.lat,
          longitude: geo.lon,
          org: 'AS13335 ExampleNet',
        ),
      );
    }
  }
  return resolver;
}

List<LiveDestinationHub> _buildSyntheticHubs(int count) {
  return List<LiveDestinationHub>.generate(count, (i) {
    final geo = _sampleCountries[i % _sampleCountries.length];
    final world = latLonToWorldPoint(geo.lat, geo.lon);
    final kind = i % 5 == 0
        ? LiveRouteKind.direct
        : (i % 11 == 0 ? LiveRouteKind.block : LiveRouteKind.proxy);
    final outbound = kind == LiveRouteKind.proxy ? '🇯🇵 Tokyo 0${(i % 4) + 1}' : kind.name;
    return LiveDestinationHub(
      id: '${kind.name}:${geo.cc}:${geo.city.toLowerCase()}:$outbound:$i',
      routeKind: kind,
      isChained: i % 3 == 0,
      countryCode: geo.cc,
      city: geo.city,
      latitude: geo.lat,
      longitude: geo.lon,
      worldPos: world,
      outboundTag: outbound,
      chainTags: kind == LiveRouteKind.proxy ? [outbound, 'select'] : [kind.name],
      connectionCount: 3 + (i % 15),
      uploadBps: 4096 * (i + 1),
      downloadBps: 32768 * (i + 1),
      totalBytes: 1048576 * (i + 1),
      topHosts: ['api$i.example.com'],
      topApps: const ['Safari'],
    );
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await WorldVectorMapData.load();
  });

  group('Module A — Live connections data pipeline benchmarks', () {
    test('jsonDecode + RawClashConnectionsResponse.fromJson across 50/200/500/2000 connections', () {
      printBenchHeader('Module A1: Clash JSON Decode + Model Parse');
      for (final count in const [50, 200, 500, 2000]) {
        final rawJson = _buildClashConnectionsPayloadJson(count);
        final res = measureSync(
          'clash_json_parse(n=$count, ${(rawJson.length / 1024).toStringAsFixed(0)}KB)',
          (_) {
            final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
            final parsed = RawClashConnectionsResponse.fromJson(decoded);
            expect(parsed.connections.length, count);
          },
          warmup: 3,
          iterations: count >= 2000 ? 12 : 25,
        );
        printBenchResult(res);
      }
    });

    test('aggregateLiveConnections (cold vs warm GeoIP) across 50/200/500/2000 connections', () {
      printBenchHeader('Module A2: aggregateLiveConnections');
      final mapData = WorldVectorMapData.cached;
      final t0 = DateTime.utc(2026, 12, 8, 12);

      for (final count in const [50, 200, 500, 2000]) {
        final raw1 = RawClashConnectionsResponse.fromJson(
          jsonDecode(_buildClashConnectionsPayloadJson(count)) as Map<String, dynamic>,
        );
        final raw2 = RawClashConnectionsResponse.fromJson(
          jsonDecode(_buildClashConnectionsPayloadJson(count, tick: 2)) as Map<String, dynamic>,
        );

        final warmResolver = _buildWarmGeoResolver(count);
        addTearDown(warmResolver.dispose);
        final prevTraffic = <String, TrafficSample>{};
        final lastSpeeds = <String, ({int upBps, int downBps})>{};

        // Prime previous traffic sample for realistic delta-speed calculation.
        aggregateLiveConnections(
          response: raw1,
          prevTraffic: prevTraffic,
          lastSpeeds: lastSpeeds,
          geoResolver: warmResolver,
          mapData: mapData,
          activeExitTag: '🇯🇵 Tokyo 01',
          globalChainActive: false,
          clashApiPort: 16756,
          mixedPort: 12334,
          now: t0,
        );

        final resWarm = measureSync(
          'aggregate_warm_geo(n=$count)',
          (iter) {
            final out = aggregateLiveConnections(
              response: raw2,
              prevTraffic: Map<String, TrafficSample>.of(prevTraffic),
              lastSpeeds: Map<String, ({int upBps, int downBps})>.of(lastSpeeds),
              geoResolver: warmResolver,
              mapData: mapData,
              activeExitTag: '🇯🇵 Tokyo 01',
              globalChainActive: false,
              clashApiPort: 16756,
              mixedPort: 12334,
              now: t0.add(Duration(seconds: 2 + iter)),
            );
            expect(out.snapshot.totalActiveCount, count);
          },
          warmup: 3,
          iterations: count >= 2000 ? 12 : 25,
        );
        printBenchResult(resWarm);
      }
    });

    test('computeLiveArcGeometries + hitTestLiveArcs hover sweep across 16/48/120 hubs', () {
      printBenchHeader('Module A3: Arc Geometry & Hover Hit-Test');
      final origin = latLonToWorldPoint(31.23, 121.47);
      final exit = latLonToWorldPoint(35.68, 139.69);
      final primaryHops = <MapRouteHop>[
        MapRouteHop(
          role: MapHopRole.origin,
          stepIndex: 0,
          id: 'origin',
          title: 'Origin',
          placeLabel: 'Shanghai',
          countryCode: 'CN',
          worldPos: origin,
          accentColor: Colors.blue,
        ),
        MapRouteHop(
          role: MapHopRole.exit,
          stepIndex: 1,
          id: 'exit',
          title: 'Tokyo 01',
          placeLabel: 'Tokyo',
          countryCode: 'JP',
          worldPos: exit,
          accentColor: Colors.green,
        ),
      ];

      for (final count in const [16, 48, 120]) {
        final hubs = _buildSyntheticHubs(count);
        late List<LiveArcGeometry> geometries;
        final geomRes = measureSync(
          'computeLiveArcGeometries(hubs=$count)',
          (_) {
            geometries = computeLiveArcGeometries(
              hubs: hubs,
              originPos: origin,
              exitPos: exit,
              scale: 1.8,
              primaryRouteHops: primaryHops,
            );
            expect(geometries.length, count);
          },
          iterations: 40,
        );
        printBenchResult(geomRes);

        Offset worldToScreen(Offset w) => Offset(w.dx * 0.65, w.dy * 0.65);
        final hitRes = measureSync(
          'hitTestLiveArcs_hover(hubs=$count)',
          (iter) {
            final probe = Offset(120.0 + (iter % 25) * 32.0, 90.0 + (iter % 15) * 26.0);
            hitTestLiveArcs(
              localPos: probe,
              geometries: geometries,
              worldToScreen: worldToScreen,
            );
          },
          warmup: 10,
          iterations: 100,
        );
        printBenchResult(hitRes);
      }
    });

    test('LiveConnectionsSheet search/filter haystack scan across 80 and 500 entries', () {
      printBenchHeader('Module A4: Connections Sheet Search Filtering');
      final mapData = WorldVectorMapData.cached;
      final t0 = DateTime.utc(2026, 12, 8, 12);

      for (final maxEntries in const [80, 500]) {
        final raw = RawClashConnectionsResponse.fromJson(
          jsonDecode(_buildClashConnectionsPayloadJson(maxEntries)) as Map<String, dynamic>,
        );
        final resolver = _buildWarmGeoResolver(maxEntries);
        addTearDown(resolver.dispose);
        final snap = aggregateLiveConnections(
          response: raw,
          prevTraffic: <String, TrafficSample>{},
          geoResolver: resolver,
          mapData: mapData,
          activeExitTag: '🇯🇵 Tokyo 01',
          globalChainActive: false,
          clashApiPort: 16756,
          mixedPort: 12334,
          now: t0,
          maxEntries: maxEntries,
        ).snapshot;

        const query = 'safari';
        final filterRes = measureSync(
          'sheet_search_filter(entries=${snap.connections.length})',
          (_) {
            final filtered = snap.connections.where((c) {
              final haystack = <String>[
                c.host,
                c.destinationIp,
                '${c.destinationPort}',
                c.processName,
                c.processPath,
                if (c.processId != null) '${c.processId}',
                if (c.uid != null) 'uid ${c.uid}',
                c.rule,
                c.outboundTag,
                c.org,
                c.sourceIp,
              ].join(' ').toLowerCase();
              return haystack.contains(query);
            }).toList(growable: false);
            expect(filtered, isNotEmpty);
          },
          warmup: 10,
          iterations: 60,
        );
        printBenchResult(filterRes);
      }
    });
  });
}
