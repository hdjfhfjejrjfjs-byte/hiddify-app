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
    useEffect(() {
      if (section != null) {
        selectedCat.value = initialCat;
      }
      return null;
    }, [section]);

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
        !isMobile &&
        (PlatformUtils.isIOS || PlatformUtils.isMacOS) &&
        ref.watch(hiddifyCoreServiceProvider).core.hasVpnProfile;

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
          _SettingsOptionsMenuButton(isMobile: isMobile),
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

class _SettingsOptionsMenuButton extends HookConsumerWidget {
  const _SettingsOptionsMenuButton({required this.isMobile});

  final bool isMobile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final menuCtrl = useMemoized(MenuController.new);

    Future<void> importClipboard() async {
      final shouldImport = await ref
          .read(dialogNotifierProvider.notifier)
          .showConfirmation(
            title: t.common.msg.import.confirm,
            message: t.dialogs.confirmation.settings.import.msg,
          );
      if (shouldImport) {
        await ref.read(configOptionNotifierProvider.notifier).importFromClipboard();
      }
    }

    Future<void> importFile() async {
      final shouldImport = await ref
          .read(dialogNotifierProvider.notifier)
          .showConfirmation(
            title: t.common.msg.import.confirm,
            message: t.dialogs.confirmation.settings.import.msg,
          );
      if (shouldImport) {
        await ref.read(configOptionNotifierProvider.notifier).importFromJsonFile();
      }
    }

    Future<void> resetAllOptions() async {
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
    }

    if (!isMobile) {
      return MenuAnchor(
        controller: menuCtrl,
        menuChildren: <Widget>[
          SubmenuButton(
            menuChildren: <Widget>[
              MenuItemButton(
                onPressed: importClipboard,
                child: Text(t.pages.settings.options.import.clipboard),
              ),
              MenuItemButton(
                onPressed: importFile,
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
                onPressed: () async =>
                    await ref.read(configOptionNotifierProvider.notifier).exportJsonClipboard(excludePrivate: false),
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
            onPressed: resetAllOptions,
            child: Text(t.pages.settings.options.reset, style: TextStyle(color: scheme.error)),
          ),
        ],
        builder: (context, controller, child) => IconButton(
          key: const ValueKey('settings_options_menu_button'),
          tooltip: MaterialLocalizations.of(context).showMenuTooltip,
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
          icon: const Icon(Icons.more_vert_rounded),
        ),
      );
    }

    // Mobile / iOS inline-expandable MenuAnchor: avoids horizontal double-menu overlap on 375-393px screens.
    return MenuAnchor(
      controller: menuCtrl,
      alignmentOffset: const Offset(-8, 4),
      menuChildren: <Widget>[
        StatefulBuilder(
          builder: (context, setMenuState) {
            // Stored via StatefulBuilder closure across rebuilds while menu stays open
            return _MobileSettingsInlineMenuContent(
              t: t,
              theme: theme,
              scheme: scheme,
              onClose: menuCtrl.close,
              onImportClipboard: importClipboard,
              onImportFile: importFile,
              onExportAnonClip: () => ref.read(configOptionNotifierProvider.notifier).exportJsonClipboard(),
              onExportAnonFile: () => ref.read(configOptionNotifierProvider.notifier).exportJsonFile(),
              onExportAllClip: () =>
                  ref.read(configOptionNotifierProvider.notifier).exportJsonClipboard(excludePrivate: false),
              onExportAllFile: () =>
                  ref.read(configOptionNotifierProvider.notifier).exportJsonFile(excludePrivate: false),
              onReset: resetAllOptions,
            );
          },
        ),
      ],
      builder: (context, controller, child) => IconButton(
        key: const ValueKey('settings_options_menu_button'),
        tooltip: MaterialLocalizations.of(context).showMenuTooltip,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        icon: const Icon(Icons.more_vert_rounded),
      ),
    );
  }
}

class _MobileSettingsInlineMenuContent extends StatefulWidget {
  const _MobileSettingsInlineMenuContent({
    required this.t,
    required this.theme,
    required this.scheme,
    required this.onClose,
    required this.onImportClipboard,
    required this.onImportFile,
    required this.onExportAnonClip,
    required this.onExportAnonFile,
    required this.onExportAllClip,
    required this.onExportAllFile,
    required this.onReset,
  });

