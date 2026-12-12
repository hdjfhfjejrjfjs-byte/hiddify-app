import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/overview/settings_page.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubCoreWithVpnProfile extends CoreInterface {
  _StubCoreWithVpnProfile(this._hasProfile);
  final bool _hasProfile;

  @override
  bool get hasVpnProfile => _hasProfile;
}

void main() {
  Future<ProviderContainer> pumpSettings(
    WidgetTester tester, {
    required Size size,
    bool hasProfile = true,
    bool hasVpnProfile = true,
    String initialLocation = '/settings',
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        hasAnyProfileProvider.overrideWith((_) => Stream.value(hasProfile)),
        hiddifyCoreServiceProvider.overrideWith(
          (ref) => HiddifyCoreService(ref, coreOverride: _StubCoreWithVpnProfile(hasVpnProfile)),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.listen(sharedPreferencesProvider, (_, _) {});
    container.listen(translationsProvider, (_, _) {});
    container.listen(hasAnyProfileProvider, (_, _) {});
    await tester.runAsync(() => container.read(sharedPreferencesProvider.future));
    await tester.runAsync(() => container.read(translationsProvider.future));
    await tester.runAsync(() => container.read(hasAnyProfileProvider.future));
    await tester.pump();

    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          name: 'settings',
          path: '/settings',
          builder: (_, state) => SettingsPage(section: state.uri.queryParameters['section']),
          routes: [
            GoRoute(name: 'general', path: 'general', builder: (_, _) => const Scaffold(body: Text('GENERAL_SUB'))),
            GoRoute(
              name: 'chainOptions',
              path: 'chain-options',
              builder: (_, _) => const Scaffold(body: Text('CHAIN_SUB')),
            ),
            GoRoute(
              name: 'routingOptions',
              path: 'routing-options',
              builder: (_, _) => const Scaffold(body: Text('ROUTING_SUB')),
            ),
            GoRoute(name: 'dnsOptions', path: 'dns-options', builder: (_, _) => const Scaffold(body: Text('DNS_SUB'))),
            GoRoute(
              name: 'inboundOptions',
              path: 'inbound-options',
              builder: (_, _) => const Scaffold(body: Text('INBOUND_SUB')),
            ),
            GoRoute(name: 'tlsTricks', path: 'tls-tricks', builder: (_, _) => const Scaffold(body: Text('TLS_SUB'))),
            GoRoute(name: 'profiles', path: 'profiles', builder: (_, _) => const Scaffold(body: Text('PROFILES_SUB'))),
            GoRoute(name: 'logs', path: 'logs', builder: (_, _) => const Scaffold(body: Text('LOGS_SUB'))),
            GoRoute(name: 'about', path: 'about', builder: (_, _) => const Scaffold(body: Text('ABOUT_SUB'))),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    final appTheme = AppTheme(AppThemeMode.system, 'en');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: appTheme.lightTheme(null),
          darkTheme: appTheme.darkTheme(null),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('mobile (<600px) renders clean grouped drill-down list including Reset VPN profile', (tester) async {
    await pumpSettings(tester, size: const Size(390, 844));

    expect(find.byKey(const ValueKey('settings_mobile_grouped_list')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_reset_tunnel_tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_mobile_tile_general')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_mobile_tile_chain')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings_mobile_tile_profiles')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const ValueKey('settings_mobile_tile_profiles')), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings_mobile_tile_general')),
      -120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('settings_mobile_tile_general')));
    await tester.pumpAndSettle();
    expect(find.text('GENERAL_SUB'), findsOneWidget);
  });

  testWidgets('narrow desktop/tablet pane (<540px content width) degrades gracefully with zero overflow', (
    tester,
  ) async {
    // 620px total width >= 600px (non-mobile), wrapped in a 240px sidebar模拟 -> 380px pane (<540px)
    tester.view.physicalSize = const Size(620, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        hasAnyProfileProvider.overrideWith((_) => Stream.value(true)),
        hiddifyCoreServiceProvider.overrideWith(
          (ref) => HiddifyCoreService(ref, coreOverride: _StubCoreWithVpnProfile(true)),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(sharedPreferencesProvider, (_, _) {});
    container.listen(translationsProvider, (_, _) {});
    container.listen(hasAnyProfileProvider, (_, _) {});
    await tester.runAsync(() => container.read(sharedPreferencesProvider.future));
    await tester.runAsync(() => container.read(translationsProvider.future));
    await tester.runAsync(() => container.read(hasAnyProfileProvider.future));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Row(
            children: [
              const SizedBox(width: 240),
              Expanded(child: SettingsPage(section: 'warp')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings_reset_tunnel_chip')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const ValueKey('settings_reset_tunnel_chip')), findsOneWidget);
  });

  testWidgets('desktop split aligns detail title flush with detail card and uses filled shield icon', (
    tester,
  ) async {
    await pumpSettings(tester, size: const Size(1000, 720), initialLocation: '/settings?section=dns');

    final titleRect = tester.getRect(find.byKey(const ValueKey('settings_desktop_detail_title')));
    final cardRect = tester.getRect(find.byKey(const ValueKey('settings_desktop_detail_card')));
    expect((titleRect.left - cardRect.left).abs(), lessThan(0.5));
    expect(find.byIcon(Icons.shield_rounded), findsOneWidget);
    expect(find.byIcon(Icons.shield_outlined), findsNothing);
  });
}
