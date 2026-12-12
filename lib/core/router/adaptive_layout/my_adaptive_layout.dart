import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/router/adaptive_layout/shell_route_action.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/core/router/go_router/routing_config_notifier.dart';
import 'package:hiddify/features/stats/widget/side_bar_stats_overview.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const double _kCollapsedRailWidth = 80.0;
const double _kDefaultExpandedRailWidth = 256.0;
const double _kMinExpandedRailWidth = 180.0;
const double _kMaxExpandedRailWidth = 360.0;
const double _kCollapseSnapThreshold = 136.0;

class MyAdaptiveLayout extends HookConsumerWidget {
  const MyAdaptiveLayout({
    super.key,
    required this.navigationShell,
    required this.isMobileBreakpoint,
    required this.showProfilesAction,
    this.showProxiesAction = false,
  });
  // managed by go router(Shell Route)
  final StatefulNavigationShell navigationShell;
  final bool isMobileBreakpoint;
  final bool showProfilesAction;
  final bool showProxiesAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final hasSharedPrefs = ref.watch(sharedPreferencesProvider).hasValue;
    final persistedCollapsed = hasSharedPrefs ? ref.watch(Preferences.sidebarCollapsed) : null;
    final persistedWidth = hasSharedPrefs ? ref.watch(Preferences.sidebarWidth) : _kDefaultExpandedRailWidth;

    final localCollapsed = useState<bool?>(null);
    final localWidth = useState<double>(_kDefaultExpandedRailWidth);

    // Live drag overrides so dragging tracks the pointer at 120fps without writing SharedPreferences per frame.
    final dragCollapsed = useState<bool?>(null);
    final dragWidth = useState<double?>(null);
    final dragStartGlobalX = useRef<double>(0.0);
    final dragStartVisualWidth = useRef<double>(_kDefaultExpandedRailWidth);

    final baseCollapsed = hasSharedPrefs ? persistedCollapsed : localCollapsed.value;
    final baseWidth = (hasSharedPrefs ? persistedWidth : localWidth.value)
        .clamp(_kMinExpandedRailWidth, _kMaxExpandedRailWidth);

    final effectiveCollapsed = dragCollapsed.value ?? baseCollapsed;
    final expandedWidth = (dragWidth.value ?? baseWidth).clamp(_kMinExpandedRailWidth, _kMaxExpandedRailWidth);
    final isRailExtended = !(effectiveCollapsed ?? !Breakpoint(context).isDesktop());

    void commitSidebarState({required bool collapsed, double? width}) {
      if (hasSharedPrefs) {
        ref.read(Preferences.sidebarCollapsed.notifier).update(collapsed);
        if (width != null) {
          ref.read(Preferences.sidebarWidth.notifier).update(width);
        }
      } else {
        localCollapsed.value = collapsed;
        if (width != null) {
          localWidth.value = width;
        }
      }
    }

    void toggleSidebar() {
      dragCollapsed.value = null;
      dragWidth.value = null;
      commitSidebarState(collapsed: isRailExtended);
    }

    void handleDragStart(DragStartDetails details) {
      dragStartGlobalX.value = details.globalPosition.dx;
      dragStartVisualWidth.value = isRailExtended ? expandedWidth : _kCollapsedRailWidth;
      dragCollapsed.value = !isRailExtended;
      dragWidth.value = expandedWidth;
    }

    void handleDragUpdate(DragUpdateDetails details, {required bool isRtl}) {
      final signedDx = (details.globalPosition.dx - dragStartGlobalX.value) * (isRtl ? -1.0 : 1.0);
      final rawWidth = dragStartVisualWidth.value + signedDx;
      if (rawWidth < _kCollapseSnapThreshold) {
        dragCollapsed.value = true;
      } else {
        dragCollapsed.value = false;
        dragWidth.value = rawWidth.clamp(_kMinExpandedRailWidth, _kMaxExpandedRailWidth);
      }
    }

    void handleDragEnd() {
      final finalCollapsed = dragCollapsed.value;
      final finalWidth = dragWidth.value;
      dragCollapsed.value = null;
      dragWidth.value = null;
      if (finalCollapsed != null) {
        commitSidebarState(
          collapsed: finalCollapsed,
          width: finalCollapsed ? null : finalWidth?.clamp(_kMinExpandedRailWidth, _kMaxExpandedRailWidth),
        );
      }
    }

