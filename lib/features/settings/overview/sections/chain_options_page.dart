import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/chain/model/chain_enum.dart';
import 'package:hiddify/features/chain/notifier/chain_profile_notifier.dart';
import 'package:hiddify/features/chain/overview/chain_mode_icon.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/overview/profiles_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/preference_tile.dart';
import 'package:hiddify/features/settings/widget/warp_hop_options.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _ChainCopy {
  const _ChainCopy({
    required this.topologyTitle,
    required this.appNode,
    required this.mainNodeTitle,
    required this.targetWeb,
    required this.finalExitBadge,
    required this.hop1Badge,
    required this.hop2Badge,
    required this.directTitle,
    required this.directSubtitle,
    required this.directExplain,
    required this.unblockerTitle,
    required this.unblockerSubtitle,
    required this.unblockerExplain,
    required this.extraTitle,
    required this.extraSubtitle,
    required this.extraExplain,
    required this.modeSectionTitle,
    required this.engineSectionTitle,
    required this.paramsSectionTitle,
    required this.warpDesc,
    required this.psiphonDesc,
    required this.profileDesc,
  });

  final String topologyTitle;
  final String appNode;
  final String mainNodeTitle;
  final String targetWeb;
  final String finalExitBadge;
  final String hop1Badge;
  final String hop2Badge;
  final String directTitle;
  final String directSubtitle;
  final String directExplain;
  final String unblockerTitle;
  final String unblockerSubtitle;
  final String unblockerExplain;
  final String extraTitle;
  final String extraSubtitle;
  final String extraExplain;
  final String modeSectionTitle;
  final String engineSectionTitle;
  final String paramsSectionTitle;
  final String warpDesc;
  final String psiphonDesc;
  final String profileDesc;

  factory _ChainCopy.of(Translations t, String langCode) {
    final c = t.pages.settings.chain;
    if (langCode.startsWith('zh')) {
      return const _ChainCopy(
        topologyTitle: '实时流量拓扑路径',
        appNode: '本机应用',
        mainNodeTitle: '主代理节点',
        targetWeb: '目标网站',
        finalExitBadge: '最终出口 IP',
        hop1Badge: '第 1 跳 · 前置穿墙',
        hop2Badge: '第 2 跳 · 安全落地',
        directTitle: '标准直连（关闭链式）',
        directSubtitle: '仅走当前主节点，延迟最低、速度最快',
        directExplain: '流量直接经由当前订阅节点访问目标网站，不经过额外中转跳板。',
        unblockerTitle: '前置破封锁（解锁器）',
        unblockerSubtitle: '主节点被封连不上时，借前置跳板突破封锁',
        unblockerExplain: '先连前置跳板绕过本地网络封锁，再在隧道内拨通你的主节点；目标网站看到的仍是「主节点」的出口 IP（适合自建或独享节点被墙时救活）。',
        extraTitle: '后置隐私落地（额外安全）',
        extraSubtitle: '防不可信节点窥探流量，并更换最终出口 IP',
        extraExplain: '先连主节点过墙，再套一层加密安全落地；主节点无法看到你访问的内容，目标网站看到的是「安全落地」的新出口 IP（适合公共/机场节点隐私保护）。',
        modeSectionTitle: '工作模式',
        engineSectionTitle: '选择链式跳板服务',
        paramsSectionTitle: '跳板参数配置',
        warpDesc: 'Cloudflare 高速 WireGuard / MASQUE 隧道',
        psiphonDesc: '强抗封锁混淆网络，支持指定多国区域',
        profileDesc: '串联另一份已导入的订阅作为前置或落地节点',
      );
    }
    return _ChainCopy(
      topologyTitle: c.title,
      appNode: c.levels.app.title,
      mainNodeTitle: c.levels.mainProfile.title,
      targetWeb: 'Internet',
      finalExitBadge: c.finalIp,
      hop1Badge: 'Hop 1 · Entry',
      hop2Badge: 'Hop 2 · Exit',
      directTitle: c.quick.off,
      directSubtitle: 'Single-hop via main proxy for lowest latency',
      directExplain: 'Traffic travels directly through your active proxy profile to destination websites.',
      unblockerTitle: c.quick.unblocker.title,
      unblockerSubtitle: c.quick.unblocker.subtitle,
      unblockerExplain: '${c.quick.unblocker.mayConnect}. ${c.quick.unblocker.personalOnly}.',
      extraTitle: c.quick.extraSecurity.title,
      extraSubtitle: c.quick.extraSecurity.subtitle,
      extraExplain: '${c.quick.extraSecurity.notTracked}. ${c.quick.extraSecurity.forPublic}.',
      modeSectionTitle: c.title,
      engineSectionTitle: c.subtitle,
      paramsSectionTitle: t.pages.settings.title,
      warpDesc: 'Cloudflare WireGuard / MASQUE tunnel',
      psiphonDesc: 'Censorship-resistant network with region selection',
      profileDesc: 'Chain another imported profile as proxy hop',
    );
  }
}

class ChainOptionsPage extends HookConsumerWidget {
  const ChainOptionsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final langCode = ref.watch(localePreferencesProvider).flutterLocale.languageCode;
    final copy = _ChainCopy.of(t, langCode);
    final reduceAnimations = ref.watch(Preferences.reduceAnimations);

    final profiles = ref.watch(profilesNotifierProvider).value ?? [];
    final chainStatus = ref.watch(ConfigOptions.chainStatus);
    final extraMode = ref.watch(ConfigOptions.extraSecurityMode);
    final unblockerMode = ref.watch(ConfigOptions.unblockerMode);
    final activeProfile = ref.watch(activeProfileProvider).value;
    final activeProfileName = activeProfile?.name ?? t.common.notSet;

