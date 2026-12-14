import 'package:flutter/material.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/preference_tile.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class DnsOptionsPage extends HookConsumerWidget {
  const DnsOptionsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final list = ListView(
      padding: EdgeInsets.only(top: embedded ? 8 : 0, bottom: 16),
      children: [
          ValuePreferenceWidget(
            value: ref.watch(ConfigOptions.remoteDnsAddress),
            icon: Icons.vpn_lock_rounded,
            preferences: ref.watch(ConfigOptions.remoteDnsAddress.notifier),
            title: t.pages.settings.dns.remoteDns,
          ),
          ChoicePreferenceWidget(
            selected: ref.watch(ConfigOptions.remoteDnsDomainStrategy),
            preferences: ref.watch(ConfigOptions.remoteDnsDomainStrategy.notifier),
            choices: DomainStrategy.values,
            title: t.pages.settings.dns.remoteDnsDomainStrategy,
            icon: Icons.sync_alt_rounded,
            presentChoice: (value) => value.present(t),
          ),
          SwitchListTile.adaptive(
            title: Text(t.pages.settings.dns.enableFakeDns),
            secondary: const Icon(Icons.private_connectivity_rounded),
            value: ref.watch(ConfigOptions.enableFakeDns),
            onChanged: ref.read(ConfigOptions.enableFakeDns.notifier).update,
          ),
          ValuePreferenceWidget(
            title: t.pages.settings.dns.directDns,
            icon: Icons.public_rounded,
            value: ref.watch(ConfigOptions.directDnsAddress),
            preferences: ref.watch(ConfigOptions.directDnsAddress.notifier),
          ),
          ChoicePreferenceWidget(
            selected: ref.watch(ConfigOptions.directDnsDomainStrategy),
            preferences: ref.watch(ConfigOptions.directDnsDomainStrategy.notifier),
            choices: DomainStrategy.values,
            title: t.pages.settings.dns.directDnsDomainStrategy,
            icon: Icons.sync_alt_rounded,
            presentChoice: (value) => value.present(t),
          ),
          if (!PlatformUtils.isIOS)
            SwitchListTile.adaptive(
              key: const ValueKey('dns_independent_cache_switch'),
              title: Text(t.pages.settings.dns.independentDnsCache),
              secondary: const Icon(Icons.cached_rounded),
              value: ref.watch(ConfigOptions.independentDnsCache),
              onChanged: ref.read(ConfigOptions.independentDnsCache.notifier).update,
            ),
          SwitchListTile.adaptive(
            key: const ValueKey('dns_persist_cache_switch'),
            title: Text(t.pages.settings.dns.persistDnsCache),
            subtitle: Text(t.pages.settings.dns.persistDnsCacheHint),
            secondary: const Icon(Icons.storage_rounded),
            value: ref.watch(ConfigOptions.persistDnsCache),
            onChanged: ref.read(ConfigOptions.persistDnsCache.notifier).update,
          ),
      ],
    );
    if (embedded) return list;
    return Scaffold(
      appBar: AppBar(title: Text(t.pages.settings.dns.title)),
      body: list,
    );
  }
}
