import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class FreeProfileConsentDialog extends HookConsumerWidget {
  const FreeProfileConsentDialog({super.key, required this.title, required this.consent});
  final String title;
  final String consent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    return AlertDialog(
      title: Text(title),
      content: ConstrainedBox(
        constraints: AlertDialogConst.boxConstraints,
        child: SingleChildScrollView(
          child: MarkdownBody(
            // a space between a link's text and its address, "[text] (https://…)", breaks the link in
            // markdown; the consents come from a remote list, so the dialog doesn't rely on it
            data: consent.replaceAllMapped(RegExp(r'\]\s+\((https?://)'), (m) => '](${m[1]}'),
            onTapLink: (text, href, title) {
              if (href != null) UriUtils.tryLaunch(Uri.parse(href));
            },
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => context.pop(false), child: Text(t.common.cancel)),
        FilledButton(onPressed: () => context.pop(true), child: Text(t.common.kContinue)),
      ],
    );
  }
}
