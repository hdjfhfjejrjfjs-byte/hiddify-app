import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/uri_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class ChainLicenseDialog extends HookConsumerWidget {
  const ChainLicenseDialog({required this.mode, super.key});

  final ChainMode mode;

  KeyEventResult _handleKeyEvent(KeyEvent event, String key) {
    if (KeyboardConst.activate.contains(event.logicalKey) && event is KeyDownEvent) {
      final url = mode.isWarp() ? WarpConst.url[key] : PsiphonConst.url[key];
      if (url != null) {
        UriUtils.tryLaunch(Uri.parse(url));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final colors = Theme.of(context).colorScheme;

    final termsKey = mode.isWarp() ? WarpConst.warpTermsOfServiceKey : PsiphonConst.psiphonTermsOfServiceKey;
    final privacyKey = mode.isWarp() ? WarpConst.warpPrivacyPolicyKey : PsiphonConst.psiphonPrivacyPolicyKey;

    final termsFocused = useState(false);
    final privacyFocused = useState(false);
    final termsNode = useFocusNode();
    final privacyNode = useFocusNode();

    final termsRecognizer = useMemoized(TapGestureRecognizer.new);
    final privacyRecognizer = useMemoized(TapGestureRecognizer.new);

    useEffect(() {
      void onTermsFocus() => termsFocused.value = termsNode.hasPrimaryFocus;
      void onPrivacyFocus() => privacyFocused.value = privacyNode.hasPrimaryFocus;
      termsNode.addListener(onTermsFocus);
      privacyNode.addListener(onPrivacyFocus);
      return () {
        termsNode.removeListener(onTermsFocus);
        privacyNode.removeListener(onPrivacyFocus);
        termsRecognizer.dispose();
        privacyRecognizer.dispose();
      };
    }, [termsNode, privacyNode, termsRecognizer, privacyRecognizer]);

    final termsUrl = mode.isWarp() ? WarpConst.url[termsKey]! : PsiphonConst.url[termsKey]!;
    final privacyUrl = mode.isWarp() ? WarpConst.url[privacyKey]! : PsiphonConst.url[privacyKey]!;
    termsRecognizer.onTap = () => UriUtils.tryLaunch(Uri.parse(termsUrl));
    privacyRecognizer.onTap = () => UriUtils.tryLaunch(Uri.parse(privacyUrl));

    TextStyle linkStyle(bool focused) => TextStyle(
      color: focused ? colors.tertiary : colors.primary,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: focused ? colors.tertiary : colors.primary,
    );

    final title = mode.isWarp() ? t.dialogs.warpLicense.title : t.dialogs.psiphonLicense.title;
    final description = mode.isWarp()
        ? t.dialogs.warpLicense.description(
            tos: (text) => TextSpan(text: text, style: linkStyle(termsFocused.value), recognizer: termsRecognizer),
            privacy: (text) =>
                TextSpan(text: text, style: linkStyle(privacyFocused.value), recognizer: privacyRecognizer),
          )
        : t.dialogs.psiphonLicense.description(
            tos: (text) => TextSpan(text: text, style: linkStyle(termsFocused.value), recognizer: termsRecognizer),
            privacy: (text) =>
                TextSpan(text: text, style: linkStyle(privacyFocused.value), recognizer: privacyRecognizer),
          );

    return AlertDialog(
      title: Text(title),
      content: ConstrainedBox(
        constraints: AlertDialogConst.boxConstraints,
        child: SingleChildScrollView(
          child: Column(
            children: [
              Focus(
                focusNode: termsNode,
                onKeyEvent: (node, event) => _handleKeyEvent(event, termsKey),
                child: const Gap(0.1),
              ),
              Focus(
                focusNode: privacyNode,
                onKeyEvent: (node, event) => _handleKeyEvent(event, privacyKey),
                child: const Gap(0.1),
              ),
              Text.rich(description),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => context.pop(false), child: Text(t.common.decline)),
        FilledButton(onPressed: () => context.pop(true), child: Text(t.common.agree)),
      ],
    );
  }
}
