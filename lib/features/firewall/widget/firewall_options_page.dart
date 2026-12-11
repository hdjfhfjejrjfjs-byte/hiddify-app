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
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/platform_utils.dart';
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
  final isHostFirewall =
      status.backend != FirewallBackendKind.iosNetworkExtension &&
      status.backend != FirewallBackendKind.macosNetworkExtension &&
      status.backend != FirewallBackendKind.androidVpnLockdown &&
      !PlatformUtils.isAndroid;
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
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AddFirewallEntryDialog(
      t: t,
      title: title,
      hint: hint,
      onSubmit: onSubmit,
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
    final syncedBlockedIpCount = globalBlocklist.enabledIpCount;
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

    final list = ListView(
      key: const ValueKey('firewall_options_list'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // 1. Live Engine Status Card
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color.alphaBlend(statusColor.withValues(alpha: 0.10), scheme.surfaceContainer),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: statusColor.withValues(alpha: 0.40)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(statusIcon, color: statusColor, size: 22),
                      const Gap(10),
                      Expanded(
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
                  const Gap(6),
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
                      key: const ValueKey('firewall_requires_tun_hint'),
                      style: theme.textTheme.bodySmall?.copyWith(color: semantic.info),
                    ),
                  ],
                  if (isAndroidBackend && !status.strictLockdown) ...[
                    const Gap(6),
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
                  const Gap(10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (!isAndroidBackend)
                        OutlinedButton.icon(
                          key: const ValueKey('firewall_inspect_rules_btn'),
                          icon: const Icon(Icons.code_rounded, size: 16),
                          label: Text(text.inspectRules),
                          onPressed: () => showFirewallRulePreviewSheet(context, ref, t),
                        ),
                      if (!isAndroidBackend && (mode.isEnabled || status.active || status.installedInKernel))
                        OutlinedButton.icon(
                          key: const ValueKey('firewall_emergency_reset_btn'),
                          style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                          icon: const Icon(Icons.restart_alt_rounded, size: 16),
                          label: Text(text.emergencyReset),
                          onPressed: () async {
                            await ref.read(firewallNotifierProvider.notifier).emergencyReset();
                            ref.read(inAppNotificationControllerProvider).showSuccessToast(text.emergencyResetDone);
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
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),

        // 2. KillSwitch Operating Mode (Desktop host firewall & Apple NetworkExtension only;
        // Android enforces VPN lockdown exclusively via OS system VPN settings)
        if (!isAndroidBackend) ...[
          SectionHeader(text.modeSection),
          for (final candidate in KillSwitchMode.values)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Material(
                color: mode == candidate
                    ? scheme.secondaryContainer.withValues(alpha: 0.78)
                    : scheme.surfaceContainer,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: mode == candidate
                        ? scheme.primary.withValues(alpha: 0.55)
                        : scheme.outlineVariant.withValues(alpha: 0.50),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('firewall_mode_card_${candidate.key}'),
                  onTap: () => selectFirewallMode(context, ref, candidate, t),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          mode == candidate ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                          size: 20,
                          color: mode == candidate ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        const Gap(12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                candidate.presentTitle(t),
                                style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              const Gap(2),
                              Text(
                                candidate.presentDescription(t),
                                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],

        // 3. Leak Protection Toggles
        if (!isAndroidBackend) ...[
          SectionHeader(text.protectionSection),
          SwitchListTile.adaptive(
            key: const ValueKey('firewall_switch_allow_lan'),
            secondary: const Icon(Icons.lan_rounded),
            title: Text(text.allowLan),
            subtitle: Text(text.allowLanHint),
            value: allowLan,
            onChanged: ref.read(firewallNotifierProvider.notifier).setAllowLan,
          ),
          if (isHostFirewall)
            SwitchListTile.adaptive(
              key: const ValueKey('firewall_switch_block_ipv6'),
              secondary: const Icon(Icons.vpn_lock_rounded),
              title: Text(text.blockIpv6),
              subtitle: Text(text.blockIpv6Hint),
              value: blockIpv6,
              onChanged: ref.read(firewallNotifierProvider.notifier).setBlockIpv6,
            ),
          SwitchListTile.adaptive(
            key: const ValueKey('firewall_switch_dns_protection'),
            secondary: const Icon(Icons.dns_rounded),
            title: Text(text.dnsLeakProtection),
            subtitle: Text(text.dnsLeakProtectionHint),
            value: dnsProtection,
            onChanged: ref.read(firewallNotifierProvider.notifier).setDnsLeakProtection,
          ),
          SwitchListTile.adaptive(
            key: const ValueKey('firewall_switch_hold_to_stop'),
            secondary: const Icon(Icons.touch_app_rounded),
            title: Text(t.pages.killSwitch.hold),
            subtitle: Text(t.pages.killSwitch.holdSubtitle),
            value: holdToStop,
            onChanged: ref.read(firewallNotifierProvider.notifier).setHoldToStop,
          ),
        ],

        // 4. Exceptions & Custom CIDR / DNS Lists (Desktop Host Firewall Backends)
        if (isHostFirewall) ...[
          SectionHeader(text.exceptionsSection),
          FirewallExceptionChipSection(
            sectionKey: const ValueKey('firewall_allowed_cidrs_section'),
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
            sectionKey: const ValueKey('firewall_allowed_dns_section'),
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
          Padding(
            key: const ValueKey('firewall_blocked_cidrs_section'),
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Material(
              color: scheme.surfaceContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.50)),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('firewall_open_blocklist_btn'),
                onTap: () => context.pushNamed('blocklist'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.gpp_bad_rounded, color: semantic.danger, size: 22),
                      const Gap(12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.pages.settings.blocklist.firewallSyncCardTitle,
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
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
            ),
          ),
        ],
        if (status.allowedEndpoints.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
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

class _AddFirewallEntryDialog extends StatefulWidget {
  const _AddFirewallEntryDialog({
    required this.t,
    required this.title,
    required this.hint,
    required this.onSubmit,
  });

  final Translations t;
  final String title;
  final String hint;
  final Future<bool> Function(String) onSubmit;

  @override
  State<_AddFirewallEntryDialog> createState() => _AddFirewallEntryDialogState();
}

class _AddFirewallEntryDialogState extends State<_AddFirewallEntryDialog> {
  late final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit(String value) async {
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
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('firewall_exception_input'),
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: widget.hint,
          errorText: _errorText,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: _submit,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.t.common.cancel),
        ),
        FilledButton(
          key: const ValueKey('firewall_exception_save_btn'),
          onPressed: () => _submit(_controller.text),
          child: Text(widget.t.pages.settings.firewall.addEntry),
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
    this.chipsStartInset = 32,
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

    return Padding(
      key: sectionKey,
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: scheme.onSurfaceVariant),
              const Gap(12),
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
            child: items.isEmpty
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
                      for (final item in items)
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
