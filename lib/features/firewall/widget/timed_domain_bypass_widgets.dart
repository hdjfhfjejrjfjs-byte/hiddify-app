import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/firewall/model/timed_domain_bypass.dart';
import 'package:hiddify/features/firewall/notifier/timed_domain_bypass_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Opens the dialog to add a temporary direct-bypass domain with 5m / 30m / 1h / 1d presets.
Future<void> showAddTimedDomainBypassDialog({
  required BuildContext context,
  required Translations t,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AddTimedDomainBypassDialog(t: t),
  );
}

/// Embedded section inside Firewall's Exceptions grouped card displaying active temporary domain
/// direct-bypass rules with live ticking countdowns, progress bars, +30m extend, and revocation.
class TimedDomainBypassSection extends ConsumerStatefulWidget {
  const TimedDomainBypassSection({
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  });

  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<TimedDomainBypassSection> createState() => _TimedDomainBypassSectionState();
}

class _TimedDomainBypassSectionState extends ConsumerState<TimedDomainBypassSection> {
  Timer? _ticker;

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _syncTicker(bool hasEntries) {
    if (hasEntries && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final now = ref.read(timedBypassClockProvider)().toUtc();
        final current = ref.read(timedDomainBypassProvider);
        if (current.any((e) => e.isExpiredAt(now))) {
          unawaited(ref.read(timedDomainBypassProvider.notifier).pruneExpired());
        }
        setState(() {});
      });
    } else if (!hasEntries && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ref.watch(translationsProvider).requireValue;
    final fwText = t.pages.settings.firewall;
    final td = fwText.timedDomains;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final entries = ref.watch(timedDomainBypassProvider);
    final history = ref.watch(timedDomainHistoryProvider);
    final activeDomains = {for (final e in entries) e.domain};
    final inactiveSaved = history.where((r) => !activeDomains.contains(r.domain)).toList(growable: false);
    final now = ref.read(timedBypassClockProvider)().toUtc();

    _syncTicker(entries.isNotEmpty);

    return Padding(
      key: const ValueKey('firewall_timed_domains_section'),
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 24,
                child: Icon(
                  Icons.timer_outlined,
                  size: 22,
                  color: entries.isNotEmpty ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
              const Gap(16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(td.title, style: theme.textTheme.bodyLarge),
                        if (entries.isNotEmpty)
                          Container(
                            key: const ValueKey('firewall_timed_domains_count_badge'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              td.activeCount(n: entries.length),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                      ],
                    ),
                    Text(
                      td.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                key: const ValueKey('firewall_add_timed_domain_btn'),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(fwText.addEntry),
                onPressed: () => showAddTimedDomainBypassDialog(context: context, t: t),
              ),
            ],
          ),
          const Gap(8),
          LayoutBuilder(
            builder: (context, constraints) {
              final startInset = constraints.maxWidth >= 460 ? 40.0 : 0.0;
              if (entries.isEmpty && inactiveSaved.isEmpty) {
                return Padding(
                  padding: EdgeInsetsDirectional.only(start: startInset),
                  child: Text(
                    fwText.noneConfigured,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                );
              }
              return Padding(
                padding: EdgeInsetsDirectional.only(start: startInset),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < entries.length; i++) ...[
                      if (i > 0) const Gap(8),
                      _TimedDomainCard(
                        entry: entries[i],
                        now: now,
                        t: t,
                        semantic: semantic,
                        onExtend: () async {
                          final domain = entries[i].domain;
                          final label = entries[i].displayLabel;
                          await ref.read(timedDomainBypassProvider.notifier).extend(domain);
                          ref
                              .read(inAppNotificationControllerProvider)
                              .showInfoToast(td.extendedToast(domain: label));
                        },
                        onRevoke: () async {
                          final domain = entries[i].domain;
                          final label = entries[i].displayLabel;
                          await ref.read(timedDomainBypassProvider.notifier).revoke(domain);
                          ref
                              .read(inAppNotificationControllerProvider)
                              .showInfoToast(td.revokedToast(domain: label));
                        },
                      ),
                    ],
                    if (entries.length >= 2) ...[
                      const Gap(6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              td.autoCleanupHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                              ),
                            ),
                          ),
                          TextButton(
                            key: const ValueKey('firewall_timed_domains_revoke_all_btn'),
                            style: TextButton.styleFrom(
                              foregroundColor: semantic.danger,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            ),
                            onPressed: () async {
                              await ref.read(timedDomainBypassProvider.notifier).revokeAll();
                              ref.read(inAppNotificationControllerProvider).showInfoToast(td.revokedAllToast);
                            },
                            child: Text(td.revokeAll),
                          ),
                        ],
                      ),
                    ],
                    if (inactiveSaved.isNotEmpty) ...[
                      if (entries.isNotEmpty) const Gap(10),
                      Text(
                        td.savedSectionLabel,
                        key: const ValueKey('firewall_saved_timed_domains_label'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                        ),
                      ),
                      const Gap(6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final record in inactiveSaved)
                            _SavedTimedDomainChip(
                              record: record,
                              t: t,
                              onActivate: () async {
                                final durationLabel = record.lastDurationPreset.present(t);
                                final entry = await ref
                                    .read(timedDomainBypassProvider.notifier)
                                    .reEnable(record);
                                if (entry != null) {
                                  ref
                                      .read(inAppNotificationControllerProvider)
                                      .showSuccessToast(
                                        td.addedToast(domain: entry.displayLabel, duration: durationLabel),
                                      );
                                }
                              },
                              onDelete: () => ref.read(timedDomainHistoryProvider.notifier).remove(record.domain),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _TimedDomainCard extends StatelessWidget {
  const _TimedDomainCard({
    required this.entry,
    required this.now,
    required this.t,
    required this.semantic,
    required this.onExtend,
    required this.onRevoke,
  });

  final TimedDomainBypassEntry entry;
  final DateTime now;
  final Translations t;
  final AppSemanticColors semantic;
  final VoidCallback onExtend;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final td = t.pages.settings.firewall.timedDomains;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final remaining = entry.remainingAt(now);
    final progress = entry.progressAt(now);
    final urgent = remaining <= const Duration(minutes: 5);
    final accent = urgent ? semantic.warning : scheme.primary;
    final remainingText = formatTimedBypassRemaining(remaining, dayUnit: td.dayUnit);

    return DecoratedBox(
      key: ValueKey('firewall_timed_domain_card_${entry.domain}'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: urgent
              ? semantic.warning.withValues(alpha: 0.45)
              : scheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                    ),
                    const Gap(8),
                    Flexible(
                      child: Text(
                        entry.displayLabel,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (entry.includeSubdomains) ...[
                      const Gap(6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          td.subdomainsBadge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSecondaryContainer,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      key: ValueKey('firewall_timed_domain_countdown_${entry.domain}'),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: accent.withValues(alpha: urgent ? 0.65 : 0.35)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.schedule_rounded, size: 12, color: accent),
                          const Gap(4),
                          Text(
                            remainingText,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: accent,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Gap(6),
                    Tooltip(
                      message: td.extendTooltip,
                      child: InkWell(
                        key: ValueKey('firewall_timed_domain_extend_${entry.domain}'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: onExtend,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainer,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
                          ),
                          child: Text(
                            td.extend30m,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Gap(4),
                    Tooltip(
                      message: td.revokeTooltip,
                      child: InkWell(
                        key: ValueKey('firewall_timed_domain_revoke_${entry.domain}'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: onRevoke,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(Icons.close_rounded, size: 16, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const Gap(7),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: Container(
                height: 3.5,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: progress,
                  child: Container(color: accent),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddTimedDomainBypassDialog extends ConsumerStatefulWidget {
  const _AddTimedDomainBypassDialog({required this.t});

  final Translations t;

  @override
  ConsumerState<_AddTimedDomainBypassDialog> createState() => _AddTimedDomainBypassDialogState();
}

class _AddTimedDomainBypassDialogState extends ConsumerState<_AddTimedDomainBypassDialog> {
  late final TextEditingController _controller = TextEditingController();
  bool _includeSubdomains = true;
  TimedBypassDuration _selectedDuration = TimedBypassDuration.min30;
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onInputChanged(String value) {
    final trimmed = value.trim();
    setState(() {
      _errorText = null;
      if (trimmed.startsWith('*.') || trimmed.startsWith('.')) {
        _includeSubdomains = true;
      }
    });
  }

  String _formatExpiryPreview(DateTime nowLocal, Duration duration) {
    final td = widget.t.pages.settings.firewall.timedDomains;
    final target = nowLocal.add(duration);
    final hh = target.hour.toString().padLeft(2, '0');
    final mm = target.minute.toString().padLeft(2, '0');
    final clock = '$hh:$mm';
    final sameDay =
        target.year == nowLocal.year && target.month == nowLocal.month && target.day == nowLocal.day;
    return sameDay ? td.expiresToday(time: clock) : td.expiresTomorrow(time: clock);
  }

  Future<void> _submit() async {
    final td = widget.t.pages.settings.firewall.timedDomains;
    final parsed = parseTimedBypassDomain(_controller.text);
    if (parsed.error != null || parsed.domain == null) {
      setState(() {
        _errorText = switch (parsed.error) {
          TimedDomainValidationError.empty => td.errorEmpty,
          TimedDomainValidationError.ipAddress => td.errorIpAddress,
          TimedDomainValidationError.invalidFormat || null => td.errorInvalid,
        };
      });
      return;
    }

    final entry = await ref
        .read(timedDomainBypassProvider.notifier)
        .addOrUpdate(
          rawInput: _controller.text,
          includeSubdomains: _includeSubdomains,
          duration: _selectedDuration.duration,
        );
    if (!mounted) return;
    if (entry != null) {
      ref
          .read(inAppNotificationControllerProvider)
          .showSuccessToast(
            td.addedToast(
              domain: entry.displayLabel,
              duration: _selectedDuration.present(widget.t),
            ),
          );
      Navigator.of(context).pop();
    } else {
      setState(() => _errorText = td.errorInvalid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final td = widget.t.pages.settings.firewall.timedDomains;
    final history = ref.watch(timedDomainHistoryProvider);
    final parsed = parseTimedBypassDomain(_controller.text);
    final previewDomain = parsed.domain ?? 'example.com';
    final nowLocal = ref.read(timedBypassClockProvider)().toLocal();

    return AlertDialog(
      key: const ValueKey('firewall_add_timed_domain_dialog'),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(td.dialogTitle),
          const Gap(4),
          Text(
            td.dialogSubtitle,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 320, maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('firewall_timed_domain_input'),
                controller: _controller,
                autofocus: true,
                onChanged: _onInputChanged,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: td.inputLabel,
                  hintText: td.inputHint,
                  errorText: _errorText,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              if (history.isNotEmpty) ...[
                const Gap(10),
                Text(
                  td.savedQuickPick,
                  style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const Gap(6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final record in history.take(8))
                      ActionChip(
                        key: ValueKey('firewall_dialog_saved_domain_${record.domain}'),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        avatar: Icon(Icons.history_rounded, size: 14, color: scheme.primary),
                        label: Text(
                          record.displayLabel,
                          style: theme.textTheme.labelSmall?.copyWith(fontFamily: 'monospace'),
                        ),
                        onPressed: () {
                          _controller.value = TextEditingValue(
                            text: record.domain,
                            selection: TextSelection.collapsed(offset: record.domain.length),
                          );
                          setState(() {
                            _includeSubdomains = record.includeSubdomains;
                            _selectedDuration = record.lastDurationPreset;
                            _errorText = null;
                          });
                        },
                      ),
                  ],
                ),
              ],
              const Gap(14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          td.includeSubdomains,
                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                        ),
                        const Gap(2),
                        Text(
                          _includeSubdomains
                              ? td.scopeBoth(domain: previewDomain)
                              : td.scopeExact(domain: previewDomain),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Gap(8),
                  Switch.adaptive(
                    key: const ValueKey('firewall_timed_domain_subdomains_switch'),
                    value: _includeSubdomains,
                    onChanged: (v) => setState(() => _includeSubdomains = v),
                  ),
                ],
              ),
              const Gap(16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      td.durationLabel,
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  Text(
                    _formatExpiryPreview(nowLocal, _selectedDuration.duration),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const Gap(8),
              Row(
                children: [
                  for (var i = 0; i < TimedBypassDuration.values.length; i++) ...[
                    if (i > 0) const Gap(8),
                    Expanded(
                      child: _DurationPresetButton(
                        preset: TimedBypassDuration.values[i],
                        label: TimedBypassDuration.values[i].present(widget.t),
                        selected: _selectedDuration == TimedBypassDuration.values[i],
                        onTap: () => setState(() => _selectedDuration = TimedBypassDuration.values[i]),
                      ),
                    ),
                  ],
                ],
              ),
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
          key: const ValueKey('firewall_timed_domain_confirm_btn'),
          onPressed: _submit,
          child: Text(td.confirmAction),
        ),
      ],
    );
  }
}

class _SavedTimedDomainChip extends StatelessWidget {
  const _SavedTimedDomainChip({
    required this.record,
    required this.t,
    required this.onActivate,
    required this.onDelete,
  });

  final TimedDomainSavedRecord record;
  final Translations t;
  final VoidCallback onActivate;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final td = t.pages.settings.firewall.timedDomains;
    final durationLabel = record.lastDurationPreset.present(t);

    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: td.reEnableTooltip(domain: record.displayLabel, duration: durationLabel),
            child: InkWell(
              key: ValueKey('firewall_saved_timed_domain_${record.domain}'),
              onTap: onActivate,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(8, 5, 6, 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.play_arrow_rounded, size: 15, color: scheme.primary),
                    const Gap(4),
                    Text(
                      record.displayLabel,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    const Gap(6),
                    Text(
                      durationLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Tooltip(
            message: td.forgetTooltip,
            child: InkWell(
              key: ValueKey('firewall_saved_timed_domain_delete_${record.domain}'),
              onTap: onDelete,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(4, 5, 7, 5),
                child: Icon(Icons.close_rounded, size: 14, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DurationPresetButton extends StatelessWidget {
  const _DurationPresetButton({
    required this.preset,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final TimedBypassDuration preset;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? Color.alphaBlend(scheme.primary.withValues(alpha: 0.14), scheme.surfaceContainer)
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.65),
            width: selected ? 1.5 : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('firewall_timed_duration_${preset.key}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
