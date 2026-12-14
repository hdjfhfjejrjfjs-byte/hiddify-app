import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:installed_apps/installed_apps.dart';

class SettingDetailChips<T extends Object> extends HookConsumerWidget {
  const SettingDetailChips({
    super.key,
    required this.values,
    this.t,
    this.scrollController,
    this.useEllipsis = false,
    this.isPackageName = false,
    this.surfaceColor,
    this.horizontalInset = 16,
  });

  final List<T> values;
  final Map<String, String>? t;
  final ScrollController? scrollController;
  final bool useEllipsis;
  final bool isPackageName;
  final Color? surfaceColor;
  final double horizontalInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final controller = scrollController ?? useScrollController();
    final showStartBtn = useState(false);
    final showEndBtn = useState(false);

    void syncButtons() {
      if (!controller.hasClients) return;
      final position = controller.position;
      if (position.maxScrollExtent <= 0.5) {
        if (showStartBtn.value) showStartBtn.value = false;
        if (showEndBtn.value) showEndBtn.value = false;
      } else {
        final canGoStart = position.pixels > position.minScrollExtent + 0.5;
        final canGoEnd = position.pixels < position.maxScrollExtent - 0.5;
        if (showStartBtn.value != canGoStart) showStartBtn.value = canGoStart;
        if (showEndBtn.value != canGoEnd) showEndBtn.value = canGoEnd;
      }
    }

    useEffect(() {
      controller.addListener(syncButtons);
      return () => controller.removeListener(syncButtons);
    }, [controller]);

    void scrollBy(double delta) {
      if (!controller.hasClients) return;
      final target = (controller.offset + delta).clamp(
        controller.position.minScrollExtent,
        controller.position.maxScrollExtent,
      );
      controller.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }

    final scrimBase = surfaceColor ?? theme.scaffoldBackgroundColor;

    return LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback((_) => syncButtons());

        final listView = ListView.separated(
          controller: controller,
          padding: EdgeInsets.zero,
          itemCount: values.length,
          scrollDirection: Axis.horizontal,
          itemBuilder: (context, index) => SettingDetailChip<T>(
            value: values[index],
            t: t,
            useEllipsis: useEllipsis,
            isPackageName: isPackageName,
          ),
          separatorBuilder: (context, index) => const Gap(8),
        );

        return Padding(
          padding: EdgeInsets.fromLTRB(horizontalInset, 0, horizontalInset, 12),
          child: SizedBox(
            height: 32,
            child: PlatformUtils.isDesktop
                ? Stack(
                    children: [
                      listView,
                      if (showStartBtn.value)
                        PositionedDirectional(
                          start: 0,
                          top: 0,
                          bottom: 0,
                          child: _ChipScrollEdge(
                            isStart: true,
                            scrimBase: scrimBase,
                            onTap: () => scrollBy(-220),
                          ),
                        ),
                      if (showEndBtn.value)
                        PositionedDirectional(
                          end: 0,
                          top: 0,
                          bottom: 0,
                          child: _ChipScrollEdge(
                            isStart: false,
                            scrimBase: scrimBase,
                            onTap: () => scrollBy(220),
                          ),
                        ),
                    ],
                  )
                : listView,
          ),
        );
      },
    );
  }
}

/// `https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-apple.srs` → `geosite-apple`.
String shortenRuleSetUrl(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return value.length > 28 ? '${value.substring(0, 13)}…${value.substring(value.length - 12)}' : value;
  }
  var name = uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
  if (name.endsWith('.srs')) {
    name = name.substring(0, name.length - 4);
  } else if (name.endsWith('.json')) {
    name = name.substring(0, name.length - 5);
  }
  return name.isEmpty ? uri.host : name;
}

class SettingDetailChip<T extends Object> extends ConsumerWidget {
  const SettingDetailChip({
    super.key,
    required this.value,
    required this.t,
    required this.useEllipsis,
    required this.isPackageName,
  });

  final T value;
  final Map<String, String>? t;
  final bool useEllipsis;
  final bool isPackageName;

  Widget valueByType(T value, ThemeData theme) {
    if (value is MapEntry) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          tText('${value.key}', theme),
          SizedBox(
            height: 14,
            child: VerticalDivider(
              width: 12,
              thickness: 1,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
            ),
          ),
          tText('${value.value}', theme),
        ],
      );
    } else {
      return tText('$value', theme);
    }
  }

  Widget tText(String value, ThemeData theme) {
    final text = useEllipsis ? shortenRuleSetUrl(value) : value;
    return Text(
      t == null ? text : t![text] ?? text,
      style: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w500,
        color: theme.colorScheme.onSurface,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final chip = Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.42)),
      ),
      child: isPackageName
          ? AndroidAppInfo(packageName: '$value')
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: valueByType(value, theme),
            ),
    );

    if (useEllipsis && value is! MapEntry) {
      return Tooltip(
        message: '$value',
        waitDuration: const Duration(milliseconds: 450),
        child: chip,
      );
    }
    return chip;
  }
}

class AndroidAppInfo extends HookConsumerWidget {
  const AndroidAppInfo({super.key, required this.packageName});

  final String packageName;

  String useEllipsis() {
    if (packageName.length > 20) {
      return '${packageName.substring(0, 10)}...${packageName.substring(packageName.length - 10)}';
    } else {
      return packageName;
    }
  }

  Future<AppInfo?> getAppInfo() async => await InstalledApps.getAppInfo(packageName);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final app = useFuture<AppInfo?>(useMemoized(() => getAppInfo(), [packageName]));
    if (app.hasData && app.data?.icon != null) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 10, 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 18,
              child: CircleAvatar(backgroundColor: Colors.transparent, child: Image.memory(app.data!.icon!)),
            ),
            const Gap(6),
            Flexible(
              child: Text(
                app.data!.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ],
        ),
      );
    } else if (app.hasError || (app.hasData && app.data == null)) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Text(useEllipsis(), style: Theme.of(context).textTheme.labelMedium),
      );
    } else {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
  }
}

class _ChipScrollEdge extends StatelessWidget {
  const _ChipScrollEdge({
    required this.isStart,
    required this.scrimBase,
    required this.onTap,
  });

  final bool isStart;
  final Color scrimBase;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final alignLeft = isStart != isRtl;

    return SizedBox(
      width: 52,
      child: Stack(
        alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
                    end: alignLeft ? Alignment.centerRight : Alignment.centerLeft,
                    colors: [
                      scrimBase,
                      scrimBase.withValues(alpha: 0.92),
                      scrimBase.withValues(alpha: 0),
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ),
          ),
          ScrollBtn(isStart: isStart, onTap: onTap),
        ],
      ),
    );
  }
}

class ScrollBtn extends ConsumerWidget {
  const ScrollBtn({super.key, required this.isStart, required this.onTap});

  final bool isStart;
  final GestureTapCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final showLeftArrow = isStart != isRtl;
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.65)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            showLeftArrow ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
            size: 18,
            color: scheme.onSurface,
          ),
        ),
      ),
    );
  }
}
