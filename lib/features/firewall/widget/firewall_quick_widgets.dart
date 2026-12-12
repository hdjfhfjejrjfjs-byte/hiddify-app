import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class FirewallQuickSection extends ConsumerWidget {
  const FirewallQuickSection({super.key});

  static const _androidPlatformChannel = MethodChannel('com.hiddify.app/platform');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.firewall;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final mode = ref.watch(FirewallPreferences.mode);
    final status = ref.watch(firewallNotifierProvider);

    final isAppleNeBackend = status.isAppleNeBackend;
    final isAndroidBackend = status.isAndroidBackend;
    final (badgeColor, badgeText) = isAndroidBackend
        ? (status.strictLockdown
            ? (semantic.success, text.statusActive)
            : (scheme.onSurfaceVariant, text.statusOff))
        : switch ((mode, status.active, status.strictLockdown)) {
            (_, _, true) => (semantic.danger, text.statusLockdown),
            (_, true, false) => (semantic.success, text.statusActive),
            (KillSwitchMode.soft || KillSwitchMode.strict, false, false) => (
              semantic.info,
              isAppleNeBackend ? text.statusNeStandby : text.statusStandby,
            ),
            _ => (scheme.onSurfaceVariant, text.statusOff),
          };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.shield_outlined, size: 18),
              const Gap(8),
              Expanded(
                child: Row(
                  children: [
                    Text(
                      text.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const Gap(6),
                    Flexible(
                      child: Container(
                        key: const ValueKey('quick_settings_firewall_status_badge'),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          badgeText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.5,
                            color: badgeColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Gap(8),
              TextButton(
                key: const ValueKey('quick_settings_open_firewall_btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: () {
                  final isMobile = Breakpoint(context).isMobile();
                  final router = GoRouter.maybeOf(context);
                  final rootNav = Navigator.of(context, rootNavigator: true);
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                  }
                  if (router != null) {
                    if (isMobile) {
                      router.goNamed('firewallOptions');
                    } else {
                      router.goNamed('settings', queryParameters: const {'section': 'firewall'});
                    }
                  } else {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      rootNav.push(MaterialPageRoute<void>(builder: (_) => const FirewallOptionsPage()));
                    });
                  }
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.pages.settings.title),
                    const SizedBox(width: 2),
                    const Icon(Icons.chevron_right_rounded, size: 18),
                  ],
                ),
              ),
            ],
          ),
          const Gap(4),
          if (isAndroidBackend)
            OutlinedButton.icon(
              key: const ValueKey('quick_settings_android_vpn_settings_btn'),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text(text.openSystemVpnSettings),
              onPressed: () => _androidPlatformChannel.invokeMethod<void>('open_vpn_settings'),
            )
          else
            SegmentedButton<KillSwitchMode>(
              key: const ValueKey('quick_settings_firewall_segmented'),
              showSelectedIcon: false,
              segments: [
                for (final candidate in KillSwitchMode.values)
                  ButtonSegment(
                    value: candidate,
                    label: Text(candidate.presentShort(t), overflow: TextOverflow.ellipsis),
                  ),
              ],
              selected: {mode},
              onSelectionChanged: (newSet) => selectFirewallMode(context, ref, newSet.first, t),
            ),
          if (status.lastError != null && status.lastError!.trim().isNotEmpty) ...[
            const Gap(6),
            Text(
              status.lastError!,
              key: const ValueKey('quick_firewall_last_error_banner'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

class HomeStrictLockdownBanner extends ConsumerWidget {
  const HomeStrictLockdownBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(FirewallPreferences.mode);
    final status = ref.watch(firewallNotifierProvider);
    final isDisconnected = ref.watch(
      connectionNotifierProvider.select(
        (s) => switch (s.value) {
          Disconnected() || null => true,
          _ => false,
        },
      ),
    );
    if (mode != KillSwitchMode.strict || !isDisconnected || !status.strictLockdown) {
      return const SizedBox.shrink();
    }

    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.firewall;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final danger = AppSemanticColors.of(context).danger;

    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: DecoratedBox(
              key: const ValueKey('home_strict_lockdown_banner'),
              decoration: BoxDecoration(
                color: Color.alphaBlend(danger.withValues(alpha: 0.16), scheme.surfaceContainerHigh),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: danger.withValues(alpha: 0.55)),
              ),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 8, 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.lock_rounded, size: 16, color: danger),
                    const Gap(8),
                    Flexible(
                      child: Text(
                        text.lockdownBanner,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: danger,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Gap(8),
                    TextButton(
                      key: const ValueKey('home_strict_unlock_btn'),
                      style: TextButton.styleFrom(
                        foregroundColor: danger,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      onPressed: () => ref
                          .read(firewallNotifierProvider.notifier)
                          .setMode(KillSwitchMode.off, elevateIfNeeded: true),
                      child: Text(text.unlockAction),
                    ),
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
