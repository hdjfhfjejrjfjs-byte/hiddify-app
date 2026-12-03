import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hiddify/features/settings/notifier/reset_tunnel/reset_tunnel_notifier.dart';
import 'package:hiddify/features/settings/overview/sections/chain_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/dns_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/general_page.dart';
import 'package:hiddify/features/settings/overview/sections/inbound_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/routing_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/tls_tricks_page.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

enum ConfigOptionSection {
  warp,
  fragment;

  static final _warpKey = GlobalKey(debugLabel: "warp-section-key");
  static final _fragmentKey = GlobalKey(debugLabel: "fragment-section-key");

  GlobalKey get key => switch (this) {
    ConfigOptionSection.warp => _warpKey,
    ConfigOptionSection.fragment => _fragmentKey,
  };
}

enum _SettingsCat { general, chain, routing, dns, inbound, tls }

class _SettingsCatItem {
  const _SettingsCatItem({
    required this.cat,
    required this.title,
    required this.icon,
  });

  final _SettingsCat cat;
  final String title;
  final IconData icon;
}

class SettingsPage extends HookConsumerWidget {
  SettingsPage({super.key, String? section})
    : section = section != null ? ConfigOptionSection.values.byName(section) : null;

  final ConfigOptionSection? section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    final isMobile = Breakpoint(context).isMobile();

    final initialCat = switch (section) {
      ConfigOptionSection.warp => _SettingsCat.chain,
      ConfigOptionSection.fragment => _SettingsCat.tls,
      null => _SettingsCat.general,
    };
    final selectedCat = useState<_SettingsCat>(initialCat);

    final categories = <_SettingsCatItem>[
      _SettingsCatItem(cat: _SettingsCat.general, title: t.pages.settings.general.title, icon: Icons.layers_rounded),
      if (hasAnyProfile)
        _SettingsCatItem(cat: _SettingsCat.chain, title: t.pages.settings.chain.title, icon: Icons.webhook_rounded),
      _SettingsCatItem(cat: _SettingsCat.routing, title: t.pages.settings.routing.title, icon: Icons.route_rounded),
      _SettingsCatItem(cat: _SettingsCat.dns, title: t.pages.settings.dns.title, icon: Icons.dns_rounded),
      _SettingsCatItem(cat: _SettingsCat.inbound, title: t.pages.settings.inbound.title, icon: Icons.input_rounded),
      _SettingsCatItem(cat: _SettingsCat.tls, title: t.pages.settings.tlsTricks.title, icon: Icons.content_cut_rounded),
    ];

    final effectiveCat = categories.any((c) => c.cat == selectedCat.value)
        ? selectedCat.value
        : _SettingsCat.general;

    final showResetTunnel =
        (PlatformUtils.isIOS || PlatformUtils.isMacOS) && ref.watch(hiddifyCoreServiceProvider).core.hasVpnProfile;

