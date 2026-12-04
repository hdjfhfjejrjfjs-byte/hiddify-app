import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingsOptionsMenuButton extends HookConsumerWidget {
  const SettingsOptionsMenuButton({super.key, required this.isMobile});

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
            message: t.dialogs.confirmation.settings.reset.msg,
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
