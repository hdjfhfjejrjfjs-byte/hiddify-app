import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingInputDialog<T> extends HookConsumerWidget with PresLogger {
  const SettingInputDialog({
    super.key,
    required this.title,
    required this.initialValue,
    this.mapTo,
    this.validator,
    this.valueFormatter,
    this.possibleValues,
    this.onReset,
    this.optionalAction,
    this.icon,
    this.digitsOnly = false,
  });

  final String title;
  final T initialValue;
  final T? Function(String value)? mapTo;
  final bool Function(String value)? validator;
  final String Function(T value)? valueFormatter;
  final List<T>? possibleValues;
  final VoidCallback? onReset;
  final (String text, VoidCallback)? optionalAction;
  final IconData? icon;
  final bool digitsOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;

    final textController = useTextEditingController(
      text: valueFormatter?.call(initialValue) ?? initialValue.toString(),
    );
    final inputFocusNode = useFocusNode();
    final errorMessage = useState<String?>(null);
    final okBtnFocusNode = useFocusNode();
    KeyEventResult handleKeyEvent(FocusNode node, KeyEvent event) {
      final key = event.logicalKey;
      if ((KeyboardConst.select.contains(key) || key == LogicalKeyboardKey.tab) && event is KeyDownEvent) {
        okBtnFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final inputFormatters = [
      FilteringTextInputFormatter.singleLineFormatter,
      if (digitsOnly) FilteringTextInputFormatter.digitsOnly,
    ];

    void submit() {
      final raw = textController.value.text;
      if (validator?.call(raw) == false) {
        errorMessage.value = raw.trim().isEmpty
            ? t.pages.settings.routing.routeRule.rule.canNotBeEmpty
            : t.errors.singbox.invalidConfigOptions;
        return;
      }
      errorMessage.value = null;
      if (mapTo != null) {
        context.pop(mapTo!.call(raw));
      } else {
        context.pop(T == String ? raw : null);
      }
    }

    final availableDialogWidth = math.min(
      AlertDialogConst.maxWidth,
      math.max(AlertDialogConst.minWidth, MediaQuery.sizeOf(context).width - 128),
    );

    return AlertDialog(
      title: Text(title),
      icon: icon != null ? Icon(icon) : null,
      content: ConstrainedBox(
        constraints: AlertDialogConst.boxConstraints,
        child: SizedBox(
          width: availableDialogWidth,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (possibleValues != null)
                  RawAutocomplete<String>(
                    textEditingController: textController,
                    focusNode: inputFocusNode,
                    optionsBuilder: (textEditingValue) {
                      final pattern = textEditingValue.text;
                      final items = possibleValues!.map((p) => p.toString());
                      var res = items
                          .where((suggestion) => suggestion.toLowerCase().contains(pattern.toLowerCase()))
                          .toList();
                      if (res.length <= 1) res = [pattern, ...items.where((s) => s != pattern)];
                      return res;
                    },
                    onSelected: (suggestion) {
                      textController.text = suggestion;
                      if (errorMessage.value != null) errorMessage.value = null;
                    },
                    fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                      focusNode.onKeyEvent = handleKeyEvent;
                      return TextField(
                        controller: controller,
                        focusNode: focusNode,
                        textDirection: TextDirection.ltr,
                        inputFormatters: inputFormatters,
                        keyboardType: digitsOnly ? TextInputType.number : null,
                        autofocus: true,
                        onChanged: (_) {
                          if (errorMessage.value != null) errorMessage.value = null;
                        },
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: title,
                          errorText: errorMessage.value,
                        ),
                      );
                    },
                    optionsViewBuilder: (context, onSelected, options) {
                      return Align(
                        alignment: AlignmentDirectional.topStart,
                        child: Material(
                          elevation: 4,
                          borderRadius: BorderRadius.circular(8),
                          clipBehavior: Clip.antiAlias,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: availableDialogWidth,
                              maxHeight: 220,
                            ),
                            child: ListView.builder(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              itemCount: options.length,
                              itemBuilder: (context, index) {
                                final suggestion = options.elementAt(index);
                                return ListTile(
                                  contentPadding: const EdgeInsets.symmetric(vertical: 3, horizontal: 10),
                                  minTileHeight: 0,
                                  title: Text(
                                    suggestion,
                                    textDirection: TextDirection.ltr,
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                  onTap: () => onSelected(suggestion),
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  )
              else
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CustomTextFormField(
                      controller: textController,
                      inputFormatters: inputFormatters,
                      autoCorrect: true,
                      hint: title,
                      onChanged: (_) {
                        if (errorMessage.value != null) errorMessage.value = null;
                      },
                    ),
                    if (errorMessage.value != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        errorMessage.value!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        if (optionalAction != null)
          TextButton(
            onPressed: () {
              optionalAction!.$2();
              context.pop(T == String ? textController.value.text : null);
            },
            child: Text(optionalAction!.$1),
          ),
        if (onReset != null)
          TextButton(
            onPressed: () {
              onReset!();
              context.pop();
            },
            child: Text(t.common.reset),
          ),
        TextButton(
          onPressed: () => context.pop(),
          child: Text(t.common.cancel),
        ),
        FilledButton(
          focusNode: okBtnFocusNode,
          onPressed: submit,
          child: Text(t.common.ok),
        ),
      ],
    );
  }
}
