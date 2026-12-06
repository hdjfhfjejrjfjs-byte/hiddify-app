import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/utils/number_formatters.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Compact frosted glass pill anchored on the home map for live connection status,
/// manual one-shot refresh, dynamic refresh controls, and the live connections inspector.
class MapLiveTrafficChip extends ConsumerWidget {
  const MapLiveTrafficChip({
    super.key,
    required this.showLiveConnections,
    required this.snapshot,
    required this.compact,
    required this.onOpenInspector,
    required this.onOpenRefreshControls,
    this.onManualRefresh,
  });

  final bool showLiveConnections;
  final LiveConnectionsSnapshot snapshot;
  final bool compact;
  final VoidCallback onOpenInspector;
  final VoidCallback onOpenRefreshControls;
  final VoidCallback? onManualRefresh;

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

    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Material(
          color: scheme.surfaceContainerLow.withValues(alpha: 0.88),
          shape: StadiumBorder(
            side: BorderSide(
              color: hasError
                  ? semantic.warning.withValues(alpha: 0.55)
                  : scheme.outlineVariant.withValues(alpha: 0.78),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: 34,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Left segment: Live dot + count -> opens Live Connections Inspector
                InkWell(
                  key: const ValueKey('map_live_traffic_inspector_btn'),
                  onTap: onOpenInspector,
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

                // Optional middle button: 1-tap manual refresh when dynamic refresh is OFF or errored
                if (showManualRefreshBtn && onManualRefresh != null) ...[
                  Container(
                    width: 1,
                    height: 16,
                    color: scheme.outlineVariant.withValues(alpha: 0.65),
                  ),
                  Tooltip(
                    message: liveStrings.refreshNow,
                    child: InkWell(
                      key: const ValueKey('map_live_manual_refresh_btn'),
                      onTap: snapshot.isRefreshing ? null : onManualRefresh,
                      child: SizedBox(
                        width: 30,
                        height: 34,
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
                  color: scheme.outlineVariant.withValues(alpha: 0.65),
                ),

                // Right segment: interval / Off badge -> opens Dynamic Refresh Controls
                Tooltip(
                  message: liveStrings.dynamicRefresh,
                  child: InkWell(
                    key: const ValueKey('map_live_refresh_controls_btn'),
                    onTap: onOpenRefreshControls,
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
              ],
            ),
          ),
        ),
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
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 260),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: routeColor.withValues(alpha: 0.5)),
            ),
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
                    connectionCountLabel,
                    if (hub.totalBps > 0) '↓ ${hub.downloadBps.speed()}',
                    if (hub.topHosts.isNotEmpty) hub.topHosts.first,
                  ].join(' · '),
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

/// Opens the Live Connections Inspector modal bottom sheet, optionally pre-filtered to [initialHub].
Future<void> showLiveConnectionsSheet(
  BuildContext context, {
  LiveDestinationHub? initialHub,
  void Function(LiveDestinationHub hub)? onFocusHub,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 520),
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
  LiveRouteKind? _routeFilter;
  String? _destinationCountryFilter;
  String? _destinationCityFilter;
  String? _destinationLabelFilter;
  bool _showConnectionsTab = false;
  bool _showIntervalBar = false;

  @override
  void initState() {
    super.initState();
    final hub = widget.initialHub;
    if (hub != null) {
      _routeFilter = hub.routeKind;
      _destinationCountryFilter = hub.countryCode;
      _destinationCityFilter = hub.city;
      _destinationLabelFilter = hub.city.isNotEmpty
          ? (hub.countryCode.isNotEmpty ? '${hub.city} · ${hub.countryCode}' : hub.city)
          : hub.countryCode;
      _showConnectionsTab = true;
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
      return true;
    }).toList(growable: false);

    final filteredConnections = snapshot.connections.where((c) {
      if (_routeFilter != null && c.routeKind != _routeFilter) return false;
      if (_destinationCountryFilter != null && c.countryCode != _destinationCountryFilter) return false;
      if (_destinationCityFilter != null &&
          _destinationCityFilter!.isNotEmpty &&
          c.city.toLowerCase() != _destinationCityFilter!.toLowerCase()) {
        return false;
      }
      return true;
    }).toList(growable: false);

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

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.68),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header row: Title + count + inline play/pause + refresh + interval chip
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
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
                          onSelected: (_) => setState(() => _routeFilter = null),
                        ),
                        const Gap(6),
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${liveStrings.routeProxy} (${snapshot.proxyCount})'),
                          selected: _routeFilter == LiveRouteKind.proxy,
                          onSelected: (_) => setState(
                            () => _routeFilter = _routeFilter == LiveRouteKind.proxy ? null : LiveRouteKind.proxy,
                          ),
                        ),
                        const Gap(6),
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${liveStrings.routeDirect} (${snapshot.directCount})'),
                          selected: _routeFilter == LiveRouteKind.direct,
                          onSelected: (_) => setState(
                            () => _routeFilter = _routeFilter == LiveRouteKind.direct ? null : LiveRouteKind.direct,
                          ),
                        ),
                        if (snapshot.blockCount > 0) ...[
                          const Gap(6),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: Text('${liveStrings.routeBlock} (${snapshot.blockCount})'),
                            selected: _routeFilter == LiveRouteKind.block,
                            onSelected: (_) => setState(
                              () => _routeFilter = _routeFilter == LiveRouteKind.block ? null : LiveRouteKind.block,
                            ),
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
                      _destinationLabelFilter = null;
                    }),
                  ),
                ),
              ),

            const Gap(6),
            const Divider(height: 1),

            // Content body
            Expanded(
              child: _showConnectionsTab
                  ? _buildConnectionsList(context, filteredConnections, t, semantic)
                  : _buildHubsList(context, filteredHubs, t, semantic, placeNameFor),
            ),
          ],
        ),
      ),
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

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: connections.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
      itemBuilder: (context, index) {
        final conn = connections[index];
        final routeColor = switch (conn.routeKind) {
          LiveRouteKind.proxy => semantic.success,
          LiveRouteKind.direct => semantic.info,
          LiveRouteKind.block => semantic.danger,
        };
        final chainStr = conn.cleanChains.isNotEmpty
            ? conn.cleanChains.reversed.join(' → ')
            : conn.outboundTag;

        return ListTile(
          dense: true,
          title: Row(
            children: [
              if (conn.countryCode.length == 2) ...[
                IPCountryFlag(countryCode: conn.countryCode),
                const Gap(6),
              ],
              Expanded(
                child: Text(
                  conn.displayTarget,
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
          subtitle: Text(
            [
              if (conn.processName.isNotEmpty) conn.processName,
              if (chainStr.isNotEmpty) chainStr,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: routeColor.withValues(alpha: 0.9)),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '↓ ${conn.downloadBps > 0 ? conn.downloadBps.speed() : conn.downloadBytes.size()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.success,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                '↑ ${conn.uploadBps > 0 ? conn.uploadBps.speed() : conn.uploadBytes.size()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.info,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      },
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
      child: Padding(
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
