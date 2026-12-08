import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/overview/profiles_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/settings/overview/sections/chain_options_page.dart';
import 'package:hiddify/features/settings/overview/settings_page.dart';
import 'package:hiddify/features/stats/notifier/stats_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _iosSampleProfile = ProfileEntity.remote(
  id: 'ios-prof-1',
  active: true,
  name: '极速云 Pro · 全球专线',
  url: 'https://example.com/ios-sub',
  lastUpdate: DateTime(2026),
);

class _StubActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => Stream.value(_iosSampleProfile);
}

class _StubProfilesNotifier extends ProfilesNotifier {
  @override
  Stream<List<ProfileEntity>> build() => Stream.value([_iosSampleProfile]);
}

class _StubConnectedNotifier extends ConnectionNotifier {
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Connected());
}

class _StubStatsNotifier extends StatsNotifier {
  @override
  Stream<SystemInfo> build() => Stream.value(SystemInfo.create());
}

class _StubMainOutbounds extends MainOutboundsNotifier {
  _StubMainOutbounds(this.list);
  final OutboundGroupList list;

  @override
  Stream<OutboundGroupList> build() => Stream.value(list);
}

class _StubProxiesOverview extends ProxiesOverviewNotifier {
  _StubProxiesOverview(this.group);
  final OutboundGroup? group;

  @override
  Stream<OutboundGroup?> build() => Stream.value(group);
}