    void handleDragCancel() {
      dragCollapsed.value = null;
      dragWidth.value = null;
    }

    // focus switch management
    final primaryFocusHash = useState<int?>(null);
    final navScopeNode = useFocusScopeNode();
    useEffect(() {
      bool isArrowConsumingFocus(FocusNode? node) {
        final ctx = node?.context;
        if (ctx == null) return false;
        if (ctx.widget is EditableText || ctx.widget is Slider) return true;
        return ctx.findAncestorWidgetOfExactType<EditableText>() != null ||
            ctx.findAncestorWidgetOfExactType<Slider>() != null;
      }

      bool handler(KeyEvent event) {
        final arrows = isMobileBreakpoint ? KeyboardConst.verticalArrows : KeyboardConst.horizontalArrows;
        if (!arrows.contains(event.logicalKey)) return false;
        final currentFocus = FocusManager.instance.primaryFocus;
        // Never hijack arrow keys from text inputs, sliders, or overlays/dialogs.
        if (isArrowConsumingFocus(currentFocus)) return false;
        final focusCtx = currentFocus?.context;
        if (focusCtx != null && ModalRoute.of(focusCtx)?.isCurrent == false) return false;
        final inBranch = branchesScope.values.any((node) => node.hasFocus);
        final inNav = navScopeNode.hasFocus;
        if (!inBranch && !inNav) return false;

        if (event is KeyDownEvent) {
          primaryFocusHash.value = currentFocus.hashCode;
          return false;
        }
        if (event is KeyUpEvent) {
          if (primaryFocusHash.value == currentFocus.hashCode) {
            if (inBranch) {
              navScopeNode.requestFocus();
            } else if (inNav) {
              branchesScope[getNameOfBranch(
                    isMobileBreakpoint,
                    showProfilesAction,
                    navigationShell.currentIndex,
                    showProxiesAction: showProxiesAction,
                  )]
                  ?.requestFocus();
            }
          }
          primaryFocusHash.value = null;
        }
        return false;
      }

      HardwareKeyboard.instance.addHandler(handler);
      return () {
        HardwareKeyboard.instance.removeHandler(handler);
      };
    }, [isMobileBreakpoint, showProfilesAction, showProxiesAction, navigationShell.currentIndex]);
    // Owns the system back press for the whole shell.
    //
    // It has to sit here, on the visible shell, and nowhere else. A PopScope
    // inside a branch stays mounted after the user leaves that branch, and go
    // router then lets it answer presses meant for another branch, which locks
    // the back button for good (flutter/flutter#193098).
    //
    // canPop is always false so the platform always routes the press to us.
    // Otherwise Android closes the app without calling into Flutter at all, and
    // no callback of ours ever runs. A press that a branch can handle is popped
    // by go router before it reaches here, so this only sees presses at the
    // root of a branch.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final homeIndex = getIndexOfBranch(
          isMobileBreakpoint,
          showProfilesAction,
          'home',
          showProxiesAction: showProxiesAction,
        );
        if (navigationShell.currentIndex != homeIndex) {
          // on another branch: go home instead of closing the app
          navigationShell.goBranch(homeIndex);
        } else {
          // already home: this is the way out of the app
          SystemNavigator.pop();
        }
      },
      // Keeps the claim above alive on the platform side.
      //
      // Every branch navigator broadcasts whether it can handle a back press,
      // and the last broadcast wins. Popping a page inside a branch leaves it
      // reporting "cannot handle", which reaches Android and makes it close the
      // app on the next press without ever calling Flutter. The PopScope above
      // always handles the press, so that report is wrong: replace it.
      child: NotificationListener<NavigationNotification>(
        onNotification: (notification) {
          if (notification.canHandlePop) return false;
          const NavigationNotification(canHandlePop: true).dispatch(context);
          return true;
        },
        child: Material(
          child: Scaffold(
            body: isMobileBreakpoint
                ? navigationShell
                : Row(
                    children: [
                      FocusScope(
                        node: navScopeNode,
                        child: NavigationRail(
                          minWidth: _kCollapsedRailWidth,
                          minExtendedWidth: expandedWidth,
                          extended: isRailExtended,
                          labelType: NavigationRailLabelType.none,
                          destinations: _navRailDests(
                            _actions(t, showProfilesAction, isMobileBreakpoint, showProxiesAction: showProxiesAction),
                            showTooltip: !isRailExtended,
                            expandedWidth: expandedWidth,
                          ),
                          selectedIndex: navigationShell.currentIndex,
                          onDestinationSelected: (index) => _onTap(context, index),
                          trailing: Expanded(
                            child: _SidebarTrailing(
                              isExtended: isRailExtended,
                              expandedWidth: expandedWidth,
                              onToggle: toggleSidebar,
                            ),
                          ),
                        ),
                      ),
                      _SidebarResizeDivider(
                        isExtended: isRailExtended,
                        isDragging: dragCollapsed.value != null,
                        onTap: toggleSidebar,
                        onDragStart: handleDragStart,
                        onDragUpdate: handleDragUpdate,
                        onDragEnd: handleDragEnd,
                        onDragCancel: handleDragCancel,
                      ),
                      // Keeps the rail visible to screen readers (#2097).
                      //
                      // Every page route draws a modal barrier, and its
                      // BlockSemantics drops all the semantics painted before
                      // it, up to the nearest container. Without this boundary
                      // that reached the rail, so NVDA saw no sidebar at all
                      // (flutter/flutter#135656).
                      Expanded(child: Semantics(container: true, child: navigationShell)),
                    ],
                  ),
            bottomNavigationBar: isMobileBreakpoint
                ? Builder(
                    builder: (context) {
                      final mobileActions = _actions(
                        t,
                        showProfilesAction,
                        isMobileBreakpoint,
                        showProxiesAction: showProxiesAction,
                      );
                      return FocusScope(
                        node: navScopeNode,
                        child: NavigationBar(
                          selectedIndex: navigationShell.currentIndex < mobileActions.length
                              ? navigationShell.currentIndex
                              : 0,
                          destinations: _navDests(mobileActions),
                          onDestinationSelected: (index) => _onTap(context, index),
                        ),
                      );
                    },
                  )
                : null,
          ),
        ),
      ),
    );
  }

  // shell route action onTap
  void _onTap(BuildContext context, int index) {
    navigationShell.goBranch(index, initialLocation: index == navigationShell.currentIndex);
  }

  List<ShellRouteAction> _actions(
    Translations t,
    bool showProfilesAction,
    bool isMobileBreakpoint, {
    bool showProxiesAction = false,
  }) => [
    ShellRouteAction(Icons.power_settings_new_rounded, t.pages.home.title),
    if (showProxiesAction) ShellRouteAction(Icons.bolt_rounded, t.pages.proxies.title),
    if (showProfilesAction && !isMobileBreakpoint) ShellRouteAction(Icons.view_list_rounded, t.pages.profiles.title),
    ShellRouteAction(Icons.settings_rounded, t.pages.settings.title),
    if (!isMobileBreakpoint) ShellRouteAction(Icons.description_rounded, t.pages.logs.title),
    if (!isMobileBreakpoint) ShellRouteAction(Icons.info_rounded, t.pages.about.title),
  ];

  List<NavigationDestination> _navDests(List<ShellRouteAction> actions) =>
      actions.map((e) => NavigationDestination(icon: Icon(e.icon), label: e.title)).toList();

  List<NavigationRailDestination> _navRailDests(
    List<ShellRouteAction> actions, {
    required bool showTooltip,
    required double expandedWidth,
  }) {
    final maxLabelWidth = (expandedWidth - _kCollapsedRailWidth - 16.0).clamp(48.0, double.infinity);
    return actions
        .map(
          (e) => NavigationRailDestination(
            icon: showTooltip
                ? Tooltip(
                    message: e.title,
                    excludeFromSemantics: true,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Icon(e.icon),
                  )
                : Icon(e.icon),
            label: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth),
              child: Text(
                e.title,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        )
        .toList();
  }
}

