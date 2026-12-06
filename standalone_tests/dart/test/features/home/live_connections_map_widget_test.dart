import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/core/widget/ambient_motion.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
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

    // Tap Copy -> inline Copied confirmation
    await tester.tap(find.byKey(const ValueKey('live_conn_copy_conn-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Copied'), findsOneWidget);
    // Advance past 1.5s copy reset timer so no pending timer remains
    await tester.pump(const Duration(seconds: 2));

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
}
