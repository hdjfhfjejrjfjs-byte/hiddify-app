import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/chain/model/chain_enum.dart';
import 'package:hiddify/features/chain/overview/chain_mode_button.dart';
import 'package:hiddify/features/chain/overview/chain_mode_icon.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class ChainTimelineHeader extends HookConsumerWidget {
  const ChainTimelineHeader(this.level, {super.key});

  final ChainTimelineLevel level;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final chain = ref.watch(ConfigOptions.chainStatus);
    final showFinalIp =
        (level.isMainProfile() && !chain.isExtraSecurity()) || (level.isExtraSecurity() && chain.isExtraSecurity());

    return Container(
      margin: const EdgeInsetsDirectional.only(end: 16),
      constraints: const BoxConstraints(minHeight: 36),
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: const BorderRadiusDirectional.only(
          topEnd: Radius.circular(100),
          bottomEnd: Radius.circular(100),
        ),
      ),
      child: Row(
        children: [
          const Gap(4),
          SizedBox.square(
            dimension: 22,
            // the chain icons as on the home card, moving only while their chain is on
            child: switch (level) {
              ChainTimelineLevel.extraSecurity => ChainTypeIcon(
                type: ChainType.extraSecurity,
                mode: ref.watch(ConfigOptions.extraSecurityMode),
                animate: chain.isExtraSecurity(),
              ),
              ChainTimelineLevel.unblocker => ChainTypeIcon(
                type: ChainType.unblocker,
                mode: ref.watch(ConfigOptions.unblockerMode),
                animate: chain.isUnblocker(),
              ),
              _ => Icon(level.icon(), size: 20, color: theme.colorScheme.onSurfaceVariant),
            },
          ),
          const Gap(10),
          Expanded(
            child: Text(
              level.present(t).title,
              style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurface),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (showFinalIp) ...[
            const Gap(8),
            AnimatedOpacity(
              duration: ChainConst.finalIpDuration,
              opacity: 1,
              child: Text(
                t.pages.settings.chain.finalIp,
                style: theme.textTheme.labelMedium?.copyWith(color: AppSemanticColors.of(context).success),
                maxLines: 1,
              ),
            ),
          ],
          const Gap(8),
          if (level.isExtraSecurity()) const ChainModeButton.extraSecurity(),
          if (level.isUnblocker()) const ChainModeButton.unblocker(),
        ],
      ),
    );
  }
}
