import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/features/chain/model/chain_enum.dart';
import 'package:hiddify/features/chain/overview/chain_mode_icon.dart';
import 'package:hiddify/features/chain/widget/chain_topology_card.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/preference_tile.dart';
import 'package:hiddify/features/settings/widget/warp_hop_options.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class ChainOptionsPage extends HookConsumerWidget {
  const ChainOptionsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final copy = t.pages.settings.chain.overview;
    final reduceAnimations = ref.watch(Preferences.reduceAnimations);

    final chainStatus = ref.watch(ConfigOptions.chainStatus);
    final extraMode = ref.watch(ConfigOptions.extraSecurityMode);
    final unblockerMode = ref.watch(ConfigOptions.unblockerMode);
    final activeProfile = ref.watch(activeProfileProvider).value;
    final activeProfileName = activeProfile?.name ?? t.common.notSet;

    final isExtra = chainStatus.isExtraSecurity();
    final isUnblocker = chainStatus.isUnblocker();
    final activeChainType = isExtra ? ChainType.extraSecurity : ChainType.unblocker;
    final activeEngine = isExtra ? extraMode : unblockerMode;
    final brightness = Theme.of(context).brightness;
    final (accentMain, _) = chainStatus == ChainStatus.off
        ? (Theme.of(context).colorScheme.primary, Theme.of(context).colorScheme.primary)
        : activeChainType.colors(activeEngine, brightness: brightness);

    final animDuration = Duration(milliseconds: reduceAnimations ? 80 : 240);
    final isCompactMobile = MediaQuery.sizeOf(context).width < 600;

    final content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: ListView(
          padding: isCompactMobile
              ? const EdgeInsets.fromLTRB(16, 14, 16, 28)
              : const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            // 1. Visual Live Packet-Flow Topology Card
            ChainTopologyHeroCard(
              t: t,
              chainStatus: chainStatus,
              activeEngine: activeEngine,
              activeEngineLabel: activeEngine.present(t),
              activeProfileName: activeProfileName,
              accentColor: accentMain,
            ),
            const Gap(20),

            // 2. Section: Working Mode
            _SectionHeader(title: copy.modeSectionTitle),
            const Gap(10),
            _ChainModeSelectorGrid(
              t: t,
              selected: chainStatus,
              extraMode: extraMode,
              unblockerMode: unblockerMode,
              onSelect: (next) => ref.read(ConfigOptions.chainStatus.notifier).update(next),
            ),

            // 3. Progressive Disclosure: Hop Engine & Parameters ONLY when Chain is enabled
            AnimatedSize(
              duration: animDuration,
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: chainStatus == ChainStatus.off
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _SectionHeader(
                            title: copy.engineSectionTitle,
                            badgeText: isUnblocker ? copy.hop1Badge : copy.hop2Badge,
                            badgeColor: accentMain,
                          ),
                          const Gap(10),
                          _HopEngineSelectorRow(
                            t: t,
                            selectedEngine: activeEngine,
                            accentColor: accentMain,
                            onSelect: (next) {
                              if (isExtra) {
                                ref.read(ConfigOptions.extraSecurityMode.notifier).update(next);
                              } else {
                                ref.read(ConfigOptions.unblockerMode.notifier).update(next);
                              }
                            },
                          ),
                          const Gap(20),
                          _SectionHeader(
                            title: '${activeEngine.present(t)} · ${copy.paramsSectionTitle}',
                          ),
                          const Gap(10),
                          _HopParametersCard(
                            key: ValueKey('${chainStatus.name}_${activeEngine.name}'),
                            isExtra: isExtra,
                            engine: activeEngine,
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );

    if (embedded) return content;
    return Scaffold(
      appBar: AppBar(title: Text(t.pages.settings.chain.title)),
      body: content,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    this.badgeText,
    this.badgeColor,
  });

  final String title;
  final String? badgeText;
  final Color? badgeColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        if (badgeText != null && badgeColor != null) ...[
          const Gap(8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
            decoration: BoxDecoration(
              color: badgeColor!.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: badgeColor!.withValues(alpha: 0.35)),
            ),
            child: Text(
              badgeText!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: badgeColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ChainModeSelectorGrid extends StatelessWidget {
  const _ChainModeSelectorGrid({
    required this.t,
    required this.selected,
    required this.extraMode,
    required this.unblockerMode,
    required this.onSelect,
  });

  final Translations t;
  final ChainStatus selected;
  final ChainMode extraMode;
  final ChainMode unblockerMode;
  final ValueChanged<ChainStatus> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final copy = t.pages.settings.chain.overview;
    final brightness = Theme.of(context).brightness;
    final (unblockerColor, _) = ChainType.unblocker.colors(unblockerMode, brightness: brightness);
    final (extraColor, _) = ChainType.extraSecurity.colors(extraMode, brightness: brightness);

    List<Widget> buildCards({required bool compactRow}) => [
      _ModeCardItem(
        keyValue: const ValueKey('chain_mode_card_off'),
        status: ChainStatus.off,
        selected: selected == ChainStatus.off,
        icon: Icons.bolt_rounded,
        accentColor: scheme.primary,
        title: copy.directTitle,
        subtitle: copy.directSubtitle,
        compactRow: compactRow,
        onTap: () => onSelect(ChainStatus.off),
      ),
      _ModeCardItem(
        keyValue: const ValueKey('chain_mode_card_unblocker'),
        status: ChainStatus.unblocker,
        selected: selected == ChainStatus.unblocker,
        icon: Icons.lock_open_rounded,
        accentColor: unblockerColor,
        badge: copy.hop1Badge,
        title: copy.unblockerTitle,
        subtitle: copy.unblockerSubtitle,
        compactRow: compactRow,
        onTap: () => onSelect(ChainStatus.unblocker),
      ),
      _ModeCardItem(
        keyValue: const ValueKey('chain_mode_card_extraSecurity'),
        status: ChainStatus.extraSecurity,
        selected: selected == ChainStatus.extraSecurity,
        icon: Icons.verified_user_rounded,
        accentColor: extraColor,
        badge: copy.hop2Badge,
        title: copy.extraTitle,
        subtitle: copy.extraSubtitle,
        compactRow: compactRow,
        onTap: () => onSelect(ChainStatus.extraSecurity),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 600) {
          final cards = buildCards(compactRow: false);
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: cards[0]),
                const Gap(10),
                Expanded(child: cards[1]),
                const Gap(10),
                Expanded(child: cards[2]),
              ],
            ),
          );
        }
        final cards = buildCards(compactRow: true);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cards[0],
            const Gap(8),
            cards[1],
            const Gap(8),
            cards[2],
          ],
        );
      },
    );
  }
}

