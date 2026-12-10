import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/features/common/qr_code_dialog.dart';
import 'package:hiddify/features/profile/add/phone_import/phone_import_notifier.dart';
import 'package:hiddify/features/profile/add/phone_import/send_to_tv.dart';
import 'package:hiddify/features/profile/data/subscription_identity.dart';
import 'package:hiddify/features/profile/model/profile_protection.dart';
import 'package:hiddify/features/profile/protection/stealth_share.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/utils/uri_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// How a profile can be shared: its link as a QR code and to copy, when it has one (a remote
/// profile), then its configuration to copy, share or save. The configuration is built when the
/// dialog opens; copying is offered only when it fits the clipboard.
///
/// Also shares a single proxy ([title] and [configHint] then say so): it has no link, so its
/// configuration itself is the QR code when it is small enough to scan.
class ShareProfileDialog extends HookConsumerWidget {
  const ShareProfileDialog({
    super.key,
    required this.name,
    required this.loadConfig,
    this.link,
    this.title,
    this.configHint,
    this.encryptedText,
  });

  final String name;

  /// The encrypted text an encrypted profile came as (a `henc://` config or link): shared
  /// instead of its link and configuration, which are never shown.
  final String? encryptedText;

  /// Above [name]; "Share profile" when null.
  final String? title;

  /// Above the steps, what is shared when it is not a whole profile (a single proxy); none when null.
  final String? configHint;

  /// The dialog's width where the steps and the result are side by side.
  static const wideWidth = 880.0;

  /// Whether the screen has room for the steps and the result side by side: a desktop window, a
  /// tablet, a TV. A phone has one column.
  static bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 720;

  /// The most bytes (UTF-8) a QR code holds that a phone camera still reads well off a phone's
  /// screen: version 20, whose modules are still about 2.5 px wide in this dialog on a phone.
  static const maxQrBytes = 650;

  /// The subscription link; null for a profile without one.
  final String? link;

  /// Builds the configuration JSON.
  final Future<String> Function() loadConfig;

  /// The most the clipboard takes. Android sends a copy through a binder transaction of at most
  /// 1 MB, two bytes a character, shared with the rest of the call; other platforms take far more.
  static int get maxClipboardChars => Platform.isAndroid ? 256 * 1024 : 4 * 1024 * 1024;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (encryptedText case final encrypted?) return _EncryptedShare(name: name, text: encrypted);
    final t = ref.watch(translationsProvider).requireValue;
    final share = t.pages.profiles.share;
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final link = this.link;
    // a subscription is shared by its link: its configuration is not built
    final config = useFuture(useMemoized(() => link == null ? loadConfig() : null));
    // Smaller on short phones, so the whole dialog fits without scrolling.
    final qrSize = (MediaQuery.sizeOf(context).height * 0.28).clamp(160.0, QrCodeDialogConst.qrBoxSize);
    final wide = isWide(context);
    final json = config.data;

