import 'package:flutter/material.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingText extends ConsumerWidget {
  const SettingText({
    super.key,
    required this.title,
    required this.value,
    required this.setValue,
    this.displayValue,
    this.defaultValue,
    this.validator,
    this.readOnly = false,
  });

  final String title;
  final String value;
  final String? displayValue;
  final Function(String value) setValue;
  final String? defaultValue;
  final FormFieldValidator<String>? validator;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shown = displayValue ?? value;
    final isEmpty = shown.isEmpty;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      title: Text(title),
      subtitle: Text(
        isEmpty ? t.common.empty : shown,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: isEmpty ? scheme.onSurfaceVariant.withValues(alpha: 0.65) : scheme.onSurfaceVariant,
        ),
      ),
      trailing: readOnly
          ? null
          : Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
      onTap: () async {
        final result = await ref
            .read(dialogNotifierProvider.notifier)
            .showSettingText(label: title, value: value, defaultValue: defaultValue, validator: validator);
        if (result is String) setValue(result);
      },
    );
  }
}
