import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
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

    Widget buildControlsRow({required bool stretch}) {
      final inspectorBtn = InkWell(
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
                if (!compact || stretch) ...[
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
      );

      return Row(
        mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (stretch) Expanded(child: inspectorBtn) else inspectorBtn,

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
    }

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
                child: buildControlsRow(stretch: true),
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
            buildControlsRow(stretch: false),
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
