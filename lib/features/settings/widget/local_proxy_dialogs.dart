import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/utils/proxy_secret.dart';
import 'package:hiddify/core/widget/shimmer_skeleton.dart';
import 'package:hiddify/features/common/qr_code_dialog.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// The local proxy for this device and for other devices on the network, one tab each. Shown when
/// the user picks proxy mode ([onPick]), from the Manual tab on the home page, and from LAN sharing
/// ([otherDevices]). In VPN mode this device's apps already go through the VPN, so only other
/// devices are shown, without the tabs.
class ProxyDialog extends HookConsumerWidget {
  const ProxyDialog({super.key, this.onPick = false, this.otherDevices = false});

  final bool onPick;
  final bool otherDevices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final other = useState(otherDevices);
    final mode = ref.watch(ConfigOptions.serviceMode);
    if (mode == ServiceMode.tun || mode == ServiceMode.router) return const LanSharingQrDialog();
    final header = Consumer(
      builder: (context, ref, _) {
        final t = ref.watch(translationsProvider).requireValue;
        return SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: false, label: Text(t.dialogs.localProxy.thisDevice)),
              ButtonSegment(value: true, label: Text(t.dialogs.localProxy.otherDevices)),
            ],
            selected: {other.value},
            onSelectionChanged: (value) => other.value = value.first,
          ),
        );
      },
    );
    return other.value ? LanSharingQrDialog(header: header) : LocalProxyDialog(onPick: onPick, header: header);
  }
}

/// What another device on the local network needs to use the shared proxy: a code to scan, and the
/// values to enter by hand. It opens at once and looks up this device's local IP while open. The
/// network's port always asks for the password.
class LanSharingQrDialog extends HookConsumerWidget {
  const LanSharingQrDialog({super.key, this.header});

  final Widget? header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    // One lookup per opening. The time limit keeps a core that never answers from leaving the
    // dialog loading forever.
    final lookup = useFuture(
      useMemoized(() => _findLanIp(ref).timeout(const Duration(seconds: 10), onTimeout: () => null)),
    );
    // Null while the lookup runs. A lookup that ends without an address gets 127.0.0.1, the same
    // answer the core gives when this device has no local network.
    final ip = lookup.connectionState == ConnectionState.done ? (lookup.data ?? InternetAddress.loopbackIPv4) : null;
    // the network has a port of its own, apart from this device's
    final port = ref.watch(ConfigOptions.lanSharingPort);
    final secret = ref.watch(ConfigOptions.lanSharingPassword);
    final shared = ref.watch(ConfigOptions.allowConnectionFromLan);
    Future<void> turnOn() => ref.read(ConfigOptions.allowConnectionFromLan.notifier).update(true);
    // The device that scans would reach itself at 127.0.0.1, so that gets no code and no link.
    final host = ip == null || ip.isLoopback ? null : ip.address;
    const name = QrCodeDialogConst.lanProfileName;
    final link = host == null ? null : 'socks://${_userInfo(secret)}$host:$port#$name';

    final content = Column(
      children: [
        if (link != null) QrCodeCard('#profile-title: $name\n$link') else QrPlaceholder(loading: ip == null),
        const Gap(10),
        Text(
          t.dialogs.qrCode.lanLine,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
        const Gap(14),
        _ProxyFields(
          hostLabel: t.dialogs.qrCode.ip,
          host: ip?.address,
          port: port,
          otherPort: ref.watch(ConfigOptions.mixedPort),
          onPortSaved: ref.read(ConfigOptions.lanSharingPort.notifier).update,
          // one the user removed in the settings leaves the port open to the whole network
          password: secret.isEmpty ? null : secret,
          onSetPassword: () => ref.read(ConfigOptions.lanSharingPassword.notifier).update(generateProxySecret()),
        ),
      ],
    );

    return _ProxyDialogFrame(
      header: header,
      links: host == null ? null : (telegram: _telegramLink(host, port, secret), full: link!),
      // while it is off there is no link to copy
      copyLink: shared,
      children: [
        if (shared)
          content
        else
          // what turning it on gives, faint and out of reach, under the button that does it
          Stack(
            alignment: Alignment.center,
            children: [
              Opacity(opacity: .25, child: IgnorePointer(child: content)),
              FilledButton.icon(
                onPressed: turnOn,
                icon: const Icon(Icons.power_settings_new_rounded, size: 18),
                label: Text(t.dialogs.localProxy.turnOnSharing),
              ),
            ],
          ),
      ],
    );
  }
}

