import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/connection/data/connection_repository.dart';
import 'package:hiddify/features/connection/model/connection_failure.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_host_resolver.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/model/timed_domain_bypass.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/features/firewall/notifier/timed_domain_bypass_notifier.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hiddify/features/firewall/widget/firewall_quick_widgets.dart';
import 'package:hiddify/features/profile/data/profile_data_providers.dart';
import 'package:hiddify/features/profile/data/profile_path_resolver.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ControllableConnectionNotifier extends ConnectionNotifier {
  _ControllableConnectionNotifier(this.controller);
  final StreamController<ConnectionStatus> controller;

  @override
  Stream<ConnectionStatus> build() => controller.stream;
}

class _EmptyMainOutbounds extends MainOutboundsNotifier {
  @override
  Stream<OutboundGroupList> build() => Stream.value(OutboundGroupList());
}

class _StubAppDirectories extends AppDirectories {
  _StubAppDirectories(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _StubActiveProfile extends ActiveProfile {
  _StubActiveProfile([this.profile]);
  final ProfileEntity? profile;

  @override
  Stream<ProfileEntity?> build() => Stream.value(profile);
}

class _FakeFirewallRepository implements FirewallRepository {
  _FakeFirewallRepository({
    this.simulatedBackend = FirewallBackendKind.macosPf,
    this.simulatedLastError,
    this.failEmergencyReset = false,
  });

  final FirewallBackendKind simulatedBackend;
  String? simulatedLastError;
  bool failEmergencyReset;

  final List<FirewallPolicyInput> appliedPolicies = [];
  int disableCalls = 0;
  int stopDaemonCalls = 0;
  int resolveEndpointCalls = 0;
  int resetCalls = 0;

  @override
  Future<FirewallStatus> status({
    required String workingDir,
    bool useAppleNetworkExtension = false,
  }) async {
    return FirewallStatus(
      ok: simulatedLastError == null,
      backend: simulatedBackend,
      hasPrivilege: true,
      lastError: simulatedLastError,
    );
  }

  @override
  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy) async {
    appliedPolicies.add(policy);
    final shouldActivate = switch (policy.mode) {
      KillSwitchMode.off => false,
      KillSwitchMode.strict => true,
      KillSwitchMode.soft =>
        policy.phase != FirewallConnectionPhase.disconnected || !policy.userInitiatedDisconnect,
    };
    final enforcedStrictLockdown =
        policy.mode == KillSwitchMode.strict &&
        policy.phase == FirewallConnectionPhase.disconnected &&
        simulatedBackend.isDesktopHostFirewall;
    return FirewallStatus(
      ok: simulatedLastError == null,
      active: shouldActivate &&
          (simulatedBackend.isDesktopHostFirewall || policy.phase != FirewallConnectionPhase.disconnected),
      installedInKernel: shouldActivate && simulatedBackend.isDesktopHostFirewall,
      hasPrivilege: true,
      backend: simulatedBackend,
      mode: policy.mode,
      phase: policy.phase,
      strictLockdown: enforcedStrictLockdown,
      activeRuleCount: shouldActivate ? 14 : 0,
      allowedEndpoints: policy.allowedEndpoints,
      mobilePolicy: MobileTunnelPolicy(
        includeAllNetworks: policy.mode.isEnabled,
        excludeLocalNetworks: policy.allowLan,
        enforceRoutes: policy.dnsLeakProtection,
      ),
      lastError: simulatedLastError,
    );
  }

  @override
  Future<FirewallStatus> disable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async {
    disableCalls++;
    return FirewallStatus(backend: simulatedBackend, hasPrivilege: true);
  }

  @override
  Future<FirewallStatus> emergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async {
    resetCalls++;
    if (failEmergencyReset) {
      return FirewallStatus(
        ok: false,
        active: true,
        installedInKernel: true,
        strictLockdown: true,
        backend: simulatedBackend,
        mode: KillSwitchMode.strict,
        lastError: 'pfctl flush permission denied',
      );
    }
    return FirewallStatus(backend: simulatedBackend, hasPrivilege: true);
  }

  @override
  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request) async {
    final mode = KillSwitchMode.fromKey(request['configuredMode'] as String?);
    return FirewallStatus(
      active: mode == KillSwitchMode.strict && simulatedBackend.isDesktopHostFirewall,
      strictLockdown: mode == KillSwitchMode.strict && simulatedBackend.isDesktopHostFirewall,
      mode: mode,
      backend: simulatedBackend,
      hasPrivilege: true,
    );
  }

  @override
  Future<FirewallRulePreview> previewRules(
    FirewallPolicyInput policy, {
    String? overrideBackend,
  }) async {
    return FirewallRulePreview(
      ok: true,
      backend: simulatedBackend,
      shouldActivate: policy.mode.isEnabled,
      anchors: const [
        RuleAnchorPreview(
          name: '000.allowLoopback',
          description: 'Allow lo0',
          enabled: true,
          content: 'pass quick on lo0 all',
        ),
        RuleAnchorPreview(
          name: '310.blockDNS',
          description: 'Block DNS leaks',
          enabled: true,
          content: 'block return out quick proto { tcp, udp } to any port { 53, 853 }',
        ),
      ],
      renderedScript: 'pass quick on lo0 all\nblock return out quick all\n',
      mobilePolicy: const MobileTunnelPolicy(),
    );
  }

  @override
  Future<List<String>> extractEndpointsFromConfigFile(String configFilePath) async =>
      const <String>['203.0.113.88'];

  @override
  Future<List<String>> resolveEndpointsFromConfigFile(
    String configFilePath, {
    int timeoutMs = 2500,
  }) async {
    resolveEndpointCalls++;
    return const <String>['198.51.100.77', '203.0.113.88'];
  }

  @override
  Future<bool> stopDaemon(String workingDir) async {
    stopDaemonCalls++;
    return true;
  }

