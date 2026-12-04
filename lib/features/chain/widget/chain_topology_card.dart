import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/chain/overview/chain_mode_icon.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';

/// Visual left-to-right packet pipeline showing exact hop order, roles, and final exit IP owner.
class ChainTopologyHeroCard extends StatelessWidget {
  const ChainTopologyHeroCard({
    super.key,
    required this.t,
    required this.chainStatus,
    required this.activeEngine,
    required this.activeEngineLabel,
    required this.activeProfileName,
    required this.accentColor,
  });

  final Translations t;
  final ChainStatus chainStatus;
  final ChainMode activeEngine;
  final String activeEngineLabel;
  final String activeProfileName;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final green = AppSemanticColors.of(context).success;
    final copy = t.pages.settings.chain.overview;

    final isUnblocker = chainStatus.isUnblocker();
    final isExtra = chainStatus.isExtraSecurity();

    final explainText = switch (chainStatus) {
      ChainStatus.off => copy.directExplain,
      ChainStatus.unblocker => copy.unblockerExplain,
      ChainStatus.extraSecurity => copy.extraExplain,
    };

    final nodes = <_TopologyNodeSpec>[
      _TopologyNodeSpec(
        keyId: 'app',
        icon: Icons.devices_rounded,
        title: copy.appNode,
        subtitle: null,
        color: scheme.onSurfaceVariant,
        highlighted: false,
        isFinalExit: false,
      ),
      if (isUnblocker)
        _TopologyNodeSpec(
          keyId: 'unblocker_hop',
          icon: Icons.lock_open_rounded,
          modeIcon: activeEngine,
          title: activeEngineLabel,
          subtitle: copy.hop1Badge,
          color: accentColor,
          highlighted: true,
          isFinalExit: false,
        ),
      _TopologyNodeSpec(
        keyId: 'main_proxy',
        icon: Icons.dns_rounded,
        title: activeProfileName,
        subtitle: copy.mainNodeTitle,
        color: scheme.primary,
        highlighted: true,
        isFinalExit: !isExtra,
      ),
      if (isExtra)
        _TopologyNodeSpec(
          keyId: 'extra_hop',
          icon: Icons.verified_user_rounded,
          modeIcon: activeEngine,
          title: activeEngineLabel,
          subtitle: copy.hop2Badge,
          color: accentColor,
          highlighted: true,
          isFinalExit: true,
        ),
      _TopologyNodeSpec(
        keyId: 'internet',
        icon: Icons.public_rounded,
        title: copy.targetWeb,
        subtitle: null,
        color: green,
        highlighted: false,
        isFinalExit: false,
      ),
    ];

    return Container(
      key: const ValueKey('chain_topology_hero_card'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: chainStatus == ChainStatus.off
              ? scheme.outlineVariant.withValues(alpha: 0.75)
              : accentColor.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.route_rounded, size: 16, color: accentColor),
                    const Gap(6),
                    Text(
                      copy.topologyTitle,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const Gap(14),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < nodes.length; i++) ...[
                        _TopologyNodeChip(
                          spec: nodes[i],
                          finalExitLabel: copy.finalExitBadge,
                        ),
                        if (i < nodes.length - 1)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: 16,
                              color: nodes[i + 1].highlighted
                                  ? nodes[i + 1].color
                                  : scheme.onSurfaceVariant.withValues(alpha: 0.65),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainer.withValues(alpha: 0.7),
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(15)),
              border: Border(
                top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 15,
                    color: chainStatus == ChainStatus.off ? scheme.onSurfaceVariant : accentColor,
                  ),
                ),
                const Gap(8),
                Expanded(
                  child: Text(
                    explainText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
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

class _TopologyNodeSpec {
  const _TopologyNodeSpec({
    required this.keyId,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.highlighted,
    required this.isFinalExit,
    this.modeIcon,
  });

  final String keyId;
  final IconData icon;
  final ChainMode? modeIcon;
  final String title;
  final String? subtitle;
  final Color color;
  final bool highlighted;
  final bool isFinalExit;
}

class _TopologyNodeChip extends StatelessWidget {
  const _TopologyNodeChip({
    required this.spec,
    required this.finalExitLabel,
  });

  final _TopologyNodeSpec spec;
  final String finalExitLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final green = AppSemanticColors.of(context).success;

    final bg = spec.highlighted
        ? spec.color.withValues(alpha: 0.12)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.65);
    final border = spec.highlighted
        ? spec.color.withValues(alpha: 0.45)
        : scheme.outlineVariant.withValues(alpha: 0.65);

    return Container(
      key: ValueKey('topology_node_${spec.keyId}'),
      constraints: const BoxConstraints(minHeight: 52, maxWidth: 210),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: spec.highlighted ? spec.color.withValues(alpha: 0.18) : scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(8),
            ),
            child: spec.modeIcon != null
                ? ChainModeIcon(mode: spec.modeIcon!, size: 17)
                : Icon(spec.icon, size: 16, color: spec.highlighted ? spec.color : scheme.onSurfaceVariant),
          ),
          const Gap(9),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (spec.subtitle != null)
                  Text(
                    spec.subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 10.5,
                      color: spec.highlighted ? spec.color : scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                Text(
                  spec.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: spec.highlighted ? FontWeight.w700 : FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
                if (spec.isFinalExit) ...[
                  const Gap(2),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(color: green, shape: BoxShape.circle),
                      ),
                      const Gap(4),
                      Flexible(
                        child: Text(
                          finalExitLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.5,
                            color: green,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
