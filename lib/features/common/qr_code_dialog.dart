import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/gen/assets.gen.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

export 'package:hiddify/features/profile/share/profile_share_dialog.dart' show ShareProfileDialog;
export 'package:hiddify/features/settings/widget/local_proxy_dialogs.dart'
    show LanSharingQrDialog, LocalProxyDialog, ProxyDialog;

class QrCodeDialog extends HookConsumerWidget {
  const QrCodeDialog(this.data, {super.key, required this.title, required this.link});

  /// The text encoded in the QR code.
  final String data;
  final String title;

  /// Copied by the copy-full-link button.
  final String link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final linkCopied = useQrCopiedFlag();

    return Dialog(
      child: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QrCodeCard(data),
              const Gap(16),
              Text(title, style: theme.textTheme.headlineSmall, textAlign: TextAlign.center),
              const Gap(12),
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: link));
                      linkCopied.show();
                    },
                    child: QrCopiedSwap(
                      label: t.dialogs.qrCode.copyFullLink,
                      copied: linkCopied.value,
                      alignment: Alignment.center,
                    ),
                  ),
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


class QrCodeCard extends HookConsumerWidget {
  const QrCodeCard(this.data, {this.size = QrCodeDialogConst.qrBoxSize, this.maxSize});

  final String data;
  final double size;

  /// A dense code grows up to this, so that its modules stay wide enough for a camera.
  final double? maxSize;

  /// Up to this version the logo sits in the middle, on a code with error correction to spare for
  /// it. A denser code has none: the logo would cover too many of its small modules, and the
  /// lower error correction makes it a smaller code with larger modules.
  static const logoMaxVersion = 10;

  /// A dense code grows, where there is room, until a module is this wide, in logical pixels.
  static const _module = 4.0;

  /// The widest a dense code grows.
  static const maxBox = 344.0;

  /// The white margin a scanner needs around the code is four modules, kept between these.
  static const _minQuiet = 12.0;
  static const _maxQuiet = 16.0;

  /// Up to this version a code without a logo keeps the medium error correction; a denser one has
  /// the lowest, which makes it a smaller code with larger modules. On a screen little is lost.
  static const _mediumMaxVersion = 14;

  /// Whether [data] fits a QR code at all, at the lowest error correction this widget falls back to.
  static bool fits(String data) => _make(data, QrErrorCorrectLevel.L) != null;

  static QrImage? _make(String data, int level) {
    try {
      return QrImage(QrCode.fromData(data: data, errorCorrectLevel: level));
    } catch (_) {
      return null; // too long for a code at this level
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The code always sits on white so any scanner reads it, so its colors come from the
    // light tones of the theme's primary color, whatever the app's own brightness is.
    final colors = ColorScheme.fromSeed(seedColor: Theme.of(context).colorScheme.primary);
    final (image, logo) = useMemoized(() {
      final spare = _make(data, QrErrorCorrectLevel.Q);
      if (spare != null && spare.typeNumber <= logoMaxVersion) return (spare, true);
      final medium = _make(data, QrErrorCorrectLevel.M);
      if (medium != null && medium.typeNumber <= _mediumMaxVersion) return (medium, false);
      return (_make(data, QrErrorCorrectLevel.L) ?? medium, false);
    }, [data]);
    // never an error box: what no code holds is said in words, in the code's place
    if (image == null) {
      final theme = Theme.of(context);
      return Container(
        width: size,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.qr_code_2_rounded, color: theme.colorScheme.onSurfaceVariant),
            const Gap(6),
            Text(
              ref.watch(translationsProvider).requireValue.pages.profiles.share.mode.tooLongForQr,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    // The box is made for the code, not the code scaled into a box: a module is a whole number of
    // device pixels, and the box is the modules and the quiet zone around them, nothing more.
    final n = image.moduleCount;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    double moduleIn(double width) => ((width - 2 * _minQuiet) / n * pixelRatio).floorToDouble() / pixelRatio;
    final room = (maxSize == null || maxSize! < size ? size : maxSize!).clamp(size, maxBox < size ? size : maxBox);
    var module = moduleIn(size);
    // a dense code takes the room there is, up to modules a camera reads with ease
    if (module < _module) module = moduleIn(room).clamp(module, _module);
    if (module <= 0) module = (size - 2 * _minQuiet) / n; // more modules than pixels: as it comes
    final quiet = (4 * module).clamp(_minQuiet, _maxQuiet);
    final box = n * module + 2 * quiet;
    final logoSize = (box * 0.21).clamp(36.0, 44.0);

    return Container(
      width: box,
      height: box,
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size.square(box),
            painter: _QrPainter(image, eyes: colors.primary, modules: colors.onSurface, module: module, origin: quiet),
          ),
          if (logo)
            Container(
              width: logoSize,
              height: logoSize,
              padding: EdgeInsets.all(logoSize * 0.18),
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(logoSize * 0.3),
                border: Border.all(color: Colors.white, width: 3),
              ),
              child: Assets.images.logo.svg(colorFilter: ColorFilter.mode(colors.onPrimary, BlendMode.srcIn)),
            ),
        ],
      ),
    );
  }
}

/// Paints a QR code's modules as plain squares, each [module] wide from [origin]: every module is
/// as wide as every other, however dense the code, and the three finder patterns are standard
/// square eyes, drawn module by module like the rest (a stroked outline is no longer three modules
/// wide at a pixel or two a module).
class _QrPainter extends CustomPainter {
  const _QrPainter(this.image, {required this.eyes, required this.modules, required this.module, required this.origin});

  final QrImage image;
  final Color eyes;
  final Color modules;
  final double module;
  final double origin;

