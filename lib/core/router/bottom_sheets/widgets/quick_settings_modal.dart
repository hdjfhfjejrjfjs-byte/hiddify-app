import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/features/chain/overview/chain_quick_toggles.dart';
import 'package:hiddify/features/firewall/widget/firewall_quick_widgets.dart';
import 'package:hiddify/features/kill_switch/widget/kill_switch_controls.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/lan_sharing_tile.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Computes the fractional `[min, initial, max]` bounds for [QuickSettingsModal].
///
/// Opens noticeably taller than Flutter's non-scroll-controlled `9 / 16` (`0.5625`) cap while
/// capping the unadjusted height on ultra-tall desktop monitors so no blank void appears below
/// the controls. Always satisfies `0 < min <= initial <= max <= 1`.
@visibleForTesting
({double initial, double min, double max}) quickSettingsSheetSizes({
  required double availableHeight,
  double? persistedFraction,
}) {
  const minFraction = 0.38;
  const maxFraction = 0.94;
  const defaultFraction = 0.68;
  const defaultMaxAutoPixels = 620.0;
  const targetMinPixels = 260.0;
  const minSafePixels = 160.0;

  if (availableHeight <= 0) {
    final initial = (persistedFraction ?? defaultFraction).clamp(minFraction, maxFraction);
    return (initial: initial, min: minFraction, max: maxFraction);
  }

  final rawMin = math.min(minFraction, targetMinPixels / availableHeight);
  final minSize = math.min(1.0, math.max(rawMin, minSafePixels / availableHeight));
  final maxSize = math.min(1.0, math.max(maxFraction, minSize));
  final adaptiveDefault = math.min(defaultFraction, defaultMaxAutoPixels / availableHeight).clamp(minSize, maxSize);
  final initialSize = (persistedFraction ?? adaptiveDefault).clamp(minSize, maxSize);
  return (initial: initialSize, min: minSize, max: maxSize);
}

class QuickSettingsModal extends HookConsumerWidget {
  const QuickSettingsModal({super.key});

  static const _dismissOverscrollPixels = 64.0;
  static const _nearMinFlingVelocity = 900.0;
  static const _hardFlingVelocity = 1800.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    final killSwitch = ref.watch(ConfigOptions.killSwitch);
    final hasSharedPrefs = ref.watch(sharedPreferencesProvider).hasValue;
    final persistedFraction = hasSharedPrefs ? ref.watch(Preferences.quickSettingsSheetHeight) : null;

    final sheetController = useMemoized(DraggableScrollableController.new);
    useEffect(() => sheetController.dispose, [sheetController]);

    final dragStartGlobalY = useRef<double>(0.0);
    final dragStartSize = useRef<double>(0.68);
    final dragOverscrollPixels = useRef<double>(0.0);
    final isDraggingHandle = useState<bool>(false);

