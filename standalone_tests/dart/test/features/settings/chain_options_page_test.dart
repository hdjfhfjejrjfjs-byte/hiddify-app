import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/overview/profiles_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/overview/sections/chain_options_page.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _sampleProfile = ProfileEntity.remote(
  id: 'p-main',
  active: true,
  name: 'VPN3-Trojan',
  url: 'https://example.com/sub',
  lastUpdate: DateTime(2026),
);

class _StubActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => Stream.value(_sampleProfile);
}

class _StubProfilesNotifier extends ProfilesNotifier {
  @override
  Stream<List<ProfileEntity>> build() => Stream.value([_sampleProfile]);
}

void main() {
  late Translations zhTranslations;
  late SharedPreferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'locale': AppLocale.zhCn.name});
    prefs = await SharedPreferences.getInstance();
    zhTranslations = await AppLocale.zhCn.build();
  });

  testWidgets('ChainOptionsPage displays scientifically ordered topology and progressive disclosure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 820);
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
    final appTheme = AppTheme(AppThemeMode.system, 'zh');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: appTheme.lightTheme(null),
          darkTheme: appTheme.darkTheme(null),
          themeMode: ThemeMode.dark,
          home: const Scaffold(body: ChainOptionsPage(embedded: true)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 1. Default OFF: App -> Main Proxy -> Target Web; engine selector hidden (progressive disclosure)
    expect(container.read(ConfigOptions.chainStatus), ChainStatus.off);
    expect(find.byKey(const ValueKey('topology_node_app')), findsOneWidget);
    expect(find.byKey(const ValueKey('topology_node_main_proxy')), findsOneWidget);
    expect(find.byKey(const ValueKey('topology_node_internet')), findsOneWidget);
    expect(find.byKey(const ValueKey('topology_node_unblocker_hop')), findsNothing);
    expect(find.byKey(const ValueKey('topology_node_extra_hop')), findsNothing);
    expect(find.byKey(const ValueKey('chain_engine_card_warp')), findsNothing);

    final cardRect = tester.getRect(find.byKey(const ValueKey('chain_topology_hero_card')));
    final appRect0 = tester.getRect(find.byKey(const ValueKey('topology_node_app')));
    final mainRect0 = tester.getRect(find.byKey(const ValueKey('topology_node_main_proxy')));
    final webRect0 = tester.getRect(find.byKey(const ValueKey('topology_node_internet')));
    expect(appRect0.center.dx, lessThan(mainRect0.center.dx));
    expect(mainRect0.center.dx, lessThan(webRect0.center.dx));
    // All nodes share uniform height, endpoints are symmetric, and middle proxy sits dead-center across full width.
    expect(appRect0.height, closeTo(mainRect0.height, 0.5));
    expect(webRect0.height, closeTo(mainRect0.height, 0.5));
    expect(appRect0.width, closeTo(webRect0.width, 0.5));
    expect(mainRect0.center.dx, closeTo(cardRect.center.dx, 1.0));
    expect(appRect0.left - cardRect.left, closeTo(cardRect.right - webRect0.right, 1.0));

    // All 3 mode cards align their titles on the exact same vertical baseline
    final offTitleY = tester.getTopLeft(find.text(zhTranslations.pages.settings.chain.overview.directTitle)).dy;
    final unbTitleY = tester.getTopLeft(find.text(zhTranslations.pages.settings.chain.overview.unblockerTitle)).dy;
    final extTitleY = tester.getTopLeft(find.text(zhTranslations.pages.settings.chain.overview.extraTitle)).dy;
    expect(offTitleY, closeTo(unbTitleY, 0.5));
    expect(offTitleY, closeTo(extTitleY, 0.5));

    // 2. Tap Unblocker: App -> Unblocker (Hop 1) -> Main Proxy (Hop 2) -> Target Web!
    await tester.tap(find.byKey(const ValueKey('chain_mode_card_unblocker')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(container.read(ConfigOptions.chainStatus), ChainStatus.unblocker);
    expect(find.byKey(const ValueKey('topology_node_unblocker_hop')), findsOneWidget);
    expect(find.byKey(const ValueKey('chain_engine_card_warp')), findsOneWidget);

    final appX1 = tester.getCenter(find.byKey(const ValueKey('topology_node_app'))).dx;
    final unbX1 = tester.getCenter(find.byKey(const ValueKey('topology_node_unblocker_hop'))).dx;
    final mainX1 = tester.getCenter(find.byKey(const ValueKey('topology_node_main_proxy'))).dx;
    expect(appX1, lessThan(unbX1));
    expect(unbX1, lessThan(mainX1));

    // Switch engine to WARP and verify WARP options appear
    await tester.tap(find.byKey(const ValueKey('chain_engine_card_warp')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(container.read(ConfigOptions.unblockerMode), ChainMode.warp);

    // 3. Tap Extra Security: App -> Main Proxy (Hop 1) -> Extra Security (Hop 2) -> Target Web!
    await tester.tap(find.byKey(const ValueKey('chain_mode_card_extraSecurity')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(container.read(ConfigOptions.chainStatus), ChainStatus.extraSecurity);
    expect(find.byKey(const ValueKey('topology_node_extra_hop')), findsOneWidget);
    expect(find.byKey(const ValueKey('topology_node_unblocker_hop')), findsNothing);

    final appX2 = tester.getCenter(find.byKey(const ValueKey('topology_node_app'))).dx;
    final mainX2 = tester.getCenter(find.byKey(const ValueKey('topology_node_main_proxy'))).dx;
    final extraX2 = tester.getCenter(find.byKey(const ValueKey('topology_node_extra_hop'))).dx;
    expect(appX2, lessThan(mainX2));
    expect(mainX2, lessThan(extraX2));

    // 4. Verify narrow 375px phone layout renders cleanly without layout overflow
    tester.view.physicalSize = const Size(375, 812);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
  });
}
