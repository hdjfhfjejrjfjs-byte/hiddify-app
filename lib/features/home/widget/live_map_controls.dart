import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/notifier/quick_ip_blocklist_controller.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/stats/notifier/stats_notifier.dart';
import 'package:hiddify/utils/number_formatters.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Compact frosted glass HUD anchored on the home map for live connection status,
/// manual one-shot refresh, dynamic refresh controls, live connections inspector, and
/// (when the sidebar is collapsed or on mobile) integrated real-time upload/download speed.
class MapLiveTrafficChip extends ConsumerWidget {
  const MapLiveTrafficChip({
    super.key,
    required this.showLiveConnections,
    required this.snapshot,
    required this.compact,
    required this.onOpenInspector,
    required this.onOpenRefreshControls,
    this.onManualRefresh,
    this.showSpeed = false,
  });

  final bool showLiveConnections;
  final LiveConnectionsSnapshot snapshot;
  final bool compact;
  final VoidCallback onOpenInspector;
  final VoidCallback onOpenRefreshControls;
  final VoidCallback? onManualRefresh;
  final bool showSpeed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final liveStrings = t.pages.home.map.live;
    final refreshEnabled = ref.watch(Preferences.liveMapRefreshEnabled);
    final intervalSec = ref.watch(Preferences.liveMapRefreshIntervalSeconds);

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final hasError = showLiveConnections && snapshot.hasError;
    final dotColor = !showLiveConnections
        ? semantic.muted
        : hasError
            ? semantic.warning
            : refreshEnabled
                ? semantic.success
                : semantic.muted;

    final showManualRefreshBtn = showLiveConnections && (!refreshEnabled || hasError);
    final countText = hasError ? '--' : '${snapshot.totalActiveCount}';
    final intervalText = !showLiveConnections
        ? liveStrings.pausedBadge
        : (refreshEnabled ? liveStrings.intervalSeconds(sec: intervalSec) : liveStrings.pausedBadge);

    final dividerColor = scheme.outlineVariant.withValues(alpha: 0.65);

