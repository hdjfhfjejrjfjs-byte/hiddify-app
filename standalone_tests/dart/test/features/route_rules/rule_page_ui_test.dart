import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/route_rules/overview/rule_page.dart';
import 'package:hiddify/features/route_rules/widget/outbound_badge.dart';
import 'package:hiddify/features/route_rules/widget/setting_detail_chips.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestDirectories extends AppDirectories {
  _TestDirectories(this.dir);

  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('rule_page_ui_test');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<ProviderContainer> createContainer({
    AppLocale locale = AppLocale.en,
    Region region = Region.cn,
    List<Rule>? savedRules,
  }) async {
    SharedPreferences.setMockInitialValues({'region': region.name});
    if (savedRules != null) {
      for (var i = 0; i < savedRules.length; i++) {
        savedRules[i].listOrder = i;
      }
      File('${dir.path}/route_rule.proto').writeAsBytesSync(RouteRule(rules: savedRules).writeToBuffer());
    }
    final container = ProviderContainer(
      overrides: [
        appDirectoriesProvider.overrideWith(() => _TestDirectories(dir)),
        translationsProvider.overrideWith((ref) => locale.build()),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appDirectoriesProvider.future);
    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    container.listen(rulesNotifierProvider, (_, _) {});
    return container;
  }

  Future<void> pumpRulePage(
    WidgetTester tester,
    ProviderContainer container, {
    int? orderId,
    Size size = const Size(980, 760),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final darkTheme = ThemeData.dark(useMaterial3: true).copyWith(
      extensions: const [AppSemanticColors.dark],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: darkTheme,
          home: RulePage(ruleListOrder: orderId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('shortenRuleSetUrl', () {
    test('extracts filename without .srs/.json and drops redundant host prefix', () {
      expect(
        shortenRuleSetUrl('https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geosite-category-ads-all.srs'),
        'geosite-category-ads-all',
      );
      expect(
        shortenRuleSetUrl('https://example.com/rules/custom-list.json'),
        'custom-list',
      );
      expect(
        shortenRuleSetUrl('https://rules.example.org/'),
        'rules.example.org',
      );
      expect(
        shortenRuleSetUrl('a_very_long_non_url_identifier_that_exceeds_limit'),
        'a_very_long_n…xceeds_limit',
      );
    });
  });

  group('RulePage UI', () {
    testWidgets(
      'built-in blockAds renders localized title, semantic badge, clean chips, and collapses empty fields',
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
      (tester) async {
        final container = (await tester.runAsync(createContainer))!;
      final rules = container.read(rulesNotifierProvider);
      final blockAds = rules.firstWhere((r) => r.name == BuiltinRule.blockAds.key);

      await pumpRulePage(tester, container, orderId: blockAds.listOrder);

      // Localized name shown in AppBar + Name field; raw internal key never leaked
      expect(find.text('Ads and malware'), findsNWidgets(2));
      expect(find.text('builtin:blockAds'), findsNothing);

      // Upfront read-only banner + built-in badge + duplicate CTA + semantic outbound badge
      expect(find.byKey(const ValueKey('rule_readonly_banner')), findsOneWidget);
      expect(find.text('Built-in rule'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule_duplicate_btn')), findsOneWidget);
      expect(find.byType(OutboundStatusBadge), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);

      // Clean rule-set chip labels without raw.git.../ prefix + Tooltip with full URL
      expect(find.text('geosite-category-ads-all'), findsOneWidget);
      expect(find.textContaining('raw.git'), findsNothing);
      final chipTooltips = tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message).toList();
      expect(
        chipTooltips,
        contains('https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geosite-category-ads-all.srs'),
      );

      // Unconfigured fields collapsed by default (13 empty/default fields on blockAds)
      expect(find.byKey(const ValueKey('rule_toggle_empty_fields_btn')), findsOneWidget);
      expect(find.text('Show 13 unconfigured conditions'), findsOneWidget);
      expect(find.text('Package names'), findsNothing);
      expect(find.text('Not available on this platform'), findsNothing);

      // Expanding reveals the grouped empty sections cleanly
      await tester.tap(find.byKey(const ValueKey('rule_toggle_empty_fields_btn')));
      await tester.pumpAndSettle();

      expect(find.text('Hide unconfigured conditions'), findsOneWidget);
      expect(find.text('Apps & processes'), findsOneWidget);
      expect(find.text('Available only in TUN mode'), findsOneWidget);
      expect(find.text('Package names'), findsOneWidget);
    });

    testWidgets(
      'desktop chip scroll button stays strictly aligned inside the 16px inset viewport',
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
      (tester) async {
        final container = (await tester.runAsync(createContainer))!;
      final rules = container.read(rulesNotifierProvider);
      final blockAds = rules.firstWhere((r) => r.name == BuiltinRule.blockAds.key);

      // Narrow width ensures horizontal chip list overflows and shows the right ScrollBtn
      await pumpRulePage(tester, container, orderId: blockAds.listOrder, size: const Size(520, 760));

      final chipsFinder = find.byType(SettingDetailChips<String>);
      final scrollBtnFinder = find.byType(ScrollBtn);
      expect(chipsFinder, findsOneWidget);
      expect(scrollBtnFinder, findsOneWidget);

      final chipsRect = tester.getRect(chipsFinder);
      final btnRect = tester.getRect(scrollBtnFinder);
      // ScrollBtn must stay strictly inside horizontalInset (16px) of SettingDetailChips
      expect(btnRect.right, lessThanOrEqualTo(chipsRect.right - 16.0 + 0.5));
      expect(btnRect.left, greaterThanOrEqualTo(chipsRect.left + 16.0 - 0.5));
    });

    testWidgets(
      'editable custom rule displays all sections directly and warns on mixed IP + domain',
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
      (tester) async {
        final custom = Rule(
          name: 'Custom Split',
          enabled: true,
          outbound: Outbound.proxy,
          ipCidrs: ['1.1.1.1/32'],
          domains: ['example.com'],
        );
        final container = (await tester.runAsync(() => createContainer(savedRules: [custom])))!;
      final rules = container.read(rulesNotifierProvider);
      final customRule = rules.firstWhere((r) => r.name == 'Custom Split');

      await pumpRulePage(tester, container, orderId: customRule.listOrder, size: const Size(980, 1400));

      expect(find.byKey(const ValueKey('rule_readonly_banner')), findsNothing);
      expect(find.byKey(const ValueKey('rule_toggle_empty_fields_btn')), findsNothing);
      expect(find.byKey(const ValueKey('rule_mixed_ip_domain_warning')), findsOneWidget);
      expect(find.text('Apps & processes'), findsOneWidget);
      expect(find.text('Network & ports'), findsOneWidget);
      expect(find.text('IP match'), findsOneWidget);
      expect(find.text('Domain match'), findsOneWidget);
      expect(find.byType(OutboundStatusBadge), findsOneWidget);
      expect(find.text('Proxy'), findsOneWidget);
    });

    testWidgets(
      'zh-CN built-in blockAds displays localized Chinese name, badge, and unconfigured toggle',
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
      (tester) async {
        final container = (await tester.runAsync(() => createContainer(locale: AppLocale.zhCn)))!;
        final rules = container.read(rulesNotifierProvider);
        final blockAds = rules.firstWhere((r) => r.name == BuiltinRule.blockAds.key);

        await pumpRulePage(tester, container, orderId: blockAds.listOrder);

        expect(find.text('builtin:blockAds'), findsNothing);
        expect(find.text('内置'), findsOneWidget);
        expect(find.text('拦截'), findsOneWidget);
        expect(find.text('展开其余 13 项未配置条件'), findsOneWidget);
      },
    );
  });
}