/// What other apps on this device need to use the local proxy: proxy mode routes nothing by itself,
/// each app is set to use it in its own settings. [onPick] offers not to show it again on picking
/// proxy mode.
class LocalProxyDialog extends ConsumerWidget {
  const LocalProxyDialog({super.key, this.onPick = false, this.header});

  final bool onPick;
  final Widget? header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final port = ref.watch(ConfigOptions.mixedPort);
    final auth = ref.watch(ConfigOptions.localProxyAuth);
    // the one secret of the user "hiddify", shared with the local network's port
    final secret = ref.watch(ConfigOptions.lanSharingPassword);
    // the local port asks for the secret only while the user has it ask
    final asked = auth ? secret : '';
    const host = '127.0.0.1';
    final link = 'socks://${_userInfo(asked)}$host:$port#${QrCodeDialogConst.localhostProfileName}';

    // A password that is asked must exist: one the user removed in the settings gets a new one.
    Future<void> setPassword() async {
      if (secret.isEmpty) await ref.read(ConfigOptions.lanSharingPassword.notifier).update(generateProxySecret());
      await ref.read(ConfigOptions.localProxyAuth.notifier).update(true);
    }

    return _ProxyDialogFrame(
      header: header,
      links: (telegram: _telegramLink(host, port, asked), full: link),
      footer: onPick ? const _DontShowAgain() : null,
      children: [
        _Steps(t.dialogs.localProxy.steps),
        const Gap(16),
        _ProxyFields(
          hostLabel: t.dialogs.localProxy.server,
          host: host,
          port: port,
          otherPort: ref.watch(ConfigOptions.lanSharingPort),
          onPortSaved: ref.read(ConfigOptions.mixedPort.notifier).update,
          password: asked.isEmpty ? null : asked,
          onSetPassword: setPassword,
          // the local port need not ask: the secret stays for the local network's port
          onRemovePassword: () => ref.read(ConfigOptions.localProxyAuth.notifier).update(false),
        ),
      ],
    );
  }
}

/// The two links of a proxy dialog's Copy link menu.
typedef _Links = ({String telegram, String full});

/// A proxy dialog: [header] (the tabs), [children], [footer], then Copy link — off while [links]
/// is null, and left out unless [copyLink] — and Close.
class _ProxyDialogFrame extends StatelessWidget {
  const _ProxyDialogFrame({
    required this.header,
    required this.links,
    required this.children,
    this.footer,
    this.copyLink = true,
  });

  final Widget? header;
  final _Links? links;
  final List<Widget> children;
  final Widget? footer;
  final bool copyLink;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (header case final header?) ...[header, const Gap(20)],
              ...children,
              if (footer case final footer?) ...[const Gap(8), footer],
              const Gap(12),
              Row(
                children: [
                  if (copyLink) _CopyLinkButton(links),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(MaterialLocalizations.of(context).closeButtonLabel),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Copy link: a menu of the Telegram and the full link. Picking one closes it and the button says
/// Copied for a moment.
class _CopyLinkButton extends HookConsumerWidget {
  const _CopyLinkButton(this.links);

  final _Links? links;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = ref.watch(translationsProvider).requireValue.dialogs.localProxy;
    final copied = useQrCopiedFlag();
    final links = this.links;
    void copy(String value) {
      Clipboard.setData(ClipboardData(text: value));
      copied.show();
    }

    return MenuAnchor(
      menuChildren: [
        if (links != null) ...[
          MenuItemButton(
            leadingIcon: const Icon(Icons.telegram, color: _telegramBlue),
            onPressed: () => copy(links.telegram),
            child: Text(text.telegramLink),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.link_rounded),
            onPressed: () => copy(links.full),
            child: Text(text.fullLink),
          ),
        ],
      ],
      builder: (context, menu, _) => TextButton(
        onPressed: links == null ? null : () => menu.isOpen ? menu.close() : menu.open(),
        child: QrCopiedSwap(label: text.copyLink, copied: copied.value, alignment: Alignment.center),
      ),
    );
  }
}

/// The copyable values of a proxy: [host] (null while it is looked up) and [port], then the user
/// and [password], or, while no password is asked ([password] null), a warning with [onSetPassword].
/// The port and the password are edited in place; the password is seen only while edited. While it
/// is edited, [onRemovePassword], when given, stops asking for it.
class _ProxyFields extends HookConsumerWidget {
  const _ProxyFields({
    required this.hostLabel,
    required this.host,
    required this.port,
    this.otherPort,
    required this.onPortSaved,
    required this.password,
    required this.onSetPassword,
    this.onRemovePassword,
  });