    Widget buildCategoryDetail(_SettingsCat cat) => switch (cat) {
      _SettingsCat.general => const GeneralPage(key: ValueKey('cat_general'), embedded: true),
      _SettingsCat.chain => const ChainOptionsPage(key: ValueKey('cat_chain'), embedded: true),
      _SettingsCat.routing => const RoutingOptionsPage(key: ValueKey('cat_routing'), embedded: true),
      _SettingsCat.dns => const DnsOptionsPage(key: ValueKey('cat_dns'), embedded: true),
      _SettingsCat.inbound => const InboundOptionsPage(key: ValueKey('cat_inbound'), embedded: true),
      _SettingsCat.tls => const TlsTricksPage(key: ValueKey('cat_tls'), embedded: true),
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(t.pages.settings.title),
        actions: [
          MenuAnchor(
            menuChildren: <Widget>[
              SubmenuButton(
                menuChildren: <Widget>[
                  MenuItemButton(
                    onPressed: () async => await ref
                        .read(dialogNotifierProvider.notifier)
                        .showConfirmation(
                          title: t.common.msg.import.confirm,
                          message: t.dialogs.confirmation.settings.import.msg,
                        )
                        .then((shouldImport) async {
                          if (shouldImport) {
                            await ref.read(configOptionNotifierProvider.notifier).importFromClipboard();
                          }
                        }),
                    child: Text(t.pages.settings.options.import.clipboard),
                  ),
                  MenuItemButton(
                    onPressed: () async => await ref
                        .read(dialogNotifierProvider.notifier)
                        .showConfirmation(
                          title: t.common.msg.import.confirm,
                          message: t.dialogs.confirmation.settings.import.msg,
                        )
                        .then((shouldImport) async {
                          if (shouldImport) {
                            await ref.read(configOptionNotifierProvider.notifier).importFromJsonFile();
                          }
                        }),
                    child: Text(t.pages.settings.options.import.file),
                  ),
                ],
                child: Text(t.common.import),
              ),
              SubmenuButton(
                menuChildren: <Widget>[
                  MenuItemButton(
                    onPressed: () async => await ref.read(configOptionNotifierProvider.notifier).exportJsonClipboard(),
                    child: Text(t.pages.settings.options.export.anonymousToClipboard),
                  ),
                  MenuItemButton(
                    onPressed: () async => await ref.read(configOptionNotifierProvider.notifier).exportJsonFile(),
                    child: Text(t.pages.settings.options.export.anonymousToFile),
                  ),
                  const PopupMenuDivider(),
                  MenuItemButton(
                    onPressed: () async => await ref
                        .read(configOptionNotifierProvider.notifier)
                        .exportJsonClipboard(excludePrivate: false),
                    child: Text(t.pages.settings.options.export.allToClipboard),
                  ),
                  MenuItemButton(
                    onPressed: () async =>
                        await ref.read(configOptionNotifierProvider.notifier).exportJsonFile(excludePrivate: false),
                    child: Text(t.pages.settings.options.export.allToFile),
                  ),
                ],
                child: Text(t.common.export),
              ),
              const PopupMenuDivider(),
              MenuItemButton(
                child: Text(t.pages.settings.options.reset),
                onPressed: () async {
                  final confirmed = await ref
                      .read(dialogNotifierProvider.notifier)
                      .showConfirmation(
                        title: t.pages.settings.options.reset,
                        message: t.dialogs.confirmation.settings.import.msg,
                        icon: Icons.restart_alt_rounded,
                        positiveBtnTxt: t.common.reset,
                        isDestructive: true,
                      );
                  if (confirmed) {
                    await ref.read(configOptionNotifierProvider.notifier).resetOption();
                  }
                },
              ),
            ],
            builder: (context, controller, child) => IconButton(
              tooltip: MaterialLocalizations.of(context).showMenuTooltip,
              onPressed: () {
                if (controller.isOpen) {
                  controller.close();
                } else {
                  controller.open();
                }
              },
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ),
          const Gap(8),
        ],
      ),
      body: isMobile
          ? Column(
              children: [
                SizedBox(
                  height: 46,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    itemCount: categories.length,
                    separatorBuilder: (_, _) => const Gap(6),
                    itemBuilder: (context, index) {
                      final item = categories[index];
                      final active = item.cat == effectiveCat;
                      return ChoiceChip(
                        selected: active,
                        showCheckmark: false,
                        avatar: Icon(
                          item.icon,
                          size: 16,
                          color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                        ),
                        label: Text(item.title),
                        onSelected: (_) => selectedCat.value = item.cat,
                      );
                    },
                  ),
                ),
                Expanded(child: buildCategoryDetail(effectiveCat)),
                const Divider(height: 1),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        if (hasAnyProfile)
                          TextButton.icon(
                            onPressed: () => context.pushNamed('profiles'),
                            icon: const Icon(Icons.view_list_rounded, size: 18),
                            label: Text(t.pages.profiles.title),
                          ),
                        TextButton.icon(
                          onPressed: () => context.pushNamed('logs'),
                          icon: const Icon(Icons.description_rounded, size: 18),
                          label: Text(t.pages.logs.title),
                        ),
                        TextButton.icon(
                          onPressed: () => context.pushNamed('about'),
                          icon: const Icon(Icons.info_rounded, size: 18),
                          label: Text(t.pages.about.title),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            )
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1040),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 212,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ...categories.map((item) {
                              final active = item.cat == effectiveCat;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Material(
                                  color: active ? scheme.secondaryContainer : Colors.transparent,
                                  borderRadius: BorderRadius.circular(12),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => selectedCat.value = item.cat,
                                    child: SizedBox(
                                      height: 44,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 12),
                                        child: Row(
                                          children: [
                                            Icon(
                                              item.icon,
                                              size: 20,
                                              color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                                            ),
                                            const Gap(10),
                                            Expanded(
                                              child: Text(
                                                item.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.labelLarge?.copyWith(
                                                  color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                                                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                            if (showResetTunnel) ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: Divider(height: 1),
                              ),
                              Material(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  onTap: () async {
                                    await ref.read(resetTunnelNotifierProvider.notifier).run();
                                  },
                                  child: SizedBox(
                                    height: 44,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                      child: Row(
                                        children: [
                                          Icon(Icons.autorenew_rounded, size: 20, color: scheme.error),
                                          const Gap(10),
                                          Expanded(
                                            child: Text(
                                              t.pages.settings.resetTunnel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.labelLarge?.copyWith(color: scheme.error),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const Gap(16),
                      VerticalDivider(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.6)),
                      const Gap(16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 10),
                              child: Text(
                                categories.firstWhere((c) => c.cat == effectiveCat).title,
                                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            Expanded(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(16),
                                  child: buildCategoryDetail(effectiveCat),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class SettingsSection extends HookConsumerWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    required this.namedLocation,
  });

  final String title;
  final IconData icon;
  final Widget? subtitle;
  final String namedLocation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle,
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.push(namedLocation),
    );
  }
}