  @override
  bool validateIpOrCidr(String input, {bool singleIpOnly = false}) {
    return const RustFirewallRepository().validateIpOrCidr(input, singleIpOnly: singleIpOnly);
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hiddify_fw_dart_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('RustFirewallRepository FFI v11 roundtrip & broad CIDR rejection (< /4)', () async {
    const repo = RustFirewallRepository();
    expect(repo.validateIpOrCidr('192.168.1.0/24'), isTrue);
    expect(repo.validateIpOrCidr('10.0.0.0/8'), isTrue);
    expect(repo.validateIpOrCidr('2001:db8::1'), isTrue);
    expect(repo.validateIpOrCidr('0.0.0.0/0'), isFalse);
    expect(repo.validateIpOrCidr('128.0.0.0/1'), isFalse);
    expect(repo.validateIpOrCidr('64.0.0.0/2'), isFalse);
    expect(repo.validateIpOrCidr('8000::/1'), isFalse);
    expect(repo.validateIpOrCidr('2000::/3'), isFalse);
    expect(repo.validateIpOrCidr('0.0.0.5/8'), isFalse);
    expect(repo.validateIpOrCidr('::/0'), isFalse);
    expect(repo.validateIpOrCidr('not-an-ip'), isFalse);
    expect(repo.validateIpOrCidr('1.1.1.1/24', singleIpOnly: true), isFalse);

    final preview = await repo.previewRules(
      FirewallPolicyInput(
        workingDir: tempDir.path,
        mode: KillSwitchMode.soft,
        phase: FirewallConnectionPhase.connected,
        allowedEndpoints: const ['185.220.101.9'],
      ),
      overrideBackend: 'macos_pf',
    );
    expect(preview.ok, isTrue);
    expect(preview.backend, FirewallBackendKind.macosPf);
    expect(preview.renderedScript, contains('185.220.101.9/32'));
    expect(preview.renderedScript, contains('utun0, utun1'));
  });

  test('Single-flight coalescing, initial-failure unlock, mid-session drop lock, and app exit cleanup', () async {
    SharedPreferences.setMockInitialValues({'started_by_user': true});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final sampleProfile = LocalProfileEntity(
      id: 'prof-1',
      active: true,
      name: 'Test Node',
      lastUpdate: DateTime.utc(2026),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        profilePathResolverProvider.overrideWithValue(ProfilePathResolver(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(() => _StubActiveProfile(sampleProfile)),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(() async {
      await connCtrl.close();
      container.dispose();
    });

    await container.read(sharedPreferencesProvider.future);
    await container.read(appDirectoriesProvider.future);
    container.listen(connectionNotifierProvider, (_, _) {});
    container.listen(firewallNotifierProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // 1. Enabling Soft mode while already connected resolves domain endpoints automatically
    fakeRepo.appliedPolicies.clear();
    fakeRepo.resolveEndpointCalls = 0;
    await container.read(firewallNotifierProvider.notifier).setMode(KillSwitchMode.soft);
    expect(fakeRepo.appliedPolicies.length, 1);
    expect(fakeRepo.resolveEndpointCalls, 1);
    expect(fakeRepo.appliedPolicies.single.allowedEndpoints, containsAll(['1.1.1.1', '8.8.8.8', '198.51.100.77']));

    // Synchronous preference burst coalesces into a single applyPolicy pass
    fakeRepo.appliedPolicies.clear();
    unawaited(container.read(firewallNotifierProvider.notifier).setAllowLan(false));
    await container.read(firewallNotifierProvider.notifier).setBlockIpv6(false);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(fakeRepo.appliedPolicies.length, 1);
    expect(fakeRepo.appliedPolicies.single.allowLan, isFalse);
    expect(fakeRepo.appliedPolicies.single.blockIpv6, isFalse);

    // 2. AUDIT-04: prepareForConnect resolves domain endpoints before singbox.start
    final preConn = await container.read(firewallNotifierProvider.notifier).prepareForConnect(sampleProfile);
    expect(fakeRepo.resolveEndpointCalls, 2);
    expect(preConn.active, isTrue);
    expect(preConn.allowedEndpoints, containsAll(['198.51.100.77', '203.0.113.88']));

    // 3. AUDIT-07: Initial connection attempt fails BEFORE ever reaching Connected -> Soft MUST disarm!
    connCtrl.add(const Disconnected(ConnectionFailure.unexpected()));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(container.read(firewallNotifierProvider).active, isFalse);

    // 4. Now connect successfully -> Connected sets _wasConnectedInSession = true
    connCtrl.add(const Connecting());
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(firewallNotifierProvider).active, isTrue);

    connCtrl.add(const Connected());
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(container.read(firewallNotifierProvider).active, isTrue);
    expect(container.read(firewallNotifierProvider).phase, FirewallConnectionPhase.connected);

    // Mid-session unexpected drop -> Soft KillSwitch MUST stay active to prevent leaks!
    connCtrl.add(const Disconnected(ConnectionFailure.unexpected()));
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(container.read(firewallNotifierProvider).active, isTrue);

    // 5. AUDIT-08: Desktop graceful exit cleans up Soft rules + daemon WITHOUT clearing startedByUser
    container.read(firewallNotifierProvider.notifier).markAppExiting();
    await container.read(firewallNotifierProvider.notifier).prepareForAppExit(persistsTunnelAfterExit: false);
    expect(fakeRepo.disableCalls, 1);
    expect(fakeRepo.stopDaemonCalls, 1);
    expect(container.read(Preferences.startedByUser), isTrue);
  });

  testWidgets('FirewallOptionsPage, Strict dialog, lastError banner & HomeStrictLockdownBanner work end-to-end', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository(simulatedLastError: 'pfctl simulated warning');

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, 'en').lightTheme(null),
          home: const Scaffold(
            body: Column(
              children: [
                HomeStrictLockdownBanner(),
                Expanded(child: FirewallOptionsPage(embedded: true)),
              ],
            ),
          ),
        ),
      ),
    );

    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    // AUDIT-19: lastError must be clearly visible on FirewallOptionsPage
    expect(find.byKey(const ValueKey('firewall_last_error_banner')), findsOneWidget);
    expect(find.text('pfctl simulated warning'), findsOneWidget);
    fakeRepo.simulatedLastError = null;

    expect(find.byKey(const ValueKey('home_strict_lockdown_banner')), findsNothing);

    // Tap Strict mode -> confirmation dialog appears
    await tester.tap(find.byKey(const ValueKey('firewall_mode_card_strict')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_strict_confirm_dialog')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('firewall_strict_confirm_btn')));
    await tester.pumpAndSettle();

    // Strict lockdown banner now appears because backend is desktop host firewall
    expect(find.byKey(const ValueKey('home_strict_lockdown_banner')), findsOneWidget);

    // Scroll to Bypass IP/CIDR section and test broad prefix rejection (`128.0.0.0/1`) + valid CIDR
    final listFinder = find.byKey(const ValueKey('firewall_options_list'));
    final cidrSection = find.byKey(const ValueKey('firewall_allowed_cidrs_section'));
    await tester.scrollUntilVisible(
      cidrSection,
      250,
      scrollable: find.descendant(of: listFinder, matching: find.byType(Scrollable)).first,
    );
    await tester.pumpAndSettle();

    final addBtn = find.descendant(of: cidrSection, matching: find.byType(TextButton));
    await tester.tap(addBtn);
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('firewall_exception_input')), '128.0.0.0/1');
    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    expect(find.textContaining('0.0.0.0/0'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('firewall_exception_input')), '192.168.88.0/24');
    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('192.168.88.0/24'),
      120,
      scrollable: find.descendant(of: listFinder, matching: find.byType(Scrollable)).first,
    );
    expect(find.text('192.168.88.0/24'), findsOneWidget);

