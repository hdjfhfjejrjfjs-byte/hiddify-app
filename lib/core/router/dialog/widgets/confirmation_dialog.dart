import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class ConfirmationDialog extends HookConsumerWidget {
  const ConfirmationDialog({
    super.key,
    required this.title,
    required this.message,
    this.icon,
    this.positiveBtnTxt,
    this.isDestructive = false,
  });

  final String title;
  final String message;
  final IconData? icon;
  final String? positiveBtnTxt;
  final bool isDestructive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      icon: icon != null ? Icon(icon, color: isDestructive ? colors.error : null) : null,
      title: Text(title),
      content: ConstrainedBox(
        constraints: AlertDialogConst.boxConstraints,
        child: SingleChildScrollView(child: Text(message)),
      ),
      actions: [
        TextButton(onPressed: () => context.pop(false), child: Text(t.common.cancel)),
        FilledButton(
          style: isDestructive
              ? FilledButton.styleFrom(backgroundColor: colors.error, foregroundColor: colors.onError)
              : null,
          onPressed: () => context.pop(true),
          child: Text(positiveBtnTxt ?? t.common.ok),
        ),
      ],
    );
  }
}
