import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingRadio<T> extends ConsumerWidget {
  const SettingRadio({
    super.key,
    required this.title,
    required this.values,
    required this.value,
    required this.setValue,
    this.defaultValue,
    this.t,
    this.readOnly = false,
    this.valueBuilder,
  });

  final String title;
  final List<T> values;
  final T value;
  final Function(T value) setValue;
  final T? defaultValue;
  final Map<String, String>? t;
  final bool readOnly;
  final Widget Function(BuildContext context, T value, String label)? valueBuilder;

  String textWithTranslation(T e) {
    if (t == null) return '$e';
    return t!['$e'] ?? '$e';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = textWithTranslation(value);
    final isDefault = defaultValue != null && value == defaultValue;

    final valueWidget = valueBuilder != null
        ? valueBuilder!(context, value, label)
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: isDefault ? scheme.onSurfaceVariant.withValues(alpha: 0.7) : scheme.onSurface,
                fontWeight: isDefault ? FontWeight.w500 : FontWeight.w600,
              ),
            ),
          );

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: isDefault && readOnly && valueBuilder == null ? scheme.onSurfaceVariant : scheme.onSurface,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          valueWidget,
          if (!readOnly) ...[
            const Gap(4),
            Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
          ],
        ],
      ),
      onTap: () async {
        final result = await ref
            .read(dialogNotifierProvider.notifier)
            .showSettingRadio<T>(title: title, values: values, value: value, defaultValue: defaultValue, t: t);
        if (result is T) setValue(result);
      },
    );
  }
}
