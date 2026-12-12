import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:fixnum/fixnum.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/widget/ambient_motion.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/notifier/quick_ip_blocklist_controller.dart';
import 'package:hiddify/features/home/widget/home_compact_controls.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/home/widget/live_map_controls.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/model/connection_health.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/stats/notifier/stats_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

RawClashConnectionsResponse _sampleClashResponse({bool includeFirst = true}) {
  return RawClashConnectionsResponse(
    downloadTotal: 50000,
    uploadTotal: 12000,
    connections: [
      if (includeFirst)
        RawClashConnection(
          id: 'conn-1',
          network: 'tcp',
          inboundType: 'tun/tun-in',
          sourceIp: '172.19.0.1',
          sourcePort: 51234,
          destinationIp: '198.52.10.5',
          destinationPort: 443,
          host: 'api.example.de',
          dnsMode: 'normal',
          processPath: '/Applications/Safari.app/Contents/MacOS/Safari',
          processId: 4821,
          chains: const ['🇯🇵 Tokyo 01 § 0', 'select'],
          rule: 'domain_suffix',
          rulePayload: 'example.de',
          uploadBytes: 4096,
          downloadBytes: 24576,
          startedAt: DateTime.utc(2026, 12, 6, 12),
        ),
      RawClashConnection(
        id: 'conn-2',
        network: 'udp',
        inboundType: 'tun/tun-in',
        sourceIp: '172.19.0.1',
        sourcePort: 52345,
        destinationIp: '198.52.20.8',
        destinationPort: 443,
        host: 'news.yahoo.co.jp',
        dnsMode: 'normal',
        processPath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        chains: const ['direct §hide§'],
        rule: 'domain_suffix',
        rulePayload: 'jp',
        uploadBytes: 1024,
        downloadBytes: 8192,
        startedAt: DateTime.utc(2026, 12, 6, 12),
      ),
    ],
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await WorldVectorMapData.load();
  });

  testWidgets(
    'HomeGeoIpMap renders live arcs, supports disabling dynamic refresh, interval switching, manual refresh, and inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': true,
        'live_map_refresh_interval_seconds': 2,
      });
      final prefs = await SharedPreferences.getInstance();

      var fetchCount = 0;
      String? capturedSecret;
      int? capturedPort;

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          statsNotifierProvider.overrideWith(_StubStatsNotifier.new),
          clashConnectionsFetcherProvider.overrideWithValue(({required int port, required String secret}) async {
            fetchCount++;
            capturedPort = port;
            capturedSecret = secret;
            return ClashFetchSuccess(_sampleClashResponse());
          }),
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

      // Initial connection + first live poll settle
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(fetchCount, greaterThanOrEqualTo(1));
      expect(capturedPort, 16756);
      expect(capturedSecret, isNotNull);
      expect(capturedSecret!.isNotEmpty, isTrue);

      // Live traffic arcs layer & chip should render with 2 connections
      expect(find.byKey(const ValueKey('home_live_traffic_arcs_layer')), findsOneWidget);
      expect(find.byKey(const ValueKey('map_live_traffic_inspector_btn')), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('2s'), findsOneWidget);

      // Open Dynamic Refresh Controls sheet
      await tester.tap(find.byKey(const ValueKey('map_live_refresh_controls_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Change refresh interval to 5s
      await tester.tap(find.byKey(const ValueKey('live_map_interval_5s')));
      await tester.pump();
      expect(container.read(Preferences.liveMapRefreshIntervalSeconds), 5);

      // Turn OFF dynamic refresh ("关闭动态刷新")
      await tester.tap(find.byKey(const ValueKey('live_map_refresh_switch')));
      await tester.pump();
      expect(container.read(Preferences.liveMapRefreshEnabled), isFalse);

      // Picking an interval while dynamic refresh is OFF auto-enables dynamic refresh (matching LiveConnectionsSheet)
      await tester.tap(find.byKey(const ValueKey('live_map_interval_3s')));
      await tester.pump();
      expect(container.read(Preferences.liveMapRefreshIntervalSeconds), 3);
      expect(container.read(Preferences.liveMapRefreshEnabled), isTrue);

      // Restore 5s + turn dynamic refresh OFF again to verify frozen polling pause
      await tester.tap(find.byKey(const ValueKey('live_map_interval_5s')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('live_map_refresh_switch')));
      await tester.pump();
      expect(container.read(Preferences.liveMapRefreshEnabled), isFalse);

      // Close sheet
      Navigator.of(tester.element(find.byKey(const ValueKey('live_map_refresh_switch')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Verify zero polling happens while dynamic refresh is OFF over 6 seconds
      final countAfterPause = fetchCount;
      await tester.pump(const Duration(seconds: 6));
      expect(fetchCount, countAfterPause);

      // Frozen live arcs stay visible and manual 1-tap refresh button appears
      expect(find.byKey(const ValueKey('home_live_traffic_arcs_layer')), findsOneWidget);
      expect(find.byKey(const ValueKey('map_live_manual_refresh_btn')), findsOneWidget);

      // Tap manual refresh -> triggers exactly 1 fetch
      await tester.tap(find.byKey(const ValueKey('map_live_manual_refresh_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fetchCount, countAfterPause + 1);

      // Open Live Connections Inspector sheet and verify hosts/apps appear
      await tester.tap(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Live connections'), findsOneWidget);
      expect(find.textContaining('api.example.de'), findsOneWidget);

      // Close inspector
      Navigator.of(tester.element(find.text('Live connections'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Disable live connection graph completely -> arcs disappear and polling remains stopped
      await container.read(Preferences.liveMapShowConnections.notifier).update(false);
      await tester.pump();
      expect(find.byKey(const ValueKey('home_live_traffic_arcs_layer')), findsNothing);
    },
  );

  testWidgets('HomeGeoIpMap surfaces Clash API authorization error cleanly without crashing', (tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({
      'live_map_show_connections': true,
      'live_map_refresh_enabled': true,
      'reduce_animations': true,
    });
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
        proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
        clashConnectionsFetcherProvider.overrideWithValue(
          ({required int port, required String secret}) async =>
              const ClashFetchFailure(LiveConnectionsError.unauthorized),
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
          themeMode: ThemeMode.light,
          home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Chip shows '--' error state and manual retry button
    expect(find.text('--'), findsOneWidget);
    expect(find.byKey(const ValueKey('map_live_manual_refresh_btn')), findsOneWidget);

    // Opening inspector displays explicit localized unauthorized message
    await tester.tap(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Reconnect to authorize live connection view'), findsOneWidget);
  });

  testWidgets('LiveConnectionsSheet supports search, inline detail expansion with PID/source/rule, copy, and close', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({
      'live_map_show_connections': true,
      'live_map_refresh_enabled': false,
      'reduce_animations': true,
    });
    final prefs = await SharedPreferences.getInstance();

    var includeFirst = true;
    final closedIds = <String>[];
    var closerResult = true;

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
        proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
        clashConnectionsFetcherProvider.overrideWithValue(({required int port, required String secret}) async {
          return ClashFetchSuccess(_sampleClashResponse(includeFirst: includeFirst));
        }),
        clashConnectionCloserProvider.overrideWithValue(({
          required int port,
          required String secret,
          required String connectionId,
        }) async {
          closedIds.add(connectionId);
          if (closerResult && connectionId == 'conn-1') {
            includeFirst = false;
          }
          return closerResult;
        }),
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
    await tester.pump();

    // Trigger manual refresh while dynamic refresh is OFF
    await tester.tap(find.byKey(const ValueKey('map_live_manual_refresh_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Open Live Connections Inspector and switch to Connections tab
    await tester.tap(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('Connections'));
    await tester.pump();

    // Search by PID filters down to conn-1 only
    await tester.enterText(find.byKey(const ValueKey('live_connections_search_field')), '4821');
    await tester.pump();
    expect(find.byKey(const ValueKey('live_conn_row_conn-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('live_conn_row_conn-2')), findsNothing);

    // Clear search restores both rows
    await tester.tap(find.byKey(const ValueKey('live_connections_search_clear_btn')));
    await tester.pump();
    expect(find.byKey(const ValueKey('live_conn_row_conn-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('live_conn_row_conn-2')), findsOneWidget);

    // Tap conn-1 row -> expands inline detail card with PID, destination IP:port, source, and rule
    await tester.tap(find.byKey(const ValueKey('live_conn_row_conn-1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('live_conn_detail_conn-1')), findsOneWidget);
    expect(find.textContaining('Safari (PID 4821)'), findsWidgets);
    expect(find.textContaining('198.52.10.5:443'), findsOneWidget);
    expect(find.textContaining('172.19.0.1:51234'), findsOneWidget);

    // Refreshing snapshot preserves expanded card
    await tester.tap(find.byKey(const ValueKey('live_sheet_manual_refresh_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('live_conn_detail_conn-1')), findsOneWidget);

    // Open More ▾ -> Tap Copy -> shows Copied confirmation banner
    await tester.tap(find.byKey(const ValueKey('live_conn_block_more_conn-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('live_conn_copy_conn-1')));
    await tester.pumpAndSettle();
    expect(find.text('Copied'), findsOneWidget);
    // Advance past 4.5s banner auto-dismiss timer & 1.5s copy reset timer so no pending timer remains
    await tester.pump(const Duration(seconds: 5));

    // Failure case on Close surfaces inline error banner without hiding failure
    closerResult = false;
    await tester.tap(find.byKey(const ValueKey('live_conn_close_conn-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(closedIds, ['conn-1']);
    expect(find.text("Couldn't close connection"), findsOneWidget);
    expect(find.byKey(const ValueKey('live_conn_row_conn-1')), findsOneWidget);

    // Success case on Close calls DELETE and refreshes conn-1 out of the list
    closerResult = true;
    await tester.ensureVisible(find.byKey(const ValueKey('live_conn_close_conn-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('live_conn_close_conn-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(closedIds, ['conn-1', 'conn-1']);
    expect(find.byKey(const ValueKey('live_conn_row_conn-1')), findsNothing);
    expect(find.byKey(const ValueKey('live_conn_row_conn-2')), findsOneWidget);
  });

  testWidgets(
    'Lazy visibility optimization: pauses polling off-tab (TickerMode=false), on app hidden, and throttles when desktop unfocused',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Always restore global visibility notifiers before mutating them.
      addTearDown(() {
        windowFocused.value = true;
        seeLifecycle(AppLifecycleState.resumed);
        seeWindow(hidden: false);
      });
      windowFocused.value = true;
      seeLifecycle(AppLifecycleState.resumed);
      seeWindow(hidden: false);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': true,
        'live_map_refresh_interval_seconds': 2,
      });
      final prefs = await SharedPreferences.getInstance();

      var fakeNow = DateTime.utc(2026, 12, 6, 12);
      var fetchCount = 0;

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          liveConnectionsClockProvider.overrideWithValue(() => fakeNow),
          clashConnectionsFetcherProvider.overrideWithValue(({required int port, required String secret}) async {
            fetchCount++;
            return ClashFetchSuccess(_sampleClashResponse());
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sharedPreferencesProvider.future);
      await container.read(translationsProvider.future);
      final appTheme = AppTheme(AppThemeMode.system, 'en');
      final tabActive = ValueNotifier<bool>(true);
      addTearDown(tabActive.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: appTheme.lightTheme(null),
            darkTheme: appTheme.darkTheme(null),
            themeMode: ThemeMode.dark,
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: tabActive,
                builder: (_, active, child) => TickerMode(enabled: active, child: child!),
                child: const SizedBox.expand(child: HomeGeoIpMap()),
              ),
            ),
          ),
        ),
      );

      // 1. Visible Home tab performs initial fetch.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(fetchCount, 1);
      expect(find.text('2'), findsOneWidget);

      // 2. Switching to another tab (TickerMode=false, as in StatefulShellRoute.indexedStack)
      //    must stop ALL polling immediately (0 fetches over 10 seconds).
      tabActive.value = false;
      await tester.pump();
      final countWhenOffTab = fetchCount;
      fakeNow = fakeNow.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 10));
      expect(fetchCount, countWhenOffTab);

      // 3. Returning to Home tab preserves snapshot without 0-flash and triggers immediate catch-up fetch.
      tabActive.value = true;
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fetchCount, countWhenOffTab + 1);

      // 4. Minimizing / hiding desktop window (appSeen=false) stops polling completely.
      seeWindow(hidden: true);
      await tester.pump();
      final countWhenHidden = fetchCount;
      fakeNow = fakeNow.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 10));
      expect(fetchCount, countWhenHidden);

      // Restoring window resumes and catches up immediately.
      seeWindow(hidden: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fetchCount, countWhenHidden + 1);

      // 5. Desktop window unfocused (windowFocused=false) throttles 2s cadence to >=10s.
      windowFocused.value = false;
      await tester.pump();
      final countWhenBlurred = fetchCount;
      fakeNow = fakeNow.add(const Duration(seconds: 6));
      await tester.pump(const Duration(seconds: 6));
      expect(fetchCount, countWhenBlurred);

      // After 10s total unfocused, throttled tick fires once.
      fakeNow = fakeNow.add(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fetchCount, countWhenBlurred + 1);

      // Refocusing after staleness triggers catch-up and restores 2s cadence.
      fakeNow = fakeNow.add(const Duration(seconds: 3));
      windowFocused.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fetchCount, countWhenBlurred + 2);

      // 6. Turning Dynamic Refresh OFF, switching off-tab and back must NOT trigger any auto-fetch.
      await container.read(Preferences.liveMapRefreshEnabled.notifier).update(false);
      await tester.pump();
      final countWhenPaused = fetchCount;
      tabActive.value = false;
      await tester.pump();
      fakeNow = fakeNow.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 10));
      tabActive.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fetchCount, countWhenPaused);
      expect(find.text('2'), findsOneWidget);
    },
  );

  testWidgets(
    'Overlapping same-source/same-dest routes can be tapped distinctly mid-arc and via co-located overlap picker',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': true,
        'reduce_animations': true,
      });
      final prefs = await SharedPreferences.getInstance();

      // Two distinct proxy routes sharing the exact same exitPos (Tokyo) AND destination (DE centroid).
      final overlappingResponse = RawClashConnectionsResponse(
        downloadTotal: 40000,
        uploadTotal: 10000,
        connections: [
          RawClashConnection(
            id: 'ov-a',
            network: 'tcp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            destinationIp: '198.52.30.10',
            destinationPort: 443,
            host: 'alpha.example.de',
            dnsMode: 'normal',
            processPath: '/Applications/Safari.app/Contents/MacOS/Safari',
            chains: const ['🇯🇵 Tokyo 01 § 0', 'select'],
            rule: 'final',
            rulePayload: '',
            uploadBytes: 2048,
            downloadBytes: 12000,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
          RawClashConnection(
            id: 'ov-b',
            network: 'tcp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            destinationIp: '198.52.31.10',
            destinationPort: 443,
            host: 'beta.example.de',
            dnsMode: 'normal',
            processPath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
            chains: const ['🇸🇬 SG 02 § 1', 'select'],
            rule: 'final',
            rulePayload: '',
            uploadBytes: 1024,
            downloadBytes: 9000,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
        ],
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          statsNotifierProvider.overrideWith(_StubStatsNotifier.new),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(overlappingResponse),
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

      // Settle camera and initial poll.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 950));

      // Zoom out and drag open map space so both Tokyo exit and Germany destination sit squarely inside the viewport.
      await tester.tap(find.byKey(const ValueKey('map_zoom_out_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('map_zoom_out_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.dragFrom(const Offset(120, 120), const Offset(360, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final stageBox = tester.renderObject<RenderBox>(find.byKey(const ValueKey('home_geo_map_stage_box')));
      final painterWidget = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byKey(const ValueKey('home_live_traffic_arcs_layer')),
          matching: find.byType(CustomPaint),
        ),
      );
      final arcPainter = painterWidget.painter! as LiveTrafficArcsPainter;
      expect(arcPainter.geometries.length, 2);

      final geomA = arcPainter.geometries.firstWhere((g) => g.hub.outboundTag == '🇯🇵 Tokyo 01');
      final geomB = arcPainter.geometries.firstWhere((g) => g.hub.outboundTag == '🇸🇬 SG 02');
      expect(geomA.bundleSize, 2);
      expect(geomB.bundleSize, 2);

      final midA = stageBox.localToGlobal(
        evaluateQuadBezier(geomA.sourcePos, geomA.controlPoint, geomA.destPos, 0.5),
      );
      final midB = stageBox.localToGlobal(
        evaluateQuadBezier(geomB.sourcePos, geomB.controlPoint, geomB.destPos, 0.5),
      );
      final sharedDest = stageBox.localToGlobal(geomA.clusterCenter);
      expect(sharedDest.dx, inInclusiveRange(20.0, 1080.0));
      expect(sharedDest.dy, inInclusiveRange(20.0, 740.0));

      // 1. Tap mid-arc of Route A -> opens inspector filtered strictly to Tokyo 01 (alpha.example.de only).
      await tester.tapAt(midA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('alpha.example.de'), findsOneWidget);
      expect(find.text('beta.example.de'), findsNothing);
      Navigator.of(tester.element(find.text('alpha.example.de'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 2. Tap mid-arc of Route B -> opens inspector filtered strictly to SG 02 (beta.example.de only).
      await tester.tapAt(midB);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('beta.example.de'), findsOneWidget);
      expect(find.text('alpha.example.de'), findsNothing);
      Navigator.of(tester.element(find.text('beta.example.de'))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 3. Tap shared destination cluster -> opens overlapping route picker listing BOTH routes.
      await tester.tapAt(sharedDest);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Select route'), findsOneWidget);
      expect(find.byKey(ValueKey('live_overlap_hub_${geomA.hub.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('live_overlap_hub_${geomB.hub.id}')), findsOneWidget);

      // Choose Route B from picker -> opens inspector filtered strictly to beta.example.de.
      await tester.tap(find.byKey(ValueKey('live_overlap_hub_${geomB.hub.id}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('beta.example.de'), findsOneWidget);
      expect(find.text('alpha.example.de'), findsNothing);
    },
  );

  testWidgets(
    'connection detail quick-blocks IP, closes matching active sockets, supports Undo/Unblock, and guards FakeIP',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': false,
        'reduce_animations': true,
      });
      final prefs = await SharedPreferences.getInstance();

      final quickBlocked = <String>{};
      final otherBlocked = <String>{'203.0.113.99/32'};
      final blockStateRevision = ValueNotifier<int>(0);
      addTearDown(blockStateRevision.dispose);
      final closedIds = <String>[];
      var failNextBlock = false;

      final fakeController = _FakeQuickBlocklistController(
        onBlock: (rawIp, {required isFake, required dnsMode}) async {
          final check = validateBlockableIp(rawIp, isFake: isFake, dnsMode: dnsMode);
          if (check.rejection != null || check.cidr == null) {
            return QuickBlockIpResult(status: check.rejection ?? QuickBlockIpStatus.invalidIp);
          }
          if (failNextBlock) {
            failNextBlock = false;
            return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: check.cidr);
          }
          final added = quickBlocked.add(check.cidr!);
          blockStateRevision.value++;
          return QuickBlockIpResult(
            status: added ? QuickBlockIpStatus.blocked : QuickBlockIpStatus.alreadyBlocked,
            cidr: check.cidr,
          );
        },
        onUnblock: (rawIp) async {
          final norm = normalizeSingleIpCidrEntry(rawIp);
          if (norm == null) return const QuickBlockIpResult(status: QuickBlockIpStatus.invalidIp);
          quickBlocked.remove(norm);
          blockStateRevision.value++;
          return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: norm);
        },
      );

      final response = RawClashConnectionsResponse(
        downloadTotal: 80000,
        uploadTotal: 20000,
        connections: [
          RawClashConnection(
            id: 'conn-a1',
            network: 'tcp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            sourcePort: 51001,
            destinationIp: '198.52.10.5',
            destinationPort: 443,
            host: 'target.example.de',
            dnsMode: 'normal',
            processPath: '/Applications/Safari.app/Contents/MacOS/Safari',
            processId: 4821,
            chains: const ['🇯🇵 Tokyo 01 § 0', 'select'],
            rule: 'domain_suffix',
            rulePayload: 'example.de',
            uploadBytes: 4096,
            downloadBytes: 24576,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
          RawClashConnection(
            id: 'conn-a2',
            network: 'udp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            sourcePort: 51002,
            destinationIp: '198.52.10.5',
            destinationPort: 443,
            host: 'cdn.example.de',
            dnsMode: 'normal',
            processPath: '/Applications/Safari.app/Contents/MacOS/Safari',
            processId: 4821,
            chains: const ['🇯🇵 Tokyo 01 § 0', 'select'],
            rule: 'domain_suffix',
            rulePayload: 'example.de',
            uploadBytes: 1024,
            downloadBytes: 4096,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
          RawClashConnection(
            id: 'conn-fake',
            network: 'tcp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            sourcePort: 51003,
            destinationIp: '198.18.0.12',
            destinationPort: 443,
            host: 'fakeip.example.com',
            dnsMode: 'fake-ip',
            processPath: '/usr/bin/curl',
            processId: 9001,
            chains: const ['🇯🇵 Tokyo 01 § 0', 'select'],
            rule: 'final',
            rulePayload: '',
            uploadBytes: 512,
            downloadBytes: 1024,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
          RawClashConnection(
            id: 'conn-other-blocked',
            network: 'tcp',
            inboundType: 'tun/tun-in',
            sourceIp: '172.19.0.1',
            sourcePort: 51004,
            destinationIp: '203.0.113.99',
            destinationPort: 443,
            host: 'already-custom.example.org',
            dnsMode: 'normal',
            processPath: '/usr/bin/curl',
            processId: 9002,
            chains: const ['block'],
            rule: 'ip_cidr',
            rulePayload: '203.0.113.99/32',
            uploadBytes: 0,
            downloadBytes: 0,
            startedAt: DateTime.utc(2026, 12, 6, 12),
          ),
        ],
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          statsNotifierProvider.overrideWith(_StubStatsNotifier.new),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(
              RawClashConnectionsResponse(
                downloadTotal: response.downloadTotal,
                uploadTotal: response.uploadTotal,
                connections: response.connections.where((c) => !closedIds.contains(c.id)).toList(),
              ),
            ),
          ),
          clashConnectionCloserProvider.overrideWithValue(
            ({required int port, required String secret, required String connectionId}) async {
              closedIds.add(connectionId);
              return true;
            },
          ),
          quickIpBlocklistControllerProvider.overrideWithValue(fakeController),
          quickBlockedIpsProvider.overrideWith((ref) {
            void listener() => ref.invalidateSelf();
            blockStateRevision.addListener(listener);
            ref.onDispose(() => blockStateRevision.removeListener(listener));
            return QuickBlocklistState(
              quickBlockedCidrs: Set<String>.unmodifiable(quickBlocked),
              otherBlockedCidrs: otherBlocked,
            );
          }),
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

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Open live connections sheet, trigger one-shot refresh, and switch to Connections tab.
      await tester.tap(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey('live_sheet_manual_refresh_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Connections'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 1. Failure surfaces inline error banner without closing sockets (Block IP is in More ▾ for domain rows).
      failNextBlock = true;
      await tester.tap(find.text('target.example.de'));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('live_conn_block_more_conn-a1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('live_conn_block_more_conn-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('live_conn_block_ip_conn-a1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('live_sheet_action_banner')), findsOneWidget);
      expect(find.text("Couldn't update IP blocklist"), findsOneWidget);
      expect(closedIds, isEmpty);

      // 2. Blocking 198.52.10.5 adds 198.52.10.5/32, closes BOTH active sockets for that IP, and offers Undo.
      await tester.ensureVisible(find.byKey(const ValueKey('live_conn_block_more_conn-a1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('live_conn_block_more_conn-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('live_conn_block_ip_conn-a1')));
      await tester.pumpAndSettle();

      expect(quickBlocked, contains('198.52.10.5/32'));
      expect(closedIds, containsAll(<String>['conn-a1', 'conn-a2']));
      expect(find.text('Blocked 198.52.10.5/32 (added to IP Blocklist)'), findsOneWidget);
      expect(find.byKey(const ValueKey('live_sheet_banner_undo_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('live_sheet_banner_manage_btn')), findsOneWidget);

      // 3. Tapping Undo removes 198.52.10.5/32 from IP Blocklist immediately, and banner auto-dismisses after 4.5s.
      await tester.tap(find.byKey(const ValueKey('live_sheet_banner_undo_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(quickBlocked, isNot(contains('198.52.10.5/32')));
      expect(find.text('Removed 198.52.10.5/32 from IP Blocklist'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 4600));
      expect(find.byKey(const ValueKey('live_sheet_action_banner')), findsNothing);

      // 3b. Search query shows explicit filtered count ("Showing 1 of 2").
      await tester.enterText(find.byKey(const ValueKey('live_connections_search_field')), 'fakeip');
      await tester.pump();
      expect(find.byKey(const ValueKey('live_connections_filtered_count')), findsOneWidget);
      expect(find.text('Showing 1 of 2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('live_connections_search_clear_btn')));
      await tester.pump();

      // 4. FakeIP connection with domain surfaces enabled Block Domain inline and never exposes blocking 198.18.x.x.
      await tester.tap(find.text('fakeip.example.com'));
      await tester.pump();
      expect(find.byKey(const ValueKey('live_conn_block_ip_conn-fake')), findsNothing);
      final fakeDomainBtnFinder = find.byKey(const ValueKey('live_conn_block_domain_conn-fake'));
      await tester.ensureVisible(fakeDomainBtnFinder);
      await tester.pump();
      final fakeDomainBtn = tester.widget<OutlinedButton>(fakeDomainBtnFinder);
      expect(fakeDomainBtn.onPressed, isNotNull);
      await tester.tap(fakeDomainBtnFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('live_sheet_action_banner')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('live_sheet_banner_undo_btn')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 4600));

      // 5. Connection already blocked by another custom rule shows disabled "Blocked" item in More ▾.
      await tester.tap(find.text('already-custom.example.org'));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('live_conn_block_more_conn-other-blocked')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('live_conn_block_more_conn-other-blocked')));
      await tester.pumpAndSettle();
      final otherMenuItem = tester.widget<PopupMenuItem<String>>(
        find.byKey(const ValueKey('live_conn_block_ip_conn-other-blocked')),
      );
      expect(otherMenuItem.enabled, isFalse);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('live_conn_block_ip_conn-other-blocked')),
          matching: find.text('Blocked'),
        ),
        findsOneWidget,
      );
    },
  );

  _registerAuditPolishTests();
}

class _FakeQuickBlocklistController extends QuickIpBlocklistController {
  _FakeQuickBlocklistController({
    required this.onBlock,
    required this.onUnblock,
  });

  final Future<QuickBlockIpResult> Function(String rawIp, {required bool isFake, required String dnsMode}) onBlock;
  final Future<QuickBlockIpResult> Function(String rawIp) onUnblock;

  @override
  Future<QuickBlockIpResult> blockIp(String rawIp, {bool isFake = false, String dnsMode = ''}) =>
      onBlock(rawIp, isFake: isFake, dnsMode: dnsMode);

  @override
  Future<QuickBlockIpResult> unblockIp(String rawIp, {bool isFake = false, String dnsMode = ''}) => onUnblock(rawIp);

  @override
  Future<QuickBlockDomainResult> blockDomain(String rawHost) =>
      Future.value(QuickBlockDomainResult(status: QuickBlockDomainStatus.blocked, domain: normalizeDomainEntry(rawHost)));

  @override
  Future<QuickBlockDomainResult> unblockDomain(String rawHost) =>
      Future.value(QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: normalizeDomainEntry(rawHost)));
}

class _SpyBottomSheetsNotifier extends BottomSheetsNotifier {
  int healthSheetOpened = 0;

  @override
  Future<void> showConnectionHealth() async {
    healthSheetOpened++;
  }
}

void _registerAuditPolishTests() {
  testWidgets(
    'UI audit fixes: ExitBeaconHud semantic delay colors, 44dp mobile map controls, and top-bar health & narrow mode',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final appTheme = AppTheme(AppThemeMode.system, 'en');
      final darkTheme = appTheme.darkTheme(null);
      final darkSemantic = darkTheme.extension<AppSemanticColors>()!;

      // 1. ExitBeaconHud colors high latency with danger instead of hardcoded success green.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          ],
          child: MaterialApp(
            theme: darkTheme,
            home: const Scaffold(
              body: Center(
                child: ExitBeaconHud(
                  maxCardWidth: 300,
                  identityKey: 'high-delay',
                  countryCode: '',
                  organization: '',
                  nodeHeadline: 'Tokyo 01',
                  subtitleText: 'Tokyo · Japan',
                  delayMs: 1850,
                ),
              ),
            ),
          ),
        ),
      );
      final delayWidget = tester.widget<Text>(find.text('1850 ms'));
      expect(delayWidget.style?.color, darkSemantic.danger);

      // 2. MapControlsOverlay uses 44x44 touch target on narrow/mobile and 36x34 on desktop.
      await tester.pumpWidget(
        MaterialApp(
          theme: darkTheme,
          home: Scaffold(
            body: Center(
              child: MapControlsOverlay(
                detached: false,
                zoom: 2.0,
                touchFriendly: true,
                onZoomIn: () {},
                onZoomOut: () {},
                onRecenter: () {},
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('map_zoom_in_btn'))),
        AppHudConst.mobileControlSize,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: darkTheme,
          home: Scaffold(
            body: Center(
              child: MapControlsOverlay(
                detached: false,
                zoom: 2.0,
                touchFriendly: false,
                onZoomIn: () {},
                onZoomOut: () {},
                onRecenter: () {},
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('map_zoom_in_btn'))),
        AppHudConst.desktopControlSize,
      );

      // 3. HomeTopBarConnectedAction shows degraded health warning, opens health sheet on tap, and collapses
      // disconnect label to compact icon on narrow (<440px) screens.
      final spySheets = _SpyBottomSheetsNotifier();
      tester.view.physicalSize = const Size(380, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          activeProxyNotifierProvider.overrideWith(_StubHighDelayActiveProxy.new),
          connectionHealthProvider.overrideWithValue(
            ConnectionHealth(
              status: const Connected(),
              mainGroup: 'select',
              pickTag: 'Tokyo 01',
              server: OutboundInfo(tag: 'Tokyo 01', urlTestDelay: 65535),
              fastest: null,
              hop: null,
              chain: null,
            ),
          ),
          bottomSheetsNotifierProvider.overrideWith(() => spySheets),
        ],
      );
      addTearDown(container.dispose);
      await container.read(sharedPreferencesProvider.future);
      await container.read(translationsProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: darkTheme,
            home: const Scaffold(
              body: Center(child: HomeTopBarConnectedAction()),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.text('Disconnect'), findsNothing); // Collapsed to icon on 380px narrow viewport
      await tester.tap(find.byKey(const ValueKey('home_topbar_health_btn')));
      await tester.pump();
      expect(spySheets.healthSheetOpened, 1);
    },
  );

  testWidgets(
    'Bottom-left live traffic and speed HUD merges into one single-row pill on wide collapsed desktop and one two-row card on narrow mobile',
    (tester) async {
      final appTheme = AppTheme(AppThemeMode.system, 'en');

      // 1. Wide desktop with collapsed sidebar -> single-row merged stadium pill with speed readout
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': true,
        'live_map_refresh_interval_seconds': 3,
        'sidebar_collapsed': true,
        'reduce_animations': true,
      });
      final collapsedPrefs = await SharedPreferences.getInstance();

      final desktopContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(collapsedPrefs)),
          translationsProvider.overrideWith((_) => AppLocale.en.build()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          statsNotifierProvider.overrideWith(_StubStatsNotifier.new),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(_sampleClashResponse()),
          ),
        ],
      );
      addTearDown(desktopContainer.dispose);
      await desktopContainer.read(sharedPreferencesProvider.future);
      await desktopContainer.read(translationsProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: desktopContainer,
          child: MaterialApp(
            theme: appTheme.lightTheme(null),
            darkTheme: appTheme.darkTheme(null),
            themeMode: ThemeMode.dark,
            home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final desktopChip = find.byType(MapLiveTrafficChip);
      expect(desktopChip, findsOneWidget);
      expect(find.byKey(const ValueKey('map_live_speed_readout')), findsOneWidget);
      expect(find.descendant(of: desktopChip, matching: find.byType(MapGlassSurface)), findsOneWidget);
      expect(tester.getSize(desktopChip).height, AppHudConst.pillHeight);

      final desktopInspectorRect = tester.getRect(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
      final desktopSpeedRect = tester.getRect(find.byKey(const ValueKey('map_live_speed_readout')));
      expect(desktopSpeedRect.left, greaterThan(desktopInspectorRect.right));
      expect((desktopSpeedRect.center.dy - desktopInspectorRect.center.dy).abs(), lessThan(4.0));

      // 2. Narrow mobile viewport (380px) -> single unified two-row glass card (speed below live controls)
      tester.view.physicalSize = const Size(380, 700);
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: desktopContainer,
          child: MaterialApp(
            theme: appTheme.lightTheme(null),
            darkTheme: appTheme.darkTheme(null),
            themeMode: ThemeMode.dark,
            home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final mobileChip = find.byType(MapLiveTrafficChip);
      expect(mobileChip, findsOneWidget);
      expect(find.byKey(const ValueKey('map_live_speed_readout')), findsOneWidget);
      expect(find.descendant(of: mobileChip, matching: find.byType(MapGlassSurface)), findsOneWidget);
      expect(tester.getSize(mobileChip).height, greaterThan(AppHudConst.pillHeight));

      final mobileInspectorRect = tester.getRect(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
      final mobileSpeedRect = tester.getRect(find.byKey(const ValueKey('map_live_speed_readout')));
      expect(mobileSpeedRect.top, greaterThanOrEqualTo(mobileInspectorRect.bottom));

      // Tapping controls inside the merged narrow card still opens the inspector cleanly
      await tester.tap(find.byKey(const ValueKey('map_live_traffic_inspector_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Live connections'), findsOneWidget);
    },
  );

  test('liveConnectionsSheetDimensions maintains valid min <= initial <= max across desktop, mobile, and tiny viewports', () {
    for (final size in const [
      Size(1440, 900),
      Size(1100, 760),
      Size(820, 900),
      Size(390, 844),
      Size(260, 220),
      Size(140, 110),
      Size.zero,
    ]) {
      final d = liveConnectionsSheetDimensions(
        availableWidth: size.width,
        availableHeight: size.height,
      );
      expect(d.minHeight, lessThanOrEqualTo(d.initialHeight));
      expect(d.initialHeight, lessThanOrEqualTo(d.maxHeight));
      expect(d.maxHeight, lessThanOrEqualTo(size.height));
      expect(d.minWidth, lessThanOrEqualTo(d.initialWidth));
      expect(d.initialWidth, lessThanOrEqualTo(d.maxWidth));
      expect(d.maxWidth, lessThanOrEqualTo(size.width));
    }

    final desktop = liveConnectionsSheetDimensions(availableWidth: 1100, availableHeight: 760);
    expect(desktop.initialWidth, closeTo(520.0, 1e-6));
    expect(desktop.minWidth, closeTo(340.0, 1e-6));
    expect(desktop.maxWidth, closeTo(1100.0, 1e-6));
    expect(desktop.initialHeight, closeTo(760.0 * 0.76, 1e-6));
  });

  testWidgets(
    'LiveConnectionsSheet resizes height, width (left & right edges), and corner 2D, persists, resets on double-tap, and dismisses',
    (tester) async {
      const viewport = Size(1100, 760);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'live_map_show_connections': true,
        'live_map_refresh_enabled': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final t = AppLocale.en.buildSync();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          translationsProvider.overrideWithValue(AsyncData(t)),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_StubOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(_sampleClashResponse()),
          ),
        ],
      );
      addTearDown(container.dispose);

      late BuildContext hostContext;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme(AppThemeMode.dark, '').darkTheme(null),
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      unawaited(showLiveConnectionsSheet(hostContext));
      await tester.pumpAndSettle();

      final boxFinder = find.byKey(const ValueKey('live_connections_sheet_box'));
      final topHandle = find.byKey(const ValueKey('live_sheet_top_drag_handle'));
      final leftHandle = find.byKey(const ValueKey('live_sheet_left_resize_handle'));
      final rightHandle = find.byKey(const ValueKey('live_sheet_right_resize_handle'));
      final topRightCorner = find.byKey(const ValueKey('live_sheet_top_right_corner_handle'));

      expect(boxFinder, findsOneWidget);
      expect(topHandle, findsOneWidget);
      expect(leftHandle, findsOneWidget);
      expect(rightHandle, findsOneWidget);
      expect(topRightCorner, findsOneWidget);

      // 1. Default dimensions: 520w × (760 * 0.76 = 577.6h)
      expect(tester.getSize(boxFinder).width, closeTo(520.0, 1.0));
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.76, 1.5));

      Future<void> smoothDrag(
        Finder target,
        Offset delta, {
        PointerDeviceKind kind = PointerDeviceKind.mouse,
      }) async {
        final gesture = await tester.startGesture(tester.getCenter(target), kind: kind);
        await tester.pump();
        const steps = 8;
        for (var i = 0; i < steps; i++) {
          await gesture.moveBy(delta / steps.toDouble());
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
      }

      // 2. Drag top handle UP by 76px (+0.10 height fraction -> 0.86)
      await smoothDrag(topHandle, const Offset(0, -76));
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.86, 2.0));
      expect(container.read(Preferences.liveConnectionsSheetHeight), closeTo(0.86, 0.015));

      // 3. Drag right edge handle RIGHT by +120px -> centered width grows by +240px (520 -> 760px)
      await smoothDrag(rightHandle, const Offset(120, 0));
      expect(tester.getSize(boxFinder).width, closeTo(760.0, 2.5));
      expect(container.read(Preferences.liveConnectionsSheetWidth), closeTo(760.0, 2.5));

      // 4. Drag left edge handle RIGHT (inward) by +80px -> centered width shrinks by -160px (760 -> 600px)
      await smoothDrag(leftHandle, const Offset(80, 0));
      expect(tester.getSize(boxFinder).width, closeTo(600.0, 2.5));
      expect(container.read(Preferences.liveConnectionsSheetWidth), closeTo(600.0, 2.5));

      // 5. Drag top-right corner diagonally (+70px right, -38px up) -> width 600->740, height 0.86->0.91
      await smoothDrag(topRightCorner, const Offset(70, -38));
      expect(tester.getSize(boxFinder).width, closeTo(740.0, 3.0));
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.91, 3.0));

      // 6. Tap dimmed barrier to the LEFT of the centered 740px sheet (x=30, y=500) -> dismisses!
      //    Reopening restores both saved width (~740) and saved height (~0.91).
      await tester.tapAt(const Offset(30, 500));
      await tester.pumpAndSettle();
      expect(boxFinder, findsNothing);

      unawaited(showLiveConnectionsSheet(hostContext));
      await tester.pumpAndSettle();
      expect(tester.getSize(boxFinder).width, closeTo(740.0, 3.0));
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.91, 3.0));

      // 7. Double-tap right edge handle -> resets width back to 520px while keeping custom height
      await tester.tap(rightHandle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(rightHandle);
      await tester.pumpAndSettle();
      expect(container.read(Preferences.liveConnectionsSheetWidth), isNull);
      expect(tester.getSize(boxFinder).width, closeTo(520.0, 2.0));
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.91, 3.0));

      // 8. Double-tap top handle -> resets height back to 0.76
      await tester.tap(topHandle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(topHandle);
      await tester.pumpAndSettle();
      expect(container.read(Preferences.liveConnectionsSheetHeight), isNull);
      expect(tester.getSize(boxFinder).height, closeTo(viewport.height * 0.76, 2.0));

      // 9. Save custom height (~0.84) then pull top handle all the way down past min + 64px to dismiss
      //    without overwriting the saved height.
      await smoothDrag(topHandle, const Offset(0, -60.8), kind: PointerDeviceKind.touch);
      final savedBeforeDismiss = container.read(Preferences.liveConnectionsSheetHeight)!;
      expect(savedBeforeDismiss, closeTo(0.84, 0.02));

      await smoothDrag(topHandle, const Offset(0, 520), kind: PointerDeviceKind.touch);
      expect(boxFinder, findsNothing);
      expect(container.read(Preferences.liveConnectionsSheetHeight), closeTo(savedBeforeDismiss, 1e-6));
    },
  );
}

class _StubStatsNotifier extends StatsNotifier {
  @override
  Stream<SystemInfo> build() => Stream.value(
        SystemInfo(
          uplink: Int64(12288),
          downlink: Int64(1572864),
        ),
      );
}

class _StubHighDelayActiveProxy extends ActiveProxyNotifier {
  @override
  AsyncValue<OutboundInfo> build() => AsyncData(
        OutboundInfo(
          tag: 'Tokyo 01',
          urlTestDelay: 1850,
        ),
      );
}