    final trafficControlsRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Left segment: Live dot + count -> opens Live Connections Inspector
        InkWell(
          key: const ValueKey('map_live_traffic_inspector_btn'),
          onTap: onOpenInspector,
          child: SizedBox(
            height: AppHudConst.pillHeight,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(11, 0, 8, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                      boxShadow: (showLiveConnections && refreshEnabled && !hasError)
                          ? [BoxShadow(color: dotColor.withValues(alpha: 0.55), blurRadius: 5)]
                          : null,
                    ),
                  ),
                  const Gap(6),
                  if (!compact) ...[
                    Text(
                      !showLiveConnections
                          ? liveStrings.title
                          : (refreshEnabled ? liveStrings.liveBadge : liveStrings.pausedBadge),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (showLiveConnections) ...[
                      const Gap(4),
                      Text(
                        '·',
                        style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const Gap(4),
                    ],
                  ],
                  if (showLiveConnections)
                    Text(
                      countText,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),

        // Optional middle button: 1-tap manual refresh when dynamic refresh is OFF or errored
        if (showManualRefreshBtn && onManualRefresh != null) ...[
          Container(
            width: 1,
            height: 16,
            color: dividerColor,
          ),
          Tooltip(
            message: liveStrings.refreshNow,
            child: InkWell(
              key: const ValueKey('map_live_manual_refresh_btn'),
              onTap: snapshot.isRefreshing ? null : onManualRefresh,
              child: SizedBox(
                width: 30,
                height: AppHudConst.pillHeight,
                child: Center(
                  child: snapshot.isRefreshing
                      ? SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: scheme.primary,
                          ),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 16,
                          color: scheme.onSurfaceVariant,
                        ),
                ),
              ),
            ),
          ),
        ],

        Container(
          width: 1,
          height: 16,
          color: dividerColor,
        ),

        // Right segment: interval / Off badge -> opens Dynamic Refresh Controls
        Tooltip(
          message: liveStrings.dynamicRefresh,
          child: InkWell(
            key: const ValueKey('map_live_refresh_controls_btn'),
            onTap: onOpenRefreshControls,
            child: SizedBox(
              height: AppHudConst.pillHeight,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 9, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      intervalText,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: (showLiveConnections && refreshEnabled)
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const Gap(2),
                    Icon(
                      Icons.expand_more_rounded,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );

    final borderColor = hasError ? semantic.warning.withValues(alpha: 0.55) : null;

    // Narrow mobile viewports with speed enabled: stack into one unified rounded glass card
    // so it never collides with bottom-right map controls.
    if (showSpeed && compact) {
      return MapGlassSurface(
        borderRadius: AppRadius.hud,
        borderColor: borderColor,
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: AppHudConst.pillHeight,
                child: trafficControlsRow,
              ),
              Container(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.55),
              ),
              const SizedBox(
                height: 28,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 11),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _LiveSpeedReadout(compact: true),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return MapGlassSurface(
      stadium: true,
      borderColor: borderColor,
      child: SizedBox(
        height: AppHudConst.pillHeight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            trafficControlsRow,
            if (showSpeed) ...[
              Container(
                width: 1,
                height: 16,
                color: dividerColor,
              ),
              const Padding(
                padding: EdgeInsetsDirectional.fromSTEB(10, 0, 12, 0),
                child: _LiveSpeedReadout(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Isolated 1Hz upload/download speed readout embedded inside [MapLiveTrafficChip] so
/// periodic speed ticks rebuild only the speed digits and never the surrounding HUD or map.
class _LiveSpeedReadout extends ConsumerWidget {
  const _LiveSpeedReadout({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (uplink, downlink) = ref.watch(
      statsNotifierProvider.select((stats) {
        final s = stats.asData?.value;
        return s == null ? (0, 0) : (s.uplink.toInt(), s.downlink.toInt());
      }),
    );

    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final textStyle = compact ? theme.textTheme.labelSmall : theme.textTheme.labelMedium;

    return Directionality(
      key: const ValueKey('map_live_speed_readout'),
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('↑ ', style: textStyle?.copyWith(color: semantic.info, fontWeight: FontWeight.w700)),
          Text(
            uplink.speed(),
            style: textStyle?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Gap(compact ? 8 : 10),
          Text('↓ ', style: textStyle?.copyWith(color: semantic.success, fontWeight: FontWeight.w700)),
          Text(
            downlink.speed(),
            style: textStyle?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact floating tooltip shown on Desktop when hovering a destination hub dot on the map.
class LiveHubHoverTooltip extends StatelessWidget {
  const LiveHubHoverTooltip({
    super.key,
    required this.hub,
    required this.placeLabel,
    required this.routeLabel,
    required this.connectionCountLabel,
  });

  final LiveDestinationHub hub;
  final String placeLabel;
  final String routeLabel;
  final String connectionCountLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final routeColor = switch (hub.routeKind) {
      LiveRouteKind.proxy => semantic.success,
      LiveRouteKind.direct => semantic.info,
      LiveRouteKind.block => semantic.danger,
    };

    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: MapGlassSurface(
          borderRadius: AppRadius.input,
          borderColor: routeColor.withValues(alpha: 0.50),
          alpha: 0.92,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hub.countryCode.length == 2) ...[
                      IPCountryFlag(countryCode: hub.countryCode),
                      const Gap(6),
                    ],
                    Flexible(
                      child: Text(
                        placeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const Gap(6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: routeColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        routeLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: routeColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const Gap(3),
                Text(
                  [
                    if (hub.routeKind == LiveRouteKind.proxy && hub.outboundTag.isNotEmpty) hub.outboundTag,
                    connectionCountLabel,
                    if (hub.totalBps > 0) '↓ ${hub.downloadBps.speed()}',
                    if (hub.topHosts.isNotEmpty) hub.topHosts.first,
                  ].join(' · '),
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact modal route selector shown when tapping a co-located destination cluster where
/// multiple overlapping arcs converge on the same geographic coordinate.
Future<LiveDestinationHub?> showOverlappingHubsPickerSheet(
  BuildContext context, {
  required List<LiveDestinationHub> hubs,
  required String placeLabel,
}) {
  return showModalBottomSheet<LiveDestinationHub>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 460),
    builder: (_) => _OverlappingHubsPickerSheet(
      hubs: hubs,
      placeLabel: placeLabel,
    ),
  );
}

class _OverlappingHubsPickerSheet extends ConsumerWidget {
  const _OverlappingHubsPickerSheet({
    required this.hubs,
    required this.placeLabel,
  });

  final List<LiveDestinationHub> hubs;
  final String placeLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final primaryCountry = hubs.isNotEmpty ? hubs.first.countryCode : '';

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.56),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 10),
              child: Row(
                children: [
                  if (primaryCountry.length == 2) ...[
                    IPCountryFlag(countryCode: primaryCountry, size: 24),
                    const Gap(10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveStrings.selectRouteTitle,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (placeLabel.isNotEmpty)
                          Text(
                            placeLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: hubs.length,
                separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
                itemBuilder: (context, index) {
                  final hub = hubs[index];
                  final routeColor = switch (hub.routeKind) {
                    LiveRouteKind.proxy => semantic.success,
                    LiveRouteKind.direct => semantic.info,
                    LiveRouteKind.block => semantic.danger,
                  };
                  final routeLabel = switch (hub.routeKind) {
                    LiveRouteKind.proxy => liveStrings.routeProxy,
                    LiveRouteKind.direct => liveStrings.routeDirect,
                    LiveRouteKind.block => liveStrings.routeBlock,
                  };
                  final titleText = (hub.routeKind == LiveRouteKind.proxy && hub.outboundTag.isNotEmpty)
                      ? hub.outboundTag
                      : routeLabel;

                  return ListTile(
                    key: ValueKey('live_overlap_hub_${hub.id}'),
                    dense: true,
                    leading: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: hub.routeKind == LiveRouteKind.proxy ? routeColor : Colors.transparent,
                        border: Border.all(color: routeColor, width: 2),
                      ),
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            titleText,
                            textDirection: TextDirection.ltr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const Gap(6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: routeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            routeLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: routeColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Text(
                      [
                        liveStrings.connectionCount(n: hub.connectionCount),
                        if (hub.topHosts.isNotEmpty) hub.topHosts.take(2).join(', '),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    trailing: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '↓ ${hub.downloadBps > 0 ? hub.downloadBps.speed() : hub.totalBytes.size()}',
                          textDirection: TextDirection.ltr,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: semantic.success,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (hub.uploadBps > 0)
                          Text(
                            '↑ ${hub.uploadBps.speed()}',
                            textDirection: TextDirection.ltr,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: semantic.info,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                      ],
                    ),
                    onTap: () => Navigator.of(context).pop(hub),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the Dynamic Refresh Controls bottom sheet (toggle dynamic refresh ON/OFF,
/// select refresh interval, manual refresh, show/hide live connection graph, and legend).
Future<void> showMapRefreshControlsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 420),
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
      child: Padding(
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

/// Computes bounded `[min, initial, max]` height and width dimensions (in logical pixels) for
/// [LiveConnectionsSheet].
///
/// Guarantees `0 <= minHeight <= initialHeight <= maxHeight <= availableHeight` and
/// `0 <= minWidth <= initialWidth <= maxWidth <= availableWidth` across desktop, tablet, and mobile
/// viewports.
@visibleForTesting
({
  double initialHeight,
  double minHeight,
  double maxHeight,
  double initialWidth,
  double minWidth,
  double maxWidth,
}) liveConnectionsSheetDimensions({
  required double availableWidth,
  required double availableHeight,
  double? persistedHeightFraction,
  double? persistedWidth,
}) {
  const minHeightFraction = 0.36;
  const maxHeightFraction = 0.95;
  const defaultHeightFraction = 0.76;
  const targetMinHeightPx = 270.0;
  const safeMinHeightPx = 180.0;

  const defaultWidthPx = 520.0;
  const desktopMinWidthPx = 340.0;
  const mobileMinWidthRatio = 0.75;
  const safeMinWidthPx = 240.0;

  final double minHeight;
  final double maxHeight;
  final double initialHeight;
  if (availableHeight <= 0) {
    minHeight = 0.0;
    maxHeight = 0.0;
    initialHeight = 0.0;
  } else {
    final rawMinFrac = math.min(minHeightFraction, targetMinHeightPx / availableHeight);
    final minFrac = math.min(1.0, math.max(rawMinFrac, math.min(1.0, safeMinHeightPx / availableHeight)));
    final maxFrac = math.min(1.0, math.max(maxHeightFraction, minFrac));
    final chosenFrac = (persistedHeightFraction ?? defaultHeightFraction).clamp(minFrac, maxFrac);
    minHeight = minFrac * availableHeight;
    maxHeight = maxFrac * availableHeight;
    initialHeight = chosenFrac * availableHeight;
  }

  final double minWidth;
  final double maxWidth;
  final double initialWidth;
  if (availableWidth <= 0) {
    minWidth = 0.0;
    maxWidth = 0.0;
    initialWidth = 0.0;
  } else {
    maxWidth = availableWidth;
    if (availableWidth <= safeMinWidthPx) {
      minWidth = availableWidth;
    } else {
      final targetMin = math.min(desktopMinWidthPx, availableWidth * mobileMinWidthRatio);
      minWidth = math.min(availableWidth, math.max(safeMinWidthPx, targetMin));
    }
    final defaultWidth = math.min(defaultWidthPx, maxWidth).clamp(minWidth, maxWidth);
    initialWidth = (persistedWidth ?? defaultWidth).clamp(minWidth, maxWidth);
  }

  return (
    initialHeight: initialHeight,
    minHeight: minHeight,
    maxHeight: maxHeight,
    initialWidth: initialWidth,
    minWidth: minWidth,
    maxWidth: maxWidth,
  );
}

enum _LiveSheetResizeEdge { left, right, topLeft, topRight }

/// Opens the Live Connections Inspector modal bottom sheet, optionally pre-filtered to [initialHub].
Future<void> showLiveConnectionsSheet(
  BuildContext context, {
  LiveDestinationHub? initialHub,
  void Function(LiveDestinationHub hub)? onFocusHub,
}) {
  return showModalBottomSheet<void>(
    context: context,
    enableDrag: false,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(),
    shape: const RoundedRectangleBorder(borderRadius: BottomSheetConst.borderRadius),
    clipBehavior: Clip.antiAlias,
    builder: (_) => LiveConnectionsSheet(
      initialHub: initialHub,
      onFocusHub: onFocusHub,
    ),
  );
}

class LiveConnectionsSheet extends ConsumerStatefulWidget {
  const LiveConnectionsSheet({
    super.key,
    this.initialHub,
    this.onFocusHub,
  });

  final LiveDestinationHub? initialHub;
  final void Function(LiveDestinationHub hub)? onFocusHub;

  @override
  ConsumerState<LiveConnectionsSheet> createState() => _LiveConnectionsSheetState();
}

class _LiveConnectionsSheetState extends ConsumerState<LiveConnectionsSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  LiveRouteKind? _routeFilter;
  String? _destinationCountryFilter;
  String? _destinationCityFilter;
  String? _outboundTagFilter;
  String? _destinationLabelFilter;
  bool _showConnectionsTab = false;
  bool _showIntervalBar = false;
  String? _expandedConnId;
  String? _copiedConnId;
  Timer? _copyResetTimer;
  Timer? _bannerAutoDismissTimer;
  final Set<String> _closingIds = {};
  final Set<String> _blockingIds = {};
  final Set<String> _blockingDomainIds = {};
  final Set<String> _blockingCompanyIds = {};
  final Set<String> _unblockingAllIds = {};
  String? _bannerMessage;
  bool _bannerIsError = false;
  String? _bannerUndoCidr;
  String? _bannerUndoSubnet;
  String? _bannerUndoDomain;
  String? _bannerUndoSuffix;
  ({String asn, String org})? _bannerUndoCompany;
  List<ActiveBlockMatch>? _bannerRestoreMatches;
  bool _bannerShowManageRule = false;
  bool _bannerUndoBusy = false;

  static const double _dismissOverscrollPixels = 64.0;
  static const double _nearMinFlingVelocity = 900.0;
  static const double _hardFlingVelocity = 1800.0;

  bool _isDraggingTop = false;
  _LiveSheetResizeEdge? _activeResizeEdge;
  double _dragStartGlobalX = 0.0;
  double _dragStartGlobalY = 0.0;
  double _dragStartWidth = 520.0;
  double _dragStartHeight = 480.0;
  double _dragOverscrollPixels = 0.0;
  double? _liveHeightFraction;
  double? _liveWidth;
  double? _localFallbackHeightFraction;
  double? _localFallbackWidth;

  @override
  void initState() {
    super.initState();
    final hub = widget.initialHub;
    if (hub != null) {
      _routeFilter = hub.routeKind;
      _destinationCountryFilter = hub.countryCode;
      _destinationCityFilter = hub.city;
      _outboundTagFilter = (hub.routeKind == LiveRouteKind.proxy && hub.outboundTag.isNotEmpty)
          ? hub.outboundTag
          : null;
      final basePlace = hub.city.isNotEmpty
          ? (hub.countryCode.isNotEmpty ? '${hub.city} · ${hub.countryCode}' : hub.city)
          : hub.countryCode;
      _destinationLabelFilter = [
        if (basePlace.isNotEmpty) basePlace,
        if (_outboundTagFilter != null) _outboundTagFilter!,
      ].join(' · ');
      _showConnectionsTab = true;
    }
  }

  @override
  void dispose() {
    _copyResetTimer?.cancel();
    _bannerAutoDismissTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _copyTarget(LiveConnectionEntry conn) {
    final text = conn.displayTarget;
    if (text.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)).catchError((_) {}));
    _copyResetTimer?.cancel();
    setState(() => _copiedConnId = conn.id);
    _copyResetTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && _copiedConnId == conn.id) {
        setState(() => _copiedConnId = null);
      }
    });
  }

  Future<void> _closeConnection(String connId, Translations t) async {
    if (_closingIds.contains(connId)) return;
    setState(() {
      _closingIds.add(connId);
      _clearBanner();
    });
    try {
      final ok = await ref.read(liveConnectionsNotifierProvider.notifier).closeConnection(connId);
      if (!mounted) return;
      if (ok) {
        if (_expandedConnId == connId) {
          setState(() => _expandedConnId = null);
        }
      } else {
        setState(() {
          _showBanner(t.pages.home.map.live.closeFailed, isError: true);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _closingIds.remove(connId));
      }
    }
  }

  void _clearBanner() {
    _bannerAutoDismissTimer?.cancel();
    _bannerAutoDismissTimer = null;
    _bannerMessage = null;
    _bannerIsError = false;
    _bannerUndoCidr = null;
    _bannerUndoSubnet = null;
    _bannerUndoDomain = null;
    _bannerUndoSuffix = null;
    _bannerUndoCompany = null;
    _bannerRestoreMatches = null;
    _bannerShowManageRule = false;
  }

  void _showBanner(
    String message, {
    bool isError = false,
    String? undoCidr,
    String? undoSubnet,
    String? undoDomain,
    String? undoSuffix,
    ({String asn, String org})? undoCompany,
    List<ActiveBlockMatch>? restoreMatches,
    bool showManageRule = false,
  }) {
    _bannerAutoDismissTimer?.cancel();
    _bannerAutoDismissTimer = null;
    _bannerMessage = message;
    _bannerIsError = isError;
    _bannerUndoCidr = undoCidr;
    _bannerUndoSubnet = undoSubnet;
    _bannerUndoDomain = undoDomain;
    _bannerUndoSuffix = undoSuffix;
    _bannerUndoCompany = undoCompany;
    _bannerRestoreMatches = restoreMatches;
    _bannerShowManageRule = showManageRule;
    if (!isError) {
      _bannerAutoDismissTimer = Timer(const Duration(milliseconds: 4500), () {
        if (mounted) {
          setState(_clearBanner);
        }
      });
    }
  }

  void _openRoutingRulesSettings() {
    final router = GoRouter.maybeOf(context);
    Navigator.of(context).pop();
    if (router == null) return;
    unawaited(router.pushNamed('blocklist'));
  }

  Future<void> _blockConnectionIp(LiveConnectionEntry conn, Translations t) async {
    if (_blockingIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _blockingIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockIp(
            conn.destinationIp,
            isFake: conn.isFakeIp,
            dnsMode: conn.dnsMode,
          );
      if (!mounted) return;
      if (!result.isSuccess || result.cidr == null) {
        setState(() {
          _showBanner(
            result.status == QuickBlockIpStatus.fakeIp
                ? liveStrings.blockIpFakeHint
                : result.status == QuickBlockIpStatus.protectedServer
                    ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? conn.destinationIp)
                    : liveStrings.blockIpFailed,
            isError: true,
          );
        });
        return;
      }

      final cidr = result.cidr!;
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final idsToClose = <String>{if (!isHistoricalBlocked) conn.id};
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        final itemCheck = validateBlockableIp(
          item.destinationIp,
          isFake: item.isFakeIp,
          dnsMode: item.dnsMode,
        );
        if (itemCheck.cidr == cidr) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      setState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        _showBanner(
          liveStrings.blockIpAdded(ip: cidr),
          undoCidr: result.status == QuickBlockIpStatus.blocked ? cidr : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() => _blockingIds.remove(conn.id));
      }
    }
  }

  Future<void> _blockConnectionSubnet(LiveConnectionEntry conn, String subnetCidr, Translations t) async {
    if (_blockingIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _blockingIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockCidr(subnetCidr);
      if (!mounted) return;
      if (!result.isSuccess || result.cidr == null) {
        setState(() {
          _showBanner(
            result.status == QuickBlockIpStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? subnetCidr)
                : liveStrings.blockIpFailed,
            isError: true,
          );
        });
        return;
      }
      final cidr = result.cidr!;
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      await liveNotifier.refreshNow(queueIfInFlight: true);
      if (!mounted) return;
      setState(() {
        if (_expandedConnId == conn.id) _expandedConnId = null;
        _showBanner(
          liveStrings.blockIpAdded(ip: cidr),
          undoSubnet: result.status == QuickBlockIpStatus.blocked ? cidr : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) setState(() => _blockingIds.remove(conn.id));
    }
  }

  Future<void> _unblockSubnet(String subnetCidr, {required Translations t}) async {
    if (_bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    setState(() => _bannerUndoBusy = true);
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockCidr(subnetCidr);
      if (!mounted) return;
      setState(() {
        _showBanner(
          result.isSuccess
              ? liveStrings.blockIpRemoved(ip: result.cidr ?? subnetCidr)
              : liveStrings.blockIpFailed,
          isError: !result.isSuccess,
          showManageRule: result.isSuccess,
        );
      });
    } finally {
      if (mounted) setState(() => _bannerUndoBusy = false);
    }
  }

  Future<void> _blockConnectionRootSuffix(LiveConnectionEntry conn, String rootDomain, Translations t) async {
    if (_blockingDomainIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _blockingDomainIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockDomainSuffix(rootDomain);
      if (!mounted) return;
      if (!result.isSuccess || result.domain == null) {
        setState(() {
          _showBanner(
            result.status == QuickBlockDomainStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? rootDomain)
                : liveStrings.blockDomainFailed,
            isError: true,
          );
        });
        return;
      }
      final suffix = result.domain!;
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      await liveNotifier.refreshNow(queueIfInFlight: true);
      if (!mounted) return;
      setState(() {
        if (_expandedConnId == conn.id) _expandedConnId = null;
        _showBanner(
          liveStrings.blockDomainAdded(domain: '*.$suffix'),
          undoSuffix: result.status == QuickBlockDomainStatus.blocked ? suffix : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) setState(() => _blockingDomainIds.remove(conn.id));
    }
  }

  Future<void> _unblockSuffix(String suffix, {required Translations t}) async {
    if (_bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    setState(() => _bannerUndoBusy = true);
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockDomainSuffix(suffix);
      if (!mounted) return;
      setState(() {
        _showBanner(
          result.isSuccess
              ? liveStrings.blockDomainRemoved(domain: '*.${result.domain ?? suffix}')
              : liveStrings.blockDomainFailed,
          isError: !result.isSuccess,
          showManageRule: result.isSuccess,
        );
      });
    } finally {
      if (mounted) setState(() => _bannerUndoBusy = false);
    }
  }

  Future<void> _unblockIp(String rawIp, {String? connId, required Translations t}) async {
    if (connId != null && _blockingIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      if (connId != null) {
        _blockingIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockIp(rawIp);
      if (!mounted) return;
      if (!result.isSuccess) {
        setState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      setState(() {
        _showBanner(
          liveStrings.blockIpRemoved(ip: result.cidr ?? rawIp),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          if (connId != null) {
            _blockingIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Future<void> _blockConnectionDomain(LiveConnectionEntry conn, Translations t) async {
    if (_blockingDomainIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _blockingDomainIds.add(conn.id);
      _clearBanner();
    });
    final targetHost = conn.host.isNotEmpty ? conn.host : conn.cachedDomain;
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockDomain(targetHost);
      if (!mounted) return;
      if (!result.isSuccess || result.domain == null) {
        setState(() {
          _showBanner(
            result.status == QuickBlockDomainStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? targetHost)
                : liveStrings.blockDomainFailed,
            isError: true,
          );
        });
        return;
      }

      final domain = result.domain!;
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final idsToClose = <String>{if (!isHistoricalBlocked) conn.id};
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        if (normalizeDomainEntry(item.host) == domain) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      setState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        _showBanner(
          liveStrings.blockDomainAdded(domain: domain),
          undoDomain: result.status == QuickBlockDomainStatus.blocked ? domain : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() => _blockingDomainIds.remove(conn.id));
      }
    }
  }

  Future<void> _unblockDomain(String rawDomain, {String? connId, required Translations t}) async {
    if (connId != null && _blockingDomainIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      if (connId != null) {
        _blockingDomainIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockDomain(rawDomain);
      if (!mounted) return;
      if (!result.isSuccess) {
        setState(() {
          _showBanner(liveStrings.blockDomainFailed, isError: true);
        });
        return;
      }
      setState(() {
        _showBanner(
          liveStrings.blockDomainRemoved(domain: result.domain ?? rawDomain),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          if (connId != null) {
            _blockingDomainIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Future<void> _blockConnectionCompany(LiveConnectionEntry conn, Translations t) async {
    if (_blockingCompanyIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _blockingCompanyIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockCompany(
            asn: conn.asn,
            org: conn.org,
            sampleIp: conn.destinationIp,
          );
      if (!mounted) return;
      if (!result.isSuccess) {
        setState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }

      final companyDisplay = conn.companyLabel.isNotEmpty ? conn.companyLabel : (result.label ?? '');
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final blockState = ref.read(quickBlockedIpsProvider);
      final idsToClose = <String>{
        if (!isHistoricalBlocked && !blockState.exemptIps.contains(conn.destinationIp)) conn.id,
      };
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        if (blockState.exemptIps.contains(item.destinationIp)) continue;
        if (blockState.isCompanyBlocked(asn: item.asn, org: item.org) ||
            blockState.isIpCovered(item.destinationIp)) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      setState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        final msg = result.exemptedTargets.isNotEmpty
            ? liveStrings.blockCompanyAddedWithExempt(
                company: companyDisplay,
                exempt: result.exemptedTargets.join(', '),
              )
            : liveStrings.blockCompanyAdded(company: companyDisplay);
        _showBanner(
          msg,
          undoCompany: result.status == QuickBlockCompanyStatus.blocked
              ? (asn: conn.asn, org: conn.org)
              : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() => _blockingCompanyIds.remove(conn.id));
      }
    }
  }

  Future<void> _unblockCompany({
    required String asn,
    required String org,
    String sampleIp = '',
    String? connId,
    required Translations t,
  }) async {
    if (connId != null && _blockingCompanyIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      if (connId != null) {
        _blockingCompanyIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockCompany(
            asn: asn,
            org: org,
            sampleIp: sampleIp,
          );
      if (!mounted) return;
      if (!result.isSuccess) {
        setState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      setState(() {
        _showBanner(
          liveStrings.blockCompanyRemoved(company: result.label ?? (org.isNotEmpty ? org : asn)),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          if (connId != null) {
            _blockingCompanyIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Set<String> _busySetForKind(BlocklistEntryKind kind) => switch (kind) {
        BlocklistEntryKind.ip || BlocklistEntryKind.cidr => _blockingIds,
        BlocklistEntryKind.domain || BlocklistEntryKind.domainSuffix => _blockingDomainIds,
        BlocklistEntryKind.org || BlocklistEntryKind.asn => _blockingCompanyIds,
      };

  String _unblockedBannerTextForMatch(ActiveBlockMatch match, Translations t) {
    final liveStrings = t.pages.home.map.live;
    return switch (match.kind) {
      BlocklistEntryKind.ip || BlocklistEntryKind.cidr => liveStrings.blockIpRemoved(ip: match.value),
      BlocklistEntryKind.domain ||
      BlocklistEntryKind.domainSuffix =>
        liveStrings.blockDomainRemoved(domain: match.displayTarget),
      BlocklistEntryKind.org ||
      BlocklistEntryKind.asn =>
        liveStrings.blockCompanyRemoved(company: match.displayTarget),
    };
  }

  String _failedBannerTextForKind(BlocklistEntryKind kind, Translations t) {
    final liveStrings = t.pages.home.map.live;
    return kind.isDomainLike ? liveStrings.blockDomainFailed : liveStrings.blockIpFailed;
  }

  /// Unblocks a single [ActiveBlockMatch] according to its exact blocking method (`IP`, `CIDR subnet`,
  /// `Domain`, `Root domain suffix`, `Company`, or `ASN`) and offers 1-tap Undo in the feedback banner.
  Future<void> _unblockActiveMatch(
    ActiveBlockMatch match, {
    required String connId,
    required Translations t,
  }) async {
    final busySet = _busySetForKind(match.kind);
    if (busySet.contains(connId)) return;
    setState(() {
      busySet.add(connId);
      _clearBanner();
    });
    try {
      final controller = ref.read(quickIpBlocklistControllerProvider);
      final ok = await controller.unblockMatch(match);
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _showBanner(_failedBannerTextForKind(match.kind, t), isError: true);
        });
        return;
      }
      setState(() {
        _showBanner(
          _unblockedBannerTextForMatch(match, t),
          restoreMatches: [match],
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() => busySet.remove(connId));
      }
    }
  }

  /// Unblocks all active Global Blocklist rules currently matching [connId] in one tap.
  Future<void> _unblockAllActiveMatches(
    List<ActiveBlockMatch> matches, {
    required String connId,
    required Translations t,
  }) async {
    if (matches.isEmpty || _unblockingAllIds.contains(connId)) return;
    final liveStrings = t.pages.home.map.live;
    setState(() {
      _unblockingAllIds.add(connId);
      _clearBanner();
    });
    try {
      final removed = await ref.read(quickIpBlocklistControllerProvider).unblockAllMatches(matches);
      if (!mounted) return;
      if (removed <= 0) {
        setState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      setState(() {
        _showBanner(
          removed == 1
              ? _unblockedBannerTextForMatch(matches.first, t)
              : liveStrings.unblockAllRemoved(count: removed),
          restoreMatches: List.unmodifiable(matches),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        setState(() => _unblockingAllIds.remove(connId));
      }
    }
  }

  /// Restores rules that were just unblocked when the user taps Undo in the action banner.
  Future<void> _restoreUnblockedMatches(List<ActiveBlockMatch> matches, {required Translations t}) async {
    if (_bannerUndoBusy || matches.isEmpty) return;
    final liveStrings = t.pages.home.map.live;
    setState(() => _bannerUndoBusy = true);
    try {
      final controller = ref.read(quickIpBlocklistControllerProvider);
      var restored = 0;
      for (final m in matches) {
        final ok = switch (m.kind) {
          BlocklistEntryKind.ip => (await controller.blockIp(m.displayTarget)).isSuccess,
          BlocklistEntryKind.cidr => (await controller.blockCidr(m.value)).isSuccess,
          BlocklistEntryKind.domain => (await controller.blockDomain(m.value)).isSuccess,
          BlocklistEntryKind.domainSuffix => (await controller.blockDomainSuffix(m.value)).isSuccess,
          BlocklistEntryKind.org => (await controller.blockCompany(org: m.value, asn: m.note)).isSuccess,
          BlocklistEntryKind.asn => (await controller.blockCompany(asn: m.value)).isSuccess,
        };
        if (ok) restored++;
      }
      if (!mounted) return;
      if (restored <= 0) {
        setState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      final first = matches.first;
      final restoredMsg = switch (first.kind) {
        BlocklistEntryKind.ip || BlocklistEntryKind.cidr => liveStrings.blockIpAdded(ip: first.value),
        BlocklistEntryKind.domain ||
        BlocklistEntryKind.domainSuffix =>
          liveStrings.blockDomainAdded(domain: first.displayTarget),
        BlocklistEntryKind.org ||
        BlocklistEntryKind.asn =>
          liveStrings.blockCompanyAdded(company: first.displayTarget),
      };
      setState(() {
        _showBanner(restoredMsg, showManageRule: true);
      });
    } finally {
      if (mounted) setState(() => _bannerUndoBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ref.watch(translationsProvider).requireValue;
    final liveStrings = t.pages.home.map.live;
    final langCode = ref.watch(localePreferencesProvider).flutterLocale.languageCode;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final snapshot = ref.watch(liveConnectionsNotifierProvider);
    final refreshEnabled = ref.watch(Preferences.liveMapRefreshEnabled);
    final intervalSec = ref.watch(Preferences.liveMapRefreshIntervalSeconds);
    final mapData = WorldVectorMapData.cached;

    final filteredHubs = snapshot.hubs.where((h) {
      if (_routeFilter != null && h.routeKind != _routeFilter) return false;
      if (_destinationCountryFilter != null && h.countryCode != _destinationCountryFilter) return false;
      if (_outboundTagFilter != null &&
          _outboundTagFilter!.isNotEmpty &&
          h.outboundTag != _outboundTagFilter) {
        return false;
      }
      return true;
    }).toList(growable: false);

    final query = _searchQuery.trim().toLowerCase();
    final filteredConnections = snapshot.connections.where((c) {
      if (_routeFilter != null && c.routeKind != _routeFilter) return false;
      if (_destinationCountryFilter != null && c.countryCode != _destinationCountryFilter) return false;
      if (_destinationCityFilter != null &&
          _destinationCityFilter!.isNotEmpty &&
          c.city.toLowerCase() != _destinationCityFilter!.toLowerCase()) {
        return false;
      }
      if (_outboundTagFilter != null &&
          _outboundTagFilter!.isNotEmpty &&
          c.outboundTag != _outboundTagFilter) {
        return false;
      }
      if (query.isNotEmpty) {
        final haystack = <String>[
          c.host,
          c.destinationIp,
          '${c.destinationPort}',
          c.processName,
          c.processPath,
          if (c.processId != null) '${c.processId}',
          if (c.uid != null) 'uid ${c.uid}',
          c.rule,
          c.outboundTag,
          c.asn,
          c.org,
          c.cachedDomain,
          c.sourceIp,
        ].join(' ').toLowerCase();
        if (!haystack.contains(query)) return false;
      }
      return true;
    }).toList(growable: false);

    if (_expandedConnId != null && !filteredConnections.any((c) => c.id == _expandedConnId)) {
      final staleId = _expandedConnId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _expandedConnId == staleId) {
          setState(() => _expandedConnId = null);
        }
      });
    }

    String placeNameFor(String countryCode, String city) {
      final countryName = countryCode.length == 2
          ? localizedCountryLabel(countryCode, langCode: langCode, mapData: mapData)
          : '';
      if (city.isNotEmpty && countryName.isNotEmpty) return '$city · $countryName';
      if (city.isNotEmpty) return city;
      if (countryName.isNotEmpty) return countryName;
      return liveStrings.unknownRegion;
    }

    String errorText(LiveConnectionsError error) => switch (error) {
          LiveConnectionsError.none => '',
          LiveConnectionsError.clashApiDisabled => liveStrings.errorClashApiDisabled,
          LiveConnectionsError.unauthorized => liveStrings.errorUnauthorized,
          LiveConnectionsError.unreachable => liveStrings.errorUnreachable,
        };

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final hasSharedPrefs = ref.watch(sharedPreferencesProvider).hasValue;
    final persistedHeightFraction = hasSharedPrefs
        ? ref.watch(Preferences.liveConnectionsSheetHeight)
        : _localFallbackHeightFraction;
    final persistedWidth = hasSharedPrefs
        ? ref.watch(Preferences.liveConnectionsSheetWidth)
        : _localFallbackWidth;

    void commitHeightFraction(double? fraction) {
      if (hasSharedPrefs) {
        ref.read(Preferences.liveConnectionsSheetHeight.notifier).update(fraction);
      } else {
        setState(() => _localFallbackHeightFraction = fraction);
      }
    }

    void commitWidth(double? width) {
      if (hasSharedPrefs) {
        ref.read(Preferences.liveConnectionsSheetWidth.notifier).update(width);
      } else {
        setState(() => _localFallbackWidth = width);
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final mediaSize = MediaQuery.sizeOf(context);
        final availableWidth = constraints.hasBoundedWidth && constraints.maxWidth > 0
            ? constraints.maxWidth
            : mediaSize.width;
        final rawMaxHeight = constraints.hasBoundedHeight && constraints.maxHeight > 0
            ? constraints.maxHeight
            : mediaSize.height;
        final availableHeight = math.max(0.0, rawMaxHeight - bottomInset);

        final dims = liveConnectionsSheetDimensions(
          availableWidth: availableWidth,
          availableHeight: availableHeight,
          persistedHeightFraction: _liveHeightFraction ?? persistedHeightFraction,
          persistedWidth: _liveWidth ?? persistedWidth,
        );
        final isActivelyResizing = _isDraggingTop || _activeResizeEdge != null;
        final canResizeWidth = (dims.maxWidth - dims.minWidth) > 8.0;

        void beginVerticalResize(DragStartDetails details) {
          setState(() {
            _isDraggingTop = true;
            _dragStartGlobalY = details.globalPosition.dy;
            _dragStartHeight = dims.initialHeight;
            _dragOverscrollPixels = 0.0;
          });
        }

        void updateVerticalResize(DragUpdateDetails details) {
          if (availableHeight <= 0) return;
          final dy = details.globalPosition.dy - _dragStartGlobalY;
          final rawHeight = _dragStartHeight - dy;
          _dragOverscrollPixels = rawHeight < dims.minHeight ? (dims.minHeight - rawHeight) : 0.0;
          final clampedHeight = rawHeight.clamp(dims.minHeight, dims.maxHeight);
          setState(() {
            _liveHeightFraction = clampedHeight / availableHeight;
          });
        }

        void endVerticalResize(DragEndDetails details) {
          final velocityDy = details.velocity.pixelsPerSecond.dy;
          final currentHeight = dims.initialHeight;
          final shouldDismiss =
              _dragOverscrollPixels >= _dismissOverscrollPixels ||
              (velocityDy > _nearMinFlingVelocity && currentHeight <= dims.minHeight + availableHeight * 0.06) ||
              velocityDy > _hardFlingVelocity;
          final finalFraction = _liveHeightFraction;
          setState(() {
            _isDraggingTop = false;
            _dragOverscrollPixels = 0.0;
            _liveHeightFraction = null;
          });
          if (shouldDismiss) {
            Navigator.of(context).maybePop();
            return;
          }
          if (finalFraction != null && availableHeight > 0) {
            final minFrac = dims.minHeight / availableHeight;
            final maxFrac = dims.maxHeight / availableHeight;
            commitHeightFraction(finalFraction.clamp(minFrac, maxFrac));
          }
        }

        void cancelVerticalResize() {
          setState(() {
            _isDraggingTop = false;
            _dragOverscrollPixels = 0.0;
            _liveHeightFraction = null;
          });
        }

        void beginHorizontalResize(DragStartDetails details, _LiveSheetResizeEdge edge) {
          setState(() {
            _activeResizeEdge = edge;
            _dragStartGlobalX = details.globalPosition.dx;
            _dragStartWidth = dims.initialWidth;
          });
        }

        void updateHorizontalResize(DragUpdateDetails details, double sign) {
          if (availableWidth <= 0) return;
          final dx = details.globalPosition.dx - _dragStartGlobalX;
          final rawWidth = _dragStartWidth + sign * 2.0 * dx;
          setState(() {
            _liveWidth = rawWidth.clamp(dims.minWidth, dims.maxWidth);
          });
        }

        void endHorizontalResize() {
          final finalWidth = _liveWidth;
          setState(() {
            _activeResizeEdge = null;
            _liveWidth = null;
          });
          if (finalWidth != null) {
            commitWidth(finalWidth.clamp(dims.minWidth, dims.maxWidth));
          }
        }

        void cancelHorizontalResize() {
          setState(() {
            _activeResizeEdge = null;
            _liveWidth = null;
          });
        }

        void beginCornerResize(DragStartDetails details, _LiveSheetResizeEdge corner) {
          setState(() {
            _activeResizeEdge = corner;
            _dragStartGlobalX = details.globalPosition.dx;
            _dragStartGlobalY = details.globalPosition.dy;
            _dragStartWidth = dims.initialWidth;
            _dragStartHeight = dims.initialHeight;
            _dragOverscrollPixels = 0.0;
          });
        }

        void updateCornerResize(DragUpdateDetails details, double horizontalSign) {
          final dx = details.globalPosition.dx - _dragStartGlobalX;
          final dy = details.globalPosition.dy - _dragStartGlobalY;
          final rawWidth = _dragStartWidth + horizontalSign * 2.0 * dx;
          final rawHeight = _dragStartHeight - dy;
          _dragOverscrollPixels = rawHeight < dims.minHeight ? (dims.minHeight - rawHeight) : 0.0;
          setState(() {
            if (availableWidth > 0) {
              _liveWidth = rawWidth.clamp(dims.minWidth, dims.maxWidth);
            }
            if (availableHeight > 0) {
              _liveHeightFraction = rawHeight.clamp(dims.minHeight, dims.maxHeight) / availableHeight;
            }
          });
        }

        void endCornerResize() {
          final finalWidth = _liveWidth;
          final finalFraction = _liveHeightFraction;
          setState(() {
            _activeResizeEdge = null;
            _dragOverscrollPixels = 0.0;
            _liveWidth = null;
            _liveHeightFraction = null;
          });
          if (finalWidth != null) {
            commitWidth(finalWidth.clamp(dims.minWidth, dims.maxWidth));
          }
          if (finalFraction != null && availableHeight > 0) {
            final minFrac = dims.minHeight / availableHeight;
            final maxFrac = dims.maxHeight / availableHeight;
            commitHeightFraction(finalFraction.clamp(minFrac, maxFrac));
          }
        }

        void cancelCornerResize() {
          setState(() {
            _activeResizeEdge = null;
            _dragOverscrollPixels = 0.0;
            _liveWidth = null;
            _liveHeightFraction = null;
          });
        }

        return Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: AnimatedContainer(
            key: const ValueKey('live_connections_sheet_box'),
            duration: isActivelyResizing ? Duration.zero : kAnimationDuration,
            curve: Curves.easeOutCubic,
            width: dims.initialWidth,
            height: dims.initialHeight,
            child: Stack(
              children: [
                Column(
                  children: [
                    _LiveSheetTopResizeHandle(
                      isDragging: _isDraggingTop ||
                          _activeResizeEdge == _LiveSheetResizeEdge.topLeft ||
                          _activeResizeEdge == _LiveSheetResizeEdge.topRight,
                      onVerticalDragStart: beginVerticalResize,
                      onVerticalDragUpdate: updateVerticalResize,
                      onVerticalDragEnd: endVerticalResize,
                      onVerticalDragCancel: cancelVerticalResize,
                      onDoubleTap: () => commitHeightFraction(null),
                    ),
                    // Header row: Title + count + inline play/pause + refresh + interval chip
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            liveStrings.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const Gap(8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${snapshot.totalActiveCount}',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: scheme.onSecondaryContainer,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('live_sheet_open_blocklist_btn'),
                    tooltip: liveStrings.manageBlocklist,
                    onPressed: _openRoutingRulesSettings,
                    icon: Icon(Icons.gpp_bad_outlined, color: semantic.danger),
                  ),
                  IconButton(
                    key: const ValueKey('live_sheet_toggle_refresh_btn'),
                    tooltip: refreshEnabled ? liveStrings.dynamicRefreshOff : liveStrings.dynamicRefresh,
                    onPressed: () => ref.read(Preferences.liveMapRefreshEnabled.notifier).update(!refreshEnabled),
                    icon: Icon(
                      refreshEnabled ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded,
                      color: refreshEnabled ? semantic.success : scheme.onSurfaceVariant,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('live_sheet_manual_refresh_btn'),
                    tooltip: liveStrings.refreshNow,
                    onPressed: snapshot.isRefreshing
                        ? null
                        : () => unawaited(ref.read(liveConnectionsNotifierProvider.notifier).refreshNow()),
                    icon: snapshot.isRefreshing
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh_rounded),
                  ),
                  ActionChip(
                    key: const ValueKey('live_sheet_interval_chip'),
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      refreshEnabled ? liveStrings.intervalSeconds(sec: intervalSec) : liveStrings.pausedBadge,
                    ),
                    onPressed: () => setState(() => _showIntervalBar = !_showIntervalBar),
                  ),
                ],
              ),
            ),

            // Expandable inline interval selector
            if (_showIntervalBar)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final sec in kLiveMapRefreshIntervalPresets)
                        ChoiceChip(
                          visualDensity: VisualDensity.compact,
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
              ),

            // Explicit error banner (never masks core/API failures)
            if (snapshot.hasError)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: semantic.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: semantic.danger.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded, size: 18, color: semantic.danger),
                      const Gap(8),
                      Expanded(
                        child: Text(
                          errorText(snapshot.error),
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
                        ),
                      ),
                      TextButton(
                        onPressed: () => unawaited(ref.read(liveConnectionsNotifierProvider.notifier).refreshNow()),
                        child: Text(liveStrings.refreshNow),
                      ),
                    ],
                  ),
                ),
              ),

            // View mode tabs (Destinations | Connections) & Route filter chips
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment<bool>(
                        value: false,
                        label: Text(liveStrings.destinations),
                        icon: const Icon(Icons.public_rounded, size: 16),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        label: Text(liveStrings.connections),
                        icon: const Icon(Icons.list_alt_rounded, size: 16),
                      ),
                    ],
                    selected: {_showConnectionsTab},
                    onSelectionChanged: (sel) => setState(() => _showConnectionsTab = sel.first),
                  ),
                  const Gap(8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${liveStrings.allRoutes} (${snapshot.totalActiveCount})'),
                          selected: _routeFilter == null,
                          onSelected: (_) => setState(() {
                            _routeFilter = null;
                            _outboundTagFilter = null;
                          }),
                        ),
                        const Gap(6),
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${liveStrings.routeProxy} (${snapshot.proxyCount})'),
                          selected: _routeFilter == LiveRouteKind.proxy,
                          onSelected: (_) => setState(() {
                            _routeFilter = _routeFilter == LiveRouteKind.proxy ? null : LiveRouteKind.proxy;
                            if (_routeFilter != LiveRouteKind.proxy) _outboundTagFilter = null;
                          }),
                        ),
                        const Gap(6),
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${liveStrings.routeDirect} (${snapshot.directCount})'),
                          selected: _routeFilter == LiveRouteKind.direct,
                          onSelected: (_) => setState(() {
                            _routeFilter = _routeFilter == LiveRouteKind.direct ? null : LiveRouteKind.direct;
                            _outboundTagFilter = null;
                          }),
                        ),
                        if (snapshot.blockCount > 0) ...[
                          const Gap(6),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: Text('${liveStrings.routeBlock} (${snapshot.blockCount})'),
                            selected: _routeFilter == LiveRouteKind.block,
                            onSelected: (_) => setState(() {
                              _routeFilter = _routeFilter == LiveRouteKind.block ? null : LiveRouteKind.block;
                              _outboundTagFilter = null;
                            }),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Active destination hub filter pill
            if (_destinationLabelFilter != null && _destinationLabelFilter!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: InputChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(liveStrings.filterByDestination(place: _destinationLabelFilter!)),
                    onDeleted: () => setState(() {
                      _destinationCountryFilter = null;
                      _destinationCityFilter = null;
                      _outboundTagFilter = null;
                      _destinationLabelFilter = null;
                    }),
                  ),
                ),
              ),

            // Inline action feedback banner (always visible inside modal sheet, with optional Undo)
            if (_bannerMessage != null && _bannerMessage!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Container(
                  key: const ValueKey('live_sheet_action_banner'),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: (_bannerIsError ? semantic.danger : semantic.success).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (_bannerIsError ? semantic.danger : semantic.success).withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _bannerIsError ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
                        size: 16,
                        color: _bannerIsError ? semantic.danger : semantic.success,
                      ),
                      const Gap(6),
                      Expanded(
                        child: Text(
                          _bannerMessage!,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
                        ),
                      ),
                      if (_bannerUndoCidr != null ||
                          _bannerUndoSubnet != null ||
                          _bannerUndoDomain != null ||
                          _bannerUndoSuffix != null ||
                          _bannerUndoCompany != null ||
                          (_bannerRestoreMatches != null && _bannerRestoreMatches!.isNotEmpty)) ...[
                        const Gap(4),
                        TextButton(
                          key: const ValueKey('live_sheet_banner_undo_btn'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _bannerUndoBusy
                              ? null
                              : () => unawaited(
                                    (_bannerRestoreMatches != null && _bannerRestoreMatches!.isNotEmpty)
                                        ? _restoreUnblockedMatches(_bannerRestoreMatches!, t: t)
                                        : _bannerUndoCompany != null
                                            ? _unblockCompany(
                                                asn: _bannerUndoCompany!.asn,
                                                org: _bannerUndoCompany!.org,
                                                t: t,
                                              )
                                            : _bannerUndoSuffix != null
                                                ? _unblockSuffix(_bannerUndoSuffix!, t: t)
                                                : _bannerUndoDomain != null
                                                    ? _unblockDomain(_bannerUndoDomain!, t: t)
                                                    : _bannerUndoSubnet != null
                                                        ? _unblockSubnet(_bannerUndoSubnet!, t: t)
                                                        : _unblockIp(_bannerUndoCidr!, t: t),
                                  ),
                          child: Text(liveStrings.blockIpUndo),
                        ),
                      ],
                      if (_bannerShowManageRule) ...[
                        const Gap(2),
                        TextButton(
                          key: const ValueKey('live_sheet_banner_manage_btn'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _openRoutingRulesSettings,
                          child: Text(liveStrings.manageBlocklist),
                        ),
                      ],
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () => setState(_clearBanner),
                      ),
                    ],
                  ),
                ),
              ),

            // Compact Connections search bar (kept outside Expanded list so keyboard focus never drops)
            if (_showConnectionsTab)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('live_connections_search_field'),
                      controller: _searchController,
                      onChanged: (v) => setState(() => _searchQuery = v),
                      textInputAction: TextInputAction.search,
                      style: theme.textTheme.bodyMedium,
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        hintText: liveStrings.searchHint,
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                key: const ValueKey('live_connections_search_clear_btn'),
                                icon: const Icon(Icons.close_rounded, size: 16),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                        suffixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                        filled: true,
                        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                        border: const OutlineInputBorder(
                          borderRadius: AppRadius.input,
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    if (snapshot.connections.isNotEmpty &&
                        (query.isNotEmpty || filteredConnections.length != snapshot.connections.length))
                      Padding(
                        padding: const EdgeInsets.only(top: 5, left: 4, right: 4),
                        child: Text(
                          liveStrings.filteredCount(
                            shown: filteredConnections.length,
                            total: snapshot.connections.length,
                          ),
                          key: const ValueKey('live_connections_filtered_count'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                  ],
                ),
              ),

            const Gap(6),
            const Divider(height: 1),

            // Content body
            Expanded(
              child: SafeArea(
                top: false,
                left: false,
                right: false,
                child: _showConnectionsTab
                    ? _buildConnectionsList(context, filteredConnections, t, semantic, placeNameFor)
                    : _buildHubsList(context, filteredHubs, t, semantic, placeNameFor),
              ),
            ),
          ],
        ),
        if (canResizeWidth) ...[
          Positioned(
            left: 0,
            top: 30,
            bottom: 0,
            width: 12,
            child: _LiveSheetSideResizeHandle(
              handleKey: const ValueKey('live_sheet_left_resize_handle'),
              alignLeft: true,
              isDragging: _activeResizeEdge == _LiveSheetResizeEdge.left ||
                  _activeResizeEdge == _LiveSheetResizeEdge.topLeft,
              onHorizontalDragStart: (d) => beginHorizontalResize(d, _LiveSheetResizeEdge.left),
              onHorizontalDragUpdate: (d) => updateHorizontalResize(d, -1.0),
              onHorizontalDragEnd: (_) => endHorizontalResize(),
              onHorizontalDragCancel: cancelHorizontalResize,
              onDoubleTap: () => commitWidth(null),
            ),
          ),
          Positioned(
            right: 0,
            top: 30,
            bottom: 0,
            width: 12,
            child: _LiveSheetSideResizeHandle(
              handleKey: const ValueKey('live_sheet_right_resize_handle'),
              alignLeft: false,
              isDragging: _activeResizeEdge == _LiveSheetResizeEdge.right ||
                  _activeResizeEdge == _LiveSheetResizeEdge.topRight,
              onHorizontalDragStart: (d) => beginHorizontalResize(d, _LiveSheetResizeEdge.right),
              onHorizontalDragUpdate: (d) => updateHorizontalResize(d, 1.0),
              onHorizontalDragEnd: (_) => endHorizontalResize(),
              onHorizontalDragCancel: cancelHorizontalResize,
              onDoubleTap: () => commitWidth(null),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            width: 28,
            height: 30,
            child: _LiveSheetCornerResizeHandle(
              handleKey: const ValueKey('live_sheet_top_left_corner_handle'),
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              onPanStart: (d) => beginCornerResize(d, _LiveSheetResizeEdge.topLeft),
              onPanUpdate: (d) => updateCornerResize(d, -1.0),
              onPanEnd: (_) => endCornerResize(),
              onPanCancel: cancelCornerResize,
              onDoubleTap: () {
                commitWidth(null);
                commitHeightFraction(null);
              },
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            width: 28,
            height: 30,
            child: _LiveSheetCornerResizeHandle(
              handleKey: const ValueKey('live_sheet_top_right_corner_handle'),
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              onPanStart: (d) => beginCornerResize(d, _LiveSheetResizeEdge.topRight),
              onPanUpdate: (d) => updateCornerResize(d, 1.0),
              onPanEnd: (_) => endCornerResize(),
              onPanCancel: cancelCornerResize,
              onDoubleTap: () {
                commitWidth(null);
                commitHeightFraction(null);
              },
            ),
          ),
        ],
      ],
    ),
  ),
);
      },
    );
  }

  Widget _buildHubsList(
    BuildContext context,
    List<LiveDestinationHub> hubs,
    Translations t,
    AppSemanticColors semantic,
    String Function(String cc, String city) placeNameFor,
  ) {
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (hubs.isEmpty) {
      return _EmptyLiveState(
        title: liveStrings.emptyTitle,
        subtitle: liveStrings.emptySubtitle,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: hubs.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 56),
      itemBuilder: (context, index) {
        final hub = hubs[index];
        final routeColor = switch (hub.routeKind) {
          LiveRouteKind.proxy => semantic.success,
          LiveRouteKind.direct => semantic.info,
          LiveRouteKind.block => semantic.danger,
        };
        final routeLabel = switch (hub.routeKind) {
          LiveRouteKind.proxy => liveStrings.routeProxy,
          LiveRouteKind.direct => liveStrings.routeDirect,
          LiveRouteKind.block => liveStrings.routeBlock,
        };
        final place = placeNameFor(hub.countryCode, hub.city);
        final details = <String>[
          liveStrings.connectionCount(n: hub.connectionCount),
          if (hub.topApps.isNotEmpty) hub.topApps.first,
          if (hub.topHosts.isNotEmpty) hub.topHosts.take(2).join(', '),
        ].join(' · ');

        return ListTile(
          dense: true,
          leading: hub.countryCode.length == 2
              ? IPCountryFlag(countryCode: hub.countryCode, size: 24)
              : Icon(Icons.public_rounded, color: routeColor, size: 22),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  place,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const Gap(6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: routeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  routeLabel,
                  style: theme.textTheme.labelSmall?.copyWith(color: routeColor, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          subtitle: Text(
            details,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '↓ ${hub.downloadBps.speed()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.success,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                '↑ ${hub.uploadBps.speed()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.info,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          onTap: () {
            if (hub.hasWorldPos && widget.onFocusHub != null) {
              Navigator.of(context).pop();
              widget.onFocusHub!(hub);
            } else {
              setState(() {
                _destinationCountryFilter = hub.countryCode;
                _destinationCityFilter = hub.city;
                _destinationLabelFilter = place;
                _showConnectionsTab = true;
              });
            }
          },
        );
      },
    );
  }

  Widget _buildConnectionsList(
    BuildContext context,
    List<LiveConnectionEntry> connections,
    Translations t,
    AppSemanticColors semantic,
    String Function(String cc, String city) placeNameFor,
  ) {
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (connections.isEmpty) {
      return _EmptyLiveState(
        title: liveStrings.emptyTitle,
        subtitle: liveStrings.emptySubtitle,
      );
    }

    final now = DateTime.now().toUtc();
    final blocklistState = ref.watch(quickBlockedIpsProvider);

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: connections.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
      itemBuilder: (context, index) {
        final conn = connections[index];
        final isExpanded = _expandedConnId == conn.id;
        final isCopied = _copiedConnId == conn.id;
        final isClosing = _closingIds.contains(conn.id);
        final isBlocking = _blockingIds.contains(conn.id);
        final isBlockingDomain = _blockingDomainIds.contains(conn.id);
        final isBlockingCompany = _blockingCompanyIds.contains(conn.id);
        final isUnblockingAll = _unblockingAllIds.contains(conn.id);
        final ipCheck = validateBlockableIp(
          conn.destinationIp,
          isFake: conn.isFakeIp,
          dnsMode: conn.dnsMode,
        );
        final blockCidr = ipCheck.cidr;
        final subnetCidr = blockCidr != null ? toSubnetCidr(conn.destinationIp) : null;
        final effectiveHost = conn.host.isNotEmpty ? conn.host : conn.cachedDomain;
        final blockDomain = validateBlockableDomain(effectiveHost).domain;
        final rootSuffix = blockDomain != null ? extractRegistrableDomain(blockDomain) : null;
        final hasCompany = conn.org.isNotEmpty || conn.asn.isNotEmpty;

        // Resolve ALL active Global Blocklist rules currently matching this connection by exact method.
        final activeMatches = blocklistState.resolveMatches(
          destinationIp: conn.destinationIp,
          host: effectiveHost,
          asn: conn.asn,
          org: conn.org,
          rule: conn.rule,
        );
        ActiveBlockMatch? firstMatchOf(BlocklistEntryKind kind) {
          for (final m in activeMatches) {
            if (m.kind == kind) return m;
          }
          return null;
        }

        final matchedIp = firstMatchOf(BlocklistEntryKind.ip);
        final matchedSubnet = firstMatchOf(BlocklistEntryKind.cidr);
        final matchedDomain = firstMatchOf(BlocklistEntryKind.domain);
        final matchedSuffix = firstMatchOf(BlocklistEntryKind.domainSuffix);
        final matchedOrg = firstMatchOf(BlocklistEntryKind.org);
        final matchedAsn = firstMatchOf(BlocklistEntryKind.asn);
        final matchedCompanyOrAsn = matchedOrg ?? matchedAsn;
        final matchedDomainOrSuffix = matchedDomain ?? matchedSuffix;
        final matchedIpOrSubnet = matchedIp ?? matchedSubnet;

        final isBlockedByOther =
            blockCidr != null && matchedIpOrSubnet == null && blocklistState.isBlockedByOtherRule(blockCidr);
        final isDomainBlockedByOther =
            blockDomain != null && matchedDomainOrSuffix == null && blocklistState.isDomainBlockedByOtherRule(blockDomain);
        final isAnyBlocked = activeMatches.isNotEmpty || isBlockedByOther || isDomainBlockedByOther;
        final blockedMethodBadge = activeMatches.isNotEmpty
            ? switch (activeMatches.first.kind) {
                BlocklistEntryKind.ip => liveStrings.blockedByIpBadge,
                BlocklistEntryKind.cidr => liveStrings.blockedBySubnetBadge(cidr: activeMatches.first.value),
                BlocklistEntryKind.domain => liveStrings.blockedByDomainBadge,
                BlocklistEntryKind.domainSuffix => liveStrings.blockedBySuffixBadge(
                    domain: activeMatches.first.displayTarget,
                  ),
                BlocklistEntryKind.org => liveStrings.blockedByCompanyBadge(company: activeMatches.first.value),
                BlocklistEntryKind.asn => liveStrings.blockedByAsnBadge(asn: activeMatches.first.value),
              }
            : (isBlockedByOther || isDomainBlockedByOther ? liveStrings.ipBlockedBadge : null);
        final isHistoricalBlocked = conn.id.startsWith('blk-');
        final routeColor = switch (conn.routeKind) {
          LiveRouteKind.proxy => semantic.success,
          LiveRouteKind.direct => semantic.info,
          LiveRouteKind.block => semantic.danger,
        };
        final chainStr = conn.cleanChains.isNotEmpty
            ? conn.cleanChains.reversed.join(' → ')
            : conn.outboundTag;
        final processLabel = conn.processLabel;

        final geoPlace = (conn.countryCode.isNotEmpty || conn.city.isNotEmpty)
            ? placeNameFor(conn.countryCode, conn.city)
            : '';
        final targetMetaParts = <String>[
          if (conn.destinationEndpoint.isNotEmpty && conn.destinationEndpoint != conn.displayTarget)
            conn.destinationEndpoint,
          if (geoPlace.isNotEmpty) geoPlace,
          if (conn.companyLabel.isNotEmpty) conn.companyLabel,
        ];
        final sourceParts = <String>[
          if (conn.inboundType.isNotEmpty) conn.inboundType,
          if (conn.sourceEndpoint.isNotEmpty) conn.sourceEndpoint,
        ];

        return Column(
          key: ValueKey('live_conn_row_${conn.id}'),
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              dense: true,
              onTap: () => setState(() {
                _expandedConnId = isExpanded ? null : conn.id;
              }),
              title: Row(
                children: [
                  if (conn.countryCode.length == 2) ...[
                    IPCountryFlag(countryCode: conn.countryCode),
                    const Gap(6),
                  ],
                  Expanded(
                    child: Text(
                      conn.displayTarget,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (conn.network.isNotEmpty) ...[
                    const Gap(6),
                    Text(
                      conn.network.toUpperCase(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        if (processLabel.isNotEmpty) processLabel,
                        if (chainStr.isNotEmpty) chainStr,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: routeColor.withValues(alpha: 0.9)),
                    ),
                  ),
                  if (conn.rule.isNotEmpty) ...[
                    const Gap(6),
                    Flexible(
                      flex: 0,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 112),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            conn.rule,
                            textDirection: TextDirection.ltr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '↓ ${conn.downloadBps > 0 ? conn.downloadBps.speed() : conn.downloadBytes.size()}',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: semantic.success,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        '↑ ${conn.uploadBps > 0 ? conn.uploadBps.speed() : conn.uploadBytes.size()}',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: semantic.info,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const Gap(4),
                  AnimatedRotation(
                    turns: isExpanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),

            // Inline high-signal detail card (persists cleanly across periodic snapshot refreshes)
            if (isExpanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  key: ValueKey('live_conn_detail_${conn.id}'),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Destination IP:Port + Geo/ASN + FakeIP / Method-specific Blocked badge
                      if (targetMetaParts.isNotEmpty || conn.isFakeIp || isAnyBlocked)
                        _DetailRow(
                          label: liveStrings.destination,
                          value: targetMetaParts.isNotEmpty
                              ? targetMetaParts.join(' · ')
                              : conn.destinationEndpoint,
                          ltrValue: true,
                          badge: conn.isFakeIp ? liveStrings.fakeIp : blockedMethodBadge,
                          badgeColor: conn.isFakeIp ? semantic.warning : semantic.danger,
                        ),

                      // 2. Process / PID / Path (omitted cleanly when unavailable on core/iOS)
                      if (processLabel.isNotEmpty || conn.processPath.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.process,
                          value: processLabel.isNotEmpty ? processLabel : conn.processPath,
                          secondaryValue: (conn.processPath.isNotEmpty && conn.processPath != processLabel)
                              ? conn.processPath
                              : null,
                          ltrValue: true,
                        ),

                      // 3. Inbound & Source IP:Port
                      if (sourceParts.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.source,
                          value: sourceParts.join(' · '),
                          ltrValue: true,
                        ),

                      // 4. Matched Rule & Full Outbound Chain
                      if (conn.rule.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.rule,
                          value: conn.rule,
                          ltrValue: true,
                        ),
                      if (chainStr.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.chain,
                          value: chainStr,
                          valueColor: routeColor,
                        ),

                      // 5. Duration & Cumulative Traffic
                      _DetailRow(
                        label: liveStrings.duration,
                        value: formatConnectionDuration(conn.startedAt, now: now),
                        ltrValue: true,
                        tabular: true,
                      ),
                      _DetailRow(
                        label: liveStrings.traffic,
                        value: '↑ ${conn.uploadBytes.size()}  ·  ↓ ${conn.downloadBytes.size()}',
                        ltrValue: true,
                        tabular: true,
                      ),

                      const Gap(8),

                      // 6. Compact inline actions: Copy target + Quick Block/Unblock IP + Close connection
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            TextButton.icon(
                              key: ValueKey('live_conn_copy_${conn.id}'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                foregroundColor: isCopied ? semantic.success : null,
                              ),
                              onPressed: () => _copyTarget(conn),
                              icon: Icon(
                                isCopied ? Icons.check_rounded : Icons.copy_rounded,
                                size: 15,
                              ),
                              label: Text(isCopied ? liveStrings.copied : liveStrings.copy),
                            ),
                            if (activeMatches.length >= 2)
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_unblock_all_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: semantic.success,
                                  side: BorderSide(color: semantic.success.withValues(alpha: 0.55)),
                                ),
                                onPressed: isUnblockingAll
                                    ? null
                                    : () => unawaited(_unblockAllActiveMatches(activeMatches, connId: conn.id, t: t)),
                                icon: isUnblockingAll
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: semantic.success,
                                        ),
                                      )
                                    : const Icon(Icons.done_all_rounded, size: 15),
                                label: Text(liveStrings.unblockAllMatched(count: activeMatches.length)),
                              ),
                            if (blockDomain != null || matchedDomainOrSuffix != null)
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_domain_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedDomainOrSuffix != null
                                      ? semantic.success
                                      : (isDomainBlockedByOther ? scheme.onSurfaceVariant : semantic.danger),
                                  side: BorderSide(
                                    color: (matchedDomainOrSuffix != null
                                            ? semantic.success
                                            : (isDomainBlockedByOther ? scheme.outlineVariant : semantic.danger))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: (isBlockingDomain || isDomainBlockedByOther)
                                    ? null
                                    : () => unawaited(
                                          matchedDomainOrSuffix != null
                                              ? _unblockActiveMatch(matchedDomainOrSuffix, connId: conn.id, t: t)
                                              : _blockConnectionDomain(conn, t),
                                        ),
                                icon: isBlockingDomain
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedDomainOrSuffix != null ? semantic.success : semantic.danger,
                                        ),
                                      )
                                    : Icon(
                                        matchedDomainOrSuffix != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.language_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedDomain != null
                                      ? (blockDomain != null
                                          ? liveStrings.unblockDomain
                                          : liveStrings.unblockDomainTarget(domain: matchedDomain.value))
                                      : matchedSuffix != null
                                          ? liveStrings.unblockRootSuffix(domain: matchedSuffix.displayTarget)
                                          : (isDomainBlockedByOther
                                              ? liveStrings.domainBlockedBadge
                                              : liveStrings.blockDomain),
                                ),
                              ),
                            if (blockCidr != null || matchedIpOrSubnet != null)
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_ip_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedIpOrSubnet != null
                                      ? semantic.success
                                      : (isBlockedByOther ? scheme.onSurfaceVariant : semantic.danger),
                                  side: BorderSide(
                                    color: (matchedIpOrSubnet != null
                                            ? semantic.success
                                            : (isBlockedByOther ? scheme.outlineVariant : semantic.danger))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: (isBlocking || isBlockedByOther)
                                    ? null
                                    : () => unawaited(
                                          matchedIpOrSubnet != null
                                              ? _unblockActiveMatch(matchedIpOrSubnet, connId: conn.id, t: t)
                                              : _blockConnectionIp(conn, t),
                                        ),
                                icon: isBlocking
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedIpOrSubnet != null ? semantic.success : semantic.danger,
                                        ),
                                      )
                                    : Icon(
                                        matchedIpOrSubnet != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.block_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedIp != null
                                      ? liveStrings.unblockIp
                                      : matchedSubnet != null
                                          ? liveStrings.unblockSubnet(cidr: matchedSubnet.value)
                                          : (isBlockedByOther ? liveStrings.ipBlockedBadge : liveStrings.blockIp),
                                ),
                              )
                            else if (ipCheck.rejection == QuickBlockIpStatus.fakeIp)
                              Tooltip(
                                message: liveStrings.blockIpFakeHint,
                                child: OutlinedButton.icon(
                                  key: ValueKey('live_conn_block_ip_${conn.id}'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                  onPressed: null,
                                  icon: const Icon(Icons.block_rounded, size: 15),
                                  label: Text(liveStrings.blockIp),
                                ),
                              ),
                            if (hasCompany || matchedCompanyOrAsn != null)
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_company_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedCompanyOrAsn != null ? semantic.success : semantic.warning,
                                  side: BorderSide(
                                    color: (matchedCompanyOrAsn != null ? semantic.success : semantic.warning)
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: isBlockingCompany
                                    ? null
                                    : () => unawaited(
                                          matchedCompanyOrAsn != null
                                              ? _unblockActiveMatch(matchedCompanyOrAsn, connId: conn.id, t: t)
                                              : _blockConnectionCompany(conn, t),
                                        ),
                                icon: isBlockingCompany
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedCompanyOrAsn != null ? semantic.success : semantic.warning,
                                        ),
                                      )
                                    : Icon(
                                        matchedCompanyOrAsn != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.apartment_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedOrg != null
                                      ? (hasCompany
                                          ? liveStrings.unblockCompany
                                          : liveStrings.unblockCompanyMenu(company: matchedOrg.value))
                                      : matchedAsn != null
                                          ? liveStrings.unblockAsn(asn: matchedAsn.value)
                                          : liveStrings.blockCompany,
                                ),
                              ),
                            if (rootSuffix != null ||
                                matchedSuffix != null ||
                                subnetCidr != null ||
                                matchedSubnet != null ||
                                hasCompany ||
                                matchedCompanyOrAsn != null)
                              PopupMenuButton<String>(
                                key: ValueKey('live_conn_block_more_${conn.id}'),
                                tooltip: liveStrings.blockMoreMenu,
                                onSelected: (choice) {
                                  if (choice == 'unblock_suffix' && matchedSuffix != null) {
                                    unawaited(_unblockActiveMatch(matchedSuffix, connId: conn.id, t: t));
                                  } else if (choice == 'suffix' && rootSuffix != null) {
                                    unawaited(_blockConnectionRootSuffix(conn, rootSuffix, t));
                                  } else if (choice == 'unblock_subnet' && matchedSubnet != null) {
                                    unawaited(_unblockActiveMatch(matchedSubnet, connId: conn.id, t: t));
                                  } else if (choice == 'subnet' && subnetCidr != null) {
                                    unawaited(_blockConnectionSubnet(conn, subnetCidr, t));
                                  } else if (choice == 'unblock_company' && matchedCompanyOrAsn != null) {
                                    unawaited(_unblockActiveMatch(matchedCompanyOrAsn, connId: conn.id, t: t));
                                  } else if (choice == 'company' && hasCompany) {
                                    unawaited(_blockConnectionCompany(conn, t));
                                  } else if (choice == 'unblock_all' && activeMatches.length >= 2) {
                                    unawaited(_unblockAllActiveMatches(activeMatches, connId: conn.id, t: t));
                                  } else if (choice == 'manage') {
                                    _openRoutingRulesSettings();
                                  }
                                },
                                itemBuilder: (_) => [
                                  if (matchedSuffix != null)
                                    PopupMenuItem(
                                      value: 'unblock_suffix',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.unblockRootSuffix(domain: matchedSuffix.displayTarget),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else if (rootSuffix != null)
                                    PopupMenuItem(
                                      value: 'suffix',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.public_off_rounded, size: 16, color: semantic.danger),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.blockRootSuffix(domain: rootSuffix),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (matchedSubnet != null)
                                    PopupMenuItem(
                                      value: 'unblock_subnet',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.unblockSubnet(cidr: matchedSubnet.value),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else if (subnetCidr != null)
                                    PopupMenuItem(
                                      value: 'subnet',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.hub_outlined, size: 16, color: semantic.warning),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.blockSubnet(cidr: subnetCidr),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (matchedCompanyOrAsn != null)
                                    PopupMenuItem(
                                      value: 'unblock_company',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              matchedOrg != null
                                                  ? liveStrings.unblockCompanyMenu(company: matchedOrg.value)
                                                  : liveStrings.unblockAsn(asn: matchedAsn!.value),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else if (hasCompany)
                                    PopupMenuItem(
                                      value: 'company',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.apartment_rounded, size: 16, color: semantic.warning),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.blockCompanyMenu(company: conn.companyLabel),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (activeMatches.length >= 2)
                                    PopupMenuItem(
                                      value: 'unblock_all',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.done_all_rounded, size: 16, color: semantic.success),
                                          const Gap(8),
                                          Flexible(
                                            child: Text(
                                              liveStrings.unblockAllMatched(count: activeMatches.length),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  const PopupMenuDivider(),
                                  PopupMenuItem(
                                    value: 'manage',
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.gpp_bad_outlined, size: 16, color: scheme.primary),
                                        const Gap(8),
                                        Text(liveStrings.manageBlocklist),
                                      ],
                                    ),
                                  ),
                                ],
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        liveStrings.blockMoreMenu,
                                        style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurface),
                                      ),
                                      const Gap(2),
                                      Icon(Icons.arrow_drop_down_rounded, size: 16, color: scheme.onSurfaceVariant),
                                    ],
                                  ),
                                ),
                              ),
                            if (!isHistoricalBlocked)
                              FilledButton.tonalIcon(
                                key: ValueKey('live_conn_close_${conn.id}'),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  backgroundColor: semantic.danger.withValues(alpha: 0.14),
                                  foregroundColor: semantic.danger,
                                ),
                                onPressed: isClosing ? null : () => unawaited(_closeConnection(conn.id, t)),
                                icon: isClosing
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: semantic.danger,
                                        ),
                                      )
                                    : const Icon(Icons.close_rounded, size: 15),
                                label: Text(liveStrings.closeConnection),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Formats elapsed connection duration compactly (`12s`, `04:32`, `1h 12m`), clamping negatives to `0s`.
String formatConnectionDuration(DateTime startedAt, {DateTime? now}) {
  final current = (now ?? DateTime.now()).toUtc();
  final diff = current.difference(startedAt.toUtc());
  final totalSec = diff.isNegative ? 0 : diff.inSeconds;
  if (totalSec < 60) return '${totalSec}s';
  final hours = totalSec ~/ 3600;
  final mins = (totalSec % 3600) ~/ 60;
  final secs = totalSec % 60;
  if (hours > 0) {
    return '${hours}h ${mins}m';
  }
  final mm = mins.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  return '$mm:$ss';
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.secondaryValue,
    this.ltrValue = false,
    this.tabular = false,
    this.valueColor,
    this.badge,
    this.badgeColor,
  });

  final String label;
  final String value;
  final String? secondaryValue;
  final bool ltrValue;
  final bool tabular;
  final Color? valueColor;
  final String? badge;
  final Color? badgeColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      color: valueColor ?? scheme.onSurface,
      fontWeight: FontWeight.w500,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const Gap(8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      value,
                      textDirection: ltrValue ? TextDirection.ltr : null,
                      softWrap: true,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: valueStyle,
                    ),
                    if (badge != null && badge!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: (badgeColor ?? scheme.primary).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          badge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: badgeColor ?? scheme.primary,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                          ),
                        ),
                      ),
                  ],
                ),
                if (secondaryValue != null && secondaryValue!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      secondaryValue!,
                      textDirection: TextDirection.ltr,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveSheetTopResizeHandle extends StatefulWidget {
  const _LiveSheetTopResizeHandle({
    required this.isDragging,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onVerticalDragEnd,
    required this.onVerticalDragCancel,
    required this.onDoubleTap,
  });

  final bool isDragging;
  final GestureDragStartCallback onVerticalDragStart;
  final GestureDragUpdateCallback onVerticalDragUpdate;
  final GestureDragEndCallback onVerticalDragEnd;
  final GestureDragCancelCallback onVerticalDragCancel;
  final VoidCallback onDoubleTap;

  @override
  State<_LiveSheetTopResizeHandle> createState() => _LiveSheetTopResizeHandleState();
}

class _LiveSheetTopResizeHandleState extends State<_LiveSheetTopResizeHandle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomSheetTheme = theme.bottomSheetTheme;
    final handleSize = bottomSheetTheme.dragHandleSize ?? const Size(32, 4);
    final active = _hovered || widget.isDragging;
    final baseColor = bottomSheetTheme.dragHandleColor ?? theme.colorScheme.onSurfaceVariant;
    final pillColor = baseColor.withValues(alpha: active ? 0.82 : 0.4);

    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: const ValueKey('live_sheet_top_drag_handle'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: widget.onVerticalDragStart,
        onVerticalDragUpdate: widget.onVerticalDragUpdate,
        onVerticalDragEnd: widget.onVerticalDragEnd,
        onVerticalDragCancel: widget.onVerticalDragCancel,
        onDoubleTap: widget.onDoubleTap,
        child: SizedBox(
          width: double.infinity,
          height: 30,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: widget.isDragging ? handleSize.width + 12 : handleSize.width,
              height: handleSize.height,
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(handleSize.height / 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveSheetSideResizeHandle extends StatefulWidget {
  const _LiveSheetSideResizeHandle({
    required this.handleKey,
    required this.alignLeft,
    required this.isDragging,
    required this.onHorizontalDragStart,
    required this.onHorizontalDragUpdate,
    required this.onHorizontalDragEnd,
    required this.onHorizontalDragCancel,
    required this.onDoubleTap,
  });

  final Key handleKey;
  final bool alignLeft;
  final bool isDragging;
  final GestureDragStartCallback onHorizontalDragStart;
  final GestureDragUpdateCallback onHorizontalDragUpdate;
  final GestureDragEndCallback onHorizontalDragEnd;
  final GestureDragCancelCallback onHorizontalDragCancel;
  final VoidCallback onDoubleTap;

  @override
  State<_LiveSheetSideResizeHandle> createState() => _LiveSheetSideResizeHandleState();
}

class _LiveSheetSideResizeHandleState extends State<_LiveSheetSideResizeHandle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomSheetTheme = theme.bottomSheetTheme;
    final active = _hovered || widget.isDragging;
    final baseColor = bottomSheetTheme.dragHandleColor ?? theme.colorScheme.onSurfaceVariant;
    final pillColor = active
        ? theme.colorScheme.primary.withValues(alpha: 0.85)
        : baseColor.withValues(alpha: 0.30);

    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: widget.handleKey,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: widget.onHorizontalDragStart,
        onHorizontalDragUpdate: widget.onHorizontalDragUpdate,
        onHorizontalDragEnd: widget.onHorizontalDragEnd,
        onHorizontalDragCancel: widget.onHorizontalDragCancel,
        onDoubleTap: widget.onDoubleTap,
        child: Align(
          alignment: widget.alignLeft ? Alignment.centerLeft : Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.only(
              left: widget.alignLeft ? 3 : 0,
              right: widget.alignLeft ? 0 : 3,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: active ? 4.5 : 3.5,
              height: widget.isDragging ? 52 : (active ? 44 : 34),
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveSheetCornerResizeHandle extends StatelessWidget {
  const _LiveSheetCornerResizeHandle({
    required this.handleKey,
    required this.cursor,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onPanCancel,
    required this.onDoubleTap,
  });

  final Key handleKey;
  final MouseCursor cursor;
  final GestureDragStartCallback onPanStart;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final GestureDragCancelCallback onPanCancel;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        key: handleKey,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: onPanStart,
        onPanUpdate: onPanUpdate,
        onPanEnd: onPanEnd,
        onPanCancel: onPanCancel,
        onDoubleTap: onDoubleTap,
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _EmptyLiveState extends StatelessWidget {
  const _EmptyLiveState({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hub_outlined, size: 36, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
            const Gap(10),
            Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const Gap(4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
