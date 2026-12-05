import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubConnectionNotifier extends ConnectionNotifier {
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Connected());
}

class _ControllableMainOutbounds extends MainOutboundsNotifier {
  _ControllableMainOutbounds(this.controller);
  final StreamController<OutboundGroupList> controller;

  @override
  Stream<OutboundGroupList> build() => controller.stream;
}

class _StubProxiesOverviewNotifier extends ProxiesOverviewNotifier {
  _StubProxiesOverviewNotifier([this.group]);
  final OutboundGroup? group;
  final List<String> selectedTags = [];

  @override
  Stream<OutboundGroup?> build() => Stream.value(group);

  @override
  Future<void> connectAndSelectProxy(String outboundTag) async {
    selectedTags.add(outboundTag);
  }
}

OutboundGroupList _singleActiveNode({
  required String tag,
  required String tagDisplay,
  String ip = '',
  String countryCode = '',
  String city = '',
  String org = '',
  double lat = 0,
  double lon = 0,
  int delay = 65,
}) {
  final node = OutboundInfo(
    tag: tag,
    tagDisplay: tagDisplay,
    type: 'vless',
    urlTestDelay: delay,
    ipinfo: IpInfo(
      ip: ip,
      countryCode: countryCode,
      city: city,
      org: org,
      latitude: lat,
      longitude: lon,
    ),
  );
  return OutboundGroupList(
    items: [
      OutboundGroup(
        tag: 'select',
        type: 'selector',
        selected: tag,
        selectable: true,
        items: [node],
      ),
    ],
  );
}

