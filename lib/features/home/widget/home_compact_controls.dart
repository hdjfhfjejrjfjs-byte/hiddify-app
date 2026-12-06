import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/keep_top/keep_top.dart';
import 'package:hiddify/features/proxy/model/proxy_entity.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/stats/notifier/stats_notifier.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/number_formatters.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Compact `[ ⚡ Current Node › ]` capsule shown below the connect button when idle.
class HomeDualMicroPill extends ConsumerWidget {
  const HomeDualMicroPill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeProfile = ref.watch(activeProfileProvider).value;
    if (activeProfile == null) return const SizedBox.shrink();

    final pendingSelection = ref.watch(pendingProxySelectionProvider);
    final liveServer = ref.watch(activeProxyCardProvider.select((c) => c?.server));
    final offlineList = ref.watch(activeProfileProxiesProvider).value;
    final proxyCount = ref.watch(profileProxyCountProvider(activeProfile.id)).value;
    final firstNodeLabel = liveServer != null && liveServer.tag.isNotEmpty
        ? liveServer.name
        : pendingSelection != null && pendingSelection.profileId == activeProfile.id
        ? pendingSelection.outboundTag.split('§').first.trim()
        : offlineList != null && offlineList.isNotEmpty
        ? offlineProxyToOutboundInfo(offlineList.first).name
        : (proxyCount != null && proxyCount > 0 ? t.pages.profiles.nodeCount(n: proxyCount) : t.pages.proxies.title);

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.92),
        shape: StadiumBorder(
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.85)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.goNamed('proxies'),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: 36,
              maxWidth: (MediaQuery.sizeOf(context).width - 40).clamp(160.0, 320.0),
            ),
            child: SizedBox(
              height: 36,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 10, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.bolt_rounded, size: 15, color: scheme.primary),
                    const Gap(5),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 200),
                        child: Text(
                          firstNodeLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                    ),
                    const Gap(2),
                    Icon(Icons.chevron_right_rounded, size: 16, color: scheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Top-right connected status & one-click disconnect capsule (`[ ● Connected · Disconnect ]`).
class HomeTopBarConnectedAction extends ConsumerWidget {
  const HomeTopBarConnectedAction({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(connectionNotifierProvider).value;
    final isConnected = status is Connected || status is HotReloading;
    if (!isConnected) return const SizedBox.shrink();

    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final green = semantic.success;
    final danger = semantic.danger;
    final delay = ref.watch(activeProxyNotifierProvider.select((p) => p.value?.urlTestDelay ?? 0));
    final validDelay = ConnectionConst.isValidDelay(delay);
    final screenWidth = MediaQuery.sizeOf(context).width;

    return Container(
      height: 34,
      padding: const EdgeInsetsDirectional.fromSTEB(11, 0, 4, 0),
      decoration: ShapeDecoration(
        color: Color.alphaBlend(green.withValues(alpha: 0.14), scheme.surfaceContainerLow),
        shape: StadiumBorder(side: BorderSide(color: green.withValues(alpha: 0.48))),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: green,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: green.withValues(alpha: 0.6), blurRadius: 6)],
            ),
          ),
          const Gap(7),
          Text(
            status is HotReloading
                ? t.connection.hotReloading
                : (validDelay && screenWidth >= 400
                      ? '${t.connection.connected} · ${delay}ms'
                      : t.connection.connected),
            style: theme.textTheme.labelMedium?.copyWith(
              color: green,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const Gap(8),
          Material(
            color: danger.withValues(alpha: 0.20),
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => ref.read(connectionNotifierProvider.notifier).toggleConnection(),
              child: SizedBox(
                height: 26,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.power_settings_new_rounded, size: 13, color: danger),
                      const Gap(4),
                      Text(
                        t.connection.disconnect,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: danger,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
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

/// Top-right Quick Settings slider icon button with status dot when special mode/chain is active.
class HomeQuickSettingsIconButton extends ConsumerWidget {
  const HomeQuickSettingsIconButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    if (!hasAnyProfile) return const SizedBox.shrink();

    final t = ref.watch(translationsProvider).requireValue;
    final scheme = Theme.of(context).colorScheme;
    final serviceMode = ref.watch(ConfigOptions.serviceMode);
    final chainStatus = ref.watch(ConfigOptions.chainStatus);
    final lanSharing = ref.watch(ConfigOptions.allowConnectionFromLan);
    final killSwitchMode = ref.watch(FirewallPreferences.mode);
    final hasBadge =
        chainStatus != ChainStatus.off ||
        serviceMode == ServiceMode.proxy ||
        lanSharing ||
        killSwitchMode.isEnabled;
    final badgeColor = serviceMode == ServiceMode.proxy || killSwitchMode == KillSwitchMode.strict
        ? scheme.error
        : ChainConst.warpColor;

    return Semantics(
      key: const ValueKey('home_quick_settings_button'),
      label: t.pages.home.quickSettings,
      child: IconButton(
        tooltip: t.pages.home.quickSettings,
        onPressed: () => ref.read(bottomSheetsNotifierProvider.notifier).showQuickSettings(),
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            const Icon(Icons.tune_rounded),
            if (hasBadge)
              PositionedDirectional(
                end: -1,
                top: -1,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: badgeColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: scheme.surface, width: 1.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shared visibility predicate for [AutoFallbackSpeedPill] so [HomeGeoIpMap] can position
/// its bottom-start HUD controls cleanly above the speed pill without overlap across breakpoints.
bool isAutoFallbackSpeedPillVisible(BuildContext context, WidgetRef ref) {
  final isConnected = ref.watch(
    connectionNotifierProvider.select(
      (s) => switch (s.value) {
        Connected() || HotReloading() => true,
        _ => false,
      },
    ),
  );
  if (!isConnected) return false;
  final hasSharedPrefs = ref.watch(sharedPreferencesProvider).hasValue;
  final persistedCollapsed = hasSharedPrefs ? ref.watch(Preferences.sidebarCollapsed) : null;
  final breakpoint = Breakpoint(context);
  final isMobile = breakpoint.isMobile();
  final isSidebarCollapsed = persistedCollapsed ?? !breakpoint.isDesktop();
  return isMobile || isSidebarCollapsed;
}

/// Translucent bottom-left live speed pill shown ONLY when connected AND sidebar is collapsed or on mobile.
class AutoFallbackSpeedPill extends ConsumerWidget {
  const AutoFallbackSpeedPill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isAutoFallbackSpeedPillVisible(context, ref)) return const SizedBox.shrink();

    final (uplink, downlink) = ref.watch(
      statsNotifierProvider.select((stats) {
        final s = stats.asData?.value;
        return s == null ? (0, 0) : (s.uplink.toInt(), s.downlink.toInt());
      }),
    );

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.86),
            shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.75))),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('↑ ', style: theme.textTheme.labelMedium?.copyWith(color: semantic.info, fontWeight: FontWeight.w700)),
              Text(
                uplink.speed(),
                style: theme.textTheme.labelMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Gap(10),
              Text('↓ ', style: theme.textTheme.labelMedium?.copyWith(color: semantic.success, fontWeight: FontWeight.w700)),
              Text(
                downlink.speed(),
                style: theme.textTheme.labelMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
