import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingDivider extends ConsumerWidget {
  const SettingDivider({super.key, this.title});

  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    if (title == null) return const Divider(indent: 16, endIndent: 16, height: 1);
    return Row(
      children: [
        const Expanded(child: Divider(indent: 16, endIndent: 8, height: 1)),
        Icon(size: 16, Icons.warning_rounded, color: AppSemanticColors.of(context).warning),
        const Gap(4),
        Text(title!, style: theme.textTheme.titleSmall!.copyWith(color: theme.colorScheme.onSurface)),
        const Expanded(child: Divider(indent: 8, endIndent: 16, height: 1)),
      ],
    );
  }
}