  final String hostLabel;
  final String? host;
  final int port;
  final int? otherPort;
  final Future<void> Function(int) onPortSaved;
  final String? password;
  final VoidCallback onSetPassword;
  final Future<void> Function()? onRemovePassword;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.dialogs.localProxy;
    final editing = useState<_Field?>(null);
    final host = this.host;
    final password = this.password;
    const username = 'hiddify';

    Widget editor(_Field field) => _FieldEditor(
      label: field == _Field.port ? t.dialogs.qrCode.port : t.dialogs.qrCode.password,
      initial: field == _Field.port ? '$port' : password ?? '',
      mono: field == _Field.password,
      validate: (value) => switch (field) {
        _Field.port => switch (int.tryParse(value)) {
          final p? when p >= 1024 && p <= 65535 && p != otherPort => null,
          final p? when p == otherPort => t.errors.singbox.invalidConfigOptions,
          _ => text.portRange,
        },
        _Field.password => value.length < 4 ? text.passwordTooShort : null,
      },
      onSave: (value) async {
        if (field == _Field.port) {
          await onPortSaved(int.parse(value));
        } else {
          await ref.read(ConfigOptions.lanSharingPassword.notifier).update(value);
        }
        editing.value = null;
      },
      onCancel: () => editing.value = null,
      remove: switch ((field, onRemovePassword)) {
        (_Field.password, final remove?) => (
          label: text.removePassword,
          onRemove: () async {
            await remove();
            editing.value = null;
          },
        ),
        _ => null,
      },
    );
    Widget edit(_Field field) => QrTileIcon(text.edit, Icons.edit_rounded, () => editing.value = field);

    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Column(
        children: [
          if (editing.value == _Field.port)
            editor(_Field.port)
          else
            Row(
              children: [
                Expanded(
                  child: QrCopyTile(
                    label: hostLabel,
                    value: host != null
                        ? QrValueText(host)
                        // Held at the text's line height so the tile keeps its height once the IP lands.
                        : const SizedBox(
                            height: 24,
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: ShimmerSkeleton(width: 96, height: 16),
                            ),
                          ),
                    copyText: host,
                  ),
                ),
                const Gap(8),
                IntrinsicWidth(
                  child: QrCopyTile(
                    label: t.dialogs.qrCode.port,
                    value: QrValueText('$port'),
                    copyText: '$port',
                    action: edit(_Field.port),
                  ),
                ),
              ],
            ),
          const Gap(8),
          if (password == null)
            _NoPasswordBar(text.noPassword, action: text.setPassword, onAction: onSetPassword)
          else if (editing.value == _Field.password)
            editor(_Field.password)
          else
            Row(
              children: [
                IntrinsicWidth(
                  child: QrCopyTile(label: t.dialogs.qrCode.username, value: const QrValueText(username), copyText: username),
                ),
                const Gap(8),
                Expanded(
                  child: QrCopyTile(
                    label: t.dialogs.qrCode.password,
                    value: const QrValueText('••••••••'),
                    copyText: password,
                    action: edit(_Field.password),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// A link that adds the proxy to Telegram, with the user and [secret] when there is one.
String _telegramLink(String host, int port, String secret) => Uri(
  scheme: 'tg',
  host: 'socks',
  queryParameters: {
    'server': host,
    'port': '$port',
    if (secret.isNotEmpty) ...{'user': 'hiddify', 'pass': secret},
  },
).toString();

/// The values of the local proxy dialog that can be edited.
enum _Field { port, password }

/// Telegram's own blue, beside its link.
const _telegramBlue = Color(0xFF2AABEE);

/// A value while it is edited, in place of its tile. [validate] says what is wrong with the text, or
/// null; only a valid text can be saved, and the error shows only for an invalid one.
class _FieldEditor extends HookWidget {
  const _FieldEditor({
    required this.label,
    required this.initial,
    required this.validate,
    required this.onSave,
    required this.onCancel,
    this.mono = false,
    this.remove,
  });

  final String label;
  final String initial;
  final String? Function(String) validate;
  final ValueChanged<String> onSave;
  final VoidCallback onCancel;
  final bool mono;

  /// An action under the field that clears the value instead of saving one.
  final ({String label, VoidCallback onRemove})? remove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller = useTextEditingController(text: initial);
    useListenable(controller);
    final value = controller.text.trim();
    final error = validate(value);
    void save() {
      if (error == null) onSave(value);
    }

    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: error != null ? theme.colorScheme.error : theme.colorScheme.primary, width: 2),
    );
    final style = theme.textTheme.bodyLarge;
    final field = TextField(
      controller: controller,
      autofocus: true,
      textDirection: TextDirection.ltr,
      keyboardType: mono ? TextInputType.visiblePassword : TextInputType.number,
      inputFormatters: mono ? null : [FilteringTextInputFormatter.digitsOnly],
      style: mono ? ProxySecretText.styleOf(style) : style,
      onSubmitted: (_) => save(),
      decoration: InputDecoration(
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        errorText: error,
        enabledBorder: border,
        focusedBorder: border,
        errorBorder: border,
        focusedErrorBorder: border,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(12, 14, 4, 14),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
              onPressed: onCancel,
              icon: const Icon(Icons.close_rounded),
              visualDensity: VisualDensity.compact,
            ),
            IconButton.filled(
              tooltip: MaterialLocalizations.of(context).saveButtonLabel,
              onPressed: error == null ? save : null,
              // the app's icon theme would tint it like the surface around it
              icon: Icon(Icons.check_rounded, color: error == null ? theme.colorScheme.onPrimary : null),
              visualDensity: VisualDensity.compact,
            ),
            const Gap(10),
          ],
        ),
      ),
    );
    final remove = this.remove;
    if (remove == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        field,
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            visualDensity: VisualDensity.compact,
          ),
          onPressed: remove.onRemove,
          icon: const Icon(Icons.lock_open_rounded, size: 18),
          label: Text(remove.label),
        ),
      ],
    );
  }
}