    return Dialog(
      // narrower margins than a dialog's 40: on a phone the options need the room
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
        width: wide ? ShareProfileDialog.wideWidth : 380,
        child: SingleChildScrollView(
          padding: const EdgeInsetsDirectional.fromSTEB(24, 16, 8, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? share.title,
                          style: theme.textTheme.labelLarge?.copyWith(color: s.onSurfaceVariant),
                        ),
                        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleLarge),
                      ],
                    ),
                  ),
                  IconButton(
                    style: _focusRing(s),
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Padding(
                // The outer end padding is smaller so the close button sits near the corner.
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // a subscription is shared by its link, whose content its server sends plain
                    _StealthShare(
                      source: link ?? json,
                      failed: link == null && config.hasError,
                      name: name,
                      qrSize: qrSize,
                      wide: wide,
                      allowLock: link == null,
                      lockNote: link == null ? configHint : share.mode.linkOnly,
                    ),
                    if (link != null) ...[
                      if (_canSendToTv && ref.watch(isAndroidTvProvider).value == false) ...[
                        const Gap(8),
                        _SendToTv(link),
                      ],
                    ],
                    if (link == null && json != null && json.length > maxClipboardChars) ...[
                      const Gap(8),
                      Row(
                        children: [
                          Icon(Icons.info_outline_rounded, size: 16, color: s.onSurfaceVariant),
                          const Gap(6),
                          Expanded(
                            child: Text(
                              share.tooLargeToCopy,
                              style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Phones only: they have the camera to scan the TV's code.
  static bool get _canSendToTv => Platform.isAndroid || Platform.isIOS;
}

/// Shares an encrypted profile as the encrypted text it came as, or disguised as ordinary text.
class _EncryptedShare extends HookConsumerWidget {
  const _EncryptedShare({required this.name, required this.text});

  final String name;
  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final wide = ShareProfileDialog.isWide(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
        width: wide ? ShareProfileDialog.wideWidth : 380,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t.pages.profiles.share.title,
                style: theme.textTheme.labelLarge?.copyWith(color: s.onSurfaceVariant),
              ),
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleLarge),
              _StealthShare(
                source: text,
                name: name,
                qrSize: 200,
                wide: wide,
                allowLock: false,
                sourceReadable: false,
                lockNote: t.pages.profiles.share.mode.noLockEncrypted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A share of [source] (null while it is built): the lock and disguise steps, then the result as a
/// QR code, when it is short enough, over the start of its text, to copy, send or save.
class _StealthShare extends HookConsumerWidget {
  const _StealthShare({
    required this.source,
    required this.name,
    required this.qrSize,
    this.wide = false,
    this.failed = false,
    this.allowLock = true,
    this.sourceReadable = true,
    this.lockNote,
  });

  final String? source;
  final String name;
  final double qrSize;

  /// The steps and the result side by side, not one over the other.
  final bool wide;

  /// [source] could not be built.
  final bool failed;
  final bool allowLock;

  /// Whether [source], when it has no lock step, can be read as it is.
  final bool sourceReadable;
  final String? lockNote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final mode = t.pages.profiles.share.mode;
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final core = ref.read(hiddifyCoreServiceProvider);
    final source = this.source;
    // the device ID is ready for when the user locks a disguised text to a device
    final options = useState(
      StealthOptions(
        deviceId: ref.read(SubscriptionPreferences.hwid),
        lang: defaultDisguiseLang(t.$meta.locale.languageCode, ref.read(ConfigOptions.region)),
      ),
    );
    final o = options.value;
    // passwords are typed a letter at a time, and each change would encrypt again
    const wait = Duration(milliseconds: 350);
    final lockPassword = useDebounced(o.lockPassword, wait) ?? o.lockPassword;
    final openSecret = useDebounced(o.openSecret, wait) ?? o.openSecret;
    // a carrier text is typed a letter at a time too; as one string, so that it is compared by value
    final carriersNow = [for (final k in carrierKeys) o.carriers[k] ?? ''].join('\x00');
    final carriersKey = useDebounced(carriersNow, wait) ?? carriersNow;
    final carriers = useMemoized(() => Map.fromIterables(carrierKeys, carriersKey.split('\x00')), [carriersKey]);
    final allowFields = useMemoized(() => source != null && isJsonText(source), [source]);

    final locked = useFuture(
      useMemoized(() => source == null ? null : lockStage(core, source, o.lock, lockPassword), [
        source,
        o.lock,
        lockPassword,
      ]),
      preserveState: false,
    );
    final lockedText = locked.data;
    // What is disguised is always sealed for the Hiddify app (confenc open mode): with the opening
    // password, or, with none, by the app's key alone; unless the lock already sealed all of it,
    // which is not wrapped again. Only normal with no opening password is the text as it is.
    final alreadySealed = lockedText != null && hasEncryptedConfigPrefix(lockedText);
    final sealed = o.opening != OpenLock.none;
    final needEnvelope = sealed || !alreadySealed;
    final secret = sealed ? openSecret : '';
    final opened = useFuture(
      useMemoized(() => lockedText == null || !needEnvelope ? null : openStage(core, lockedText, secret), [
        lockedText,
        needEnvelope,
        secret,
      ]),
      preserveState: false,
    );
    // the prefix is never shown or shared: the receiving app knows a sealed text without it
    final bare = lockedText == null ? null : stripEncPrefix(lockedText);
    final envelope = opened.data == null ? null : stripEncPrefix(opened.data!);
    final disguised = needEnvelope ? envelope : bare; // what the methods write
    final plain = sealed ? envelope : bare; // what normal shows
    final eager = disguised != null && disguised.length <= eagerEncodeChars;
    final variants = useFuture(
      useMemoized(
        () => disguised == null
            ? null
            : encodeVariants(
                core,
                disguised,
                eager ? encodifyMethods : [?o.method],
                lang: o.lang,
                picked: o.method,
                carriers: carriers,
              ),
        // the picked method is a key: only its failure is an error, so a pick asks again
        [disguised, o.lang, o.method, carriersKey],
      ),
    );
    // normal needs no encoding: it shows even while the lengths of the other methods are counted
    final text = o.method == null ? plain : variants.data?.texts[o.method];
    final error =
        locked.error ??
        (sealed || o.method != null ? opened.error : null) ??
        (o.method == null ? null : variants.error ?? variants.data?.error);
    final busy =
        !failed &&
        (source == null ||
            locked.connectionState == ConnectionState.waiting ||
            ((sealed || (o.method != null && needEnvelope)) && opened.connectionState == ConnectionState.waiting) ||
            (o.method != null && variants.connectionState == ConnectionState.waiting) ||
            lockPassword != o.lockPassword ||
            openSecret != o.openSecret ||
            carriersKey != carriersNow);
    final lengths = {
      for (final MapEntry(:key, :value) in (variants.data?.texts ?? const <String?, String>{}).entries)
        if (key != null) key: value.runes.length,
      null: ?plain?.runes.length,
    };

    final isJson = useMemoized(() => text != null && isJsonText(text), [text]);
    // The QR code holds the text shown, so it changes with the disguise, when that fits a code. When
    // it does not, the code holds the same content in its shortest form (Hiddify's scanner reads
    // every form), and says so. What an opening password seals stays sealed: every form here is of
    // the sealed text.
    final qrData = useMemoized(() {
      if (text == null) return null;
      String compact(String v) {
        // a JSON config without its indentation: the scanner imports it like a pasted config
        try {
          return isJsonText(v) ? jsonEncode(jsonDecode(v)) : v;
        } catch (_) {
          return v;
        }
      }

      // the byte limit is under any code's capacity; the package has the last word all the same
      bool fits(String v) => utf8.encode(v).length <= ShareProfileDialog.maxQrBytes && QrCodeCard.fits(v);
      final shown = compact(text);
      if (fits(shown)) return shown;
      // of what the picked form holds: the sealed text for a disguise
      final base = o.method == null ? plain : disguised;
      final shorter = [if (base != null) compact(base), ?variants.data?.texts[compressedMethod]].where(fits).toList()
        ..sort((a, b) => utf8.encode(a).length.compareTo(utf8.encode(b).length));
      return shorter.firstOrNull;
    }, [text, plain, disguised, variants.data]);
    // said under the code when it is not the text shown (a JSON's indentation aside)
    final qrDiffers = qrData != null && text != null && qrData != text && !isJson;
    final rtl = o.method != null && o.lang == 'fa';

    // arrow keys and a TV remote's D-pad walk the controls as they are read: the steps, then the result
    final steps = FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: StealthPanel(
        options: o,
        onChanged: (v) => options.value = v,
        lengths: lengths,
        allowLock: allowLock,
        allowFields: allowFields,
        sourceReadable: sourceReadable,
        lockNote: lockNote,
      ),
    );
    final result = FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [s.primary.withValues(alpha: 0.55), s.tertiary.withValues(alpha: 0.45)],
          ),
        ),
        child: Padding(
          // the gradient shows as a thin glowing frame
          padding: const EdgeInsets.all(1.5),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: s.surfaceContainerLow, borderRadius: BorderRadius.circular(18.5)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // an indeterminate bar animates every frame: built only while it is needed
                SizedBox(height: 2, child: busy ? const LinearProgressIndicator(minHeight: 2) : null),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.auto_awesome_rounded, size: 16, color: s.primary),
                          const Gap(8),
                          Expanded(
                            child: Text(
                              mode.result,
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      if (failed)
                        _ErrorLine(t.pages.profiles.share.configFailed)
                      else if (error != null)
                        _ErrorLine('$error'),
                      if (text != null) ...[
                        const Gap(8),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: qrData == null
                              ? const SizedBox(width: double.infinity)
                              : Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // a dense code grows to the card's width, for modules a camera reads
                                      LayoutBuilder(
                                        builder: (context, box) => Center(
                                          child: Semantics(
                                            image: true,
                                            label: mode.viewQr,
                                            child: ExcludeSemantics(
                                              child: QrCodeCard(qrData, size: qrSize, maxSize: box.maxWidth),
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (qrDiffers) ...[
                                        const Gap(6),
                                        Text(
                                          mode.qrShortest,
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                        ),
                        // a tap opens the whole text
                        Tooltip(
                          message: mode.showAll,
                          child: FocusRingInkWell(
                            onTap: () => showDialog<void>(
                              context: context,
                              builder: (_) => _FullTextDialog(title: mode.fullText, text: text, rtl: rtl),
                            ),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
                              decoration: BoxDecoration(
                                color: s.surfaceContainerHighest.withValues(alpha: 0.7),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      // only what two lines show: laying out hundreds of shaped letters
                                      // overflowed Impeller's glyph atlas ("Frame bounds are not present in
                                      // the atlas"), which drew stripes over the dialog
                                      _preview(text),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                                      style: theme.textTheme.bodySmall?.copyWith(height: 1.6, color: s.onSurface),
                                    ),
                                  ),
                                  const Gap(6),
                                  Icon(Icons.open_in_full_rounded, size: 16, color: s.onSurfaceVariant),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const Gap(8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _Badge(Icons.text_fields_rounded, mode.chars(n: text.runes.length)),
                            // invisible characters do not survive SMS: the count would mislead
                            if (o.method == 'zwc')
                              _Badge(Icons.sms_outlined, mode.sms(n: smsParts(text)), struck: mode.smsUnsupported)
                            else
                              _Badge(Icons.sms_outlined, mode.sms(n: smsParts(text))),
                          ],
                        ),
                        if (qrData == null) ...[
                          const Gap(6),
                          Text(
                            mode.tooLongForQr,
                            style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
                          ),
                        ],
                        const Gap(12),
                        _ConfigActions(json: text, name: name, extension: isJson ? 'json' : 'txt'),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // side by side where there is room (a desktop, a tablet, a TV): the result stays in sight
    // while the steps are changed
    if (wide) {
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 11, child: steps),
            const Gap(24),
            Expanded(flex: 9, child: result),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const Gap(14), steps, const Gap(16), result],
    );
  }
}

/// The start of [text] for a two-line preview, cut at a whole character (not inside a surrogate
/// pair).
String _preview(String text) {
  const max = 140;
  final runes = text.runes;
  return runes.length <= max ? text : '${String.fromCharCodes(runes.take(max))}…';
}

/// The whole of a shared text, selectable, with Copy. Long text is laid out in pieces: one Text of
/// thousands of shaped letters overflows Impeller's glyph atlas.
class _FullTextDialog extends StatelessWidget {
  const _FullTextDialog({required this.title, required this.text, required this.rtl});

  final String title;
  final String text;
  final bool rtl;

  static const _piece = 400;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = MaterialLocalizations.of(context);
    final runes = text.runes.toList();
    final pieces = [
      for (var i = 0; i < runes.length; i += _piece)
        String.fromCharCodes(runes.sublist(i, (i + _piece).clamp(0, runes.length))),
    ];
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 560,
        height: 360,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(12),
          ),
          child: SelectionArea(
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: pieces.length,
              itemBuilder: (_, i) => Text(
                pieces[i],
                textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.closeButtonLabel)),
        FilledButton.icon(
          autofocus: true,
          icon: const Icon(Icons.copy_rounded, size: 18),
          label: Text(l.copyButtonLabel),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: text));
            Navigator.of(context).pop();
          },
        ),
      ],
    );
  }
}

/// A small pill with an icon and a figure. With [struck], the figure is crossed out and [struck]
/// says why, on hover, long press, tap or focus.
class _Badge extends StatelessWidget {
  const _Badge(this.icon, this.text, {this.struck});

  final IconData icon;
  final String text;
  final String? struck;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final color = struck == null ? s.onSecondaryContainer : s.onSurfaceVariant;
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: struck == null ? s.secondaryContainer : s.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(struck == null ? icon : Icons.sms_failed_outlined, size: 13, color: color),
          const Gap(4),
          Text(
            text,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              decoration: struck == null ? null : TextDecoration.lineThrough,
              decorationColor: color,
              decorationThickness: 2,
            ),
          ),
        ],
      ),
    );
    final why = struck;
    if (why == null) return pill;
    return Tooltip(
      message: why,
      triggerMode: TooltipTriggerMode.tap,
      child: Semantics(label: '$text, $why', excludeSemantics: true, child: pill),
    );
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: theme.colorScheme.error),
          const Gap(6),
          Expanded(
            child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
          ),
        ],
      ),
    );
  }
}