    // Tap Disable on the Strict Lockdown banner -> passes elevateIfNeeded: true and unlocks
    await tester.tap(find.byKey(const ValueKey('home_strict_unlock_btn')));
    await tester.pumpAndSettle();
    expect(fakeRepo.appliedPolicies.last.elevateIfNeeded, isTrue);
    expect(find.byKey(const ValueKey('home_strict_lockdown_banner')), findsNothing);

    await connCtrl.close();
  });

  for (final (localeName, locale, expectedSoft, expectedStrict) in [
    ('Chinese (zh-CN)', AppLocale.zhCn, '智能', '严格'),
    ('Persian (fa)', AppLocale.fa, 'هوشمند', 'سخت‌گیرانه'),
  ]) {
    testWidgets('FirewallQuickSection localizes short mode labels in $localeName & hides NE false banner', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'kill_switch_mode': 'strict'});
      final prefs = await SharedPreferences.getInstance();
      final connCtrl = StreamController<ConnectionStatus>.broadcast();
      final fakeRepo = _FakeFirewallRepository(
        simulatedBackend: FirewallBackendKind.iosNetworkExtension,
      );
      final builtTranslations = (await tester.runAsync(locale.build))!;
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
          translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
          appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
          connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
          mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
          activeProfileProvider.overrideWith(_StubActiveProfile.new),
          firewallRepositoryProvider.overrideWithValue(fakeRepo),
        ],
      );
      addTearDown(container.dispose);

      await container.read(sharedPreferencesProvider.future);
      await container.read(translationsProvider.future);
      await container.read(appDirectoriesProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme(AppThemeMode.light, locale.languageCode).lightTheme(null),
            home: const Scaffold(
              body: Column(
                children: [
                  HomeStrictLockdownBanner(),
                  FirewallQuickSection(),
                ],
              ),
            ),
          ),
        ),
      );
      connCtrl.add(const Disconnected());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text(expectedSoft), findsOneWidget);
      expect(find.text(expectedStrict), findsOneWidget);
      expect(find.text('Soft'), findsNothing);
      expect(find.text('Strict'), findsNothing);

      // AUDIT-13: On iOS NE backend while disconnected, Strict mode does NOT show false lockdown banner
      expect(find.byKey(const ValueKey('home_strict_lockdown_banner')), findsNothing);
      await connCtrl.close();
    });
  }

  testWidgets('FirewallQuickSection opens inline Firewall settings in Quick Settings bottom sheet without navigating away', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'kill_switch_mode': 'soft',
      'global_blocklist_migrated_v1': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final builtTranslations = (await tester.runAsync(AppLocale.zhCn.build))!;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    var quickSheetPopped = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.dark, 'zh-CN').darkTheme(null),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  key: const ValueKey('open_quick_sheet_btn'),
                  onPressed: () {
                    showModalBottomSheet<void>(
                      context: ctx,
                      isScrollControlled: true,
                      builder: (_) => const SizedBox(
                        height: 540,
                        child: SingleChildScrollView(
                          key: ValueKey('quick_sheet_scroll'),
                          child: FirewallQuickSection(),
                        ),
                      ),
                    ).whenComplete(() => quickSheetPopped = true);
                  },
                  child: const Text('Open Quick Settings'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('open_quick_sheet_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick_settings_firewall_segmented')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick_firewall_settings_panel')), findsNothing);

    // Tap Settings button -> closes Quick Settings sheet and opens the full FirewallOptionsPage directly
    await tester.tap(find.byKey(const ValueKey('quick_settings_open_firewall_btn')));
    await tester.pumpAndSettle();
    expect(quickSheetPopped, isTrue);
    expect(find.byKey(const ValueKey('firewall_options_list')), findsOneWidget);

    // Toggle Allow LAN & Block IPv6 in the full FirewallOptionsPage
    final initialAllowLan = container.read(FirewallPreferences.allowLan);
    await tester.tap(find.byKey(const ValueKey('firewall_switch_allow_lan')));
    await tester.pumpAndSettle();
    expect(container.read(FirewallPreferences.allowLan), !initialAllowLan);

    final initialBlockIpv6 = container.read(FirewallPreferences.blockIpv6);
    final ipv6Switch = find.byKey(const ValueKey('firewall_switch_block_ipv6'));
    await tester.ensureVisible(ipv6Switch);
    await tester.pumpAndSettle();
    await tester.tap(ipv6Switch);
    await tester.pumpAndSettle();
    expect(container.read(FirewallPreferences.blockIpv6), !initialBlockIpv6);

    Navigator.of(tester.element(find.byKey(const ValueKey('firewall_options_list')))).pop();
    await tester.pumpAndSettle();

    addTearDown(() => unawaited(connCtrl.close()));
  });

  test('emergencyReset keeps KillSwitchMode intact when kernel teardown fails', () async {
    SharedPreferences.setMockInitialValues({'kill_switch_mode': 'strict'});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository(failEmergencyReset: true);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() => unawaited(connCtrl.close()));

    await container.read(sharedPreferencesProvider.future);
    await container.read(appDirectoriesProvider.future);

    final result = await container.read(firewallNotifierProvider.notifier).emergencyReset();
    expect(fakeRepo.resetCalls, 1);
    expect(result.ok, isFalse);
    expect(result.installedInKernel, isTrue);
    expect(container.read(FirewallPreferences.mode), KillSwitchMode.strict);

    // Once teardown succeeds, mode clears cleanly to off
    fakeRepo.failEmergencyReset = false;
    final okResult = await container.read(firewallNotifierProvider.notifier).emergencyReset();
    expect(okResult.ok, isTrue);
    expect(okResult.installedInKernel, isFalse);
    expect(container.read(FirewallPreferences.mode), KillSwitchMode.off);
  });

  testWidgets('Apple NetworkExtension backend switches to Strict mode without host-firewall lockdown confirmation dialog', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository(
      simulatedBackend: FirewallBackendKind.macosNetworkExtension,
    );
    final builtTranslations = (await tester.runAsync(AppLocale.en.build))!;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, 'en').lightTheme(null),
          home: const FirewallOptionsPage(),
        ),
      ),
    );
    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('firewall_mode_card_strict')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_strict_confirm_dialog')), findsNothing);
    expect(container.read(FirewallPreferences.mode), KillSwitchMode.strict);

    addTearDown(() => unawaited(connCtrl.close()));
  });

  testWidgets('Empty stored List<String> preference does not render a blank chip in allowed DNS section', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'kill_switch_allowed_dns': '',
      'kill_switch_allowed_cidrs': ';10.0.0.1;',
    });
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final builtTranslations = (await tester.runAsync(AppLocale.en.build))!;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    expect(container.read(FirewallPreferences.allowedDns), isEmpty);
    expect(container.read(FirewallPreferences.allowedCidrs), ['10.0.0.1']);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.light, 'en').lightTheme(null),
          home: const FirewallOptionsPage(),
        ),
      ),
    );
    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const ValueKey('firewall_options_list'));
    final dnsSection = find.byKey(const ValueKey('firewall_allowed_dns_section'));
    await tester.dragUntilVisible(dnsSection, listFinder, const Offset(0, -250));
    await tester.pumpAndSettle();

    expect(find.descendant(of: dnsSection, matching: find.byType(InputChip)), findsNothing);
    expect(
      find.descendant(of: dnsSection, matching: find.text(builtTranslations.pages.settings.firewall.noneConfigured)),
      findsOneWidget,
    );

    // Add and remove last entry -> persisting empty list must still read back as empty (never [''])
    await container.read(firewallNotifierProvider.notifier).addAllowedDns('1.1.1.1');
    await container.read(firewallNotifierProvider.notifier).removeAllowedDns('1.1.1.1');
    final freshContainer = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
      ],
    );
    addTearDown(freshContainer.dispose);
    await freshContainer.read(sharedPreferencesProvider.future);
    expect(freshContainer.read(FirewallPreferences.allowedDns), isEmpty);

    addTearDown(() => unawaited(connCtrl.close()));
  });

  testWidgets('FirewallOptionsPage uses balanced horizontal banner and 3-column mode grid on desktop', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(680, 680);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'kill_switch_mode': 'strict'});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final builtTranslations = (await tester.runAsync(AppLocale.zhCn.build))!;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() => unawaited(connCtrl.close()));

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.black, 'zh-CN').darkTheme(null).copyWith(platform: TargetPlatform.macOS),
          home: const Scaffold(body: FirewallOptionsPage(embedded: true)),
        ),
      ),
    );
    connCtrl.add(const Connected());
    await tester.pumpAndSettle();

    // 1. Adaptive switch theme on macOS uses ColorScheme.primary rather than Cupertino neon green
    final theme = Theme.of(tester.element(find.byKey(const ValueKey('firewall_options_list'))));
    final adaptedSwitchTheme = theme.getAdaptation<SwitchThemeData>()!.adapt(theme, const SwitchThemeData());
    expect(adaptedSwitchTheme.trackColor!.resolve({WidgetState.selected}), theme.colorScheme.primary);

    // 2. Status banner lays out action buttons to the right of the status headline and renders · separator
    final headlineRect = tester.getRect(find.text(builtTranslations.pages.settings.firewall.statusActive));
    final inspectBtnRect = tester.getRect(find.byKey(const ValueKey('firewall_inspect_rules_btn')));
    expect(inspectBtnRect.left, greaterThan(headlineRect.right));
    expect(find.text('·'), findsOneWidget);

    // 3. All 3 mode cards align side-by-side in one equal-height horizontal row
    final offRect = tester.getRect(find.byKey(const ValueKey('firewall_mode_card_off')));
    final softRect = tester.getRect(find.byKey(const ValueKey('firewall_mode_card_soft')));
    final strictRect = tester.getRect(find.byKey(const ValueKey('firewall_mode_card_strict')));
    expect((offRect.top - softRect.top).abs(), lessThan(1.0));
    expect((softRect.top - strictRect.top).abs(), lessThan(1.0));
    expect((offRect.height - strictRect.height).abs(), lessThan(1.0));
    expect(offRect.right, lessThan(softRect.left));
    expect(softRect.right, lessThan(strictRect.left));

    // 4. Compact horizontal layout brings multiple leak protection toggles into initial viewport
    final allowLanRect = tester.getRect(find.byKey(const ValueKey('firewall_switch_allow_lan')));
    final blockIpv6Rect = tester.getRect(find.byKey(const ValueKey('firewall_switch_block_ipv6')));
    expect(allowLanRect.bottom, lessThanOrEqualTo(680));
    expect(blockIpv6Rect.bottom, lessThanOrEqualTo(680));
    expect(tester.takeException(), isNull);
  });

  test('extractResolvableHostname and FirewallHostResolver handle FQDNs, /etc/hosts aliases, and FakeIP fallback', () async {
    expect(extractResolvableHostname('203.0.113.10'), isNull);
    expect(extractResolvableHostname('2001:db8::1'), isNull);
    expect(extractResolvableHostname('192.168.50.0/24'), isNull);
    expect(extractResolvableHostname('128.0.0.0/1'), isNull);
    expect(extractResolvableHostname('0.0.0.0/0'), isNull);
    expect(extractResolvableHostname('999.999.1.1'), isNull);
    expect(extractResolvableHostname('-bad.example.com'), isNull);
    expect(extractResolvableHostname('Example.COM.'), 'example.com');
    expect(extractResolvableHostname('https://api.example.com:8443/v1/test'), 'api.example.com');
    expect(extractResolvableHostname('api.example.com:443'), 'api.example.com');
    expect(extractResolvableHostname('mynas'), 'mynas');

    const sampleHosts = '''
# Local network hosts
127.0.0.1 localhost blocked.local
10.20.30.40 mynas nas.lan # home server
2001:db8::40 mynas
''';
    final hostsResolver = FirewallHostResolver(
      hostsFileReader: () async => sampleHosts,
      systemLookup: (_) async => throw const SocketException('offline'),
      dohLookup: (_) async => [InternetAddress('203.0.113.99')],
    );

    // 1. `/etc/hosts` single-label alias resolves deterministically (IPv4 first, then IPv6)
    final nasResult = await hostsResolver.resolve('mynas');
    expect(nasResult.fromHostsFile, isTrue);
    expect(nasResult.ips, ['10.20.30.40', '2001:db8::40']);

    // 2. `/etc/hosts` loopback-only override does not leak out to public DoH
    final loopbackResult = await hostsResolver.resolve('blocked.local');
    expect(loopbackResult.fromHostsFile, isTrue);
    expect(loopbackResult.ips, isEmpty);
    expect(loopbackResult.loopbackOnly, isTrue);

    // 3. System DNS returning FakeIP automatically falls back to DoH for real public IPs
    final fakeDnsFallbackResolver = FirewallHostResolver(
      hostsFileReader: () async => '',
      systemLookup: (_) async => [InternetAddress('198.18.0.42'), InternetAddress('fc00::42')],
      dohLookup: (_) async => [InternetAddress('203.0.113.10'), InternetAddress('2001:db8::10')],
    );
    final dohResult = await fakeDnsFallbackResolver.resolve('api.example.com');
    expect(dohResult.fromDohFallback, isTrue);
    expect(dohResult.ips, ['203.0.113.10', '2001:db8::10']);

    // 4. When both system DNS (FakeIP) and DoH fail to yield a real IP, reports fakeIpOnly
    final fakeOnlyResolver = FirewallHostResolver(
      hostsFileReader: () async => '',
      systemLookup: (_) async => [InternetAddress('198.18.0.42')],
      dohLookup: (_) async => const <InternetAddress>[],
    );
    final fakeOnly = await fakeOnlyResolver.resolve('api.example.com');
    expect(fakeOnly.ips, isEmpty);
    expect(fakeOnly.fakeIpOnly, isTrue);
  });

  testWidgets('Add firewall dialog resolves domains and /etc/hosts aliases to selectable deterministic IPs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final builtTranslations = (await tester.runAsync(AppLocale.zhCn.build))!;
    final fakeResolver = FirewallHostResolver(
      hostsFileReader: () async => '10.88.0.9 mynas\n',
      systemLookup: (host) async => switch (host) {
        'api.example.com' => [InternetAddress('203.0.113.10'), InternetAddress('2001:db8::10')],
        _ => const <InternetAddress>[],
      },
      dohLookup: (_) async => const <InternetAddress>[],
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
        firewallHostResolverProvider.overrideWithValue(fakeResolver),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() => unawaited(connCtrl.close()));

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.dark, 'zh-CN').darkTheme(null),
          home: const FirewallOptionsPage(),
        ),
      ),
    );
    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const ValueKey('firewall_options_list'));
    final cidrSection = find.byKey(const ValueKey('firewall_allowed_cidrs_section'));
    await tester.scrollUntilVisible(
      cidrSection,
      250,
      scrollable: find.descendant(of: listFinder, matching: find.byType(Scrollable)).first,
    );
    await tester.pumpAndSettle();

    // Open Add dialog and verify errorMaxLines allows multi-line wrapping without ellipsis truncation
    await tester.tap(find.descendant(of: cidrSection, matching: find.byType(TextButton)));
    await tester.pumpAndSettle();
    final inputField = tester.widget<TextField>(find.byKey(const ValueKey('firewall_exception_input')));
    expect(inputField.decoration?.errorMaxLines, greaterThanOrEqualTo(3));

    // Enter a domain URL -> button switches to "解析 IP" -> resolves to two selectable IP chips
    await tester.enterText(find.byKey(const ValueKey('firewall_exception_input')), 'https://api.example.com/v1');
    await tester.pumpAndSettle();
    expect(find.text(builtTranslations.pages.settings.firewall.resolveDomain), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_resolved_ip_203.0.113.10')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_resolved_ip_2001:db8::10')), findsOneWidget);

    // Unselect IPv6 chip and save -> ONLY the deterministic IPv4 address is persisted (never the domain)
    await tester.tap(find.byKey(const ValueKey('firewall_resolved_ip_2001:db8::10')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    expect(container.read(FirewallPreferences.allowedCidrs), ['203.0.113.10']);

    // Open dialog again and resolve a local `/etc/hosts` single-label alias -> shows `hosts` badge
    await tester.tap(find.descendant(of: cidrSection, matching: find.byType(TextButton)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('firewall_exception_input')), 'mynas');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_resolve_source_badge')), findsOneWidget);
    expect(find.text('hosts'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('firewall_exception_save_btn')));
    await tester.pumpAndSettle();
    expect(container.read(FirewallPreferences.allowedCidrs), ['203.0.113.10', '10.88.0.9']);
  });

  test('parseTimedBypassDomain and formatTimedBypassRemaining validate domains, reject IPs, and format clocks', () {
    final bare = parseTimedBypassDomain('GitHub.COM.');
    expect(bare.error, isNull);
    expect(bare.domain, 'github.com');
    expect(bare.forceSubdomains, isNull);

    final wildcard = parseTimedBypassDomain('*.openai.com');
    expect(wildcard.error, isNull);
    expect(wildcard.domain, 'openai.com');
    expect(wildcard.forceSubdomains, isTrue);

    final leadingDot = parseTimedBypassDomain('.example.org');
    expect(leadingDot.error, isNull);
    expect(leadingDot.domain, 'example.org');
    expect(leadingDot.forceSubdomains, isTrue);

    final url = parseTimedBypassDomain('https://api.github.com:443/repos/hiddify');
    expect(url.error, isNull);
    expect(url.domain, 'api.github.com');

    final hostPort = parseTimedBypassDomain('cdn.example.net:8443');
    expect(hostPort.error, isNull);
    expect(hostPort.domain, 'cdn.example.net');

    expect(parseTimedBypassDomain('   ').error, TimedDomainValidationError.empty);
    expect(parseTimedBypassDomain('1.1.1.1').error, TimedDomainValidationError.ipAddress);
    expect(parseTimedBypassDomain('192.168.1.0/24').error, TimedDomainValidationError.ipAddress);
    expect(parseTimedBypassDomain('2001:db8::1').error, TimedDomainValidationError.ipAddress);
    expect(parseTimedBypassDomain('2001:db8::/32').error, TimedDomainValidationError.ipAddress);
    expect(parseTimedBypassDomain('localhost').error, TimedDomainValidationError.invalidFormat);
    expect(parseTimedBypassDomain('bad domain.com').error, TimedDomainValidationError.invalidFormat);
    expect(parseTimedBypassDomain('example.com:99999').error, TimedDomainValidationError.invalidFormat);

    expect(formatTimedBypassRemaining(Duration.zero, dayUnit: 'd'), '00:00');
    expect(formatTimedBypassRemaining(const Duration(seconds: 65), dayUnit: 'd'), '01:05');
    expect(formatTimedBypassRemaining(const Duration(hours: 1, minutes: 2, seconds: 3), dayUnit: 'd'), '01:02:03');
    expect(formatTimedBypassRemaining(const Duration(days: 1, hours: 2, minutes: 5), dayUnit: '天'), '1天 02:05:00');
  });

  test('TimedDomainBypassNotifier syncs core route rules, host firewall IPs, persistence, and automatic expiry', () async {
    var fakeNow = DateTime.utc(2026, 6, 1, 12);
    final expiredEntry = TimedDomainBypassEntry(
      domain: 'expired.example.com',
      includeSubdomains: true,
      durationSeconds: 300,
      createdAtEpochMs: fakeNow.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch,
      expiresAtEpochMs: fakeNow.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
    );
    final persistedActive = TimedDomainBypassEntry(
      domain: 'saved.example.com',
      includeSubdomains: true,
      durationSeconds: 3600,
      createdAtEpochMs: fakeNow.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
      expiresAtEpochMs: fakeNow.add(const Duration(minutes: 59)).millisecondsSinceEpoch,
    );

    SharedPreferences.setMockInitialValues({
      TimedDomainBypassNotifier.prefsKey: jsonEncode([
        expiredEntry.toJson(),
        persistedActive.toJson(),
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final fakeResolver = FirewallHostResolver(
      hostsFileReader: () async => '',
      systemLookup: (host) async => switch (host) {
        'github.com' => [InternetAddress('140.82.112.4')],
        'exact.example.org' => [InternetAddress('203.0.113.55')],
        _ => const <InternetAddress>[],
      },
      dohLookup: (_) async => const <InternetAddress>[],
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
        firewallHostResolverProvider.overrideWithValue(fakeResolver),
        timedBypassClockProvider.overrideWithValue(() => fakeNow),
      ],
    );
    addTearDown(() async {
      await connCtrl.close();
      container.dispose();
    });

    await container.read(sharedPreferencesProvider.future);
    await container.read(appDirectoriesProvider.future);
    container.listen(connectionNotifierProvider, (_, _) {});
    container.listen(firewallNotifierProvider, (_, _) {});
    container.listen(timedDomainBypassProvider, (_, _) {});

    // 1. Startup automatically prunes already-expired entries and retains active persisted ones
    expect(container.read(timedDomainBypassProvider).map((e) => e.domain).toList(), ['saved.example.com']);

    // 2. Enable Soft KillSwitch and add two timed bypass domains (wildcard + exact)
    await container.read(firewallNotifierProvider.notifier).setMode(KillSwitchMode.soft);
    fakeRepo.appliedPolicies.clear();

    var coreOptionChanges = 0;
    container.listen(ConfigOptions.singboxConfigOptions, (_, _) => coreOptionChanges++);

    final addedSub = await container.read(timedDomainBypassProvider.notifier).addOrUpdate(
      rawInput: 'github.com',
      includeSubdomains: true,
      duration: TimedBypassDuration.min5.duration,
      resolveFirewallIps: false,
    );
    final addedExact = await container.read(timedDomainBypassProvider.notifier).addOrUpdate(
      rawInput: 'exact.example.org',
      includeSubdomains: false,
      duration: TimedBypassDuration.min30.duration,
      resolveFirewallIps: false,
    );
    expect(addedSub?.domain, 'github.com');
    expect(addedExact?.domain, 'exact.example.org');

    // Core routing rules contain both exact and suffix direct rules at top order (preserved by KillSwitch)
    final coreOpts = container.read(ConfigOptions.singboxConfigOptions);
    final ksApplied = ConfigOptionRepository.withKillSwitch(coreOpts.toJson());
    final rules = ((ksApplied['route-rule'] as Map)['rules'] as List).cast<Map<String, dynamic>>();
    final exactRule = rules.firstWhere((r) => r['name'] == 'firewall:timedDirectExact');
    final suffixRule = rules.firstWhere((r) => r['name'] == 'firewall:timedDirectSuffix');
    expect(exactRule['outbound'], 'direct');
    expect(exactRule['domain'], ['exact.example.org']);
    expect(suffixRule['outbound'], 'direct');
    expect(suffixRule['domain_suffix'], containsAll(['github.com', 'saved.example.com']));

    // 3. Resolving IPs updates host firewall allowedCidrs WITHOUT triggering unnecessary core config reload
    final changesBeforeResolve = coreOptionChanges;
    await container.read(timedDomainBypassProvider.notifier).resolveIpsForDomain('github.com');
    await container.read(timedDomainBypassProvider.notifier).resolveIpsForDomain('exact.example.org');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(coreOptionChanges, changesBeforeResolve);
    expect(fakeRepo.appliedPolicies.last.allowedCidrs, containsAll(['140.82.112.4', '203.0.113.55']));

    // 4. Extending +30m updates expiration without triggering core reload
    await container.read(timedDomainBypassProvider.notifier).extend('github.com');
    expect(coreOptionChanges, changesBeforeResolve);
    final extended = container.read(timedDomainBypassProvider).firstWhere((e) => e.domain == 'github.com');
    expect(extended.remainingAt(fakeNow), const Duration(minutes: 35));

    // 5. Advancing clock past github.com (35m) & exact.example.org (30m) prunes both and strips IPs & core rules
    fakeNow = fakeNow.add(const Duration(minutes: 36));
    final pruned = await container.read(timedDomainBypassProvider.notifier).pruneExpired(notify: false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(pruned.map((e) => e.domain).toSet(), {'github.com', 'exact.example.org'});
    expect(container.read(timedDomainBypassProvider).map((e) => e.domain).toList(), ['saved.example.com']);
    expect(fakeRepo.appliedPolicies.last.allowedCidrs, isNot(contains('140.82.112.4')));
    expect(fakeRepo.appliedPolicies.last.allowedCidrs, isNot(contains('203.0.113.55')));

    final postPruneRules =
        ((container.read(ConfigOptions.singboxConfigOptions).routeRule['rules'] as List?) ?? const [])
            .cast<Map<String, dynamic>>();
    expect(postPruneRules.any((r) => r['name'] == 'firewall:timedDirectExact'), isFalse);
    final postSuffix = postPruneRules.firstWhere((r) => r['name'] == 'firewall:timedDirectSuffix');
    expect(postSuffix['domain_suffix'], ['saved.example.com']);

    // 6. Expired domains remain persisted in TimedDomainHistoryNotifier and can be re-enabled in one call
    final savedHistory = container.read(timedDomainHistoryProvider);
    expect(savedHistory.map((e) => e.domain), containsAll(['github.com', 'exact.example.org']));
    expect(prefs.getString(TimedDomainHistoryNotifier.prefsKey), isNotNull);

    final githubSaved = savedHistory.firstWhere((e) => e.domain == 'github.com');
    expect(githubSaved.includeSubdomains, isTrue);
    expect(githubSaved.lastDurationPreset, TimedBypassDuration.min5);

    final reEnabled = await container.read(timedDomainBypassProvider.notifier).reEnable(
      githubSaved,
      resolveFirewallIps: false,
    );
    expect(reEnabled?.domain, 'github.com');
    expect(reEnabled?.remainingAt(fakeNow), TimedBypassDuration.min5.duration);

    // 7. Explicitly forgetting a saved domain removes it from persisted history
    await container.read(timedDomainHistoryProvider.notifier).remove('exact.example.org');
    expect(container.read(timedDomainHistoryProvider).any((e) => e.domain == 'exact.example.org'), isFalse);
  });

  testWidgets('FirewallOptionsPage timed domain bypass dialog, presets, live extend, and revoke work end-to-end', (
    tester,
  ) async {
    final fakeNow = DateTime.utc(2026, 6, 1, 14);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final connCtrl = StreamController<ConnectionStatus>.broadcast();
    final fakeRepo = _FakeFirewallRepository();
    final builtTranslations = (await tester.runAsync(AppLocale.zhCn.build))!;
    final fakeResolver = FirewallHostResolver(
      hostsFileReader: () async => '',
      systemLookup: (_) async => [InternetAddress('140.82.112.4')],
      dohLookup: (_) async => const <InternetAddress>[],
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
        translationsProvider.overrideWith((_) => Future.value(builtTranslations)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        connectionNotifierProvider.overrideWith(() => _ControllableConnectionNotifier(connCtrl)),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
        firewallRepositoryProvider.overrideWithValue(fakeRepo),
        firewallHostResolverProvider.overrideWithValue(fakeResolver),
        timedBypassClockProvider.overrideWithValue(() => fakeNow),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() => unawaited(connCtrl.close()));

    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    await container.read(appDirectoriesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme(AppThemeMode.dark, 'zh-CN').darkTheme(null),
          home: const FirewallOptionsPage(),
        ),
      ),
    );
    connCtrl.add(const Disconnected());
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const ValueKey('firewall_options_list'));
    final timedSection = find.byKey(const ValueKey('firewall_timed_domains_section'));
    await tester.scrollUntilVisible(
      timedSection,
      250,
      scrollable: find.descendant(of: listFinder, matching: find.byType(Scrollable)).first,
    );
    await tester.pumpAndSettle();

    // Open Add Timed Domain dialog -> verify all 4 duration presets exist
    await tester.tap(find.byKey(const ValueKey('firewall_add_timed_domain_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_add_timed_domain_dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_duration_5m')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_duration_30m')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_duration_1h')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_duration_1d')), findsOneWidget);

    // Entering an IP shows errorIpAddress and keeps dialog open
    await tester.enterText(find.byKey(const ValueKey('firewall_timed_domain_input')), '1.1.1.1');
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_confirm_btn')));
    await tester.pumpAndSettle();
    expect(find.text(builtTranslations.pages.settings.firewall.timedDomains.errorIpAddress), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_add_timed_domain_dialog')), findsOneWidget);

    // Entering a URL + selecting 5m preset adds *.github.com with 05:00 countdown
    await tester.enterText(find.byKey(const ValueKey('firewall_timed_domain_input')), 'https://github.com/org/repo');
    await tester.tap(find.byKey(const ValueKey('firewall_timed_duration_5m')));
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_confirm_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('firewall_add_timed_domain_dialog')), findsNothing);
    expect(find.byKey(const ValueKey('firewall_timed_domain_card_github.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_domains_count_badge')), findsOneWidget);
    expect(find.text('*.github.com'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('firewall_timed_domain_countdown_github.com')),
        matching: find.text('05:00'),
      ),
      findsOneWidget,
    );

    // Add a second exact-only domain with 1d preset -> Revoke All footer appears
    await tester.tap(find.byKey(const ValueKey('firewall_add_timed_domain_btn')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('firewall_timed_domain_input')), 'docs.example.org');
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_subdomains_switch')));
    await tester.tap(find.byKey(const ValueKey('firewall_timed_duration_1d')));
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_confirm_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('firewall_timed_domain_card_docs.example.org')), findsOneWidget);
    expect(find.text('docs.example.org'), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_timed_domains_revoke_all_btn')), findsOneWidget);

    // Tap +30m extend on github.com -> countdown updates to 35:00
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_extend_github.com')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('firewall_timed_domain_countdown_github.com')),
        matching: find.text('35:00'),
      ),
      findsOneWidget,
    );

    // Tap individual revoke on github.com -> card disappears; tap revoke on docs.example.org -> empty state
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_revoke_github.com')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_timed_domain_card_github.com')), findsNothing);
    expect(find.byKey(const ValueKey('firewall_timed_domains_revoke_all_btn')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_revoke_docs.example.org')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_timed_domain_card_docs.example.org')), findsNothing);
    expect(container.read(timedDomainBypassProvider), isEmpty);

    // Both revoked domains stay remembered as quick-reuse chips beneath Timed Domain Bypass
    expect(find.byKey(const ValueKey('firewall_saved_timed_domains_label')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_saved_timed_domain_github.com')), findsOneWidget);
    expect(find.byKey(const ValueKey('firewall_saved_timed_domain_docs.example.org')), findsOneWidget);

    // One-tap re-enable on github.com restores active 05:00 countdown immediately without typing
    await tester.tap(find.byKey(const ValueKey('firewall_saved_timed_domain_github.com')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_timed_domain_card_github.com')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('firewall_timed_domain_countdown_github.com')),
        matching: find.text('05:00'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('firewall_saved_timed_domain_github.com')), findsNothing);

    // Revoke again, then forget github.com permanently using its chip delete icon
    await tester.tap(find.byKey(const ValueKey('firewall_timed_domain_revoke_github.com')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('firewall_saved_timed_domain_delete_github.com')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('firewall_saved_timed_domain_github.com')), findsNothing);

    // Open Add dialog -> tap remembered docs.example.org chip -> pre-fills domain + exact scope + 1d preset
    await tester.tap(find.byKey(const ValueKey('firewall_add_timed_domain_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('firewall_dialog_saved_domain_docs.example.org')));
    await tester.pumpAndSettle();
    final filledField = tester.widget<TextField>(find.byKey(const ValueKey('firewall_timed_domain_input')));
    expect(filledField.controller?.text, 'docs.example.org');
    final subSwitch = tester.widget<Switch>(find.byKey(const ValueKey('firewall_timed_domain_subdomains_switch')));
    expect(subSwitch.value, isFalse);
    Navigator.of(tester.element(find.byKey(const ValueKey('firewall_add_timed_domain_dialog')))).pop();
    await tester.pumpAndSettle();
  });

  test('ConnectionRepositoryImpl.needsFirewallEndpointRefresh skips blocking firewall prep for route-only reloads', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        serviceRunningProvider.overrideWithValue(false),
        mainOutboundsNotifierProvider.overrideWith(_EmptyMainOutbounds.new),
        activeProfileProvider.overrideWith(_StubActiveProfile.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appDirectoriesProvider.future);

    final base = container.read(ConfigOptions.singboxConfigOptions);
    final routeOnly = base.copyWith(
      routeRule: {
        'rules': [
          {'name': 'firewall:timedDirectSuffix', 'domain_suffix': ['github.com'], 'outbound': 'direct'},
        ],
      },
    );
    final dnsChanged = base.copyWith(remoteDnsAddress: 'https://1.1.1.1/dns-query');
    final persistToggleOnly = base.copyWith(persistDnsCache: !base.persistDnsCache);

    expect(
      ConnectionRepositoryImpl.needsFirewallEndpointRefresh(before: base, after: routeOnly, sameProfile: true),
      isFalse,
    );
    expect(
      ConnectionRepositoryImpl.needsFirewallEndpointRefresh(before: base, after: persistToggleOnly, sameProfile: true),
      isFalse,
    );
    expect(
      ConnectionRepositoryImpl.needsFirewallEndpointRefresh(before: base, after: routeOnly, sameProfile: false),
      isTrue,
    );
    expect(
      ConnectionRepositoryImpl.needsFirewallEndpointRefresh(before: base, after: dnsChanged, sameProfile: true),
      isTrue,
    );
  });
}
