import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/bottom_sheets/widgets/quick_settings_modal.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubDirs extends AppDirectories {
  _StubDirs(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _DesktopFakeFirewallRepo implements FirewallRepository {
  @override
  Future<FirewallStatus> status({required String workingDir, bool useAppleNetworkExtension = false}) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> disable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async => const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> emergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async => const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallRulePreview> previewRules(FirewallPolicyInput policy, {String? overrideBackend}) async =>
      const FirewallRulePreview(
        ok: true,
        backend: FirewallBackendKind.macosPf,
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
  group('quickSettingsSheetSizes', () {
    void expectValid(({double initial, double min, double max}) s) {
      expect(s.min, greaterThan(0.0));
      expect(s.min, lessThanOrEqualTo(s.initial));
      expect(s.initial, lessThanOrEqualTo(s.max));
      expect(s.max, lessThanOrEqualTo(1.0));
    }

    test('opens higher than legacy 9/16 ratio on standard desktop and mobile heights', () {
      const legacyMaxRatio = 9.0 / 16.0;
      for (final h in [560.0, 740.0, 844.0]) {
        final s = quickSettingsSheetSizes(availableHeight: h);
        expectValid(s);
        expect(s.initial, closeTo(0.68, 1e-9));
        expect(s.initial, greaterThan(legacyMaxRatio));
      }
    });

    test('caps unadjusted auto-height on ultra-tall monitors while still allowing drag up to 0.94', () {
      final s = quickSettingsSheetSizes(availableHeight: 1300);
      expectValid(s);
      expect(s.initial * 1300, closeTo(620.0, 1e-9));
      expect(s.max, closeTo(0.94, 1e-9));
    });

    test('preserves valid bounds even on tiny viewports', () {
      for (final h in [0.0, 100.0, 200.0, 320.0]) {
        final s = quickSettingsSheetSizes(availableHeight: h);
        expectValid(s);
      }
    });
  });

  testWidgets('QuickSettingsModal opens taller, resizes via drag handle with mouse, persists, resets, and dismisses', (
    tester,
  ) async {
    const viewport = Size(780, 740);
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = AppLocale.en.buildSync();
    final tempDir = Directory.systemTemp.createTempSync('hiddify_quick_settings_sheet_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        translationsProvider.overrideWithValue(AsyncData(t)),
        hasAnyProfileProvider.overrideWithValue(const AsyncData(true)),
        appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
        firewallRepositoryProvider.overrideWithValue(_DesktopFakeFirewallRepo()),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appDirectoriesProvider.future);

    Future<void> openQuickSettings(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      constraints: BottomSheetConst.boxConstraints,
      isScrollControlled: true,
      showDragHandle: false,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BottomSheetConst.borderRadius),
      clipBehavior: Clip.antiAlias,
      builder: (_) => const QuickSettingsModal(),
    );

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
    await tester.pumpAndSettle();

    // 1. Open QuickSettingsModal: initial height should be 0.68 * 740 = 503.2 (> legacy 416.25).
    openQuickSettings(hostContext);
    await tester.pumpAndSettle();

    final sheetFinder = find.byType(QuickSettingsModal);
    final handleFinder = find.byKey(const ValueKey('quick_settings_drag_handle'));
    expect(sheetFinder, findsOneWidget);
    expect(handleFinder, findsOneWidget);

    final initialHeight = tester.getSize(sheetFinder).height;
    expect(initialHeight, closeTo(viewport.height * 0.68, 1.0));
    expect(initialHeight, greaterThan(viewport.height * (9.0 / 16.0) + 50));

    Future<void> smoothDrag(Finder target, double dy, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
      final gesture = await tester.startGesture(tester.getCenter(target), kind: kind);
      await tester.pump();
      const steps = 8;
      for (var i = 0; i < steps; i++) {
        await gesture.moveBy(Offset(0, dy / steps));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    // 2. Drag the resize handle UP by 111px (+0.15 fraction -> 0.83) with a desktop mouse.
    await smoothDrag(handleFinder, -111);

    final expandedHeight = tester.getSize(sheetFinder).height;
    expect(expandedHeight, closeTo(viewport.height * 0.83, 2.0));
    expect(container.read(Preferences.quickSettingsSheetHeight), closeTo(0.83, 0.01));

    // 3. Close via barrier tap and reopen: saved height (0.83) is restored.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(sheetFinder, findsNothing);

    openQuickSettings(hostContext);
    await tester.pumpAndSettle();
    expect(tester.getSize(sheetFinder).height, closeTo(viewport.height * 0.83, 2.0));

    // 4. Drag the resize handle DOWN by 185px (-0.25 fraction -> 0.58): shrinks without closing.
    await smoothDrag(handleFinder, 185);

    expect(sheetFinder, findsOneWidget);
    expect(tester.getSize(sheetFinder).height, closeTo(viewport.height * 0.58, 2.0));
    expect(container.read(Preferences.quickSettingsSheetHeight), closeTo(0.58, 0.01));

    // 5. Double-tap the resize handle: resets saved preference to null and animates back to 0.68.
    await tester.tap(handleFinder);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(handleFinder);
    await tester.pumpAndSettle();

    expect(container.read(Preferences.quickSettingsSheetHeight), isNull);
    expect(tester.getSize(sheetFinder).height, closeTo(viewport.height * 0.68, 2.0));

    // 6. Drag to 0.80 with touch to save, then pull all the way down past min + 64px to dismiss without overwriting 0.80.
    await smoothDrag(handleFinder, -88.8, kind: PointerDeviceKind.touch);
    final savedBeforeDismiss = container.read(Preferences.quickSettingsSheetHeight)!;
    expect(savedBeforeDismiss, closeTo(0.80, 0.02));

    await smoothDrag(handleFinder, 450, kind: PointerDeviceKind.touch);

    expect(sheetFinder, findsNothing);
    expect(container.read(Preferences.quickSettingsSheetHeight), closeTo(savedBeforeDismiss, 1e-6));
  });
}
