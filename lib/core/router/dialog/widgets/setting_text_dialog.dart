import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingTextDialog extends HookConsumerWidget {
  const SettingTextDialog({
    super.key,
    required this.label,
    this.value = '',
    this.defaultValue,
    this.validator,
    this.emptyErrorText,
  });

  final String label;
  final String value;
  final String? defaultValue;
  final FormFieldValidator<String>? validator;
  final String? emptyErrorText;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final formKey = useMemoized(() => GlobalKey<FormState>());
    final tController = useTextEditingController(text: value);
    return AlertDialog(
      title: Text(label),
      content: ConstrainedBox(
        constraints: AlertDialogConst.boxConstraints,
        child: SingleChildScrollView(
          child: Form(
            key: formKey,
            child: TextFormField(
              decoration: InputDecoration(hintText: label),
              controller: tController,
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return emptyErrorText ?? t.pages.settings.routing.routeRule.rule.canNotBeEmpty;
                }
                if (validator == null) return null;
                return validator!.call(value);
              },
              autofocus: true,
            ),
          ),
        ),
      ),
      actions: [
        if (defaultValue != null)
          TextButton(onPressed: () => context.pop(defaultValue), child: Text(t.common.reset)),
        TextButton(onPressed: () => context.pop(), child: Text(t.common.cancel)),
        FilledButton(
          onPressed: () {
            if (formKey.currentState!.validate()) {
              context.pop(tController.text.trim());
            }
          },
          child: Text(t.common.ok),
        ),
      ],
    );
  }
}