/// Under the local proxy's address while it asks for no password, with the action that turns it on.
class _NoPasswordBar extends StatelessWidget {
  const _NoPasswordBar(this.text, {required this.action, required this.onAction});

  final String text;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = theme.colorScheme.error;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 2, 4, 2),
      decoration: BoxDecoration(color: error.withValues(alpha: .14), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: error)),
          ),
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: onAction,
            child: Text(action),
          ),
        ],
      ),
    );
  }
}

/// In the local proxy dialog shown on picking proxy mode, over its buttons: not to show it then again.
class _DontShowAgain extends ConsumerWidget {
  const _DontShowAgain();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final hide = ref.watch(ConfigOptions.hideLocalProxyOnPick);
    void toggle() => ref.read(ConfigOptions.hideLocalProxyOnPick.notifier).update(!hide);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: toggle,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(value: hide, onChanged: (_) => toggle(), visualDensity: VisualDensity.compact),
              Text(
                t.dialogs.localProxy.dontShowAgain,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The steps of a setup, each by its number.
class _Steps extends StatelessWidget {
  const _Steps(this.steps);

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, step) in steps.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: colors.primary.withValues(alpha: .14), shape: BoxShape.circle),
                  child: Text(
                    '${i + 1}',
                    style: theme.textTheme.labelMedium?.copyWith(color: colors.primary, fontWeight: FontWeight.w700),
                  ),
                ),
                const Gap(10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(step, style: theme.textTheme.bodyMedium),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The user and secret of a socks link, or none when the proxy has no secret.
String _userInfo(String secret) => secret.isEmpty ? '' : 'hiddify:${Uri.encodeComponent(secret)}@';

/// This device's address on the local network as the core reports it, or null if the core can't say.
Future<InternetAddress?> _findLanIp(WidgetRef ref) async {
  final result = await ref.read(hiddifyCoreServiceProvider).getLANIP().run();
  return result.fold((_) => null, (r) => InternetAddress.tryParse(r.ip));
}
