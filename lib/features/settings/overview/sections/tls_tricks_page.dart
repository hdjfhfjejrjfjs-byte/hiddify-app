import 'package:flutter/material.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/optional_range.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/preference_tile.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class TlsTricksPage extends HookConsumerWidget {
  const TlsTricksPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final canChangeFragment = ref.watch(ConfigOptions.enableTlsFragment);
    final list = ListView(
      padding: EdgeInsets.only(top: embedded ? 8 : 0, bottom: 16),
      children: [
        SwitchListTile.adaptive(
          key: const ValueKey('tls_tricks_enable_fragment_switch'),
          title: Text(t.pages.settings.tlsTricks.enable),
          value: canChangeFragment,
          secondary: const Icon(Icons.content_cut_rounded),
          onChanged: ref.read(ConfigOptions.enableTlsFragment.notifier).update,
        ),
        ValuePreferenceWidget(
          value: ref.watch(ConfigOptions.tlsFragmentSize),
          preferences: ref.watch(ConfigOptions.tlsFragmentSize.notifier),
          title: t.pages.settings.tlsTricks.size,
          icon: Icons.straighten_rounded,
          inputToValue: OptionalRange.tryParse,
          presentValue: (value) => value.present(t),
          formatInputValue: (value) => value.format(),
          enabled: canChangeFragment,
        ),
        ValuePreferenceWidget(
          value: ref.watch(ConfigOptions.tlsFragmentSleep),
          preferences: ref.watch(ConfigOptions.tlsFragmentSleep.notifier),
          title: t.pages.settings.tlsTricks.sleep,
          icon: Icons.snooze_rounded,
          inputToValue: OptionalRange.tryParse,
          presentValue: (value) => value.present(t),
          formatInputValue: (value) => value.format(),
          enabled: canChangeFragment,
        ),
        SwitchListTile.adaptive(
          key: const ValueKey('tls_tricks_mixed_sni_switch'),
          title: Text(t.pages.settings.tlsTricks.mixedSniCase.enable),
          value: ref.watch(ConfigOptions.enableTlsMixedSniCase),
          secondary: const Icon(Icons.text_fields_rounded),
          onChanged: ref.read(ConfigOptions.enableTlsMixedSniCase.notifier).update,
        ),
      ],
    );
    if (embedded) return list;
    return Scaffold(
      appBar: AppBar(title: Text(t.pages.settings.tlsTricks.title)),
      body: list,
    );
  }
}
