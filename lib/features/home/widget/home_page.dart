import 'package:dartx/dartx.dart';
import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/widget/firewall_quick_widgets.dart';
import 'package:hiddify/features/home/widget/connection_button.dart';
import 'package:hiddify/features/home/widget/home_compact_controls.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart';
import 'package:hiddify/gen/assets.gen.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class HomePage extends HookConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final reduceAnimations = ref.watch(Preferences.reduceAnimations);
    final isConnected = ref.watch(
      connectionNotifierProvider.select(
        (s) => switch (s.value) {
          Connected() || HotReloading() => true,
          _ => false,
        },
      ),
    );

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final showVersionBadge = !isConnected || screenWidth >= 560;
    final compactBar = screenWidth < 480;
    final actionDensity = compactBar ? VisualDensity.compact : null;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Assets.images.logo.svg(height: 26, width: 26),
            const Gap(9),
            Flexible(
              child: Text(
                t.common.appTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            if (showVersionBadge) ...[
              const Gap(8),
              const AppVersionLabel(),
            ],
          ],
        ),
        actions: [
          const HomeTopBarConnectedAction(),
          if (isConnected) Gap(compactBar ? 2 : 6),
          IconButton(
            visualDensity: actionDensity,
            iconSize: 21,
            color: scheme.onSurfaceVariant,
            tooltip: t.pages.leakTest.title,
            icon: const Icon(Icons.policy_outlined),
            onPressed: () => context.goNamed('leakTest'),
          ),
          HomeQuickSettingsIconButton(compact: compactBar),
          Semantics(
            key: const ValueKey("profile_add_button"),
            label: t.pages.profiles.add,
            child: IconButton(
              visualDensity: actionDensity,
              iconSize: 21,
              color: scheme.onSurfaceVariant,
              tooltip: t.pages.profiles.add,
              icon: const Icon(Icons.add_rounded),
              onPressed: () => ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile(),
            ),
          ),
          Gap(compactBar ? 6 : 12),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Dynamic world map: subtle backdrop when idle, smooth fly-to exit IP & sonar HUD when connected.
          const RepaintBoundary(child: HomeGeoIpMap()),

          // Strict KillSwitch lockdown banner when disconnected with Strict mode active.
          const HomeStrictLockdownBanner(),

          // Center connect button + dual micro-pill: animates out smoothly on connect, then unmounts completely.
          Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: isConnected ? 0.0 : 1.0),
              duration: Duration(milliseconds: reduceAnimations ? 100 : 360),
              curve: Curves.easeOutCubic,
              builder: (context, visibility, child) {
                if (visibility <= 0.001) return const SizedBox.shrink();
                return IgnorePointer(
                  ignoring: isConnected,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      IgnorePointer(
                        child: Opacity(
                          opacity: visibility.clamp(0.0, 1.0),
                          child: SizedBox(
                            key: const ValueKey('home_center_cta_scrim'),
                            width: 340,
                            height: 320,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: RadialGradient(
                                  colors: [
                                    scheme.surface.withValues(alpha: 0.72),
                                    scheme.surface.withValues(alpha: 0.36),
                                    scheme.surface.withValues(alpha: 0.0),
                                  ],
                                  stops: const [0.0, 0.52, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Transform.scale(
                        scale: 0.72 + 0.28 * visibility,
                        child: Opacity(
                          opacity: visibility.clamp(0.0, 1.0),
                          child: child,
                        ),
                      ),
                    ],
                  ),
                );
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ConnectionButton(),
                      HomeDualMicroPill(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The logo, the app's name and its version, at the top of the home page.
class HomeTitle extends ConsumerWidget {
  const HomeTitle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    return Row(
      children: [
        // Both sides: the SVG is decoded after the first frame, and until then flutter_svg lays
        // out an empty box of the given size. With the height alone that box had no width,
        // so the title moved right when the logo arrived (#2789).
        Assets.images.logo.svg(width: 24, height: 24),
        const Gap(8),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: t.common.appTitle),
              const TextSpan(text: " "),
              const WidgetSpan(child: AppVersionLabel(), alignment: PlaceholderAlignment.middle),
            ],
          ),
        ),
      ],
    );
  }
}

class AppVersionLabel extends HookConsumerWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);

    final version = ref.watch(appInfoProvider).requireValue.presentVersion;
    if (version.isBlank) return const SizedBox();

    final scheme = theme.colorScheme;
    return Semantics(
      label: t.common.version,
      button: false,
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: AppRadius.stadium,
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
        child: Text(
          version,
          textDirection: TextDirection.ltr,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