void main() {
  test('WorldVectorMapData loads high-resolution 1:50m countries and trilingual cities', () async {
    final data = await WorldVectorMapData.load();
    expect(data.countries.length, greaterThanOrEqualTo(230));
    expect(data.cities.length, greaterThanOrEqualTo(1000));
    expect(data.countryPaths.containsKey('JP'), isTrue);
    expect(data.countryPaths.containsKey('HK'), isTrue);
    expect(data.countryPaths.containsKey('SG'), isTrue);
    expect(data.countryPaths.containsKey('US'), isTrue);
  });

  testWidgets('HomeGeoIpMap automatically updates place HUD and pans map camera when switching nodes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await WorldVectorMapData.load();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final streamCtrl = StreamController<OutboundGroupList>.broadcast();
    addTearDown(streamCtrl.close);

    final stubOverview = _StubProxiesOverviewNotifier(
      OutboundGroup(
        tag: 'select',
        selected: '🇯🇵 Tokyo 01 § 0',
        items: [
          OutboundInfo(tag: '🇯🇵 Tokyo 01 § 0', tagDisplay: '🇯🇵 Tokyo 01', urlTestDelay: 48),
          OutboundInfo(tag: '🇸🇬 Singapore 01 § 3', tagDisplay: '🇸🇬 Singapore 01', urlTestDelay: 56),
        ],
      ),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_StubConnectionNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(() => _ControllableMainOutbounds(streamCtrl)),
        proxiesOverviewNotifierProvider.overrideWith(() => stubOverview),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    final t = await container.read(translationsProvider.future);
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

    // 1. Emit initial connected node in Japan (Tokyo)
    streamCtrl.add(
      _singleActiveNode(
        tag: '🇯🇵 Tokyo 01 § 0',
        tagDisplay: '🇯🇵 Tokyo 01',
        ip: '203.0.113.10',
        countryCode: 'JP',
        city: 'Tokyo',
        org: 'NTT',
        lat: 35.68,
        lon: 139.69,
        delay: 48,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));

    expect(find.text('🇯🇵 Tokyo 01'), findsOneWidget);
    expect(find.textContaining('Tokyo · Japan'), findsOneWidget);
    expect(find.textContaining('203.0.113.10'), findsOneWidget);
    expect(find.text('48 ms'), findsOneWidget);

    final transformFinder = find.byKey(const ValueKey('home_geo_map_camera_transform'));
    final jpTx = tester.widget<Transform>(transformFinder).transform.getTranslation().x;

    // 2. Test interactive zoom-in, drag pan, and recenter button!
    await tester.tap(find.byKey(const ValueKey('map_zoom_in_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final zoomedScale = tester.widget<Transform>(transformFinder).transform.storage[0];

    await tester.dragFrom(const Offset(180, 180), const Offset(160, 90));
    await tester.pump();
    final draggedTx = tester.widget<Transform>(transformFinder).transform.getTranslation().x;
    expect((draggedTx - jpTx).abs(), greaterThan(50.0));

    await tester.tap(find.byKey(const ValueKey('map_recenter_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    final recenteredTx = tester.widget<Transform>(transformFinder).transform.getTranslation().x;
    expect(recenteredTx, closeTo(jpTx, 0.5));
    expect(zoomedScale, greaterThan(1.0));

    // 3. Switch node to United States (Los Angeles) -> HUD & camera pan automatically update!
    streamCtrl.add(
      _singleActiveNode(
        tag: '🇺🇸 US West 02 § 1',
        tagDisplay: '🇺🇸 US West 02',
        ip: '198.51.100.22',
        countryCode: 'US',
        city: 'Los Angeles',
        org: 'Cloudflare',
        lat: 34.05,
        lon: -118.24,
        delay: 136,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));

    expect(find.text('🇺🇸 US West 02'), findsOneWidget);
    expect(find.text('🇯🇵 Tokyo 01'), findsNothing);
    expect(find.textContaining('Los Angeles · United States'), findsOneWidget);
    expect(find.textContaining('198.51.100.22'), findsOneWidget);
    expect(find.text('136 ms'), findsOneWidget);

    final usTx = tester.widget<Transform>(transformFinder).transform.getTranslation().x;
    expect((usTx - jpTx).abs(), greaterThan(300.0));

    // 4. Switch to a Chinese-named node without emoji flag while IP probe is still in flight
    streamCtrl.add(
      _singleActiveNode(
        tag: '香港 IEPL 03 § 2',
        tagDisplay: '香港 IEPL 03',
        delay: 32,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));

    expect(find.text('香港 IEPL 03'), findsOneWidget);
    expect(find.textContaining('Hong Kong'), findsOneWidget);
    expect(find.textContaining(t.pages.proxies.checkingIp), findsOneWidget);

    // Singapore pin (another country in the subscription!) is rendered on map and clickable!
    final sgPin = find.byKey(const ValueKey('map_country_pin_SG'));
    expect(sgPin, findsOneWidget);
    await tester.tap(sgPin);
    await tester.pump();
    expect(stubOverview.selectedTags, contains('🇸🇬 Singapore 01 § 3'));
  });

  testWidgets('collapsing, expanding, or dragging sidebar never drifts map target from sonar beacon', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await WorldVectorMapData.load();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final streamCtrl = StreamController<OutboundGroupList>.broadcast();
    addTearDown(streamCtrl.close);

    final sidebarWidth = ValueNotifier<double>(256.0);
    addTearDown(sidebarWidth.dispose);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_StubConnectionNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(() => _ControllableMainOutbounds(streamCtrl)),
        proxiesOverviewNotifierProvider.overrideWith(_StubProxiesOverviewNotifier.new),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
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
          home: Scaffold(
            body: ValueListenableBuilder<double>(
              valueListenable: sidebarWidth,
              builder: (_, width, _) => Row(
                children: [
                  SizedBox(width: width, height: double.infinity),
                  const Expanded(child: HomeGeoIpMap()),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    streamCtrl.add(
      _singleActiveNode(
        tag: '🇯🇵 Tokyo 01 § 0',
        tagDisplay: '🇯🇵 Tokyo 01',
        ip: '203.0.113.10',
        countryCode: 'JP',
        city: 'Tokyo',
        lat: 35.68,
        lon: 139.69,
        delay: 42,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));

    final targetUV = latLonToWorldMapUV(35.68, 139.69);
    final stageFinder = find.byKey(const ValueKey('home_geo_map_stage_box'));
    final sonarFinder = find.byKey(const ValueKey('home_exit_sonar_ring'));

    for (final width in [256.0, 80.0, 360.0, 190.0, 80.0, 256.0]) {
      sidebarWidth.value = width;
      await tester.pump();

      // 1. Stage box strictly preserves 2048:1024 (2:1) aspect ratio
      final stageRender = tester.renderObject<RenderBox>(stageFinder);
      final stageSize = stageRender.size;
      expect(stageSize.width / stageSize.height, closeTo(kMapWorldW / kMapWorldH, 1e-4));

      // 2. Global screen point of the Tokyo pixel on the world map matches the sonar center to <0.05px!
      final mapGlobalPoint = stageRender.localToGlobal(
        Offset(targetUV.dx * stageSize.width, targetUV.dy * stageSize.height),
      );
      final sonarGlobalCenter = tester.getCenter(sonarFinder);
      expect(mapGlobalPoint.dx, closeTo(sonarGlobalCenter.dx, 0.05));
      expect(mapGlobalPoint.dy, closeTo(sonarGlobalCenter.dy, 0.05));

      // 3. Sonar center stays centered horizontally inside the Home pane (width..1200)
      final expectedCenterX = width + (1200.0 - width) * 0.5;
      expect(sonarGlobalCenter.dx, closeTo(expectedCenterX, 0.05));
    }
  });

  testWidgets('autoCheckIp = false hides real exit IP on HUD and locates strictly by node tag centroid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'auto_check_ip': false});
    final prefsOff = await SharedPreferences.getInstance();
    final streamCtrl = StreamController<OutboundGroupList>.broadcast();
    addTearDown(streamCtrl.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefsOff)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_StubConnectionNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(() => _ControllableMainOutbounds(streamCtrl)),
        proxiesOverviewNotifierProvider.overrideWith(_StubProxiesOverviewNotifier.new),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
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
          home: const Scaffold(body: HomeGeoIpMap()),
        ),
      ),
    );

    // Node tag says Singapore, even if cached ipinfo carries a US IP/coords:
    // with autoCheckIp = false, IP/org/coords from ipinfo MUST be ignored and hidden!
    streamCtrl.add(
      _singleActiveNode(
        tag: '🇸🇬 Singapore 01 § 0',
        tagDisplay: '🇸🇬 Singapore 01',
        ip: '198.51.100.77',
        countryCode: 'US',
        city: 'Los Angeles',
        org: 'Cloudflare',
        lat: 34.05,
        lon: -118.24,
        delay: 38,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));

    expect(find.textContaining('198.51.100.77'), findsNothing);
    expect(find.textContaining('Los Angeles'), findsNothing);

    final sgCentroid = countryRepresentativeCoords['SG']!;
    final sgUV = latLonToWorldMapUV(sgCentroid.$1, sgCentroid.$2);
    final stageRender = tester.renderObject<RenderBox>(find.byKey(const ValueKey('home_geo_map_stage_box')));
    final sgScreen = stageRender.localToGlobal(
      Offset(sgUV.dx * stageRender.size.width, sgUV.dy * stageRender.size.height),
    );
    final sonarCenter = tester.getCenter(find.byKey(const ValueKey('home_exit_sonar_ring')));
    expect(sgScreen.dx, closeTo(sonarCenter.dx, 0.2));
    expect(sgScreen.dy, closeTo(sonarCenter.dy, 0.2));
  });

  test('parseOriginGeoPayload parses exact lat/lon across all 5 GeoIP schemas', () {
    final ipsb = parseOriginGeoPayload('ipsb', {
      'ip': '113.88.10.2',
      'country_code': 'CN',
      'region': 'Guangdong',
      'city': 'Shenzhen',
      'latitude': 22.5431,
      'longitude': 114.0579,
      'asn_organization': 'China Telecom',
    });
    expect(ipsb, isNotNull);
    expect(ipsb!.ip, '113.88.10.2');
    expect(ipsb.countryCode, 'CN');
    expect(ipsb.city, 'Shenzhen');
    expect(ipsb.org, 'China Telecom');
    expect(ipsb.latitude, closeTo(22.5431, 1e-4));
    expect(ipsb.longitude, closeTo(114.0579, 1e-4));

    final ipinfo = parseOriginGeoPayload('ipinfo', {
      'ip': '198.51.100.5',
      'country': 'JP',
      'city': 'Osaka',
      'loc': '34.6937,135.5023',
      'org': 'AS2516 KDDI Corporation',
    });
    expect(ipinfo, isNotNull);
    expect(ipinfo!.countryCode, 'JP');
    expect(ipinfo.org, 'KDDI Corporation');
    expect(ipinfo.latitude, closeTo(34.6937, 1e-4));
    expect(ipinfo.longitude, closeTo(135.5023, 1e-4));

    final ipwhois = parseOriginGeoPayload('ipwhois', {
      'success': true,
      'ip': '203.0.113.8',
      'country_code': 'DE',
      'city': 'Frankfurt',
      'latitude': 50.1109,
      'longitude': 8.6821,
      'connection': {'org': 'Deutsche Telekom'},
    });
    expect(ipwhois, isNotNull);
    expect(ipwhois!.city, 'Frankfurt');
    expect(ipwhois.org, 'Deutsche Telekom');
    expect(ipwhois.hasCoordinates, isTrue);

    expect(parseOriginGeoPayload('ipwhois', {'success': false, 'message': 'rate limit'}), isNull);
  });

  test('buildMapRouteHops resolves Extra Security, Unblocker (Psiphon fallback), and multi-level detours', () {
    final origin = OriginGeoInfo(
      ip: '113.88.10.2',
      countryCode: 'CN',
      city: 'Shenzhen',
      org: 'China Telecom',
      latitude: 22.5431,
      longitude: 114.0579,
    );
    final detourHk = OutboundInfo(
      tag: '🇭🇰 HK Relay § 0',
      tagDisplay: '🇭🇰 HK Relay',
      urlTestDelay: 25,
      ipinfo: IpInfo(ip: '203.0.113.2', countryCode: 'HK', city: 'Hong Kong', latitude: 22.32, longitude: 114.17),
    );
    final serverJp = OutboundInfo(
      tag: '🇯🇵 Tokyo 01 § 1',
      tagDisplay: '🇯🇵 Tokyo 01',
      detour: '🇭🇰 HK Relay § 0',
      urlTestDelay: 48,
      ipinfo: IpInfo(ip: '203.0.113.10', countryCode: 'JP', city: 'Tokyo', latitude: 35.68, longitude: 139.69),
    );
    final warpHop = OutboundInfo(
      tag: 'warp-extra §hide§',
      type: 'WARP',
      status: Status.READY,
      urlTestDelay: 92,
      ipinfo: IpInfo(
        ip: '104.28.10.5',
        countryCode: 'US',
        city: 'Los Angeles',
        org: 'Cloudflare',
        latitude: 34.05,
        longitude: -118.24,
      ),
    );

    // Extra Security + detour: Origin (CN) -> Hop 1 (HK detour) -> Hop 2 (JP server) -> Exit (WARP US)
    final extraHops = buildMapRouteHops(
      originGeo: origin,
      userRegion: Region.cn,
      localeCountryCode: 'CN',
      serverOutbound: serverJp,
      hopOutbound: warpHop,
      allOutbounds: [detourHk, serverJp],
      chainStatus: ChainStatus.extraSecurity,
      extraSecMode: ChainMode.warp,
      unblockerMode: ChainMode.warp,
      extraSecPsiphonRegion: PsiphonRegion.auto,
      unblockerPsiphonRegion: PsiphonRegion.auto,
      mapData: null,
      langCode: 'en',
      allowIpInfo: true,
      primaryColor: Colors.blue,
      relayColor: Colors.teal,
      successColor: Colors.green,
      chainColor: Colors.orange,
      fallbackExitWorld: const Offset(1000, 500),
    );
    expect(extraHops.length, 4);
    expect(extraHops[0].role, MapHopRole.origin);
    expect(extraHops[0].countryCode, 'CN');
    expect(extraHops[0].ip, '113.88.10.2');
    expect(extraHops[0].isEstimated, isFalse);
    expect(extraHops[1].role, MapHopRole.relay);
    expect(extraHops[1].countryCode, 'HK');
    expect(extraHops[1].stepIndex, 1);
    expect(extraHops[2].role, MapHopRole.relay);
    expect(extraHops[2].countryCode, 'JP');
    expect(extraHops[2].stepIndex, 2);
    expect(extraHops[3].role, MapHopRole.exit);
    expect(extraHops[3].countryCode, 'US');
    expect(extraHops[3].title, 'Cloudflare WARP');
    expect(extraHops[3].org, 'Cloudflare');

    // Unblocker (Psiphon with DE region fallback before ipinfo resolves):
    // Origin (CN) -> Hop 1 (Psiphon DE) -> Hop 2 (HK detour) -> Exit (JP server)
    final unblockerHops = buildMapRouteHops(
      originGeo: origin,
      userRegion: Region.cn,
      localeCountryCode: 'CN',
      serverOutbound: serverJp,
      hopOutbound: OutboundInfo(tag: 'psiphon-unblocker §hide§', type: 'Psiphon', status: Status.CONNECTING),
      allOutbounds: [detourHk, serverJp],
      chainStatus: ChainStatus.unblocker,
      extraSecMode: ChainMode.warp,
      unblockerMode: ChainMode.psiphon,
      extraSecPsiphonRegion: PsiphonRegion.auto,
      unblockerPsiphonRegion: PsiphonRegion.germany,
      mapData: null,
      langCode: 'en',
      allowIpInfo: true,
      primaryColor: Colors.blue,
      relayColor: Colors.teal,
      successColor: Colors.green,
      chainColor: Colors.orange,
      fallbackExitWorld: const Offset(1000, 500),
    );
    expect(unblockerHops.length, 4);
    expect(unblockerHops[0].role, MapHopRole.origin);
    expect(unblockerHops[1].role, MapHopRole.relay);
    expect(unblockerHops[1].title, 'Psiphon');
    expect(unblockerHops[1].countryCode, 'DE');
    expect(unblockerHops[1].isConnecting, isTrue);
    expect(unblockerHops[2].countryCode, 'HK');
    expect(unblockerHops[3].role, MapHopRole.exit);
    expect(unblockerHops[3].countryCode, 'JP');
  });

  testWidgets('HomeGeoIpMap marks real Origin + multi-hop Cloudflare WARP relays and frames full route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await WorldVectorMapData.load();
    SharedPreferences.setMockInitialValues({
      'chain-status': ChainStatus.extraSecurity.name,
      'extra-security-mode': ChainMode.warp.name,
    });
    final prefs = await SharedPreferences.getInstance();
    final streamCtrl = StreamController<OutboundGroupList>.broadcast();
    addTearDown(streamCtrl.close);

    final realOrigin = OriginGeoInfo(
      ip: '113.88.10.2',
      countryCode: 'CN',
      region: 'Guangdong',
      city: 'Shenzhen',
      org: 'China Telecom',
      latitude: 22.5431,
      longitude: 114.0579,
      fetchedAt: DateTime.now().toUtc(),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_StubConnectionNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(() => _ControllableMainOutbounds(streamCtrl)),
        proxiesOverviewNotifierProvider.overrideWith(_StubProxiesOverviewNotifier.new),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
        originGeoNotifierProvider.overrideWith(() => _StubOriginGeoNotifier(realOrigin)),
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

    final jpServer = OutboundInfo(
      tag: '🇯🇵 Tokyo 01 § 0',
      tagDisplay: '🇯🇵 Tokyo 01',
      type: 'vless',
      urlTestDelay: 46,
      ipinfo: IpInfo(
        ip: '203.0.113.10',
        countryCode: 'JP',
        city: 'Tokyo',
        org: 'NTT',
        latitude: 35.68,
        longitude: 139.69,
      ),
    );
    final warpExit = OutboundInfo(
      tag: 'warp-extra §hide§',
      type: 'WARP',
      status: Status.READY,
      urlTestDelay: 88,
      ipinfo: IpInfo(
        ip: '104.28.10.5',
        countryCode: 'US',
        city: 'Los Angeles',
        org: 'Cloudflare',
        latitude: 34.05,
        longitude: -118.24,
      ),
    );

    streamCtrl.add(
      OutboundGroupList(
        items: [
          OutboundGroup(
            tag: 'select',
            type: 'selector',
            selected: jpServer.tag,
            selectable: true,
            items: [jpServer],
          ),
        ],
        chainHop: warpExit,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));

    // Origin, Hop 1 (Tokyo relay), and Exit (Cloudflare WARP) are all marked on the map!
    expect(find.byKey(const ValueKey('map_route_hop_origin')), findsOneWidget);
    expect(find.textContaining('Shenzhen'), findsWidgets);
    expect(find.textContaining('113.88.10.2'), findsOneWidget);

    expect(find.byKey(ValueKey('map_route_hop_relay_server_1_${jpServer.tag}')), findsOneWidget);
    expect(find.text('🇯🇵 Tokyo 01'), findsOneWidget);
    expect(find.textContaining('203.0.113.10'), findsOneWidget);

    expect(find.byKey(const ValueKey('home_exit_beacon_hud')), findsOneWidget);
    expect(find.text('Cloudflare WARP'), findsOneWidget);
    expect(find.textContaining('104.28.10.5'), findsOneWidget);

    // Top interactive route breadcrumb & Fit Route button are visible
    expect(find.byKey(const ValueKey('home_map_route_path_bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('map_fit_route_btn')), findsOneWidget);
  });
}

class _StubOriginGeoNotifier extends OriginGeoNotifier {
  _StubOriginGeoNotifier(this._info);
  final OriginGeoInfo? _info;

  @override
  OriginGeoInfo? build() => _info;
}
