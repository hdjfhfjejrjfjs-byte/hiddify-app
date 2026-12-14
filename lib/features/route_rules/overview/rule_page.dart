import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/widget/section_header.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/route_rules/model/route_rule_predicates.dart';
import 'package:hiddify/features/route_rules/notifier/rule_notifier.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/route_rules/widget/outbound_badge.dart';
import 'package:hiddify/features/route_rules/widget/setting_checkbox.dart';
import 'package:hiddify/features/route_rules/widget/setting_generic_list.dart';
import 'package:hiddify/features/route_rules/widget/setting_radio.dart';
import 'package:hiddify/features/route_rules/widget/setting_text.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:protobuf/protobuf.dart';
import 'package:recase/recase.dart';

class RulePage extends HookConsumerWidget {
  const RulePage({super.key, this.ruleListOrder});

  final int? ruleListOrder;

  String getTitle(Map<String, String> t, RuleEnum key) => t[key.name.snakeCase] ?? key.name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final ruleT = t.pages.settings.routing.routeRule.rule;

    final isRuleEdited = ref.watch(isRuleEditedProvider(ruleListOrder));
    final rule = ref.watch(ruleNotifierProvider(ruleListOrder));
    final builtin = BuiltinRule.of(rule);
    final readOnly = builtin != null;
    final killSwitch = ref.watch(FirewallPreferences.isEnabled);
    final region = killSwitch ? Region.other : ref.watch(ConfigOptions.region);
    final displayName = builtin?.present(t, region) ?? rule.name;
    final hasMixedIpAndDomain = !readOnly && ruleMixesIpAndDomainConditions(rule);

    final lockedAlert = useState(false);
    final shakes = useState(0);
    final showEmptyFields = useState(false);

    void lock() {
      lockedAlert.value = true;
      shakes.value++;
    }

    useEffect(() {
      if (!lockedAlert.value) return null;
      final hide = Timer(const Duration(milliseconds: 1800), () => lockedAlert.value = false);
      return hide.cancel;
    }, [lockedAlert.value, shakes.value]);

    void openGenericList(RuleEnum field) => context.pushNamed(
      'genericList',
      pathParameters: {
        'orderId': ruleListOrder?.toString() ?? 'new',
        'ruleEnum': field.name,
      },
    );

    final cardColor = scheme.surfaceContainer;

    final basicCard = _RuleSectionCard(
      children: [
        _Guarded(
          locked: readOnly,
          onLockedTap: lock,
          child: SettingText(
            title: RuleEnum.name.present(t),
            value: rule.name,
            displayValue: builtin != null ? displayName : null,
            readOnly: readOnly,
            setValue: (value) =>
                ref.read(ruleNotifierProvider(ruleListOrder).notifier).update<String>(RuleEnum.name, value),
          ),
        ),
        _Guarded(
          locked: readOnly,
          onLockedTap: lock,
          child: SettingRadio<Outbound>(
            title: RuleEnum.outbound.present(t),
            values: Outbound.values,
            value: rule.outbound,
            readOnly: readOnly,
            setValue: (value) =>
                ref.read(ruleNotifierProvider(ruleListOrder).notifier).update<Outbound>(RuleEnum.outbound, value),
            defaultValue: Outbound.direct,
            t: ruleT.outbound,
            valueBuilder: (context, outbound, label) => OutboundStatusBadge(outbound: outbound, label: label),
          ),
        ),
      ],
    );