/// Sends [link] to Hiddify on a TV on the same network: scans the code the TV shows in its add
/// profile sheet, then sends the link to it, where the TV user imports it.
class _SendToTv extends HookConsumerWidget {
  const _SendToTv(this.link);

  final String link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.profiles.share.toTv;
    final sending = useState(false);

    Future<void> send() async {
      if (sending.value) return;
      final scanned = await ref.read(dialogNotifierProvider.notifier).showQrScanner(hint: text.scanHint);
      if (scanned == null || !context.mounted) return;
      sending.value = true;
      final result = await sendLinkToTv(scanned, link);
      if (!context.mounted) return;
      sending.value = false;
      final notifications = ref.read(inAppNotificationControllerProvider);
      switch (result) {
        case SendToTvResult.sent:
          notifications.showSuccessToast(text.sent);
        case SendToTvResult.notTvCode:
          notifications.showErrorToast(text.notTvCode);
        case SendToTvResult.expired:
          notifications.showErrorToast(text.expired);
        case SendToTvResult.busy:
          notifications.showErrorToast(text.busy);
        case SendToTvResult.unreachable:
          notifications.showErrorToast(text.unreachable);
      }
    }

    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      onPressed: sending.value ? null : send,
      icon: sending.value
          ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.tv_rounded),
      label: Text(text.button),
    );
  }
}

