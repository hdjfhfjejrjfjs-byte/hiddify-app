import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/utils/number_formatters.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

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
    constraints: BottomSheetConst.boxConstraints,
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
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 16, 10),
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
