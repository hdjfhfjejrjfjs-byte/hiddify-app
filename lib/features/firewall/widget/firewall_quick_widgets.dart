import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/blocklist/widget/blocklist_page.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class FirewallQuickSection extends HookConsumerWidget {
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
    final isExpanded = useState(false);
    final panelKey = useMemoized(GlobalKey.new);

    final isAppleNeBackend =
        status.backend == FirewallBackendKind.iosNetworkExtension ||
        status.backend == FirewallBackendKind.macosNetworkExtension;
    final isAndroidBackend =
        status.backend == FirewallBackendKind.androidVpnLockdown || PlatformUtils.isAndroid;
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
                    Flexible(
                      child: Text(
                        text.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      ),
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
                  backgroundColor: isExpanded.value ? scheme.primary.withValues(alpha: 0.12) : null,
                ),
                onPressed: () {
                  final next = !isExpanded.value;
                  isExpanded.value = next;
                  if (next) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      final panelContext = panelKey.currentContext;
                      if (panelContext != null && panelContext.mounted) {
                        Scrollable.ensureVisible(
                          panelContext,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                        );
                      }
                    });
                  }
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.tune_rounded, size: 16),
                    const SizedBox(width: 4),
                    Text(t.pages.settings.title),
                    const SizedBox(width: 2),
                    AnimatedRotation(
                      turns: isExpanded.value ? 0.5 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: const Icon(Icons.expand_more_rounded, size: 18),
                    ),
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
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: isExpanded.value
                ? Padding(
                    key: panelKey,
                    padding: const EdgeInsets.only(top: 10, bottom: 2),
                    child: const _QuickFirewallSettingsPanel(),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _QuickFirewallSettingsPanel extends ConsumerWidget {
  const _QuickFirewallSettingsPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.firewall;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final mode = ref.watch(FirewallPreferences.mode);
    final allowLan = ref.watch(FirewallPreferences.allowLan);
    final blockIpv6 = ref.watch(FirewallPreferences.blockIpv6);
    final dnsProtection = ref.watch(FirewallPreferences.dnsLeakProtection);
    final holdToStop = ref.watch(FirewallPreferences.holdToStop);
    final allowedCidrs = ref.watch(FirewallPreferences.allowedCidrs);
    final allowedDns = ref.watch(FirewallPreferences.allowedDns);
    final syncedBlockedIpCount = ref.watch(
      blocklistNotifierProvider.select((s) => s.enabledIpCount),
    );
    final serviceMode = ref.watch(ConfigOptions.serviceMode);
    final status = ref.watch(firewallNotifierProvider);

    final isAppleNeBackend =
        status.backend == FirewallBackendKind.iosNetworkExtension ||
        status.backend == FirewallBackendKind.macosNetworkExtension;
    final isAndroidBackend =
        status.backend == FirewallBackendKind.androidVpnLockdown || PlatformUtils.isAndroid;
    final isHostFirewall = !isAppleNeBackend && !isAndroidBackend;
    final requiresTunNotice =
        mode == KillSwitchMode.soft &&
        serviceMode != ServiceMode.tun &&
        serviceMode != ServiceMode.router &&
        (status.backend == FirewallBackendKind.macosPf ||
            status.backend == FirewallBackendKind.linuxNftables ||
            status.backend == FirewallBackendKind.linuxIptables);

    return Material(
      key: const ValueKey('quick_firewall_settings_panel'),
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    Text(
                      text.backendLabel(backend: status.backend.displayLabel),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    if (status.active && status.activeRuleCount > 0)
                      Text(
                        text.rulesCount(n: status.activeRuleCount),
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
                if (status.leftoverRecovered) ...[
                  const Gap(6),
                  Text(
                    text.leftoverRecovered,
                    style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                  ),
                ],
                if (requiresTunNotice) ...[
                  const Gap(6),
                  Text(
                    text.statusRequiresTunHint,
                    key: const ValueKey('quick_firewall_requires_tun_hint'),
                    style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                  ),
                ],
                if (isAndroidBackend && !status.strictLockdown) ...[
                  const Gap(6),
                  Text(
                    text.statusAndroidLockdownHint,
                    key: const ValueKey('quick_firewall_android_lockdown_hint'),
                    style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                  ),
                ],
                if (status.lastError != null && status.lastError!.trim().isNotEmpty) ...[
                  const Gap(8),
                  DecoratedBox(
                    key: const ValueKey('quick_firewall_last_error_banner'),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
                          const Gap(8),
                          Expanded(
                            child: SelectableText(
                              status.lastError!,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (status.needsDesktopPrivilege) ...[
                  const Gap(8),
                  Row(
                    children: [
                      Icon(Icons.admin_panel_settings_outlined, size: 16, color: scheme.error),
                      const Gap(6),
                      Expanded(
                        child: Text(
                          text.privilegeNeeded,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                        ),
                      ),
                      if (status.elevationAvailable)
                        TextButton(
                          key: const ValueKey('quick_firewall_elevate_btn'),
                          onPressed: () => ref.read(firewallNotifierProvider.notifier).requestElevationAndApply(),
                          child: Text(text.elevateAction),
                        ),
                    ],
                  ),
                ],
                const Gap(8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!isAndroidBackend)
                      OutlinedButton.icon(
                        key: const ValueKey('quick_firewall_inspect_rules_btn'),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        icon: const Icon(Icons.code_rounded, size: 15),
                        label: Text(text.inspectRules),
                        onPressed: () => showFirewallRulePreviewSheet(context, ref, t),
                      ),
                    if (!isAndroidBackend && (mode.isEnabled || status.active || status.installedInKernel))
                      OutlinedButton.icon(
                        key: const ValueKey('quick_firewall_emergency_reset_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: scheme.error,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.restart_alt_rounded, size: 15),
                        label: Text(text.emergencyReset),
                        onPressed: () async {
                          await ref.read(firewallNotifierProvider.notifier).emergencyReset();
                          ref.read(inAppNotificationControllerProvider).showSuccessToast(text.emergencyResetDone);
                        },
                      ),
                    if (isAndroidBackend)
                      OutlinedButton.icon(
                        key: const ValueKey('quick_firewall_android_refresh_btn'),
                        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                        icon: const Icon(Icons.refresh_rounded, size: 15),
                        label: Text(t.pages.home.map.live.refreshNow),
                        onPressed: () => ref.read(firewallNotifierProvider.notifier).refreshPlatformStatus(),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (!isAndroidBackend) ...[
            const Divider(height: 1),
            SwitchListTile.adaptive(
              key: const ValueKey('quick_firewall_switch_allow_lan'),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              secondary: const Icon(Icons.lan_rounded, size: 20),
              title: Text(text.allowLan),
              subtitle: Text(text.allowLanHint),
              value: allowLan,
              onChanged: ref.read(firewallNotifierProvider.notifier).setAllowLan,
            ),
            if (isHostFirewall)
              SwitchListTile.adaptive(
                key: const ValueKey('quick_firewall_switch_block_ipv6'),
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                secondary: const Icon(Icons.vpn_lock_rounded, size: 20),
                title: Text(text.blockIpv6),
                subtitle: Text(text.blockIpv6Hint),
                value: blockIpv6,
                onChanged: ref.read(firewallNotifierProvider.notifier).setBlockIpv6,
              ),
            SwitchListTile.adaptive(
              key: const ValueKey('quick_firewall_switch_dns_protection'),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              secondary: const Icon(Icons.dns_rounded, size: 20),
              title: Text(text.dnsLeakProtection),
              subtitle: Text(text.dnsLeakProtectionHint),
              value: dnsProtection,
              onChanged: ref.read(firewallNotifierProvider.notifier).setDnsLeakProtection,
            ),
            SwitchListTile.adaptive(
              key: const ValueKey('quick_firewall_switch_hold_to_stop'),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              secondary: const Icon(Icons.touch_app_rounded, size: 20),
              title: Text(t.pages.killSwitch.hold),
              subtitle: Text(t.pages.killSwitch.holdSubtitle),
              value: holdToStop,
              onChanged: ref.read(firewallNotifierProvider.notifier).setHoldToStop,
            ),
          ],
          if (isHostFirewall) ...[
            const Divider(height: 1),
            FirewallExceptionChipSection(
              sectionKey: const ValueKey('quick_firewall_allowed_cidrs_section'),
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              icon: Icons.alt_route_rounded,
              title: text.allowedCidrs,
              subtitle: text.allowedCidrsHint,
              emptyLabel: text.noneConfigured,
              addLabel: text.addEntry,
              items: allowedCidrs,
              onAddPressed: () => showAddFirewallEntryDialog(
                context: context,
                t: t,
                title: text.allowedCidrs,
                hint: text.inputIpCidrHint,
                onSubmit: ref.read(firewallNotifierProvider.notifier).addAllowedCidr,
              ),
              onRemove: ref.read(firewallNotifierProvider.notifier).removeAllowedCidr,
            ),
            FirewallExceptionChipSection(
              sectionKey: const ValueKey('quick_firewall_allowed_dns_section'),
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              icon: Icons.manage_search_rounded,
              title: text.allowedDns,
              subtitle: text.allowedDnsHint,
              emptyLabel: text.noneConfigured,
              addLabel: text.addEntry,
              items: allowedDns,
              onAddPressed: () => showAddFirewallEntryDialog(
                context: context,
                t: t,
                title: text.allowedDns,
                hint: text.inputDnsIpHint,
                onSubmit: ref.read(firewallNotifierProvider.notifier).addAllowedDns,
              ),
              onRemove: ref.read(firewallNotifierProvider.notifier).removeAllowedDns,
            ),
            const Divider(height: 1),
            InkWell(
              key: const ValueKey('quick_firewall_open_blocklist_btn'),
              onTap: () {
                final router = GoRouter.maybeOf(context);
                final rootNav = Navigator.of(context, rootNavigator: true);
                if (Navigator.of(context).canPop()) {
                  Navigator.of(context).pop();
                }
                if (router != null) {
                  router.pushNamed('blocklist');
                } else {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    rootNav.push(MaterialPageRoute<void>(builder: (_) => const BlocklistPage()));
                  });
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    Icon(Icons.gpp_bad_rounded, color: semantic.danger, size: 20),
                    const Gap(12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.pages.settings.blocklist.firewallSyncCardTitle,
                            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const Gap(2),
                          Text(
                            t.pages.settings.blocklist.firewallSyncCardSubtitle(
                              count: syncedBlockedIpCount,
                            ),
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    const Gap(8),
                    Text(
                      t.pages.settings.blocklist.openBlocklist,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Gap(2),
                    Icon(Icons.chevron_right_rounded, size: 18, color: scheme.primary),
                  ],
                ),
              ),
            ),
          ],
          if (status.allowedEndpoints.isNotEmpty) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text.autoEndpoints,
                    style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const Gap(6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final ep in status.allowedEndpoints)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.cloud_done_outlined, size: 14),
                          label: Text(ep, style: theme.textTheme.labelSmall?.copyWith(fontFamily: 'monospace')),
                        ),
                    ],
                  ),
                ],
              ),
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
