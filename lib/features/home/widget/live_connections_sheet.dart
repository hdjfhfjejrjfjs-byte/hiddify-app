import 'dart:async';
import 'dart:math' as math;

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
import 'package:hiddify/features/home/widget/live_sheet_resize_handles.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/utils/number_formatters.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

part 'live_connections_sheet_actions.dart';
part 'live_connections_sheet_lists.dart';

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
  LiveSheetResizeEdge? _activeResizeEdge;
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

  void _rebuildSheetState(VoidCallback fn) {
    if (mounted) setState(fn);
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
      if (_destinationCityFilter != null &&
          _destinationCityFilter!.isNotEmpty &&
          h.city.toLowerCase() != _destinationCityFilter!.toLowerCase()) {
        return false;
      }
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

        void beginHorizontalResize(DragStartDetails details, LiveSheetResizeEdge edge) {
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

        void beginCornerResize(DragStartDetails details, LiveSheetResizeEdge corner) {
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
                    LiveSheetTopResizeHandle(
                      isDragging: _isDraggingTop ||
                          _activeResizeEdge == LiveSheetResizeEdge.topLeft ||
                          _activeResizeEdge == LiveSheetResizeEdge.topRight,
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
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    tooltip: liveStrings.manageBlocklist,
                    onPressed: _openRoutingRulesSettings,
                    icon: Icon(Icons.gpp_bad_outlined, size: 20, color: semantic.danger),
                  ),
                  IconButton(
                    key: const ValueKey('live_sheet_toggle_refresh_btn'),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    tooltip: refreshEnabled ? liveStrings.dynamicRefreshOff : liveStrings.dynamicRefresh,
                    onPressed: () => ref.read(Preferences.liveMapRefreshEnabled.notifier).update(!refreshEnabled),
                    icon: Icon(
                      refreshEnabled ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded,
                      size: 20,
                      color: refreshEnabled ? semantic.success : scheme.onSurfaceVariant,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('live_sheet_manual_refresh_btn'),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    tooltip: liveStrings.refreshNow,
                    onPressed: snapshot.isRefreshing
                        ? null
                        : () => unawaited(ref.read(liveConnectionsNotifierProvider.notifier).refreshNow()),
                    icon: snapshot.isRefreshing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh_rounded, size: 20),
                  ),
                  const Gap(2),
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
                        if (snapshot.blockCount > 0 || _routeFilter == LiveRouteKind.block) ...[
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
              Builder(
                builder: (context) {
                  final hasUndo = _bannerUndoCidr != null ||
                      _bannerUndoSubnet != null ||
                      _bannerUndoDomain != null ||
                      _bannerUndoSuffix != null ||
                      _bannerUndoCompany != null ||
                      (_bannerRestoreMatches != null && _bannerRestoreMatches!.isNotEmpty);
                  final hasBannerActions = hasUndo || _bannerShowManageRule;
                  final stackActions = hasBannerActions && dims.initialWidth < 480;

                  final actionWidgets = <Widget>[
                    if (hasUndo)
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
                    if (_bannerShowManageRule)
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
                  ];

                  return Padding(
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
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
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
                              if (!stackActions && actionWidgets.isNotEmpty) ...[
                                const Gap(4),
                                for (var i = 0; i < actionWidgets.length; i++) ...[
                                  if (i > 0) const Gap(2),
                                  actionWidgets[i],
                                ],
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
                          if (stackActions) ...[
                            const Gap(4),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Wrap(
                                spacing: 4,
                                runSpacing: 2,
                                children: actionWidgets,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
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
            width: 6,
            child: LiveSheetSideResizeHandle(
              handleKey: const ValueKey('live_sheet_left_resize_handle'),
              alignLeft: true,
              isDragging: _activeResizeEdge == LiveSheetResizeEdge.left ||
                  _activeResizeEdge == LiveSheetResizeEdge.topLeft,
              onHorizontalDragStart: (d) => beginHorizontalResize(d, LiveSheetResizeEdge.left),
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
            width: 6,
            child: LiveSheetSideResizeHandle(
              handleKey: const ValueKey('live_sheet_right_resize_handle'),
              alignLeft: false,
              isDragging: _activeResizeEdge == LiveSheetResizeEdge.right ||
                  _activeResizeEdge == LiveSheetResizeEdge.topRight,
              onHorizontalDragStart: (d) => beginHorizontalResize(d, LiveSheetResizeEdge.right),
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
            child: LiveSheetCornerResizeHandle(
              handleKey: const ValueKey('live_sheet_top_left_corner_handle'),
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              onPanStart: (d) => beginCornerResize(d, LiveSheetResizeEdge.topLeft),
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
            child: LiveSheetCornerResizeHandle(
              handleKey: const ValueKey('live_sheet_top_right_corner_handle'),
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              onPanStart: (d) => beginCornerResize(d, LiveSheetResizeEdge.topRight),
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

}