    void commitHeight(double? fraction) {
      if (hasSharedPrefs) {
        ref.read(Preferences.quickSettingsSheetHeight.notifier).update(fraction);
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.hasBoundedHeight && constraints.maxHeight > 0
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;
        final sizes = quickSettingsSheetSizes(
          availableHeight: availableHeight,
          persistedFraction: persistedFraction,
        );
        final defaultSizes = quickSettingsSheetSizes(availableHeight: availableHeight);

        return DraggableScrollableSheet(
          controller: sheetController,
          expand: false,
          shouldCloseOnMinExtent: false,
          initialChildSize: sizes.initial,
          minChildSize: sizes.min,
          maxChildSize: sizes.max,
          builder: (context, scrollController) => Column(
            children: [
              _QuickSettingsResizeHandle(
                isDragging: isDraggingHandle.value,
                onVerticalDragStart: (details) {
                  isDraggingHandle.value = true;
                  dragStartGlobalY.value = details.globalPosition.dy;
                  dragStartSize.value = sheetController.isAttached ? sheetController.size : sizes.initial;
                  dragOverscrollPixels.value = 0.0;
                },
                onVerticalDragUpdate: (details) {
                  if (availableHeight <= 0 || !sheetController.isAttached) return;
                  final dy = details.globalPosition.dy - dragStartGlobalY.value;
                  final rawSize = dragStartSize.value - (dy / availableHeight);
                  dragOverscrollPixels.value = rawSize < sizes.min ? (sizes.min - rawSize) * availableHeight : 0.0;
                  sheetController.jumpTo(rawSize.clamp(sizes.min, sizes.max));
                },
                onVerticalDragEnd: (details) {
                  isDraggingHandle.value = false;
                  final velocityDy = details.velocity.pixelsPerSecond.dy;
                  final currentSize = sheetController.isAttached ? sheetController.size : sizes.initial;
                  final shouldDismiss =
                      dragOverscrollPixels.value >= _dismissOverscrollPixels ||
                      (velocityDy > _nearMinFlingVelocity && currentSize <= sizes.min + 0.06) ||
                      velocityDy > _hardFlingVelocity;
                  dragOverscrollPixels.value = 0.0;
                  if (shouldDismiss) {
                    Navigator.of(context).maybePop();
                    return;
                  }
                  if (sheetController.isAttached) {
                    commitHeight(currentSize.clamp(sizes.min, sizes.max));
                  }
                },
                onVerticalDragCancel: () {
                  isDraggingHandle.value = false;
                  dragOverscrollPixels.value = 0.0;
                },
                onDoubleTap: () {
                  commitHeight(null);
                  if (sheetController.isAttached) {
                    sheetController.animateTo(
                      defaultSizes.initial,
                      duration: kAnimationDuration,
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          child: SegmentedButton(
                            showSelectedIcon: false,
                            segments: ServiceMode.choices
                                .map(
                                  (e) => ButtonSegment(
                                    value: e,
                                    enabled: !killSwitch || e == ServiceMode.tun || e == ServiceMode.router,
                                    tooltip: killSwitch && e != ServiceMode.tun && e != ServiceMode.router
                                        ? t.pages.killSwitch.modeLocked
                                        : null,
                                    label: Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 8),
                                      child: Text(e.presentShort(t), textAlign: TextAlign.center),
                                    ),
                                  ),
                                )
                                .toList(),
                            selected: {ref.watch(ConfigOptions.serviceMode)},
                            onSelectionChanged: (newSet) =>
                                ref.read(ConfigOptions.serviceMode.notifier).update(newSet.first),
                          ),
                        ),
                        const Divider(),
                        const LanSharingPreferenceWidget(showLeading: false),
                        const Divider(),
                        SwitchListTile.adaptive(
                          key: const ValueKey('quick_settings_live_map_switch'),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                          title: Text(t.pages.home.map.live.showLiveArcs),
                          subtitle: Text(t.pages.home.map.live.showLiveArcsHint),
                          value: ref.watch(Preferences.liveMapShowConnections),
                          onChanged: (value) => ref.read(Preferences.liveMapShowConnections.notifier).update(value),
                        ),
                        const Divider(),
                        const FirewallQuickSection(),
                        const Divider(),
                        const ChainQuickToggles(),
                        const KillSwitchQuickRow(),
                        if (hasAnyProfile)
                          Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 12, 6),
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton(
                                key: const ValueKey('quick_settings_open_chain_btn'),
                                onPressed: () {
                                  final isMobile = Breakpoint(context).isMobile();
                                  Navigator.of(context).pop();
                                  if (isMobile) {
                                    context.goNamed('chainOptions');
                                  } else {
                                    context.goNamed('settings', queryParameters: const {'section': 'warp'});
                                  }
                                },
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(t.pages.settings.chain.title),
                                    const SizedBox(width: 2),
                                    const Icon(Icons.chevron_right_rounded, size: 18),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _QuickSettingsResizeHandle extends HookWidget {
  const _QuickSettingsResizeHandle({
    required this.isDragging,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onVerticalDragEnd,
    required this.onVerticalDragCancel,
    required this.onDoubleTap,
  });

  final bool isDragging;
  final GestureDragStartCallback onVerticalDragStart;
  final GestureDragUpdateCallback onVerticalDragUpdate;
  final GestureDragEndCallback onVerticalDragEnd;
  final GestureDragCancelCallback onVerticalDragCancel;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final isHovered = useState(false);
    final theme = Theme.of(context);
    final bottomSheetTheme = theme.bottomSheetTheme;
    final handleSize = bottomSheetTheme.dragHandleSize ?? const Size(32, 4);
    final active = isHovered.value || isDragging;
    final baseColor = bottomSheetTheme.dragHandleColor ?? theme.colorScheme.onSurfaceVariant;
    final pillColor = baseColor.withValues(alpha: active ? 0.78 : 0.4);

    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      onEnter: (_) => isHovered.value = true,
      onExit: (_) => isHovered.value = false,
      child: GestureDetector(
        key: const ValueKey('quick_settings_drag_handle'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: onVerticalDragStart,
        onVerticalDragUpdate: onVerticalDragUpdate,
        onVerticalDragEnd: onVerticalDragEnd,
        onVerticalDragCancel: onVerticalDragCancel,
        onDoubleTap: onDoubleTap,
        child: SizedBox(
          width: double.infinity,
          height: 36,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: isDragging ? handleSize.width + 10 : handleSize.width,
              height: handleSize.height,
              decoration: BoxDecoration(
                color: pillColor,
                borderRadius: BorderRadius.circular(handleSize.height / 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
