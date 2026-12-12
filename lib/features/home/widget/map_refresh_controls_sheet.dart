import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Opens the Dynamic Refresh Controls bottom sheet (toggle dynamic refresh ON/OFF,
/// select refresh interval, manual refresh, show/hide live connection graph, and legend).
Future<void> showMapRefreshControlsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: BottomSheetConst.boxConstraints,
    builder: (_) => const MapRefreshControlsSheet(),
  );
}

class MapRefreshControlsSheet extends ConsumerWidget {
  const MapRefreshControlsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final showConnections = ref.watch(Preferences.liveMapShowConnections);
    final refreshEnabled = ref.watch(Preferences.liveMapRefreshEnabled);
    final intervalSec = ref.watch(Preferences.liveMapRefreshIntervalSeconds);
    final snapshot = showConnections
        ? ref.watch(liveConnectionsNotifierProvider)
        : LiveConnectionsSnapshot.empty;

    String updatedLabel() {
      final ts = snapshot.updatedAt;
      if (ts == null) return '';
      final sec = DateTime.now().toUtc().difference(ts.toUtc()).inSeconds;
      if (sec <= 1) return liveStrings.justNow;
      return liveStrings.updatedAgo(sec: sec);
    }

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Dynamic Refresh Toggle (ON / OFF)
            SwitchListTile.adaptive(
              key: const ValueKey('live_map_refresh_switch'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              secondary: Icon(
                refreshEnabled ? Icons.sync_rounded : Icons.sync_disabled_rounded,
                color: refreshEnabled ? semantic.success : scheme.onSurfaceVariant,
              ),
              title: Text(liveStrings.dynamicRefresh),
              subtitle: Text(
                refreshEnabled
                    ? liveStrings.dynamicRefreshHintOn(sec: intervalSec)
                    : liveStrings.dynamicRefreshHintOff,
              ),
              value: refreshEnabled,
              onChanged: (value) => ref.read(Preferences.liveMapRefreshEnabled.notifier).update(value),
            ),

            const Gap(6),

            // 2. Refresh Interval Selector (1s / 2s / 3s / 5s / 10s)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                liveStrings.refreshInterval,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: refreshEnabled ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const Gap(8),
            Opacity(
              opacity: refreshEnabled ? 1.0 : 0.65,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final sec in kLiveMapRefreshIntervalPresets)
                    ChoiceChip(
                      key: ValueKey('live_map_interval_${sec}s'),
                      label: Text(liveStrings.intervalSeconds(sec: sec)),
                      selected: intervalSec == sec,
                      onSelected: (_) {
                        ref.read(Preferences.liveMapRefreshIntervalSeconds.notifier).update(sec);
                        if (!refreshEnabled) {
                          ref.read(Preferences.liveMapRefreshEnabled.notifier).update(true);
                        }
                      },
                    ),
                ],
              ),
            ),

            const Gap(14),

            // 3. Manual One-Shot Refresh + Last Updated Timestamp
            Row(
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('live_map_sheet_refresh_now_btn'),
                  onPressed: (!showConnections || snapshot.isRefreshing)
                      ? null
                      : () => unawaited(ref.read(liveConnectionsNotifierProvider.notifier).refreshNow()),
                  icon: snapshot.isRefreshing
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(liveStrings.refreshNow),
                ),
                const Gap(12),
                Expanded(
                  child: Text(
                    updatedLabel(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),

            const Gap(8),
            const Divider(height: 16),

            // 4. Show Live Connection Graph Switch
            SwitchListTile.adaptive(
              key: const ValueKey('live_map_show_arcs_switch'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              secondary: const Icon(Icons.hub_rounded),
              title: Text(liveStrings.showLiveArcs),
              subtitle: Text(liveStrings.showLiveArcsHint),
              value: showConnections,
              onChanged: (value) => ref.read(Preferences.liveMapShowConnections.notifier).update(value),
            ),

            const Gap(8),

            // 5. Compact Color Legend Footer
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _LegendDot(color: semantic.success, label: liveStrings.routeProxy),
                  _LegendDot(color: semantic.info, label: liveStrings.routeDirect, hollow: true),
                  _LegendDot(color: semantic.danger, label: liveStrings.routeBlock, hollow: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label, this.hollow = false});

  final Color color;
  final String label;
  final bool hollow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: hollow ? Colors.transparent : color,
            border: Border.all(color: color, width: 1.8),
          ),
        ),
        const Gap(5),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
