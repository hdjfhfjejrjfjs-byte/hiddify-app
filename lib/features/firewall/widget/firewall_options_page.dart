import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/widget/section_header.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_host_resolver.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/features/firewall/widget/timed_domain_bypass_widgets.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Prompts the user for confirmation before enabling [KillSwitchMode.strict], matching Amnezia's
/// Always-On KillSwitch lockdown warning.
Future<bool> confirmStrictKillSwitchDialog(BuildContext context, Translations t) async {
  final text = t.pages.settings.firewall;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('firewall_strict_confirm_dialog'),
      icon: Icon(Icons.gpp_maybe_rounded, color: Theme.of(ctx).colorScheme.error),
      title: Text(text.strictConfirmTitle),
      content: Text(text.strictConfirmMsg),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(t.common.cancel),
        ),
        FilledButton(
          key: const ValueKey('firewall_strict_confirm_btn'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
            foregroundColor: Theme.of(ctx).colorScheme.onError,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(t.common.kContinue),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<void> selectFirewallMode(
  BuildContext context,
  WidgetRef ref,
  KillSwitchMode target,
  Translations t,
) async {
  final current = ref.read(FirewallPreferences.mode);
  if (current == target) return;
  final status = ref.read(firewallNotifierProvider);
  final isHostFirewall = status.isHostFirewallBackend;
  if (target == KillSwitchMode.strict && isHostFirewall) {
    final ok = await confirmStrictKillSwitchDialog(context, t);
    if (!ok || !context.mounted) return;
  }
  final isConnected = ref.read(connectionNotifierProvider).value?.isRunning == true;
  final needsElevate =
      target == KillSwitchMode.strict ||
      (target == KillSwitchMode.soft && isConnected) ||
      (target == KillSwitchMode.off && (status.active || status.installedInKernel));
  await ref
      .read(firewallNotifierProvider.notifier)
      .setMode(target, elevateIfNeeded: needsElevate);
}

Future<void> showAddFirewallEntryDialog({
  required BuildContext context,
  required Translations t,
  required String title,
  required String hint,
  required Future<bool> Function(String) onSubmit,
  Future<int> Function(Iterable<String>)? onSubmitMany,
  bool singleIpOnly = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AddFirewallEntryDialog(
      t: t,
      title: title,
      hint: hint,
      onSubmit: onSubmit,
      onSubmitMany: onSubmitMany,
      singleIpOnly: singleIpOnly,
    ),
  );
}

Future<void> showFirewallRulePreviewSheet(
  BuildContext context,
  WidgetRef ref,
  Translations t,
) async {
  final preview = await ref.read(firewallNotifierProvider.notifier).previewCurrentRules();
  if (!context.mounted) return;
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.94,
      builder: (ctx, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Row(
            children: [
              Icon(Icons.terminal_rounded, color: scheme.primary),
              const Gap(8),
              Expanded(
                child: Text(
                  '${t.pages.settings.firewall.inspectRules} · ${preview.backend.displayLabel}',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: MaterialLocalizations.of(ctx).copyButtonLabel,
                icon: const Icon(Icons.copy_rounded, size: 18),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: preview.renderedScript));
                },
              ),
            ],
          ),
          const Gap(8),
          for (final anchor in preview.anchors)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            anchor.enabled ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded,
                            size: 15,
                            color: anchor.enabled ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                          const Gap(6),
                          Expanded(
                            child: Text(
                              anchor.name,
                              style: theme.textTheme.labelLarge?.copyWith(fontFamily: 'monospace'),
                            ),
                          ),
                        ],
                      ),
                      const Gap(2),
                      Text(anchor.description, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ),
            ),
          if (preview.renderedScript.isNotEmpty) ...[
            const Gap(8),
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  preview.renderedScript,
                  style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.35),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class FirewallOptionsPage extends ConsumerWidget {
  const FirewallOptionsPage({super.key, this.embedded = false});

  final bool embedded;

  static const _platformChannel = MethodChannel('com.hiddify.app/platform');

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
    final globalBlocklist = ref.watch(blocklistNotifierProvider);
    final syncedBlockedIpCount = globalBlocklist.enabledIpCidrs.length;
    final serviceMode = ref.watch(ConfigOptions.serviceMode);
    final status = ref.watch(firewallNotifierProvider);
    final isAppleNeBackend = status.isAppleNeBackend;
    final isAndroidBackend = status.isAndroidBackend;
    final isHostFirewall = status.isHostFirewallBackend;
    final requiresTunNotice =
        mode == KillSwitchMode.soft &&
        serviceMode != ServiceMode.tun &&
        serviceMode != ServiceMode.router &&
        (status.backend == FirewallBackendKind.macosPf ||
            status.backend == FirewallBackendKind.linuxNftables ||
            status.backend == FirewallBackendKind.linuxIptables);

    final (statusColor, statusIcon, statusHeadline) = isAndroidBackend
        ? (status.strictLockdown
            ? (semantic.success, Icons.verified_user_rounded, text.statusLockdown)
            : (scheme.onSurfaceVariant, Icons.shield_outlined, text.statusOff))
        : switch ((mode, status.active, status.strictLockdown)) {
            (_, _, true) => (semantic.danger, Icons.lock_rounded, text.statusLockdown),
            (_, true, false) => (semantic.success, Icons.verified_user_rounded, text.statusActive),
            (KillSwitchMode.soft || KillSwitchMode.strict, false, false) => (
              semantic.info,
              Icons.shield_outlined,
              isAppleNeBackend ? text.statusNeStandby : text.statusStandby,
            ),
            _ => (scheme.onSurfaceVariant, Icons.shield_outlined, text.statusOff),
          };

    final statusBannerBorderRadius = BorderRadius.circular(12);
    final innerCardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
    );

    final statusActions = <Widget>[
      if (!isAndroidBackend)
        OutlinedButton.icon(
          key: const ValueKey('firewall_inspect_rules_btn'),
          style: OutlinedButton.styleFrom(
            foregroundColor: scheme.onSurface,
            backgroundColor: scheme.surfaceContainerHigh.withValues(alpha: 0.72),
            side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.75)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          icon: const Icon(Icons.code_rounded, size: 15),
          label: Text(text.inspectRules),
          onPressed: () => showFirewallRulePreviewSheet(context, ref, t),
        ),
      if (!isAndroidBackend && (mode.isEnabled || status.active || status.installedInKernel))
        OutlinedButton.icon(
          key: const ValueKey('firewall_emergency_reset_btn'),
          style: OutlinedButton.styleFrom(
            foregroundColor: semantic.danger,
            backgroundColor: Color.alphaBlend(
              semantic.danger.withValues(alpha: 0.14),
              scheme.surfaceContainerHigh,
            ),
            side: BorderSide(color: semantic.danger.withValues(alpha: 0.45)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          icon: const Icon(Icons.restart_alt_rounded, size: 15),
          label: Text(text.emergencyReset),
          onPressed: () async {
            final st = await ref.read(firewallNotifierProvider.notifier).emergencyReset();
            final notifier = ref.read(inAppNotificationControllerProvider);
            if (st.ok && !st.installedInKernel) {
              notifier.showSuccessToast(text.emergencyResetDone);
            } else {
              notifier.showErrorToast(st.lastError ?? text.privilegeNeeded);
            }
          },
        ),
      if (isAndroidBackend) ...[
        FilledButton.tonalIcon(
          key: const ValueKey('firewall_android_vpn_settings_btn'),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: Text(text.openSystemVpnSettings),
          onPressed: () => _platformChannel.invokeMethod<void>('open_vpn_settings'),
        ),
        OutlinedButton.icon(
          key: const ValueKey('firewall_android_refresh_btn'),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: Text(t.pages.home.map.live.refreshNow),
          onPressed: () => ref.read(firewallNotifierProvider.notifier).refreshPlatformStatus(),
        ),
      ],
    ];

    final statusSummary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(statusIcon, color: statusColor, size: 20),
            const Gap(8),
            Flexible(
              child: Text(
                statusHeadline,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: statusColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const Gap(4),
        Wrap(
          spacing: 6,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              text.backendLabel(backend: status.backend.displayLabel),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (status.active && status.activeRuleCount > 0) ...[
              Text(
                '·',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                text.rulesCount(n: status.activeRuleCount),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ],
    );

    final leakProtectionTiles = <Widget>[
      SwitchListTile.adaptive(
        key: const ValueKey('firewall_switch_allow_lan'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        secondary: Icon(Icons.lan_rounded, size: 22, color: scheme.onSurfaceVariant),
        title: Text(text.allowLan),
        subtitle: Text(text.allowLanHint),
        value: allowLan,
        onChanged: ref.read(firewallNotifierProvider.notifier).setAllowLan,
      ),
      if (isHostFirewall)
        SwitchListTile.adaptive(
          key: const ValueKey('firewall_switch_block_ipv6'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          secondary: Icon(Icons.vpn_lock_rounded, size: 22, color: scheme.onSurfaceVariant),
          title: Text(text.blockIpv6),
          subtitle: Text(text.blockIpv6Hint),
          value: blockIpv6,
          onChanged: ref.read(firewallNotifierProvider.notifier).setBlockIpv6,
        ),
      SwitchListTile.adaptive(
        key: const ValueKey('firewall_switch_dns_protection'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        secondary: Icon(Icons.dns_rounded, size: 22, color: scheme.onSurfaceVariant),
        title: Text(text.dnsLeakProtection),
        subtitle: Text(text.dnsLeakProtectionHint),
        value: dnsProtection,
        onChanged: ref.read(firewallNotifierProvider.notifier).setDnsLeakProtection,
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('firewall_switch_hold_to_stop'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        secondary: Icon(Icons.touch_app_rounded, size: 22, color: scheme.onSurfaceVariant),
        title: Text(t.pages.killSwitch.hold),
        subtitle: Text(t.pages.killSwitch.holdSubtitle),
        value: holdToStop,
        onChanged: ref.read(firewallNotifierProvider.notifier).setHoldToStop,
      ),
    ];

    final list = ListView(
      key: const ValueKey('firewall_options_list'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        // 1. Live Engine Status Banner
        DecoratedBox(
          key: const ValueKey('firewall_status_banner'),
          decoration: BoxDecoration(
            color: Color.alphaBlend(statusColor.withValues(alpha: 0.08), scheme.surfaceContainer),
            borderRadius: statusBannerBorderRadius,
            border: Border.all(color: statusColor.withValues(alpha: 0.34)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontalHeader = constraints.maxWidth >= 460 && statusActions.isNotEmpty;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (horizontalHeader)
                      Row(
                        children: [
                          Expanded(child: statusSummary),
                          const Gap(12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.end,
                            children: statusActions,
                          ),
                        ],
                      )
                    else
                      statusSummary,
                    if (status.leftoverRecovered) ...[
                      const Gap(8),
                      Text(
                        text.leftoverRecovered,
                        style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                      ),
                    ],
                    if (requiresTunNotice) ...[
                      const Gap(8),
                      Text(
                        text.statusRequiresTunHint,
                        key: const ValueKey('firewall_requires_tun_hint'),
                        style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                      ),
                    ],
                    if (isAndroidBackend && !status.strictLockdown) ...[
                      const Gap(8),
                      Text(
                        text.statusAndroidLockdownHint,
                        key: const ValueKey('firewall_android_lockdown_hint'),
                        style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                      ),
                    ],
                    if (status.lastError != null && status.lastError!.trim().isNotEmpty) ...[
                      const Gap(8),
                      DecoratedBox(
                        key: const ValueKey('firewall_last_error_banner'),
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
                              key: const ValueKey('firewall_elevate_btn'),
                              onPressed: () => ref.read(firewallNotifierProvider.notifier).requestElevationAndApply(),
                              child: Text(text.elevateAction),
                            ),
                        ],
                      ),
                    ],
                    if (!horizontalHeader && statusActions.isNotEmpty) ...[
                      const Gap(12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: statusActions,
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),

        // 2. KillSwitch Operating Mode (Desktop host firewall & Apple NetworkExtension only;
        // Android enforces VPN lockdown exclusively via OS system VPN settings)
        if (!isAndroidBackend) ...[
          SectionHeader(text.modeSection, padding: const EdgeInsets.only(top: 18, bottom: 10)),
          LayoutBuilder(
            builder: (context, constraints) {
              final useRowGrid = constraints.maxWidth >= 520;
              final modeCards = [
                for (final candidate in KillSwitchMode.values)
                  _FirewallModeCard(
                    candidate: candidate,
                    selected: mode == candidate,
                    compactRow: !useRowGrid,
                    title: candidate.presentTitle(t),
                    description: candidate.presentDescription(t),
                    onTap: () => selectFirewallMode(context, ref, candidate, t),
                  ),
              ];
              if (useRowGrid) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < modeCards.length; i++) ...[
                        if (i > 0) const Gap(10),
                        Expanded(child: modeCards[i]),
                      ],
                    ],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < modeCards.length; i++) ...[
                    if (i > 0) const Gap(8),
                    modeCards[i],
                  ],
                ],
              );
            },
          ),
        ],

        // 3. Leak Protection Toggles (Unified grouped surface matching the page's card grid)
        if (!isAndroidBackend) ...[
          SectionHeader(text.protectionSection, padding: const EdgeInsets.only(top: 20, bottom: 10)),
          _FirewallGroupedCard(
            shape: innerCardShape,
            children: leakProtectionTiles,
          ),
        ],

        // 4. Exceptions & Custom Rules (Timed Domain Direct Bypass on all platforms; IP/DNS/Blocklist
        // sync on Desktop Host Firewall backends)
        SectionHeader(text.exceptionsSection, padding: const EdgeInsets.only(top: 20, bottom: 10)),
        _FirewallGroupedCard(
          shape: innerCardShape,
          children: [
            const TimedDomainBypassSection(),
            if (isHostFirewall) ...[
              FirewallExceptionChipSection(
                sectionKey: const ValueKey('firewall_allowed_cidrs_section'),
                icon: Icons.alt_route_rounded,
                title: text.allowedCidrs,
                subtitle: text.allowedCidrsHint,
                emptyLabel: text.noneConfigured,
                addLabel: text.addEntry,
                items: allowedCidrs,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onAddPressed: () => showAddFirewallEntryDialog(
                  context: context,
                  t: t,
                  title: text.allowedCidrs,
                  hint: text.inputIpCidrHint,
                  onSubmit: ref.read(firewallNotifierProvider.notifier).addAllowedCidr,
                  onSubmitMany: ref.read(firewallNotifierProvider.notifier).addAllowedCidrs,
                ),
                onRemove: ref.read(firewallNotifierProvider.notifier).removeAllowedCidr,
              ),
              FirewallExceptionChipSection(
                sectionKey: const ValueKey('firewall_allowed_dns_section'),
                icon: Icons.manage_search_rounded,
                title: text.allowedDns,
                subtitle: text.allowedDnsHint,
                emptyLabel: text.noneConfigured,
                addLabel: text.addEntry,
                items: allowedDns,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onAddPressed: () => showAddFirewallEntryDialog(
                  context: context,
                  t: t,
                  title: text.allowedDns,
                  hint: text.inputDnsIpHint,
                  onSubmit: ref.read(firewallNotifierProvider.notifier).addAllowedDns,
                  onSubmitMany: ref.read(firewallNotifierProvider.notifier).addAllowedDnsEntries,
                  singleIpOnly: true,
                ),
                onRemove: ref.read(firewallNotifierProvider.notifier).removeAllowedDns,
              ),
              InkWell(
                key: const ValueKey('firewall_open_blocklist_btn'),
                onTap: () => context.pushNamed('blocklist'),
                child: Padding(
                  key: const ValueKey('firewall_blocked_cidrs_section'),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Icon(Icons.gpp_bad_rounded, color: semantic.danger, size: 22),
                      ),
                      const Gap(16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.pages.settings.blocklist.firewallSyncCardTitle,
                              style: theme.textTheme.bodyLarge,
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
          ],
        ),
        if (status.allowedEndpoints.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 14),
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
    );

    if (embedded) return list;
    return Scaffold(
      appBar: AppBar(title: Text(text.title)),
      body: list,
    );
  }
}

class _FirewallGroupedCard extends StatelessWidget {
  const _FirewallGroupedCard({
    required this.shape,
    required this.children,
  });

  final ShapeBorder shape;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 54,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _FirewallModeCard extends StatelessWidget {
  const _FirewallModeCard({
    required this.candidate,
    required this.selected,
    required this.compactRow,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final KillSwitchMode candidate;
  final bool selected;
  final bool compactRow;
  final String title;
  final String description;
  final VoidCallback onTap;

  IconData get _icon => switch (candidate) {
    KillSwitchMode.off => Icons.remove_moderator_rounded,
    KillSwitchMode.soft => Icons.verified_user_rounded,
    KillSwitchMode.strict => Icons.lock_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radioIcon = Icon(
      selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
      size: 20,
      color: selected ? scheme.primary : scheme.onSurfaceVariant,
    );

    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? Color.alphaBlend(scheme.primary.withValues(alpha: 0.12), scheme.surfaceContainer)
            : scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.55),
            width: selected ? 1.5 : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('firewall_mode_card_${candidate.key}'),
          onTap: onTap,
          child: Padding(
            padding: compactRow
                ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                : const EdgeInsets.all(14),
            child: compactRow
                ? Row(
                    children: [
                      radioIcon,
                      const Gap(12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const Gap(2),
                            Text(
                              description,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: selected
                                  ? scheme.primary.withValues(alpha: 0.18)
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              _icon,
                              size: 17,
                              color: selected ? scheme.primary : scheme.onSurfaceVariant,
                            ),
                          ),
                          const Spacer(),
                          radioIcon,
                        ],
                      ),
                      const Gap(10),
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const Gap(4),
                      Text(
                        description,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _AddFirewallEntryDialog extends ConsumerStatefulWidget {
  const _AddFirewallEntryDialog({
    required this.t,
    required this.title,
    required this.hint,
    required this.onSubmit,
    this.onSubmitMany,
    this.singleIpOnly = false,
  });

  final Translations t;
  final String title;
  final String hint;
  final Future<bool> Function(String) onSubmit;
  final Future<int> Function(Iterable<String>)? onSubmitMany;
  final bool singleIpOnly;

  @override
  ConsumerState<_AddFirewallEntryDialog> createState() => _AddFirewallEntryDialogState();
}

class _AddFirewallEntryDialogState extends ConsumerState<_AddFirewallEntryDialog> {
  late final TextEditingController _controller = TextEditingController();
  String? _errorText;
  bool _resolving = false;
  int _resolveSeq = 0;
  FirewallHostResolveResult? _resolved;
  final Set<String> _selectedIps = <String>{};

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onInputChanged(String value) {
    final nextHost = extractResolvableHostname(value);
    setState(() {
      _errorText = null;
      if (_resolved != null && _resolved!.host != nextHost) {
        _resolved = null;
        _selectedIps.clear();
      }
    });
  }

  Future<void> _resolveHost(String host) async {
    final seq = ++_resolveSeq;
    setState(() {
      _resolving = true;
      _errorText = null;
      _resolved = null;
      _selectedIps.clear();
    });
    final repo = ref.read(firewallRepositoryProvider);
    final resolver = ref.read(firewallHostResolverProvider);
    final result = await resolver.resolve(
      host,
      validator: (ip) => repo.validateIpOrCidr(ip, singleIpOnly: widget.singleIpOnly),
    );
    if (!mounted || seq != _resolveSeq) return;
    final fwText = widget.t.pages.settings.firewall;
    if (result.ips.isEmpty) {
      setState(() {
        _resolving = false;
        _errorText = result.loopbackOnly
            ? fwText.resolveLoopbackOnly
            : (result.fakeIpOnly ? fwText.resolveFakeIpOnly : fwText.resolveFailed);
      });
      return;
    }
    setState(() {
      _resolving = false;
      _resolved = result;
      _selectedIps
        ..clear()
        ..addAll(result.ips);
    });
  }

  Future<void> _handlePrimaryAction() async {
    if (_resolving) return;
    final resolved = _resolved;
    if (resolved != null && resolved.ips.isNotEmpty) {
      final chosen = resolved.ips.where(_selectedIps.contains).toList(growable: false);
      if (chosen.isEmpty) return;
      var savedCount = 0;
      if (widget.onSubmitMany != null) {
        savedCount = await widget.onSubmitMany!(chosen);
      } else {
        for (final ip in chosen) {
          if (await widget.onSubmit(ip)) savedCount++;
        }
      }
      if (!mounted) return;
      if (savedCount > 0) {
        Navigator.of(context).pop();
      } else {
        setState(() => _errorText = widget.t.pages.settings.firewall.invalidIpCidr);
      }
      return;
    }

    final value = _controller.text;
    final hostCandidate = extractResolvableHostname(value);
    if (hostCandidate != null) {
      await _resolveHost(hostCandidate);
      return;
    }

    final ok = await widget.onSubmit(value);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _errorText = widget.t.pages.settings.firewall.invalidIpCidr);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fwText = widget.t.pages.settings.firewall;
    final hostCandidate = extractResolvableHostname(_controller.text);
    final hasResolved = _resolved != null && _resolved!.ips.isNotEmpty;
    final needsResolve = !hasResolved && hostCandidate != null;
    final canPressPrimary = !_resolving && (!hasResolved || _selectedIps.isNotEmpty);

    final primaryLabel = needsResolve
        ? fwText.resolveDomain
        : (hasResolved && _selectedIps.length > 1
              ? '${fwText.addEntry} (${_selectedIps.length})'
              : fwText.addEntry);

    final sourceBadge = hasResolved
        ? (_resolved!.fromHostsFile ? 'hosts' : (_resolved!.fromDohFallback ? 'DoH' : null))
        : null;

    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 320, maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('firewall_exception_input'),
                controller: _controller,
                autofocus: true,
                onChanged: _onInputChanged,
                decoration: InputDecoration(
                  hintText: widget.hint,
                  errorText: _errorText,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _handlePrimaryAction(),
              ),
              if (hasResolved) ...[
                const Gap(12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        fwText.resolvedIpsHint,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    if (sourceBadge != null) ...[
                      const Gap(6),
                      Container(
                        key: const ValueKey('firewall_resolve_source_badge'),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          sourceBadge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSecondaryContainer,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const Gap(8),
                Wrap(
                  key: const ValueKey('firewall_resolved_ips_wrap'),
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final ip in _resolved!.ips)
                      FilterChip(
                        key: ValueKey('firewall_resolved_ip_$ip'),
                        visualDensity: VisualDensity.compact,
                        selected: _selectedIps.contains(ip),
                        label: Text(
                          ip,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                        ),
                        onSelected: (selected) {
                          setState(() {
                            if (selected) {
                              _selectedIps.add(ip);
                            } else {
                              _selectedIps.remove(ip);
                            }
                          });
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.t.common.cancel),
        ),
        FilledButton(
          key: const ValueKey('firewall_exception_save_btn'),
          onPressed: canPressPrimary ? _handlePrimaryAction : null,
          child: _resolving
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: scheme.onPrimary,
                  ),
                )
              : Text(primaryLabel),
        ),
      ],
    );
  }
}

class FirewallExceptionChipSection extends StatelessWidget {
  const FirewallExceptionChipSection({
    super.key,
    required this.sectionKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.emptyLabel,
    required this.addLabel,
    required this.items,
    required this.onAddPressed,
    required this.onRemove,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.chipsStartInset = 40,
  });

  final Key sectionKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final String emptyLabel;
  final String addLabel;
  final List<String> items;
  final VoidCallback onAddPressed;
  final Future<void> Function(String) onRemove;
  final EdgeInsetsGeometry padding;
  final double chipsStartInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visibleItems = items.where((e) => e.trim().isNotEmpty).toList(growable: false);

    return Padding(
      key: sectionKey,
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 24,
                child: Icon(icon, size: 22, color: scheme.onSurfaceVariant),
              ),
              const Gap(16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyLarge),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
              TextButton.icon(
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(addLabel),
                onPressed: onAddPressed,
              ),
            ],
          ),
          const Gap(6),
          Padding(
            padding: EdgeInsetsDirectional.only(start: chipsStartInset),
            child: visibleItems.isEmpty
                ? Text(
                    emptyLabel,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  )
                : Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final item in visibleItems)
                        InputChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(item, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                          onDeleted: () => onRemove(item),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
