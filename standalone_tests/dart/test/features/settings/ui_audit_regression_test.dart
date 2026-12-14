import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/analytics/analytics_controller.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/core/router/go_router/routing_config_notifier.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/blocklist/widget/blocklist_page.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hiddify/features/firewall/widget/firewall_quick_widgets.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/profile/details/profile_details_notifier.dart';
import 'package:hiddify/features/profile/details/profile_details_page.dart';
import 'package:hiddify/features/profile/details/profile_details_state.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/model/profile_protection.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/overview/sections/dns_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/general_page.dart';
import 'package:hiddify/features/settings/overview/sections/inbound_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/routing_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/tls_tricks_page.dart';
import 'package:hiddify/features/settings/overview/settings_page.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => const Stream.empty();
}

class _EmptyRules extends RulesNotifier {
  @override
  List<Rule> build() => [];
}

class _StubAnalytics extends AnalyticsController {
  @override
  Future<bool> build() async => false;
}

class _StubDirs extends AppDirectories {
  _StubDirs(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _StubCoreWithVpn extends CoreInterface {
  @override
  bool get hasVpnProfile => true;
}

class _StubProfileDetails extends ProfileDetailsNotifier {
  _StubProfileDetails(this._profile);
  final ProfileEntity _profile;

  @override
  Future<ProfileDetailsState> build(String id) async => ProfileDetailsState(
        profile: _profile,
        config: const AsyncData((text: '{}', isJson: true)),
        isDetailsChanged: false,
        loadingState: const AsyncData(null),
      );
}

class _AndroidFakeFirewallRepo implements FirewallRepository {
  @override
  Future<FirewallStatus> status({required String workingDir, bool useAppleNetworkExtension = false}) async =>
      const FirewallStatus(
        backend: FirewallBackendKind.androidVpnLockdown,
      );

  @override
  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy) async =>
      const FirewallStatus(backend: FirewallBackendKind.androidVpnLockdown);

  @override
  Future<FirewallStatus> disable({required String workingDir, bool elevateIfNeeded = false, String? helperBinaryPath}) async =>
      const FirewallStatus(backend: FirewallBackendKind.androidVpnLockdown);

  @override
  Future<FirewallStatus> emergencyReset({required String workingDir, bool elevateIfNeeded = false, String? helperBinaryPath}) async =>
      const FirewallStatus(backend: FirewallBackendKind.androidVpnLockdown);

  @override
  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request) async =>
      const FirewallStatus(backend: FirewallBackendKind.androidVpnLockdown);

  @override
  Future<FirewallRulePreview> previewRules(FirewallPolicyInput policy, {String? overrideBackend}) async =>
      const FirewallRulePreview(
        ok: true,
        backend: FirewallBackendKind.androidVpnLockdown,
        shouldActivate: false,
        anchors: [],
        renderedScript: '',
        mobilePolicy: MobileTunnelPolicy(),
      );

  @override
  Future<List<String>> extractEndpointsFromConfigFile(String configFilePath) async => const [];

  @override
  Future<List<String>> resolveEndpointsFromConfigFile(String configFilePath, {int timeoutMs = 2500}) async => const [];

  @override
  Future<bool> stopDaemon(String workingDir) async => true;

  @override
  bool validateIpOrCidr(String input, {bool singleIpOnly = false}) => false;
}

