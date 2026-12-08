import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bench_utils.dart';

void _recordPaint(CustomPainter painter, Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, size);
  final picture = recorder.endRecording();
  picture.dispose();
}

List<MapRouteHop> _buildRouteHops(int hopCount) {
  final coords = <(String cc, String title, Offset pos, Color color)>[
    ('CN', 'Origin', latLonToWorldPoint(31.23, 121.47), Colors.blue),
    ('JP', 'Relay 1', latLonToWorldPoint(35.68, 139.69), Colors.orange),
    ('SG', 'Relay 2', latLonToWorldPoint(1.35, 103.82), Colors.purple),
    ('DE', 'Exit', latLonToWorldPoint(50.11, 8.68), Colors.green),
  ];
  final chosen = hopCount <= 2 ? [coords.first, coords.last] : coords.take(hopCount).toList();
  return List<MapRouteHop>.generate(chosen.length, (i) {
    final c = chosen[i];
    return MapRouteHop(
      role: i == 0
          ? MapHopRole.origin
          : (i == chosen.length - 1 ? MapHopRole.exit : MapHopRole.relay),
      stepIndex: i,
      id: 'hop-$i',
      title: c.$2,
      placeLabel: c.$2,
      countryCode: c.$1,
      worldPos: c.$3,
      accentColor: c.$4,
    );
  });
}

List<LiveArcGeometry> _buildArcGeometries(int hubCount) {
  final points = <({String cc, String city, double lat, double lon})>[
    (cc: 'US', city: 'Ashburn', lat: 39.04, lon: -77.49),
    (cc: 'JP', city: 'Tokyo', lat: 35.68, lon: 139.69),
    (cc: 'DE', city: 'Frankfurt', lat: 50.11, lon: 8.68),
    (cc: 'SG', city: 'Singapore', lat: 1.35, lon: 103.82),
    (cc: 'GB', city: 'London', lat: 51.51, lon: -0.13),
    (cc: 'FR', city: 'Paris', lat: 48.86, lon: 2.35),
    (cc: 'AU', city: 'Sydney', lat: -33.87, lon: 151.21),
    (cc: 'NL', city: 'Amsterdam', lat: 52.37, lon: 4.90),
  ];
  final origin = latLonToWorldPoint(31.23, 121.47);
  final exit = latLonToWorldPoint(35.68, 139.69);
  final hubs = List<LiveDestinationHub>.generate(hubCount, (i) {
    final p = points[i % points.length];
    final kind = i % 4 == 0 ? LiveRouteKind.direct : LiveRouteKind.proxy;
    return LiveDestinationHub(
      id: '${kind.name}:${p.cc}:${p.city}:$i',
      routeKind: kind,
      isChained: i.isEven,
      countryCode: p.cc,
      city: p.city,
      latitude: p.lat,
      longitude: p.lon,
      worldPos: latLonToWorldPoint(p.lat, p.lon),
      outboundTag: 'Tokyo 0${(i % 3) + 1}',
      chainTags: const ['Tokyo 01', 'select'],
      connectionCount: 4 + (i % 10),
      uploadBps: 8192 * (i + 1),
      downloadBps: 65536 * (i + 1),
      totalBytes: 524288 * (i + 1),
      topHosts: const ['api.example.com'],
      topApps: const ['Safari'],
    );
  });
  return computeLiveArcGeometries(
    hubs: hubs,
    originPos: origin,
    exitPos: exit,
    scale: 1.5,
  );
}

class _ConnectedStubNotifier extends ConnectionNotifier {
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Connected());
}

