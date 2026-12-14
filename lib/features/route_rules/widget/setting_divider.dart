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
    final scheme = theme.colorScheme;
    if (title == null) {
      return Divider(
        indent: 16,
        endIndent: 16,
        height: 1,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        children: [
          Expanded(child: Divider(endIndent: 10, height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4))),
          Icon(size: 14, Icons.warning_amber_rounded, color: AppSemanticColors.of(context).warning),
          const Gap(5),
          Text(
            title!,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
          Expanded(child: Divider(indent: 10, height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4))),
        ],
      ),
    );
  }
}