class _SidebarResizeDivider extends HookWidget {
  const _SidebarResizeDivider({
    required this.isExtended,
    required this.isDragging,
    required this.onTap,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
  });

  final bool isExtended;
  final bool isDragging;
  final VoidCallback onTap;
  final GestureDragStartCallback onDragStart;
  final void Function(DragUpdateDetails details, {required bool isRtl}) onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onDragCancel;

  @override
  Widget build(BuildContext context) {
    final isHovered = useState(false);
    final active = isHovered.value || isDragging;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final materialLoc = MaterialLocalizations.of(context);
    final hint = isExtended ? materialLoc.expandedIconTapHint : materialLoc.collapsedIconTapHint;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    final lineColor = active
        ? scheme.primary.withValues(alpha: 0.75)
        : scheme.outlineVariant.withValues(alpha: 0.45);
    final handleColor = scheme.primary;

    return Semantics(
      key: const ValueKey("sidebar_resize_divider"),
      button: true,
      label: hint,
      child: Tooltip(
        message: hint,
        excludeFromSemantics: true,
        waitDuration: const Duration(milliseconds: 500),
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeLeftRight,
          onEnter: (_) => isHovered.value = true,
          onExit: (_) => isHovered.value = false,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onTap: onTap,
            onHorizontalDragStart: onDragStart,
            onHorizontalDragUpdate: (details) => onDragUpdate(details, isRtl: isRtl),
            onHorizontalDragEnd: (_) => onDragEnd(),
            onHorizontalDragCancel: onDragCancel,
            child: SizedBox(
              width: 8,
              height: double.infinity,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: active ? 2 : 1,
                    height: double.infinity,
                    color: lineColor,
                  ),
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 140),
                    opacity: active ? 1.0 : 0.0,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: active ? 5 : 3,
                      height: active ? 40 : 28,
                      decoration: BoxDecoration(
                        color: handleColor,
                        borderRadius: BorderRadius.circular(3),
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
  }
}

class _SidebarTrailing extends StatelessWidget {
  const _SidebarTrailing({
    required this.isExtended,
    required this.expandedWidth,
    required this.onToggle,
  });

  final bool isExtended;
  final double expandedWidth;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final animation = NavigationRail.extendedAnimation(context);
    final materialLoc = MaterialLocalizations.of(context);
    final collapseHint = materialLoc.expandedIconTapHint;
    final expandHint = materialLoc.collapsedIconTapHint;
    final activeHint = isExtended ? collapseHint : expandHint;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final toggleIcon = isExtended
        ? (isRtl ? Icons.keyboard_double_arrow_right_rounded : Icons.keyboard_double_arrow_left_rounded)
        : (isRtl ? Icons.keyboard_double_arrow_left_rounded : Icons.keyboard_double_arrow_right_rounded);
    final theme = Theme.of(context);
    final fgColor = theme.colorScheme.onSurfaceVariant;

    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        final width = lerpDouble(_kCollapsedRailWidth, expandedWidth, t)!;
        final contentOpacity = Curves.easeOut.transform(((t - 0.35) / 0.65).clamp(0.0, 1.0));

        return SizedBox(
          width: width,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (t > 0.0)
                Flexible(
                  child: ClipRect(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      heightFactor: t,
                      widthFactor: t,
                      child: Opacity(
                        opacity: contentOpacity,
                        child: SizedBox(width: expandedWidth, child: const SideBarStatsOverview()),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Semantics(
                  key: const ValueKey("sidebar_collapse_button"),
                  button: true,
                  label: activeHint,
                  child: Tooltip(
                    message: activeHint,
                    excludeFromSemantics: true,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: const BorderRadius.all(Radius.circular(22)),
                        onTap: onToggle,
                        child: SizedBox(
                          width: width - 24,
                          height: 44,
                          child: ClipRect(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 56,
                                  height: 44,
                                  child: Center(
                                    child: Icon(toggleIcon, size: 22, color: fgColor),
                                  ),
                                ),
                                if (t > 0.0)
                                  Flexible(
                                    child: Align(
                                      alignment: AlignmentDirectional.centerStart,
                                      widthFactor: t,
                                      heightFactor: 1.0,
                                      child: Opacity(
                                        opacity: contentOpacity,
                                        child: Padding(
                                          padding: const EdgeInsetsDirectional.only(start: 12, end: 16),
                                          child: Text(
                                            collapseHint,
                                            maxLines: 1,
                                            softWrap: false,
                                            overflow: TextOverflow.clip,
                                            style: theme.textTheme.labelLarge?.copyWith(color: fgColor),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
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