class _StubMainOutbounds extends MainOutboundsNotifier {
  @override
  Stream<OutboundGroupList> build() => Stream.value(
        OutboundGroupList(
          items: [
            OutboundGroup(
              tag: 'select',
              type: 'selector',
              selected: '🇯🇵 Tokyo 01 § 0',
              selectable: true,
              items: [
                OutboundInfo(
                  tag: '🇯🇵 Tokyo 01 § 0',
                  tagDisplay: '🇯🇵 Tokyo 01',
                  type: 'vless',
                  urlTestDelay: 42,
                  ipinfo: IpInfo(
                    ip: '203.0.113.10',
                    countryCode: 'JP',
                    city: 'Tokyo',
                    latitude: 35.68,
                    longitude: 139.69,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
}

class _StubOverviewNotifier extends ProxiesOverviewNotifier {
  @override
  Stream<OutboundGroup?> build() => Stream.value(null);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await WorldVectorMapData.load();
  });

  group('Module B — World map CustomPainter & Widget frame benchmarks', () {
    test('VectorWorldLandmassPainter, VectorWorldRoutePainter, LiveTrafficArcsPainter, VectorMapLabelsPainter', () {
      printBenchHeader('Module B1: Offscreen Map CustomPainter CPU Cost');
      final mapData = WorldVectorMapData.cached!;
      final darkScheme = AppTheme(AppThemeMode.system, 'en').darkTheme(null).colorScheme;
      final palette = MapThemePalette.fromColorScheme(darkScheme, trueBlack: false);
      const worldSize = Size(kMapWorldW, kMapWorldH);
      const viewportSize = Size(1280, 800);

      // 1. Landmass layer (238 countries + graticule + subscription/destination highlights)
      final subCodes = <String>{
        'US', 'JP', 'DE', 'SG', 'GB', 'FR', 'NL', 'AU', 'KR', 'CA',
        'TW', 'HK', 'CH', 'SE', 'FI', 'IE', 'IT', 'ES', 'BR', 'IN',
      };
      final destColors = <String, Color>{
        'US': Colors.green,
        'DE': Colors.green,
        'GB': Colors.blue,
        'FR': Colors.green,
        'AU': Colors.green,
        'NL': Colors.blue,
      };
      final hops4 = _buildRouteHops(4);
      final landmassRes = measureSync(
        'VectorWorldLandmassPainter.paint(238 countries)',
        (iter) {
          final painter = VectorWorldLandmassPainter(
            mapData: mapData,
            scale: 1.2 + (iter % 5) * 0.3,
            isDark: true,
            trueBlack: false,
            isConnected: true,
            activeCountryCode: 'DE',
            subscriptionCodes: subCodes,
            routeHops: hops4,
            routeAlpha: 1.0,
            primaryColor: darkScheme.primary,
            successColor: Colors.green,
            destinationCountryColors: destColors,
            palette: palette,
          );
          _recordPaint(painter, worldSize);
        },
        warmup: 3,
        iterations: 20,
      );
      printBenchResult(landmassRes);

      // 2. Primary route painter (runs at 60fps when connected — uses path.computeMetrics()!)
      for (final hopCount in const [2, 4]) {
        final hops = _buildRouteHops(hopCount);
        final routeRes = measureSync(
          'VectorWorldRoutePainter.paint(60fps, hops=$hopCount)',
          (iter) {
            final painter = VectorWorldRoutePainter(
              scale: 1.4,
              routeHops: hops,
              routePhase: (iter % 60) / 60.0,
              routeAlpha: 1.0,
            );
            _recordPaint(painter, worldSize);
          },
          iterations: 60,
        );
        printBenchResult(routeRes);
      }

      // 3. Live traffic arcs painter (runs at 60fps when animated)
      for (final hubCount in const [16, 48]) {
        final geoms = _buildArcGeometries(hubCount);
        final arcsRes = measureSync(
          'LiveTrafficArcsPainter.paint(60fps, hubs=$hubCount)',
          (iter) {
            final painter = LiveTrafficArcsPainter(
              geometries: geoms,
              scale: 1.4,
              phase: (iter % 60) / 60.0,
              animateFlow: true,
              isDark: true,
              trueBlack: false,
              successColor: Colors.green,
              infoColor: Colors.blue,
              dangerColor: Colors.red,
            );
            _recordPaint(painter, worldSize);
          },
          iterations: 60,
        );
        printBenchResult(arcsRes);
      }

      // 4. Geographic labels painter (runs every pan/zoom frame — TextPainter.layout!)
      for (final zoom in const [1.4, 2.8, 5.2]) {
        final scale = (viewportSize.width / kMapWorldW) * zoom;
        final labelsRes = measureSync(
          'VectorMapLabelsPainter.paint(zoom=${zoom.toStringAsFixed(1)})',
          (iter) {
            final painter = VectorMapLabelsPainter(
              mapData: mapData,
              langCode: 'zh',
              zoom: zoom,
              scale: scale,
              tx: -200.0 + (iter % 20) * 8.0,
              ty: -120.0 + (iter % 10) * 4.0,
              isDark: true,
              activeCountryCode: 'JP',
              highlightedCountryCodes: const {'CN', 'JP', 'DE'},
              avoidPinCenters: const [Offset(640, 400)],
              palette: palette,
            );
            _recordPaint(painter, viewportSize);
          },
          warmup: 3,
          iterations: 25,
        );
        printBenchResult(labelsRes);
      }
    });

    testWidgets('HomeGeoIpMap full widget tree single-frame animation pump with live arcs', (tester) async {
      printBenchHeader('Module B2: HomeGeoIpMap Widget Tree 60fps Frame Pump');
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': true,
        'live_map_refresh_interval_seconds': 5,
        'reduce_animations': false,
      });
      final prefs = await SharedPreferences.getInstance();

      final rawConns = List<RawClashConnection>.generate(40, (i) {
        final ccHosts = ['api.example.de', 'news.yahoo.co.jp', 'cdn.example.fr', 'edge.example.co.uk'];
        return RawClashConnection(
          id: 'bench-conn-$i',
          network: 'tcp',
          inboundType: 'tun/tun-in',
          sourceIp: '172.19.0.1',
          sourcePort: 50000 + i,
          destinationIp: '198.52.${(i % 20) + 1}.${(i % 200) + 1}',
          destinationPort: 443,
          host: ccHosts[i % ccHosts.length],
          dnsMode: 'normal',
          processPath: '/Applications/Safari.app/Contents/MacOS/Safari',
          processId: 4821,
          chains: i % 4 == 0 ? const ['direct §hide§'] : const ['🇯🇵 Tokyo 01 § 0', 'select'],
          rule: 'domain_suffix',
          rulePayload: 'example',
          uploadBytes: 4096 * (i + 1),
          downloadBytes: 32768 * (i + 1),
          startedAt: DateTime.utc(2026, 12, 8, 12),
        );
      });

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(
              RawClashConnectionsResponse(
                downloadTotal: 1000000,
                uploadTotal: 250000,
                connections: rawConns,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sharedPreferencesProvider.future);
      await container.read(translationsProvider.future);
      final appTheme = AppTheme(AppThemeMode.system, 'en');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: appTheme.lightTheme(null),
            darkTheme: appTheme.darkTheme(null),
            themeMode: ThemeMode.dark,
            home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
          ),
        ),
      );

      // Settle initial camera fly-in & first poll.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 950));

      final frameRes = await measureAsync(
        'HomeGeoIpMap_frame_pump(16ms tick, animated)',
        (_) => tester.pump(const Duration(milliseconds: 16)),
        warmup: 5,
        iterations: 30,
      );
      printBenchResult(frameRes);

      // Unmount cleanly so periodic timers do not linger after widget test completion.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