class _ModeCardItem extends StatelessWidget {
  const _ModeCardItem({
    required this.keyValue,
    required this.status,
    required this.selected,
    required this.icon,
    required this.accentColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
    this.compactRow = false,
  });

  final Key keyValue;
  final ChainStatus status;
  final bool selected;
  final IconData icon;
  final Color accentColor;
  final String? badge;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool compactRow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? Color.alphaBlend(accentColor.withValues(alpha: 0.14), scheme.surfaceContainer)
            : scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? accentColor : scheme.outlineVariant.withValues(alpha: 0.7),
            width: selected ? 1.6 : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: keyValue,
          onTap: onTap,
          child: Padding(
            padding: compactRow
                ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                : const EdgeInsets.all(14),
            child: compactRow
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? accentColor.withValues(alpha: 0.20)
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          icon,
                          size: 18,
                          color: selected ? accentColor : scheme.onSurfaceVariant,
                        ),
                      ),
                      const Gap(12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  title,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                if (badge != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: accentColor.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      badge!,
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        fontSize: 10,
                                        color: accentColor,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const Gap(3),
                            Text(
                              subtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Gap(8),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                          size: 19,
                          color: selected ? accentColor : scheme.outline,
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: selected
                                  ? accentColor.withValues(alpha: 0.20)
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              icon,
                              size: 18,
                              color: selected ? accentColor : scheme.onSurfaceVariant,
                            ),
                          ),
                          const Gap(8),
                          Expanded(
                            child: badge != null
                                ? Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                                      decoration: BoxDecoration(
                                        color: (selected ? accentColor : scheme.onSurfaceVariant).withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        badge!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          fontSize: 10.5,
                                          color: selected ? accentColor : scheme.onSurfaceVariant,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          const Gap(6),
                          Icon(
                            selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            size: 19,
                            color: selected ? accentColor : scheme.outline,
                          ),
                        ],
                      ),
                      const Gap(12),
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const Gap(4),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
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

class _HopEngineSelectorRow extends StatelessWidget {
  const _HopEngineSelectorRow({
    required this.t,
    required this.selectedEngine,
    required this.accentColor,
    required this.onSelect,
  });

  final Translations t;
  final ChainMode selectedEngine;
  final Color accentColor;
  final ValueChanged<ChainMode> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final copy = t.pages.settings.chain.overview;

    String engineDesc(ChainMode m) => switch (m) {
      ChainMode.warp => copy.warpDesc,
      ChainMode.psiphon => copy.psiphonDesc,
      ChainMode.profile => t.pages.settings.chain.profile.selectProfile,
    };

    Widget buildEngineTile(ChainMode mode, {required bool compactVertical}) {
      final isSel = mode == selectedEngine;
      return Semantics(
        selected: isSel,
        button: true,
        child: Material(
          color: isSel
              ? Color.alphaBlend(accentColor.withValues(alpha: 0.14), scheme.surfaceContainer)
              : scheme.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: isSel ? accentColor : scheme.outlineVariant.withValues(alpha: 0.7),
              width: isSel ? 1.5 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('chain_engine_card_${mode.name}'),
            onTap: () => onSelect(mode),
            child: Padding(
              padding: compactVertical
                  ? const EdgeInsets.symmetric(horizontal: 10, vertical: 11)
                  : const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: compactVertical
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isSel ? accentColor.withValues(alpha: 0.18) : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ChainModeIcon(mode: mode, size: 17),
                        ),
                        const Gap(7),
                        Text(
                          mode.present(t),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontSize: 13,
                            fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                        const Gap(3),
                        Text(
                          engineDesc(mode),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                            height: 1.28,
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isSel ? accentColor.withValues(alpha: 0.18) : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ChainModeIcon(mode: mode, size: 18),
                        ),
                        const Gap(10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                mode.present(t),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                                ),
                              ),
                              const Gap(2),
                              Text(
                                engineDesc(mode),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        const modes = ChainMode.selectable;
        if (constraints.maxWidth >= 520) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < modes.length; i++) ...[
                  if (i > 0) const Gap(10),
                  Expanded(child: buildEngineTile(modes[i], compactVertical: false)),
                ],
              ],
            ),
          );
        }
        if (constraints.maxWidth >= 300) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < modes.length; i++) ...[
                  if (i > 0) const Gap(8),
                  Expanded(child: buildEngineTile(modes[i], compactVertical: true)),
                ],
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < modes.length; i++) ...[
              if (i > 0) const Gap(8),
              buildEngineTile(modes[i], compactVertical: false),
            ],
          ],
        );
      },
    );
  }
}

