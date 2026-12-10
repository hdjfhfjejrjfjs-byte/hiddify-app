import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/widget/connection_button.dart';
import 'package:hiddify/features/home/widget/home_compact_controls.dart';
import 'package:hiddify/features/home/widget/home_page.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/stats/notifier/stats_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ControllableConnection extends ConnectionNotifier {
  _ControllableConnection(this.controller);
  final StreamController<ConnectionStatus> controller;

  @override
  Stream<ConnectionStatus> build() => controller.stream;
}

class _EmptyOutbounds extends MainOutboundsNotifier {
  @override
  Stream<OutboundGroupList> build() => Stream.value(OutboundGroupList());
}

class _EmptyProxiesOverview extends ProxiesOverviewNotifier {
  @override
  Stream<OutboundGroup?> build() => Stream.value(null);
}

class _EmptyStats extends StatsNotifier {
  @override
  Stream<SystemInfo> build() => const Stream.empty();
}

class _EmptyActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => Stream.value(null);
}

class _StubAppInfo extends AppInfo {
  @override
  Future<AppInfoEntity> build() async => const AppInfoEntity(
    name: 'Hiddify',
    version: '5.9.15',
    buildNumber: '50915',
    release: Release.general,
    operatingSystem: 'macos',
    operatingSystemVersion: '15.0',
    environment: Environment.prod,
  );
}

void main() {
  testWidgets(
    'Waiting -> Connected smoothly unmounts ConnectionButton ("正在寻找自由…") while showing top-right Connected pill',
    (tester) async {
      tester.view.physicalSize = const Size(900, 620);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({'locale': AppLocale.zhCn.name});
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      final zh = (await tester.runAsync(AppLocale.zhCn.build))!;
      final connCtrl = StreamController<ConnectionStatus>.broadcast();
      addTearDown(connCtrl.close);

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => Future.value(prefs!)),
          translationsProvider.overrideWith((_) => Future.value(zh)),
          appInfoProvider.overrideWith(_StubAppInfo.new),
          hasAnyProfileProvider.overrideWith((_) => Stream.value(true)),
          activeProfileProvider.overrideWith(_EmptyActiveProfile.new),
          connectionNotifierProvider.overrideWith(() => _ControllableConnection(connCtrl)),
          mainOutboundsNotifierProvider.overrideWith(_EmptyOutbounds.new),
          proxiesOverviewNotifierProvider.overrideWith(_EmptyProxiesOverview.new),
          activeProfileProxiesProvider.overrideWith((_) => Future.value(const [])),
          statsNotifierProvider.overrideWith(_EmptyStats.new),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(() => container.read(sharedPreferencesProvider.future));
      await tester.runAsync(() => container.read(translationsProvider.future));
      await tester.runAsync(() => container.read(appInfoProvider.future));

      final appTheme = AppTheme(AppThemeMode.system, 'zh');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: appTheme.lightTheme(null),
            darkTheme: appTheme.darkTheme(null),
            themeMode: ThemeMode.dark,
            home: const HomePage(),
          ),
        ),
      );

      // 1. Enter Waiting ("正在寻找自由…"): center button visible, top-right pill hidden.
      connCtrl.add(const ConnectionStatus.waiting());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(ConnectionButton), findsOneWidget);
      expect(find.text(zh.connection.waiting), findsWidgets);
      expect(find.textContaining(zh.connection.connected), findsNothing);

      // 2. Transition Waiting -> Connected: top-right pill appears, center button fades out & unmounts completely!
      connCtrl.add(const ConnectionStatus.connected());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byType(HomeTopBarConnectedAction), findsOneWidget);
      expect(find.textContaining(zh.connection.connected), findsOneWidget);
      expect(find.byType(ConnectionButton), findsNothing);
      expect(find.text(zh.connection.waiting), findsNothing);

      // 3. Disconnect: center button mounts back cleanly.
      connCtrl.add(const ConnectionStatus.disconnected());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byType(ConnectionButton), findsOneWidget);
      expect(find.text(zh.connection.tapToConnect), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    },
  );
}