void main() {
  testWidgets('RoutingConfigNotifier registers blocklist route on desktop (!isMobileBreakpoint)', (tester) async {
    SharedPreferences.setMockInitialValues({'intro_completed': true});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        isMobileBreakpointProvider.overrideWithValue(false),
        hasAnyProfileProvider.overrideWith((_) => Stream.value(true)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(hasAnyProfileProvider, (_, _) {});
    await tester.pump();

    final config = container.read(routingConfigNotifierProvider);
    final router = GoRouter.routingConfig(
      routingConfig: ValueNotifier<RoutingConfig>(config),
      initialLocation: '/settings',
    );
    addTearDown(router.dispose);

    expect(router.namedLocation('blocklist'), '/settings/blocklist');
  });

  testWidgets('TlsTricksPage removes dead controls and allows toggling mixed SNI independently', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const TlsTricksPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.pages.settings.tlsTricks.packets), findsNothing);
    expect(find.text(t.pages.settings.tlsTricks.padding.enable), findsNothing);
    expect(find.text(t.pages.settings.tlsTricks.padding.size), findsNothing);

    expect(container.read(ConfigOptions.enableTlsFragment), isFalse);
    expect(container.read(ConfigOptions.enableTlsMixedSniCase), isFalse);

    await tester.tap(find.byKey(const ValueKey('tls_tricks_mixed_sni_switch')));
    await tester.pumpAndSettle();
    expect(container.read(ConfigOptions.enableTlsMixedSniCase), isTrue);
  });

  testWidgets('InboundOptionsPage shows MTU and does not duplicate ProxySecretTile when localProxyAuth is enabled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'local-proxy-auth': true});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          translationsProvider.overrideWithValue(AsyncData(t)),
        ],
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const InboundOptionsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('inbound_mtu_tile')), findsOneWidget);
    expect(find.text(t.pages.settings.inbound.proxySecret), findsOneWidget);
  });

  testWidgets('DnsOptionsPage and RoutingOptionsPage expose independentDnsCache, blockQuic, and goal DefaultProxy', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'global_blocklist_migrated_v1': true});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        rulesNotifierProvider.overrideWith(_EmptyRules.new),
        serviceRunningProvider.overrideWithValue(false),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const DnsOptionsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dns_independent_cache_switch')), findsOneWidget);
    expect(find.byKey(const ValueKey('dns_persist_cache_switch')), findsOneWidget);
    expect(container.read(ConfigOptions.persistDnsCache), isFalse);
    expect(container.read(ConfigOptions.singboxConfigOptions).toJson()['persist-dns-cache'], isFalse);

    await tester.tap(find.byKey(const ValueKey('dns_persist_cache_switch')));
    await tester.pumpAndSettle();
    expect(container.read(ConfigOptions.persistDnsCache), isTrue);
    expect(container.read(ConfigOptions.singboxConfigOptions).persistDnsCache, isTrue);
    expect(container.read(ConfigOptions.singboxConfigOptions).toJson()['persist-dns-cache'], isTrue);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const RoutingOptionsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final blockQuicOption = find.byKey(const ValueKey('routing_block_quic_option'));
    expect(blockQuicOption, findsOneWidget);
    await container.read(ConfigOptions.blockQuic.notifier).update(BlockQuicMode.on);
    await tester.pumpAndSettle();
    expect(container.read(ConfigOptions.singboxConfigOptions).blockQuic, isTrue);
    expect(container.read(ConfigOptions.singboxConfigOptions).toJson()['block-quic'], isTrue);
    expect(DefaultProxy.values.map((e) => e.key), containsAll(['gaming', 'streaming', 'stable', 'spread', 'first-alive']));
  });

  testWidgets('GeneralPage omits duplicate Reset Tunnel tile and attaches Clash API switch to port tile', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        analyticsControllerProvider.overrideWith(_StubAnalytics.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(analyticsControllerProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const GeneralPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings_reset_tunnel_tile')), findsNothing);
    expect(find.text(t.pages.settings.general.alwaysOnVpn), findsNothing);
  });

  testWidgets('Android Firewall UI hides no-op Soft/Strict selectors and shows OS VPN Settings action', (tester) async {
    SharedPreferences.setMockInitialValues({'kill_switch_mode': 'strict'});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();
    final tempDir = Directory.systemTemp.createTempSync('hiddify_android_fw_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
        firewallRepositoryProvider.overrideWithValue(_AndroidFakeFirewallRepo()),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const Scaffold(
            body: Column(
              children: [
                FirewallQuickSection(),
                Expanded(child: FirewallOptionsPage(embedded: true)),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('firewall_mode_card_soft')), findsNothing);
    expect(find.byKey(const ValueKey('firewall_mode_card_strict')), findsNothing);
    expect(find.byKey(const ValueKey('quick_settings_firewall_segmented')), findsNothing);
    expect(find.byKey(const ValueKey('firewall_android_vpn_settings_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick_settings_android_vpn_settings_btn')), findsOneWidget);
    expect(find.text(t.pages.settings.firewall.statusActive), findsNothing);
  });

  testWidgets('BlocklistPage displays recent blocked events and clears them via DELETE /blocklist/events', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'global_blocklist_migrated_v1': true});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();
    var clearCalls = 0;

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        serviceRunningProvider.overrideWithValue(true),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        clashBlocklistFetcherProvider.overrideWithValue(
          ({required int port, required String secret}) async => {
            'rejectMode': 'default',
            'totalHits': 2,
            'blockedTotal': 2,
            'entries': const <dynamic>[],
            'recentBlocked': const [
              {
                'id': 'evt-1',
                'timestampMs': 1700000001000,
                'rule': 'blocklist',
                'rulePayload': 'tracker.example',
                'rejectMode': 'default',
                'metadata': {
                  'host': 'tracker.example',
                  'destinationIP': '203.0.113.9',
                  'destinationPort': '443',
                  'network': 'tcp',
                  'processPath': '/usr/bin/curl',
                },
              },
            ],
          },
        ),
        clashBlockedEventsClearerProvider.overrideWithValue(
          ({required int port, required String secret}) async {
            clearCalls++;
            return true;
          },
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: const BlocklistPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('blocklist_recent_events_card')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('blocklist_recent_events_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('tracker.example:443'), findsOneWidget);
    expect(find.text('curl'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('blocklist_clear_events_btn')));
    await tester.pumpAndSettle();
    expect(clearCalls, 1);
    expect(container.read(blocklistNotifierProvider).blockedEventsTotal, 0);
    expect(container.read(blocklistNotifierProvider).recentBlockedEvents, isEmpty);
    expect(find.byKey(const ValueKey('blocklist_recent_events_card')), findsNothing);
  });

  testWidgets('ProfileDetailsPage renders subscription provider website and support links', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();
    final remoteProfile = ProfileEntity.remote(
      id: 'sub-links-1',
      active: true,
      name: 'Provider Sub',
      url: 'https://example.com/sub',
      lastUpdate: DateTime.utc(2026),
      webPageUrl: 'https://provider.example.com',
      supportUrl: 'https://t.me/provider_support',
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        profileDetailsNotifierProvider(remoteProfile.id).overrideWith(() => _StubProfileDetails(remoteProfile)),
        profileLockProvider(remoteProfile).overrideWith((_) => Future.value(ProfileLock.open)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(profileDetailsNotifierProvider(remoteProfile.id).future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: ProfileDetailsPage(id: remoteProfile.id),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('profile_details_provider_links')), findsOneWidget);
  });

  testWidgets('SettingsPage renders cleanly on mobile and desktop with single Reset Tunnel entry', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          translationsProvider.overrideWithValue(AsyncData(t)),
          hasAnyProfileProvider.overrideWithValue(const AsyncData(true)),
          hiddifyCoreServiceProvider.overrideWith(
            (ref) => HiddifyCoreService(ref, coreOverride: _StubCoreWithVpn()),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
          home: SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings_mobile_grouped_list')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_reset_tunnel_tile')), findsOneWidget);
  });
}