  bool _inEye(int row, int col) {
    final n = image.moduleCount;
    return (row < 7 && col < 7) || (row < 7 && col >= n - 7) || (row >= n - 7 && col < 7);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final eyePaint = Paint()
      ..color = eyes
      ..isAntiAlias = false;
    final modulePaint = Paint()
      ..color = modules
      ..isAntiAlias = false;
    for (var row = 0; row < n; row++) {
      var col = 0;
      while (col < n) {
        if (!image.isDark(row, col)) {
          col++;
          continue;
        }
        // a run of dark modules of one kind is one rectangle
        final eye = _inEye(row, col);
        final start = col;
        while (col < n && image.isDark(row, col) && _inEye(row, col) == eye) {
          col++;
        }
        canvas.drawRect(
          Rect.fromLTWH(origin + start * module, origin + row * module, (col - start) * module, module),
          eye ? eyePaint : modulePaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) =>
      old.image != image || old.eyes != eyes || old.modules != modules || old.module != module || old.origin != origin;
}

/// Holds the QR code's place, at its size: loading, or saying there's no local network to share on.
class QrPlaceholder extends ConsumerWidget {
  const QrPlaceholder({required this.loading});

  final bool loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);

    return Container(
      width: QrCodeDialogConst.qrBoxSize,
      height: QrCodeDialogConst.qrBoxSize,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: loading
          ? const CircularProgressIndicator()
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.wifi_off_rounded, size: 44, color: theme.colorScheme.onSurfaceVariant),
                const Gap(10),
                Text(t.dialogs.qrCode.noLocalNetwork, style: theme.textTheme.titleSmall, textAlign: TextAlign.center),
              ],
            ),
    );
  }
}

/// A labelled value that copies [copyText] when tapped. Without [copyText] it isn't tappable.
class QrCopyTile extends HookWidget {
  const QrCopyTile({required this.label, required this.value, required this.copyText, this.action});

  final String label;
  final Widget value;
  final String? copyText;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final copied = useQrCopiedFlag();
    final copyText = this.copyText;

    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: copyText == null
            ? null
            : () {
                Clipboard.setData(ClipboardData(text: copyText));
                copied.show();
              },
        child: Padding(
          // The action's own padding stands in for the end padding.
          padding: EdgeInsetsDirectional.fromSTEB(12, 6, action == null ? 12 : 2, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    QrCopiedSwap(
                      label: label,
                      copied: copied.value,
                      style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const Gap(2),
                    value,
                  ],
                ),
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}

/// A proxy secret as it is, in a monospace font that keeps look-alike characters apart. A generated
/// one is in parts of four joined by dashes (generateProxySecret), so it needs no spacing here.
class ProxySecretText extends StatelessWidget {
  const ProxySecretText(this.secret, {super.key, this.style});

  final String secret;
  final TextStyle? style;

  /// [base] in the monospace look of a secret.
  static TextStyle? styleOf(TextStyle? base) =>
      base?.copyWith(fontFamily: 'monospace', fontFeatures: const [FontFeature.tabularFigures()], letterSpacing: .5);

  @override
  Widget build(BuildContext context) =>
      Text(secret, textDirection: TextDirection.ltr, style: styleOf(style ?? Theme.of(context).textTheme.bodyLarge));
}

/// An icon button of a credential tile.
class QrTileIcon extends StatelessWidget {
  const QrTileIcon(this.tooltip, this.icon, this.onPressed);

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon),
    iconSize: 20,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 40, height: 40),
    style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
  );
}

/// A tile's value text.
class QrValueText extends StatelessWidget {
  const QrValueText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      // Addresses and passwords read left to right in every language.
      textDirection: TextDirection.ltr,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodyLarge,
    );
  }
}

/// A flag that turns itself off a moment after each [show], for a short "copied" confirmation.
({bool value, VoidCallback show}) useQrCopiedFlag() {
  final copied = useState(false);
  final timer = useRef<Timer?>(null);
  useEffect(
    () =>
        () => timer.value?.cancel(),
    const [],
  );
  return (
    value: copied.value,
    show: () {
      copied.value = true;
      timer.value?.cancel();
      timer.value = Timer(const Duration(milliseconds: 1400), () => copied.value = false);
    },
  );
}

/// Shows [label], or a green "Copied" in its place while [copied] is true. Keeps the size of
/// the wider of the two so nothing around it shifts.
class QrCopiedSwap extends ConsumerWidget {
  const QrCopiedSwap({
    required this.label,
    required this.copied,
    this.style,
    this.alignment = AlignmentDirectional.centerStart,
  });

  final String label;
  final bool copied;
  final TextStyle? style;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final green = AppSemanticColors.of(context).success;
    const duration = Duration(milliseconds: 200);

    // The hidden text is still laid out to hold the size, so keep it out of hit tests and semantics.
    Widget slot(Widget child, {required bool visible, required Offset hiddenOffset}) => IgnorePointer(
      ignoring: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: AnimatedSlide(
          offset: visible ? Offset.zero : hiddenOffset,
          duration: duration,
          child: AnimatedOpacity(opacity: visible ? 1 : 0, duration: duration, child: child),
        ),
      ),
    );

    return Stack(
      alignment: alignment,
      children: [
        slot(
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
          visible: !copied,
          hiddenOffset: const Offset(0, -0.4),
        ),
        slot(
          Semantics(
            liveRegion: true,
            child: Text(
              t.dialogs.qrCode.copied,
              maxLines: 1,
              style: (style ?? DefaultTextStyle.of(context).style).copyWith(color: green),
            ),
          ),
          visible: copied,
          hiddenOffset: const Offset(0, 0.4),
        ),
      ],
    );
  }
}
