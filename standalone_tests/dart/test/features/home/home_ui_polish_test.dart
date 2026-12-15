import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _IdleConnectionNotifier extends ConnectionNotifier {
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Disconnected());
}

class _FixedOriginGeoNotifier extends OriginGeoNotifier {
  _FixedOriginGeoNotifier(this.fixed);
  final OriginGeoInfo fixed;

  @override
  OriginGeoInfo? build() => fixed;
}

class _EmptyActiveProxyNotifier extends ActiveProxyNotifier {
  @override
  AsyncValue<OutboundInfo> build() => const AsyncLoading();
}

class _EmptyProxiesOverviewNotifier extends ProxiesOverviewNotifier {
  @override
  Stream<OutboundGroup?> build() => Stream.value(null);
}

class _FixedLocalePreferences extends LocalePreferences {
  _FixedLocalePreferences(this.locale);
  final AppLocale locale;

  @override
  AppLocale build() => locale;
}

void main() {
  group('formatPlaceLabel localization & deduplication', () {
    test('deduplicates city-state Singapore in Chinese and localizes known cities', () async {
      final mapData = await WorldVectorMapData.load();

      expect(
        formatPlaceLabel(countryCode: 'SG', langCode: 'zh', city: 'Singapore', mapData: mapData),
        '新加坡',
      );
      expect(
        formatPlaceLabel(countryCode: 'SG', langCode: 'en', city: 'Singapore', mapData: mapData),
        'Singapore',
      );
      expect(
        formatPlaceLabel(countryCode: 'JP', langCode: 'zh', city: 'Tokyo', mapData: mapData),
        '东京 · 日本',
      );
      expect(
        formatPlaceLabel(countryCode: 'JP', langCode: 'en', city: 'Tokyo', mapData: mapData),
        'Tokyo · Japan',
      );
    });
  });

  group('HomeGeoIpMap & overlays visual audit fixes', () {
    testWidgets('idle desktop map avoids center CTA labels and renders non-compact localized origin card', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final mapData = (await tester.runAsync(WorldVectorMapData.load))!;
      SharedPreferences.setMockInitialValues({'region': 'cn'});
      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
      final zh = (await tester.runAsync(() => AppLocale.zhCn.build()))!;

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => Future.value(zh)),
          localePreferencesProvider.overrideWith(() => _FixedLocalePreferences(AppLocale.zhCn)),
          connectionNotifierProvider.overrideWith(_IdleConnectionNotifier.new),
          activeProxyCardProvider.overrideWithValue(null),
          activeProxyNotifierProvider.overrideWith(_EmptyActiveProxyNotifier.new),
          proxiesOverviewNotifierProvider.overrideWith(_EmptyProxiesOverviewNotifier.new),
          activeProfileProxiesProvider.overrideWith((_) => const []),
          originGeoNotifierProvider.overrideWith(
            () => _FixedOriginGeoNotifier(
              const OriginGeoInfo(
                ip: '104.43.106.69',
                countryCode: 'SG',
                city: 'Singapore',
                org: 'Microsoft Corporation',
                latitude: 1.3521,
                longitude: 103.8198,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        await container.read(sharedPreferencesProvider.future);
        await container.read(translationsProvider.future);
      });

      final darkTheme = ThemeData.dark(useMaterial3: true).copyWith(
        extensions: const [AppSemanticColors.dark],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: darkTheme,
            home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Origin card on wide desktop uses non-compact layout and localized deduplicated Singapore label
      final hopPinFinder = find.byType(MapRouteHopPin);
      expect(hopPinFinder, findsOneWidget);
      final hopPin = tester.widget<MapRouteHopPin>(hopPinFinder);
      expect(hopPin.compact, isFalse);
      expect(find.text('新加坡'), findsOneWidget);
      expect(find.textContaining('Singapore'), findsNothing);
      expect(find.text('104.43.106.69 · Microsoft Corporation'), findsOneWidget);

      // VectorMapLabelsPainter receives BOTH center CTA avoidance rect AND upper origin card avoidance rect
      final labelPainters = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<VectorMapLabelsPainter>()
          .toList();
      expect(labelPainters, hasLength(1));
      final avoidRects = labelPainters.single.avoidRects;
      expect(avoidRects.length, greaterThanOrEqualTo(2));
      // Center CTA rect covers the middle of the 1000x680 viewport
      expect(avoidRects.any((r) => r.contains(const Offset(500, 340))), isTrue);
      // Pin card avoidance rect covers area above the origin pin's dot (Singapore)
      final pinRect = tester.getRect(hopPinFinder);
      expect(avoidRects.any((r) => r.overlaps(pinRect)), isTrue);
      expect(mapData.countries, isNotEmpty);
    });

    testWidgets('MapControlsOverlay renders inset rounded highlight for detached recenter button while keeping size', (
      tester,
    ) async {
      final darkTheme = ThemeData.dark(useMaterial3: true).copyWith(
        extensions: const [AppSemanticColors.dark],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: darkTheme,
          home: Scaffold(
            body: Center(
              child: MapControlsOverlay(
                detached: true,
                zoom: 1.5,
                touchFriendly: false,
                onZoomIn: () {},
                onZoomOut: () {},
                onRecenter: () {},
              ),
            ),
          ),
        ),
      );

      final recenterBtn = find.byKey(const ValueKey('map_recenter_btn'));
      expect(tester.getSize(recenterBtn), AppHudConst.desktopControlSize);

      final decoratedBoxes = tester
          .widgetList<DecoratedBox>(find.descendant(of: recenterBtn, matching: find.byType(DecoratedBox)))
          .map((w) => w.decoration)
          .whereType<BoxDecoration>()
          .where((d) => d.borderRadius == BorderRadius.circular(10))
          .toList();
      expect(decoratedBoxes, hasLength(1));
    });
  });
}
