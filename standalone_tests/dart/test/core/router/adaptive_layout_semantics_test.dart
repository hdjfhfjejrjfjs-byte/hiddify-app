import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/adaptive_layout/my_adaptive_layout.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/stats/widget/side_bar_stats_overview.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The desktop sidebar must reach screen readers (#2097). Every page route
// builds a modal barrier with BlockSemantics, which drops everything painted
// before it up to the nearest semantics container: without one around the
// branch pages, the whole navigation rail vanished from the semantics tree.
void main() {
  Future<ProviderContainer> pumpShell(
    WidgetTester tester, {
    required Size size,
    required bool mobile,
    bool showProxies = false,
    bool showProfiles = false,
    SharedPreferences? prefs,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    StatefulShellBranch branch(String path) => StatefulShellBranch(
      routes: [
        GoRoute(
          path: path,
          builder: (_, _) => Scaffold(
            body: Center(
              child: ElevatedButton(onPressed: () {}, child: Text('page $path')),
            ),
          ),
          routes: [
            GoRoute(
              path: 'sub',
              builder: (_, _) => const Scaffold(body: Text('sub page')),
            ),
          ],
        ),
      ],
    );

    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => MyAdaptiveLayout(
            navigationShell: shell,
            isMobileBreakpoint: mobile,
            showProxiesAction: showProxies,
            showProfilesAction: showProfiles,
          ),
          branches: [
            branch('/home'),
            if (showProxies) branch('/proxies'),
            if (!mobile && showProfiles) branch('/profiles-overview'),
            branch('/settings'),
            if (!mobile) ...[branch('/logs'), branch('/about')],
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        translationsProvider.overrideWith((ref) => AppLocale.en.build()),
        serviceRunningProvider.overrideWith((_) => false),
        if (prefs != null) sharedPreferencesProvider.overrideWith((_) => Future.value(prefs)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(translationsProvider.future);
    if (prefs != null) {
      await container.read(sharedPreferencesProvider.future);
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  // The semantics node of a navigation destination: the one whose label holds
  // the page title, and which can be tapped.
  SemanticsFinder destination(String title) => find.semantics.byPredicate(
    (node) => node.label.contains(title) && node.getSemanticsData().hasAction(SemanticsAction.tap),
    describeMatch: (_) => 'destination "$title"',
  );

  testWidgets('sidebar destinations are in the semantics tree', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpShell(tester, size: const Size(700, 800), mobile: false);

    for (final title in ['Home', 'Settings', 'Logs', 'About']) {
      expect(destination(title), findsOne, reason: '$title is missing from the semantics tree');
    }
    final selected = destination('Home').evaluate().single;
    expect(selected.getSemanticsData().flagsCollection.isSelected, Tristate.isTrue);
    // the page content stays reachable too
    expect(find.semantics.byLabel('page /home'), findsOne);
    handle.dispose();
  });

  testWidgets('sidebar stays in the semantics tree on a sub-page', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpShell(tester, size: const Size(700, 800), mobile: false);
    GoRouter.of(tester.element(find.text('page /home'))).go('/settings/sub');
    await tester.pumpAndSettle();

    expect(destination('Settings'), findsOne);
    expect(destination('Settings').evaluate().single.getSemanticsData().flagsCollection.isSelected, Tristate.isTrue);
    expect(find.semantics.byLabel('sub page'), findsOne);
    handle.dispose();
  });

  testWidgets('bottom navigation bar destinations are in the semantics tree', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpShell(tester, size: const Size(400, 800), mobile: true);

    for (final title in ['Home', 'Settings']) {
      expect(destination(title), findsOne);
    }
    handle.dispose();
  });

  testWidgets('desktop sidebar collapses to icon-only with clickable nav and toggle buttons', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = await pumpShell(tester, size: const Size(1000, 800), mobile: false, prefs: prefs);

    final railFinder = find.byType(NavigationRail);
    final toggleBtn = find.byKey(const ValueKey('sidebar_collapse_button'));

    // Initially expanded on desktop (>= 841px): width is 256, stats + text labels visible.
    expect(tester.getSize(railFinder).width, 256.0);
    expect(find.byType(SideBarStatsOverview), findsOneWidget);
    expect(find.descendant(of: railFinder, matching: find.text('Home')), findsOneWidget);
    expect(toggleBtn, findsOneWidget);

    // Collapse the sidebar.
    await tester.tap(toggleBtn);
    await tester.pumpAndSettle();

    expect(container.read(Preferences.sidebarCollapsed), isTrue);
    expect(tester.getSize(railFinder).width, 80.0);
    expect(find.byType(SideBarStatsOverview), findsNothing);
    // Zero visible text painted inside the collapsed rail (only 0x0 hidden semantics labels remain).
    for (final textEl in find.descendant(of: railFinder, matching: find.byType(Text)).evaluate()) {
      expect(tester.getSize(find.byWidget(textEl.widget)), Size.zero);
    }

    // Navigation icon buttons remain clickable while collapsed.
    await tester.tap(find.descendant(of: railFinder, matching: find.byIcon(Icons.settings_rounded)));
    await tester.pumpAndSettle();
    expect(find.text('page /settings'), findsOneWidget);

    // Expand toggle button remains visible and clickable while collapsed.
    expect(toggleBtn, findsOneWidget);
    await tester.tap(toggleBtn);
    await tester.pumpAndSettle();

    expect(container.read(Preferences.sidebarCollapsed), isFalse);
    expect(tester.getSize(railFinder).width, 256.0);
    expect(find.byType(SideBarStatsOverview), findsOneWidget);
    expect(find.descendant(of: railFinder, matching: find.text('Settings')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('sidebar divider supports dragging resize, snap-to-collapse, and click-to-expand', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = await pumpShell(tester, size: const Size(1100, 800), mobile: false, prefs: prefs);

    final railFinder = find.byType(NavigationRail);
    final dividerFinder = find.byKey(const ValueKey('sidebar_resize_divider'));
    expect(dividerFinder, findsOneWidget);
    expect(tester.getSize(railFinder).width, 256.0);
    // Idle resize pill handle stays hidden until hovered/dragged so it never reads like a stray scrollbar.
    final handleOpacity = tester.widget<AnimatedOpacity>(
      find.descendant(of: dividerFinder, matching: find.byType(AnimatedOpacity)),
    );
    expect(handleOpacity.opacity, 0.0);

    // 1. Drag divider wider (+54px -> 310px)
    await tester.drag(dividerFinder, const Offset(54, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 310.0);
    expect(container.read(Preferences.sidebarWidth), 310.0);
    expect(container.read(Preferences.sidebarCollapsed), isFalse);

    // 2. Drag divider narrower (-120px -> 190px)
    await tester.drag(dividerFinder, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 190.0);
    expect(container.read(Preferences.sidebarWidth), 190.0);

    // 3. Drag divider past snap threshold (-100px -> raw 90px < 136px -> snaps to 80px collapsed!)
    await tester.drag(dividerFinder, const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 80.0);
    expect(container.read(Preferences.sidebarCollapsed), isTrue);
    // Saved custom expanded width (190px) is preserved for next expand!
    expect(container.read(Preferences.sidebarWidth), 190.0);

    // 4. Click divider while collapsed -> expands back to saved 190px width!
    await tester.tap(dividerFinder);
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 190.0);
    expect(container.read(Preferences.sidebarCollapsed), isFalse);

    // 5. Click divider while expanded -> collapses to 80px, then drag out (+200px -> 280px)!
    await tester.tap(dividerFinder);
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 80.0);

    await tester.drag(dividerFinder, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(railFinder).width, 280.0);
    expect(container.read(Preferences.sidebarCollapsed), isFalse);
    expect(container.read(Preferences.sidebarWidth), 280.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('promotes Proxies to a first-level destination on desktop and mobile', (tester) async {
    final handle = tester.ensureSemantics();
    final desktopContainer = await pumpShell(
      tester,
      size: const Size(1000, 800),
      mobile: false,
      showProxies: true,
      showProfiles: true,
    );

    for (final title in ['Home', 'Proxies', 'Profiles', 'Settings', 'Logs', 'About']) {
      expect(destination(title), findsOne, reason: '$title is missing on desktop');
    }
    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Proxies')));
    await tester.pumpAndSettle();
    expect(find.text('page /proxies'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    desktopContainer.dispose();

    await pumpShell(
      tester,
      size: const Size(400, 800),
      mobile: true,
      showProxies: true,
    );

    for (final title in ['Home', 'Proxies', 'Settings']) {
      expect(destination(title), findsOne, reason: '$title is missing on mobile');
    }
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Settings')));
    await tester.pumpAndSettle();
    expect(find.text('page /settings'), findsOneWidget);
    expect(destination('Settings').evaluate().single.getSemanticsData().flagsCollection.isSelected, Tristate.isTrue);
    handle.dispose();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });
}