    final sections = <_RuleSectionSpec>[
      _RuleSectionSpec(
        items: [
          _RuleFieldSpec(
            isActive: rule.ruleSets.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.ruleSet.present(t),
              values: rule.ruleSets,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              useEllipsis: true,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.ruleSet),
            ),
          ),
        ],
      ),
      _RuleSectionSpec(
        header: ruleT.sectionApps,
        badgeText: ruleT.onlyTunMode,
        badgeColor: semantic.warning,
        items: [
          _RuleFieldSpec(
            isActive: rule.packageNames.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.packageName.present(t),
              values: rule.packageNames,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly
                  ? null
                  : () => PlatformUtils.isAndroid
                        ? context.pushNamed(
                            'packageNames',
                            pathParameters: {'orderId': ruleListOrder?.toString() ?? 'new'},
                          )
                        : openGenericList(RuleEnum.packageName),
              isPackageName: true,
              showPlatformWarning: !PlatformUtils.isAndroid,
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.processNames.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.processName.present(t),
              values: rule.processNames,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              showPlatformWarning: !PlatformUtils.isDesktop,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.processName),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.processPaths.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.processPath.present(t),
              values: rule.processPaths,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              showPlatformWarning: !PlatformUtils.isDesktop,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.processPath),
            ),
          ),
        ],
      ),
      _RuleSectionSpec(
        header: ruleT.sectionNetwork,
        items: [
          _RuleFieldSpec(
            isActive: rule.network != Network.all,
            widget: _Guarded(
              locked: readOnly,
              onLockedTap: lock,
              child: SettingRadio<Network>(
                title: RuleEnum.network.present(t),
                values: Network.values,
                value: rule.network,
                readOnly: readOnly,
                setValue: (value) =>
                    ref.read(ruleNotifierProvider(ruleListOrder).notifier).update<Network>(RuleEnum.network, value),
                defaultValue: Network.all,
                t: ruleT.network,
              ),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.portRanges.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.portRange.present(t),
              values: rule.portRanges,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.portRange),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.sourcePortRanges.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.sourcePortRange.present(t),
              values: rule.sourcePortRanges,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.sourcePortRange),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.protocols.isNotEmpty,
            widget: _Guarded(
              locked: readOnly,
              onLockedTap: lock,
              child: SettingCheckbox(
                title: RuleEnum.protocol.present(t),
                values: Protocol.values,
                selectedValues: rule.protocols,
                readOnly: readOnly,
                setValue: (value) => ref
                    .read(ruleNotifierProvider(ruleListOrder).notifier)
                    .update<List<ProtobufEnum>>(RuleEnum.protocol, value),
                t: ruleT.protocol,
              ),
            ),
          ),
        ],
      ),
      _RuleSectionSpec(
        header: ruleT.sectionIp,
        items: [
          _RuleFieldSpec(
            isActive: rule.ipCidrs.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.ipCidr.present(t),
              values: rule.ipCidrs,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.ipCidr),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.sourceIpCidrs.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.sourceIpCidr.present(t),
              values: rule.sourceIpCidrs,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.sourceIpCidr),
            ),
          ),
        ],
      ),
      _RuleSectionSpec(
        header: ruleT.sectionDomain,
        items: [
          _RuleFieldSpec(
            isActive: rule.domains.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.domain.present(t),
              values: rule.domains,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.domain),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.domainSuffixes.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.domainSuffix.present(t),
              values: rule.domainSuffixes,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.domainSuffix),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.domainKeywords.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.domainKeyword.present(t),
              values: rule.domainKeywords,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.domainKeyword),
            ),
          ),
          _RuleFieldSpec(
            isActive: rule.domainRegexes.isNotEmpty,
            widget: SettingGenericList<String>(
              title: RuleEnum.domainRegex.present(t),
              values: rule.domainRegexes,
              expandable: true,
              onLockedTap: readOnly ? lock : null,
              chipSurfaceColor: cardColor,
              onTap: readOnly ? null : () => openGenericList(RuleEnum.domainRegex),
            ),
          ),
        ],
      ),
    ];

    final inactiveCount = sections.fold<int>(
      0,
      (sum, section) => sum + section.items.where((item) => !item.isActive).length,
    );

    List<Widget> buildSections({required bool onlyActive, required bool onlyInactive}) {
      final result = <Widget>[];
      for (final section in sections) {
        final widgets = [
          for (final item in section.items)
            if ((!onlyActive || item.isActive) && (!onlyInactive || !item.isActive)) item.widget,
        ];
        if (widgets.isEmpty) continue;
        if (section.header != null) {
          result.add(
            SectionHeader(
              section.header!,
              padding: const EdgeInsets.only(top: 18, bottom: 8),
              badgeText: section.badgeText,
              badgeColor: section.badgeColor,
            ),
          );
        } else {
          result.add(const Gap(14));
        }
        result.add(_RuleSectionCard(children: widgets));
      }
      return result;
    }

    return Scaffold(
      appBar: AppBar(
        title: readOnly
            ? Row(
                children: [
                  Flexible(
                    child: Text(
                      displayName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Gap(8),
                  _BuiltinTagBadge(label: t.pages.settings.routing.builtinRules.tag),
                ],
              )
            : Text(
                rule.name.isNotEmpty ? rule.name : ruleT.title,
                overflow: TextOverflow.ellipsis,
              ),
        actions: [
          if (readOnly)
            FilledButton.tonalIcon(
              key: const ValueKey('rule_duplicate_btn'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () async {
                final order = await ref.read(rulesNotifierProvider.notifier).duplicateRule(ruleListOrder!);
                if (!context.mounted) return;
                ref
                    .read(inAppNotificationControllerProvider)
                    .showSuccessToast(t.pages.settings.routing.routeRule.duplicated);
                context.pushReplacementNamed('rule', pathParameters: {'orderId': order.toString()});
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(t.pages.settings.routing.routeRule.duplicate),
            ),
          if (!readOnly)
            IconButton(
              tooltip: t.common.save,
              onPressed: isRuleEdited
                  ? () async {
                      await ref.read(ruleNotifierProvider(ruleListOrder).notifier).save();
                      if (context.mounted) context.pop();
                    }
                  : null,
              icon: const Icon(Icons.check_rounded),
            ),
          const Gap(12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (readOnly) ...[
            _ReadOnlyBanner(
              highlighted: lockedAlert.value,
              shake: shakes.value,
              text: ruleT.builtinReadOnly,
            ),
            const Gap(12),
          ],
          if (hasMixedIpAndDomain) ...[
            Material(
              key: const ValueKey('rule_mixed_ip_domain_warning'),
              color: scheme.errorContainer.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: scheme.onErrorContainer,
                    ),
                    const Gap(8),
                    Expanded(
                      child: Text(
                        ruleT.mixedIpDomainAndWarning,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Gap(12),
          ],
          basicCard,
          if (readOnly) ...[
            ...buildSections(onlyActive: true, onlyInactive: false),
            if (inactiveCount > 0) ...[
              const Gap(14),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('rule_toggle_empty_fields_btn'),
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSurfaceVariant,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 34),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => showEmptyFields.value = !showEmptyFields.value,
                  icon: Icon(
                    showEmptyFields.value ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18,
                  ),
                  label: Text(
                    showEmptyFields.value
                        ? ruleT.hideEmptyFields
                        : ruleT.showEmptyFields(count: inactiveCount),
                    style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: showEmptyFields.value
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: buildSections(onlyActive: false, onlyInactive: true),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ] else
            ...buildSections(onlyActive: false, onlyInactive: false),
        ],
      ),
    );
  }
}

class _RuleFieldSpec {
  const _RuleFieldSpec({required this.isActive, required this.widget});

  final bool isActive;
  final Widget widget;
}

class _RuleSectionSpec {
  const _RuleSectionSpec({
    this.header,
    this.badgeText,
    this.badgeColor,
    required this.items,
  });

  final String? header;
  final String? badgeText;
  final Color? badgeColor;
  final List<_RuleFieldSpec> items;
}

class _RuleSectionCard extends StatelessWidget {
  const _RuleSectionCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _BuiltinTagBadge extends StatelessWidget {
  const _BuiltinTagBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock_outline_rounded, size: 12, color: scheme.onSurfaceVariant),
          const Gap(4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Persistent calm read-only strip for built-in rules; shakes and highlights when a locked row is tapped.
class _ReadOnlyBanner extends HookWidget {
  const _ReadOnlyBanner({
    required this.highlighted,
    required this.shake,
    required this.text,
  });

  final bool highlighted;
  final int shake;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = useAnimationController(duration: const Duration(milliseconds: 360));
    useEffect(() {
      if (shake > 0 && highlighted) controller.forward(from: 0);
      return null;
    }, [shake, highlighted]);

    final shakeAnimation = useMemoized(
      () => controller.drive(
        TweenSequence<double>([
          TweenSequenceItem(tween: Tween(begin: 0, end: -6), weight: 1),
          TweenSequenceItem(tween: Tween(begin: -6, end: 6), weight: 2),
          TweenSequenceItem(tween: Tween(begin: 6, end: -3), weight: 2),
          TweenSequenceItem(tween: Tween(begin: -3, end: 0), weight: 1),
        ]).chain(CurveTween(curve: Curves.easeOut)),
      ),
      [controller],
    );
    final offset = useAnimation(shakeAnimation);

    final bgColor = highlighted ? scheme.errorContainer : scheme.surfaceContainer;
    final borderColor = highlighted
        ? scheme.error.withValues(alpha: 0.45)
        : scheme.outlineVariant.withValues(alpha: 0.5);
    final fgColor = highlighted ? scheme.onErrorContainer : scheme.onSurfaceVariant;

    return Transform.translate(
      offset: Offset(offset, 0),
      child: AnimatedContainer(
        key: const ValueKey('rule_readonly_banner'),
        duration: const Duration(milliseconds: 180),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Icon(
              highlighted ? Icons.lock_rounded : Icons.lock_outline_rounded,
              size: 16,
              color: fgColor,
            ),
            const Gap(8),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(color: fgColor),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Guarded extends StatelessWidget {
  const _Guarded({required this.locked, required this.onLockedTap, required this.child});

  final bool locked;
  final VoidCallback onLockedTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!locked) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onLockedTap,
      child: AbsorbPointer(child: child),
    );
  }
}