class _HopParametersCard extends ConsumerWidget {
  const _HopParametersCard({
    super.key,
    required this.isExtra,
    required this.engine,
  });

  final bool isExtra;
  final ChainMode engine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final scheme = Theme.of(context).colorScheme;

    final children = switch (engine) {
      ChainMode.warp => <Widget>[
        WarpHopOptions(isExtra ? ConfigOptions.extraSecurityWarp : ConfigOptions.unblockerWarp),
      ],
      ChainMode.psiphon => <Widget>[
        ChoicePreferenceWidget(
          selected: ref.watch(
            isExtra ? ConfigOptions.extraSecurityPsiphonRegion : ConfigOptions.unblockerPsiphonRegion,
          ),
          preferences: ref.watch(
            (isExtra ? ConfigOptions.extraSecurityPsiphonRegion : ConfigOptions.unblockerPsiphonRegion).notifier,
          ),
          choices: PsiphonRegion.values,
          title: t.pages.settings.chain.psiphon.selectServerRegion,
          showFlag: true,
          icon: Icons.place_rounded,
          presentChoice: (value) => value.present(t),
          onChanged: (val) async {
            if (isExtra) {
              await ref.read(ConfigOptions.extraSecurityPsiphonRegion.notifier).update(val);
            } else {
              await ref.read(ConfigOptions.unblockerPsiphonRegion.notifier).update(val);
            }
          },
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        ValuePreferenceWidget(
          value: ref.watch(
            isExtra
                ? ConfigOptions.extraSecurityPsiphonConduitPairingId
                : ConfigOptions.unblockerPsiphonConduitPairingId,
          ),
          preferences: ref.watch(
            (isExtra
                    ? ConfigOptions.extraSecurityPsiphonConduitPairingId
                    : ConfigOptions.unblockerPsiphonConduitPairingId)
                .notifier,
          ),
          title: t.pages.settings.chain.profile.conduitPairingId,
          icon: Icons.link_rounded,
          presentValue: (value) => value.isEmpty ? t.common.notSet : value,
        ),
      ],
      ChainMode.profile => const <Widget>[],
    };

    if (children.isEmpty) return const SizedBox.shrink();

    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}
