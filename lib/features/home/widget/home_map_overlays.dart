import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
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

class MapControlsOverlay extends StatelessWidget {
  const MapControlsOverlay({
    super.key,
    required this.detached,
    required this.zoom,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onRecenter,
  });

  final bool detached;
  final double zoom;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onRecenter;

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
  });

  final Key buttonKey;
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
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
    this.onTap,
  });

  final double maxCardWidth;
  final String identityKey;
  final String countryCode;
  final String organization;
  final String nodeHeadline;
  final String subtitleText;
  final int? delayMs;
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
