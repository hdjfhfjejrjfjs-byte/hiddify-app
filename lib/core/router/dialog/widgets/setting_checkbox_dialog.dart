import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/features/route_rules/notifier/rule_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:protobuf/protobuf.dart';

class SettingCheckboxDialog extends ConsumerWidget {
  const SettingCheckboxDialog({
    super.key,
    required this.title,
    required this.values,
    required this.selectedValues,
    this.defaultValue,
    this.t,
  });

  final String title;
  final List<ProtobufEnum> values;
  final List<ProtobufEnum> selectedValues;
  final List<ProtobufEnum>? defaultValue;
  final Map<String, String>? t;

  String textWithTranslation(ProtobufEnum e) {
    if (t == null) return '$e';
    return t!['$e'] ?? '$e';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final checkboxNotififier = dialogCheckboxNotifierProvider(selectedValues);
    final current = ref.watch(checkboxNotififier);

    return AlertDialog(
      title: Text(title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: AlertDialogConst.minWidth,
          maxWidth: AlertDialogConst.maxWidth,
          maxHeight: 300,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: values
                .map(
                  (e) => CheckboxListTile.adaptive(
                    contentPadding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
                    title: Text(textWithTranslation(e)),
                    value: current.contains(e),
                    onChanged: (_) => ref.read(checkboxNotififier.notifier).update(e),
                  ),
                )
                .toList(),
          ),
        ),
      ),
      actions: [
        if (defaultValue != null)
          TextButton(onPressed: () => context.pop(defaultValue), child: Text(t.common.reset)),
        TextButton(onPressed: () => context.pop(), child: Text(t.common.cancel)),
        FilledButton(onPressed: () => context.pop(current), child: Text(t.common.done)),
      ],
    );
  }
}
