import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';

const double kMapMinZoom = 0.85;
const double kMapMaxZoom = 16.0;

class CountryNodeCluster {
  const CountryNodeCluster({
    required this.countryCode,
    required this.countryLabel,
    required this.worldPos,
    required this.nodes,
    required this.bestDelay,
  });

  final String countryCode;
  final String countryLabel;
  final Offset worldPos;
  final List<OutboundInfo> nodes;
  final int? bestDelay;
}

class MapCountryNodePin extends StatelessWidget {
  const MapCountryNodePin({
    super.key,
    required this.cluster,
    required this.compact,
    required this.onTap,
  });

  final CountryNodeCluster cluster;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final badgeText = cluster.bestDelay != null
        ? '${cluster.bestDelay}ms'
        : '${cluster.nodes.length}';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: scheme.primary,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 1.5),
            boxShadow: [BoxShadow(color: scheme.primary.withValues(alpha: 0.55), blurRadius: 6)],
          ),
        ),
        const Gap(3),
        Material(
          color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
          shape: StadiumBorder(
            side: BorderSide(color: scheme.primary.withValues(alpha: 0.45)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('map_country_pin_${cluster.countryCode}'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IPCountryFlag(countryCode: cluster.countryCode, size: 20, radius: 6),
                  const Gap(4),
                  if (!compact && cluster.countryLabel.isNotEmpty) ...[
                    Text(
                      cluster.countryLabel,
                      style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const Gap(4),
                  ],
                  Text(
                    badgeText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cluster.bestDelay != null
                          ? semantic.delayColor(cluster.bestDelay!)
                          : scheme.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Interactive frosted-glass marker card rendered on the map for the Origin address
/// and each intermediate multi-hop Relay node (Cloudflare WARP / Psiphon / Detour / Entry Server).
class MapRouteHopPin extends StatelessWidget {
  const MapRouteHopPin({
    super.key,
    required this.hop,
    required this.roleLabel,
    required this.estimatedLabel,
    required this.compact,
    this.onTap,
  });

  final MapRouteHop hop;
  final String roleLabel;
  final String estimatedLabel;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final accent = hop.accentColor;
    final isOrigin = hop.role == MapHopRole.origin;

    final primaryText = isOrigin
        ? (hop.placeLabel.isNotEmpty ? hop.placeLabel : hop.title)
        : hop.title;

    final subtitleParts = <String>[
      if (!isOrigin && hop.placeLabel.isNotEmpty && hop.placeLabel != hop.title) hop.placeLabel,
      if (hop.ip.isNotEmpty) hop.ip,
      if (isOrigin && hop.org.isNotEmpty) hop.org,
      if (isOrigin && hop.isEstimated && estimatedLabel.isNotEmpty) estimatedLabel,
    ];
    final subtitle = subtitleParts.join(' · ');

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: compact ? 188 : 238),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Material(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
              side: BorderSide(color: Color.lerp(scheme.outlineVariant, accent, 0.52)!),
            ),
            child: InkWell(
              key: ValueKey('map_route_hop_${hop.id}'),
              borderRadius: BorderRadius.circular(13),
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: compact ? 5 : 6.5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isOrigin) ...[
                                Icon(Icons.my_location_rounded, size: 11, color: accent),
                                const Gap(3),
                              ],
                              Text(
                                roleLabel,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                  color: accent,
                                  fontWeight: FontWeight.w700,
                                  height: 1.15,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Gap(5),
                        if (hop.countryCode.isNotEmpty) ...[
                          IPCountryFlag(
                            countryCode: hop.countryCode,
                            organization: hop.org.isNotEmpty ? hop.org : null,
                            size: 18,
                            radius: 5,
                          ),
                          const Gap(5),
                        ],
                        Flexible(
                          child: Text(
                            primaryText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (hop.isConnecting) ...[
                          const Gap(5),
                          SizedBox.square(
                            dimension: 11,
                            child: CircularProgressIndicator(strokeWidth: 1.6, color: accent),
                          ),
                        ] else if (hop.delayMs != null) ...[
                          const Gap(5),
                          Text(
                            '${hop.delayMs}ms',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: semantic.delayColor(hop.delayMs!),
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const Gap(2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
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

/// Top compact breadcrumb bar showing the full chain (`Origin -> Hop 1 -> ... -> Exit`).
/// Tapping any hop smoothly flies the map camera to that location.
class MapRoutePathBar extends StatelessWidget {
  const MapRoutePathBar({
    super.key,
    required this.hops,
    required this.originLabel,
    required this.exitLabel,
    required this.hopLabelBuilder,
    required this.onHopTap,
    this.onFitRoute,
    this.fitRouteTooltip,
  });

  final List<MapRouteHop> hops;
  final String originLabel;
  final String exitLabel;
  final String Function(int step) hopLabelBuilder;
  final ValueChanged<MapRouteHop> onHopTap;
  final VoidCallback? onFitRoute;
  final String? fitRouteTooltip;

  String _chipText(MapRouteHop hop) {
    final shortPlace = hop.placeLabel.isNotEmpty
        ? hop.placeLabel.split(' · ').first
        : hop.countryCode;
    return switch (hop.role) {
      MapHopRole.origin => shortPlace.isNotEmpty ? '$originLabel · $shortPlace' : originLabel,
      MapHopRole.relay => hop.chainMode != null
          ? (shortPlace.isNotEmpty ? '${hop.title} · $shortPlace' : hop.title)
          : (shortPlace.isNotEmpty ? '${hopLabelBuilder(hop.stepIndex)} · $shortPlace' : hopLabelBuilder(hop.stepIndex)),
      MapHopRole.exit => hop.chainMode != null
          ? (shortPlace.isNotEmpty ? '${hop.title} · $shortPlace' : hop.title)
          : (shortPlace.isNotEmpty ? '$exitLabel · $shortPlace' : exitLabel),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: DecoratedBox(
          key: const ValueKey('home_map_route_path_bar'),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.78)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < hops.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Icon(
                        Icons.arrow_forward_rounded,
                        size: 13,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  Material(
                    color: hops[i].accentColor.withValues(alpha: 0.12),
                    shape: StadiumBorder(
                      side: BorderSide(color: hops[i].accentColor.withValues(alpha: 0.35)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      key: ValueKey('route_bar_hop_${hops[i].id}'),
                      onTap: () => onHopTap(hops[i]),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: hops[i].accentColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const Gap(5),
                            if (hops[i].countryCode.isNotEmpty) ...[
                              IPCountryFlag(
                                countryCode: hops[i].countryCode,
                                organization: hops[i].org.isNotEmpty ? hops[i].org : null,
                                size: 15,
                                radius: 4,
                              ),
                              const Gap(4),
                            ],
                            Text(
                              _chipText(hops[i]),
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                if (onFitRoute != null) ...[
                  const Gap(4),
                  Tooltip(
                    message: fitRouteTooltip ?? '',
                    child: Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: onFitRoute,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(Icons.fit_screen_rounded, size: 16, color: scheme.primary),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MapControlsOverlay extends StatelessWidget {
  const MapControlsOverlay({
    super.key,
    required this.detached,
    required this.zoom,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onRecenter,
    this.onFitRoute,
    this.fitRouteTooltip,
  });

  final bool detached;
  final double zoom;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onRecenter;
  final VoidCallback? onFitRoute;
  final String? fitRouteTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.86),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.75)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_zoom_in_btn'),
                icon: Icons.add_rounded,
                enabled: zoom < kMapMaxZoom - 0.05,
                onTap: onZoomIn,
              ),
              SizedBox(width: 24, child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6))),
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_zoom_out_btn'),
                icon: Icons.remove_rounded,
                enabled: zoom > kMapMinZoom + 0.05,
                onTap: onZoomOut,
              ),
              if (onFitRoute != null) ...[
                SizedBox(width: 24, child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6))),
                _MapCtrlIconBtn(
                  buttonKey: const ValueKey('map_fit_route_btn'),
                  icon: Icons.route_rounded,
                  tooltip: fitRouteTooltip,
                  onTap: onFitRoute!,
                ),
              ],
              SizedBox(width: 24, child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6))),
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_recenter_btn'),
                icon: Icons.my_location_rounded,
                highlighted: detached,
                onTap: onRecenter,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MapCtrlIconBtn extends StatelessWidget {
  const _MapCtrlIconBtn({
    required this.buttonKey,
    required this.icon,
    required this.onTap,
    this.enabled = true,
    this.highlighted = false,
    this.tooltip,
  });

  final Key buttonKey;
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final bool highlighted;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final btn = Material(
      color: highlighted ? scheme.primaryContainer.withValues(alpha: 0.7) : Colors.transparent,
      child: InkWell(
        key: buttonKey,
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 36,
          height: 34,
          child: Icon(
            icon,
            size: 18,
            color: !enabled
                ? scheme.onSurfaceVariant.withValues(alpha: 0.35)
                : (highlighted ? scheme.primary : scheme.onSurface),
          ),
        ),
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip, child: btn);
    }
    return btn;
  }
}

class ExitBeaconHud extends StatelessWidget {
  const ExitBeaconHud({
    super.key,
    required this.maxCardWidth,
    required this.identityKey,
    required this.countryCode,
    required this.organization,
    required this.nodeHeadline,
    required this.subtitleText,
    required this.delayMs,
    this.roleBadge,
    this.onTap,
  });

  final double maxCardWidth;
  final String identityKey;
  final String countryCode;
  final String organization;
  final String nodeHeadline;
  final String subtitleText;
  final int? delayMs;
  final String? roleBadge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final green = AppSemanticColors.of(context).success;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxCardWidth),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Material(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: Color.lerp(scheme.outlineVariant, green, 0.42)!),
            ),
            child: InkWell(
              key: const ValueKey('home_exit_beacon_hud'),
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  child: Column(
                    key: ValueKey(identityKey),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (roleBadge != null && roleBadge!.isNotEmpty) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: green.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                roleBadge!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                  color: green,
                                  fontWeight: FontWeight.w700,
                                  height: 1.15,
                                ),
                              ),
                            ),
                            const Gap(6),
                          ],
                          if (countryCode.isNotEmpty) ...[
                            IPCountryFlag(
                              countryCode: countryCode,
                              organization: organization.isNotEmpty ? organization : null,
                              size: 24,
                            ),
                            const Gap(7),
                          ],
                          Flexible(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 224),
                              child: Text(
                                nodeHeadline,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                          if (delayMs != null) ...[
                            const Gap(8),
                            Text(
                              '$delayMs ms',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: green,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                          const Gap(4),
                          Icon(Icons.chevron_right_rounded, size: 17, color: scheme.onSurfaceVariant),
                        ],
                      ),
                      if (subtitleText.isNotEmpty) ...[
                        const Gap(3),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: math.max(120.0, maxCardWidth - 28.0)),
                          child: Text(
                            subtitleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