  final Translations t;
  final ThemeData theme;
  final ColorScheme scheme;
  final VoidCallback onClose;
  final Future<void> Function() onImportClipboard;
  final Future<void> Function() onImportFile;
  final Future<void> Function() onExportAnonClip;
  final Future<void> Function() onExportAnonFile;
  final Future<void> Function() onExportAllClip;
  final Future<void> Function() onExportAllFile;
  final Future<void> Function() onReset;

  @override
  State<_MobileSettingsInlineMenuContent> createState() => _MobileSettingsInlineMenuContentState();
}

class _MobileSettingsInlineMenuContentState extends State<_MobileSettingsInlineMenuContent> {
  String? _expanded; // 'import' | 'export' | null

  Widget _buildExpandHeader({
    required Key itemKey,
    required String sectionId,
    required String label,
  }) {
    final open = _expanded == sectionId;
    return InkWell(
      key: itemKey,
      onTap: () => setState(() => _expanded = open ? null : sectionId),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: widget.theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500),
              ),
            ),
            AnimatedRotation(
              turns: open ? 0.25 : 0.0,
              duration: const Duration(milliseconds: 160),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: open ? widget.scheme.primary : widget.scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeafItem({
    required Key itemKey,
    required String label,
    required Future<void> Function() action,
    bool indented = false,
    bool destructive = false,
  }) {
    return InkWell(
      key: itemKey,
      onTap: () {
        widget.onClose();
        action();
      },
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(indented ? 26 : 16, 10, 16, 10),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            label,
            style: (indented ? widget.theme.textTheme.bodyMedium : widget.theme.textTheme.labelLarge)?.copyWith(
              color: destructive ? widget.scheme.error : widget.scheme.onSurface,
              fontWeight: destructive ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxW = (MediaQuery.sizeOf(context).width - 24).clamp(200.0, 276.0);
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: 212, maxWidth: maxW),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildExpandHeader(
            itemKey: const ValueKey('settings_menu_import_toggle'),
            sectionId: 'import',
            label: widget.t.common.import,
          ),
          if (_expanded == 'import')
            ColoredBox(
              color: widget.scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_import_clipboard'),
                    label: widget.t.pages.settings.options.import.clipboard,
                    indented: true,
                    action: widget.onImportClipboard,
                  ),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_import_file'),
                    label: widget.t.pages.settings.options.import.file,
                    indented: true,
                    action: widget.onImportFile,
                  ),
                  const Divider(height: 1),
                ],
              ),
            ),
          _buildExpandHeader(
            itemKey: const ValueKey('settings_menu_export_toggle'),
            sectionId: 'export',
            label: widget.t.common.export,
          ),
          if (_expanded == 'export')
            ColoredBox(
              color: widget.scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_export_anon_clip'),
                    label: widget.t.pages.settings.options.export.anonymousToClipboard,
                    indented: true,
                    action: widget.onExportAnonClip,
                  ),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_export_anon_file'),
                    label: widget.t.pages.settings.options.export.anonymousToFile,
                    indented: true,
                    action: widget.onExportAnonFile,
                  ),
                  const Divider(height: 1, indent: 26, endIndent: 16),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_export_all_clip'),
                    label: widget.t.pages.settings.options.export.allToClipboard,
                    indented: true,
                    action: widget.onExportAllClip,
                  ),
                  _buildLeafItem(
                    itemKey: const ValueKey('settings_menu_export_all_file'),
                    label: widget.t.pages.settings.options.export.allToFile,
                    indented: true,
                    action: widget.onExportAllFile,
                  ),
                  const Divider(height: 1),
                ],
              ),
            ),
          const Divider(height: 1),
          _buildLeafItem(
            itemKey: const ValueKey('settings_menu_reset_button'),
            label: widget.t.pages.settings.options.reset,
            destructive: true,
            action: widget.onReset,
          ),
        ],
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