/// What can be done with the result, as one row of small buttons: copy and send as text (when it
/// fits the clipboard), send as a file (where the platform's share sheet takes files) and save.
class _ConfigActions extends HookConsumerWidget {
  const _ConfigActions({required this.json, required this.name, this.extension = 'json'});

  final String json;
  final String name;

  /// The saved and shared file's extension: `txt` for a stealthy share that is not JSON.
  final String extension;

  /// Share sheets that take a file: Linux has none, and Windows' does not take files.
  static bool get _canShareFiles => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  String get _fileName {
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    return '${safe.isEmpty ? 'profile' : safe}.$extension';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final share = t.pages.profiles.share;
    final copied = useQrCopiedFlag();
    final fits = json.length <= ShareProfileDialog.maxClipboardChars;
    final notifications = ref.read(inAppNotificationControllerProvider);

    Future<void> copy() async {
      try {
        await Clipboard.setData(ClipboardData(text: json));
        copied.show();
      } on PlatformException {
        notifications.showInfoToast(t.common.msg.export.clipboard.contentTooLarge);
      }
    }

    Future<void> shareFile() async {
      final file = File('${(await getTemporaryDirectory()).path}/$_fileName');
      await file.writeAsString(json);
      // text/plain, not application/json: Android lists only the apps that take the type, and
      // many (Telegram among them) do not take JSON
      await UriUtils.tryShareFile(file.uri, mimeType: 'text/plain');
    }

    Future<void> save() async {
      try {
        final bytes = utf8.encode(json);
        final saved = await FilePicker.platform.saveFile(fileName: _fileName, bytes: bytes);
        if (saved == null) return;
        if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
          await File(saved).writeAsBytes(bytes);
        }
        notifications.showSuccessToast(t.common.msg.export.file.success);
      } catch (_) {
        notifications.showErrorToast(t.common.msg.export.file.failure);
      }
    }