void main() {
  late Translations zhTranslations;
  late SharedPreferences prefs;

  setUpAll(() async {
    await WorldVectorMapData.load();
    SharedPreferences.setMockInitialValues({'locale': AppLocale.zhCn.name});
    prefs = await SharedPreferences.getInstance();
    zhTranslations = await AppLocale.zhCn.build();
  });

  test('AppTheme enforces start-aligned AppBar titles across Light, Dark, and OLED on iOS', () {
    for (final mode in [AppThemeMode.light, AppThemeMode.dark, AppThemeMode.black]) {
      final theme = mode == AppThemeMode.light
          ? AppTheme(mode, '').lightTheme(null)
          : AppTheme(mode, '').darkTheme(null);
      expect(theme.appBarTheme.centerTitle, isFalse);
      expect(theme.appBarTheme.scrolledUnderElevation, 0);
      expect(theme.appBarTheme.surfaceTintColor, Colors.transparent);
    }
  });

  testWidgets('SettingsPage on iPhone 16 Pro (393x852) opens inline-expandable top-right menu & honors section param', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(zhTranslations)),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        hasAnyProfileProvider.overrideWith((_) => Stream.value(true)),
        profilesNotifierProvider.overrideWith(_StubProfilesNotifier.new),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(hasAnyProfileProvider.future);
    final appTheme = AppTheme(AppThemeMode.dark, '');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: appTheme.darkTheme(null).copyWith(platform: TargetPlatform.iOS),
          home: SettingsPage(section: 'warp'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Verify section='warp' automatically selects the Chain category on mobile SettingsPage
    expect(find.byKey(const ValueKey('chain_topology_hero_card')), findsOneWidget);

    // Tap top-right ⋮ menu button
    final menuBtn = find.byKey(const ValueKey('settings_options_menu_button'));
    expect(menuBtn, findsOneWidget);
    await tester.tap(menuBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final importToggle = find.byKey(const ValueKey('settings_menu_import_toggle'));
    final exportToggle = find.byKey(const ValueKey('settings_menu_export_toggle'));
    final resetBtn = find.byKey(const ValueKey('settings_menu_reset_button'));
    expect(importToggle, findsOneWidget);
    expect(exportToggle, findsOneWidget);
    expect(resetBtn, findsOneWidget);
    expect(find.byKey(const ValueKey('settings_menu_import_clipboard')), findsNothing);

    // Expand Import inline -> verify child items appear inside 393px screen bounds
    await tester.tap(importToggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final impClip = find.byKey(const ValueKey('settings_menu_import_clipboard'));
    final impFile = find.byKey(const ValueKey('settings_menu_import_file'));
    expect(impClip, findsOneWidget);
    expect(impFile, findsOneWidget);
    expect(tester.getRect(impClip).left, greaterThanOrEqualTo(0));
    expect(tester.getRect(impClip).right, lessThanOrEqualTo(393));

    // Expand Export inline -> Import collapses and all 4 Export items render cleanly
    await tester.tap(exportToggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('settings_menu_import_clipboard')), findsNothing);
    expect(find.byKey(const ValueKey('settings_menu_export_anon_clip')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_menu_export_all_file')), findsOneWidget);
  });

  testWidgets('ChainOptionsPage on iPhone SE (375x685) renders engine cards side-by-side without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 685);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(zhTranslations)),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        profilesNotifierProvider.overrideWith(_StubProfilesNotifier.new),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    final appTheme = AppTheme(AppThemeMode.dark, '');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: appTheme.darkTheme(null).copyWith(platform: TargetPlatform.iOS),
          home: const Scaffold(body: ChainOptionsPage(embedded: true)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('chain_mode_card_extraSecurity')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final psiRect = tester.getRect(find.byKey(const ValueKey('chain_engine_card_psiphon')));
    final warpRect = tester.getRect(find.byKey(const ValueKey('chain_engine_card_warp')));

    // Verify selectable engine cards sit side-by-side on the same row within 375px
    expect((psiRect.top - warpRect.top).abs(), lessThan(1.0));
    expect(psiRect.left, lessThan(warpRect.left));
    expect(warpRect.right, lessThanOrEqualTo(375.0));
    expect(tester.takeException(), isNull);

    // Reset shared mock prefs back to off for subsequent tests
    await tester.tap(find.byKey(const ValueKey('chain_mode_card_off')));
    await tester.pump();
  });

  testWidgets('HomeGeoIpMap on iPhone SE (375x685) clamps exit HUD card within viewport when panned to edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 685);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final edgeNode = OutboundInfo(
      tag: '🇺🇸 US - Ultra Long Enterprise Dedicated CN2 GIA Node 001 § 0',
      tagDisplay: '🇺🇸 US - Ultra Long Enterprise Dedicated CN2 GIA Node 001',
      type: 'vless',
      urlTestDelay: 148,
      ipinfo: IpInfo(
        ip: '142.111.55.165',
        countryCode: 'US',
        city: 'Los Angeles',
        org: 'Zenlayer Global Network Inc',
        latitude: 34.05,
        longitude: -118.24,
      ),
    );
    final group = OutboundGroup(tag: 'select', selected: edgeNode.tag, selectable: true, items: [edgeNode]);
    final groupList = OutboundGroupList(items: [group]);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(zhTranslations)),
        connectionNotifierProvider.overrideWith(_StubConnectedNotifier.new),
        mainOutboundsNotifierProvider.overrideWith(() => _StubMainOutbounds(groupList)),
        proxiesOverviewNotifierProvider.overrideWith(() => _StubProxiesOverview(group)),
        activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
        statsNotifierProvider.overrideWith(_StubStatsNotifier.new),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    final appTheme = AppTheme(AppThemeMode.dark, '');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: appTheme.darkTheme(null).copyWith(platform: TargetPlatform.iOS),
          home: const Scaffold(body: SizedBox.expand(child: HomeGeoIpMap())),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    // Drag map far horizontally from upper-left open ocean area to push geographic pin near edge of 375px screen
    await tester.dragFrom(const Offset(40, 120), const Offset(240, 120));
    await tester.pump(const Duration(milliseconds: 350));

    final hudFinder = find.byKey(const ValueKey('home_exit_beacon_hud'));
    expect(hudFinder, findsOneWidget);
    final hudRect = tester.getRect(hudFinder);
    expect(hudRect.left, greaterThanOrEqualTo(10.0));
    expect(hudRect.right, lessThanOrEqualTo(365.0));
    expect(hudRect.bottom, lessThanOrEqualTo(685.0));
    expect(tester.takeException(), isNull);
  });
}