    final isExtra = chainStatus.isExtraSecurity();
    final isUnblocker = chainStatus.isUnblocker();
    final activeChainType = isExtra ? ChainType.extraSecurity : ChainType.unblocker;
    final activeEngine = isExtra ? extraMode : unblockerMode;
    final (accentMain, _) = chainStatus == ChainStatus.off
        ? (Theme.of(context).colorScheme.primary, Theme.of(context).colorScheme.primary)
        : activeChainType.colors(activeEngine);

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
            // 1. Visual Live Packet-Flow Topology Card (100% scientifically accurate packet order!)
            _ChainTopologyHeroCard(
              copy: copy,
              chainStatus: chainStatus,
              activeEngine: activeEngine,
              activeEngineLabel: activeEngine.present(t),
              activeProfileName: activeProfileName,
              accentColor: accentMain,
            ),
            const Gap(20),

            // 2. Section: Working Mode (3 clean mutually-exclusive cards, zero duplicate dropdowns!)
            _SectionHeader(title: copy.modeSectionTitle),
            const Gap(10),
            _ChainModeSelectorGrid(
              copy: copy,
              selected: chainStatus,
              extraMode: extraMode,
              unblockerMode: unblockerMode,
              onSelect: (next) => ref.read(ConfigOptions.chainStatus.notifier).update(next),
            ),

            // 3. Progressive Disclosure: Hop Engine & Parameters ONLY when Chain is enabled!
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
                            copy: copy,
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
                            profiles: profiles,
                            activeProfileId: activeProfile?.id,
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

/// Visual left-to-right packet pipeline showing exact hop order, roles, and final exit IP owner.
class _ChainTopologyHeroCard extends StatelessWidget {
  const _ChainTopologyHeroCard({
    required this.copy,
    required this.chainStatus,
    required this.activeEngine,
    required this.activeEngineLabel,
    required this.activeProfileName,
    required this.accentColor,
  });

  final _ChainCopy copy;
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

    final isUnblocker = chainStatus.isUnblocker();
    final isExtra = chainStatus.isExtraSecurity();

    final explainText = switch (chainStatus) {
      ChainStatus.off => copy.directExplain,
      ChainStatus.unblocker => copy.unblockerExplain,
      ChainStatus.extraSecurity => copy.extraExplain,
    };

    // Build ordered pipeline nodes in TRUE network packet order!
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
                      Text(
                        finalExitLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          color: green,
                          fontWeight: FontWeight.w700,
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

class _ChainModeSelectorGrid extends StatelessWidget {
  const _ChainModeSelectorGrid({
    required this.copy,
    required this.selected,
    required this.extraMode,
    required this.unblockerMode,
    required this.onSelect,
  });

  final _ChainCopy copy;
  final ChainStatus selected;
  final ChainMode extraMode;
  final ChainMode unblockerMode;
  final ValueChanged<ChainStatus> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (unblockerColor, _) = ChainType.unblocker.colors(unblockerMode);
    final (extraColor, _) = ChainType.extraSecurity.colors(extraMode);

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
            ? Color.alphaBlend(accentColor.withValues(alpha: 0.12), scheme.surfaceContainerLow)
            : scheme.surfaceContainerLow,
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
                          const Spacer(),
                          Icon(
                            selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            size: 19,
                            color: selected ? accentColor : scheme.outline,
                          ),
                        ],
                      ),
                      const Gap(10),
                      if (badge != null) ...[
                        Text(
                          badge!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: selected ? accentColor : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Gap(2),
                      ],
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
    required this.copy,
    required this.t,
    required this.selectedEngine,
    required this.accentColor,
    required this.onSelect,
  });

  final _ChainCopy copy;
  final Translations t;
  final ChainMode selectedEngine;
  final Color accentColor;
  final ValueChanged<ChainMode> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    String engineDesc(ChainMode m) => switch (m) {
      ChainMode.warp => copy.warpDesc,
      ChainMode.psiphon => copy.psiphonDesc,
      ChainMode.profile => copy.profileDesc,
    };

    Widget buildEngineTile(ChainMode mode, {required bool compactVertical}) {
      final isSel = mode == selectedEngine;
      return Semantics(
        selected: isSel,
        button: true,
        child: Material(
          color: isSel
              ? Color.alphaBlend(accentColor.withValues(alpha: 0.12), scheme.surfaceContainerLow)
              : scheme.surfaceContainerLow,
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
    required this.profiles,
    required this.activeProfileId,
  });

  final bool isExtra;
  final ChainMode engine;
  final List<ProfileEntity> profiles;
  final String? activeProfileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final scheme = Theme.of(context).colorScheme;
    final chainType = isExtra ? ChainType.extraSecurity : ChainType.unblocker;
    final candidateProfiles = profiles.where((p) => p.id != activeProfileId).toList();
    final effectiveProfiles = candidateProfiles.isNotEmpty ? candidateProfiles : profiles;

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
      ChainMode.profile => <Widget>[
        ChoicePreferenceWidget(
          selected: ref.watch(chainProfileNotifierProvider(chainType)).value,
          preferences: ref.watch(
            (isExtra ? ConfigOptions.extraSecurityProfileId : ConfigOptions.unblockerProfileId).notifier,
          ),
          choices: effectiveProfiles,
          title: t.pages.settings.chain.profile.selectProfile,
          icon: Icons.view_list_rounded,
          presentChoice: (value) => (value as ProfileEntity?)?.name ?? '',
          autoUpdate: false,
          onChanged: (val) async {
            if (val is ProfileEntity) {
              if (isExtra) {
                await ref.read(ConfigOptions.extraSecurityProfileId.notifier).update(val.id);
              } else {
                await ref.read(ConfigOptions.unblockerProfileId.notifier).update(val.id);
              }
            }
          },
        ),
      ],
    };

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}