    Future<void> shareText() => Share.share(json);

    {
      // one small row; each way out says in its name what it sends, the text or a file, and in
      // its tooltip the rest
      final ways = [
        if (fits)
          _WayButton(
            primary: true,
            icon: copied.value ? Icons.check_rounded : Icons.content_copy_rounded,
            label: copied.value ? t.dialogs.qrCode.copied : share.copy,
            onTap: copy,
          ),
        if (fits)
          _WayButton(
            icon: Icons.chat_bubble_outline_rounded,
            label: share.mode.shareText,
            tooltip: share.mode.shareTextHint,
            onTap: shareText,
          ),
        if (_canShareFiles)
          _WayButton(
            icon: Icons.attach_file_rounded,
            label: share.mode.shareFile,
            tooltip: share.mode.shareFileHint(ext: extension),
            onTap: shareFile,
          ),
        _WayButton(
          icon: Icons.save_alt_rounded,
          label: share.mode.saveDevice,
          tooltip: share.mode.saveDeviceHint(ext: extension),
          onTap: save,
        ),
      ];
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, way) in ways.indexed) ...[if (i > 0) const Gap(6), Expanded(child: way)],
        ],
      );
    }
  }
}

/// A plain ring around a button that has the keyboard's or a TV remote's focus.
ButtonStyle _focusRing(ColorScheme s) => ButtonStyle(
  side: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.focused) ? BorderSide(color: s.onSurface, width: 2.5) : null,
  ),
);

/// One way to send the result out, as a small button: its icon over a short name, the rest in its
/// tooltip. The [primary] one is filled.
class _WayButton extends StatelessWidget {
  const _WayButton({required this.icon, required this.label, required this.onTap, this.tooltip, this.primary = false});

  final IconData icon;
  final String label;
  final String? tooltip;
  final bool primary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final color = primary ? s.onPrimary : s.onSecondaryContainer;
    final button = Semantics(
      container: true,
      button: true,
      label: tooltip == null ? label : '$label, $tooltip',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: primary ? s.primary : s.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: FocusRingInkWell(
          onTap: onTap,
          child: ConstrainedBox(
            // large enough for a finger
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 17, color: color),
                  const Gap(3),
                  // a name is never cut: one too wide for its button is drawn smaller
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: color,
                        letterSpacing: 0,
                        fontWeight: FontWeight.w600,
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
    return tooltip == null ? button : Tooltip(message: tooltip, excludeFromSemantics: true, child: button);
  }
}
