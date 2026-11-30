import 'package:flutter/material.dart';
import 'package:hiddify/core/router/dialog/widgets/setting_picker_dialog.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Delegates to [SettingPickerDialog] so every single-choice dialog shares
/// identical layout, width, keyboard navigation, and button styles.
class SettingRadioDialog<T> extends ConsumerWidget {
  const SettingRadioDialog({
    super.key,
    required this.title,
    required this.values,
    required this.value,
    this.defaultValue,
    this.t,
  });

  final String title;
  final List<T> values;
  final T value;
  final T? defaultValue;
  final Map<String, String>? t;

  String textWithTranslation(T e) {
    if (t == null) return '$e';
    return t!['$e'] ?? '$e';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingPickerDialog<T>(
      title: title,
      selected: value,
      options: values,
      getTitle: textWithTranslation,
      resetValue: defaultValue,
    );
  }
}
