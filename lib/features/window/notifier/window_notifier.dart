import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/widget/ambient_motion.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

part 'window_notifier.g.dart';

const minimumWindowSize = Size(368, 500);
const defaultWindowSize = Size(780, 560);
const maxStartupScreenFraction = 0.75;

/// Clamps a saved window [savedSize] to `[minimumWindowSize .. screenSize * 0.75]`.
Size clampStartupWindowSize(Size savedSize, Size? screenSize) {
  var width = savedSize.width;
  var height = savedSize.height;

  if (screenSize != null && screenSize.width > 0 && screenSize.height > 0) {
    final maxW = math.max(minimumWindowSize.width, screenSize.width * maxStartupScreenFraction);
    final maxH = math.max(minimumWindowSize.height, screenSize.height * maxStartupScreenFraction);
    width = width.clamp(minimumWindowSize.width, maxW);
    height = height.clamp(minimumWindowSize.height, maxH);
  } else {
    width = math.max(minimumWindowSize.width, width);
    height = math.max(minimumWindowSize.height, height);
  }

  return Size(width.roundToDouble(), height.roundToDouble());
}

/// Resolves the cold-startup window size: keeps user-adjusted dimensions while capping them to at
/// most [maxStartupScreenFraction] (75%) of the target display's visible area and never below
/// [minimumWindowSize].
Size resolveStartupWindowSize(
  Size savedSize,
  Iterable<Display> displays, {
  Offset? savedPosition,
}) {
  Display? targetDisplay;
  if (savedPosition != null) {
    for (final d in displays) {
      final pos = d.visiblePosition;
      final sz = d.visibleSize ?? d.size;
      if (pos != null && (pos & sz).contains(savedPosition)) {
        targetDisplay = d;
        break;
      }
    }
  }
  targetDisplay ??= displays.firstOrNull;
  return clampStartupWindowSize(savedSize, targetDisplay?.visibleSize ?? targetDisplay?.size);
}

@Riverpod(keepAlive: true)
class WindowNotifier extends _$WindowNotifier with AppLogger {
  Future<void>? _exitCleanupFuture;
  bool _exiting = false;

  @override
  Future<void> build() async {
    if (!PlatformUtils.isDesktop) return;

    // Intercept OS-level quit requests (macOS Cmd+Q, menu bar Quit, Dock Quit, session logout)
    // so active proxy/tunnel connections and the core helper shut down cleanly before exit.
    final exitListener = AppLifecycleListener(onExitRequested: _onExitRequested);
    ref.onDispose(exitListener.dispose);

    await windowManager.ensureInitialized();
    if (Platform.isWindows) {
      // Windows ends the session, or a setup closes the app to update it (hiddify-app#2573): the
      // window is often hidden in the tray, and the setup waits for the app to exit.
      const MethodChannel('com.hiddify.app/session').setMethodCallHandler((call) async {
        if (call.method != 'endSession') return;
        loggy.info("windows ends the session, exiting");
        await exit();
      });
    }
    await initWindowState();
  }

  Future<void> saveWindowState() async {
    if (await windowManager.isMaximized()) {
      if (!ref.read(Preferences.windowMaximized)) {
        await ref.read(Preferences.windowMaximized.notifier).update(true);
      }
    } else {
      final size = await windowManager.getSize();
      final position = await windowManager.getPosition();

      if (ref.read(Preferences.windowMaximized)) {
        await ref.read(Preferences.windowMaximized.notifier).update(false);
      }
      if (ref.read(Preferences.windowSize) != size) {
        await ref.read(Preferences.windowSize.notifier).update(size);
      }
      if (ref.read(Preferences.windowPosition) != position) {
        await ref.read(Preferences.windowPosition.notifier).update(position);
      }
    }
  }

  Future<void> initWindowState() async {
    final wasMaximized = ref.read(Preferences.windowMaximized);
    if (wasMaximized) {
      // Never auto-maximize or go fullscreen on cold startup; start as a normal bounded window.
      await ref.read(Preferences.windowMaximized.notifier).update(false);
    }

    final displays = await screenRetriever.getAllDisplays().catchError((Object e) {
      loggy.warning("failed to query displays on startup", e);
      return <Display>[];
    });

    final rawSize = ref.read(Preferences.windowSize);
    final rawPosition = ref.read(Preferences.windowPosition);
    final size = resolveStartupWindowSize(rawSize, displays, savedPosition: rawPosition);
    if (size != rawSize) {
      await ref.read(Preferences.windowSize.notifier).update(size);
    }
    loggy.debug("window state. size: $size (saved: $rawSize, wasMaximized: $wasMaximized)");

    final isWindowVisible = !wasMaximized &&
        rawPosition != null &&
        _isRectVisibleOnDisplays(rawPosition & size, displays);
    loggy.debug("window state. position: ${isWindowVisible ? rawPosition : "centered"}");
    final silentStart = ref.read(Preferences.silentStart);
    loggy.debug("window state. silent start: ${silentStart ? "Enabled" : "Disabled"}");

    await windowManager.waitUntilReadyToShow(
      WindowOptions(size: size, center: !isWindowVisible, minimumSize: minimumWindowSize),
    );
    if (isWindowVisible) {
      await windowManager.setPosition(rawPosition);
      loggy.debug("restoring window to position: $rawPosition");
    } else {
      loggy.debug("centering window on startup");
    }
    if (!silentStart) {
      // this notifier itself: Riverpod 3 does not let a provider read its own provider
      await show(focus: false);
      loggy.debug("showing app window on start");
    } else {
      seeWindow(hidden: true);
      loggy.debug("silent start, remain hidden accessible via tray");
    }
  }

  bool _isRectVisibleOnDisplays(Rect windowRect, Iterable<Display> displays, {double tolerance = 10.0}) {
    for (final display in displays) {
      if (display.visiblePosition == null || display.visibleSize == null) {
        continue;
      }
      final Rect monitorRect = display.visiblePosition! & display.visibleSize!;
      if (windowRect.left >= (monitorRect.left - tolerance) &&
          windowRect.top >= (monitorRect.top - tolerance) &&
          windowRect.right <= (monitorRect.right + tolerance) &&
          windowRect.bottom <= (monitorRect.bottom + tolerance)) {
        return true;
      }
    }
    return false;
  }

  Future<void> show({bool focus = true}) async {
    seeWindow(hidden: false);
    await windowManager.show();
    if (focus) await windowManager.focus();
    if (Platform.isMacOS) {
      await windowManager.setSkipTaskbar(false);
    }
  }

  Future<void> hide() async {
    // nothing moves from now on, without waiting for the engine to report the window hidden
    seeWindow(hidden: true);
    await windowManager.hide();
    if (Platform.isMacOS) {
      await windowManager.setSkipTaskbar(true);
    }
  }

  Future<void> showOrHide() async {
    if (await windowManager.isVisible()) {
      await hide();
    } else {
      await show();
    }
  }

  Future<AppExitResponse> _onExitRequested() async {
    loggy.info("system requested application exit");
    await _cleanupBeforeExit();
    return AppExitResponse.exit;
  }

  Future<void> _cleanupBeforeExit() => _exitCleanupFuture ??= _performCleanupBeforeExit();

  Future<void> _performCleanupBeforeExit() async {
    ref.read(firewallNotifierProvider.notifier).markAppExiting();
    await windowManager.setPreventClose(false).catchError((Object e) {
      loggy.debug("error clearing preventClose on quit: $e");
    });
    final persistsAfterExit = ref.read(hiddifyCoreServiceProvider).core.persistsAfterAppExit;
    // A system VPN belongs to macOS and remains connected after the UI quits.
    // The Disconnect action still explicitly stops it and disables on demand.
    if (!persistsAfterExit) {
      await ref
          .read(connectionNotifierProvider.notifier)
          .abortConnection()
          .timeout(const Duration(seconds: 3))
          .catchError((Object e) {
            loggy.warning("error aborting connection on quit", e);
          });
    }
    // The core runs in a process of its own: it stops now, restoring the system proxy, instead of
    // when it notices the app is gone (an AppImage's files vanish as soon as the app exits).
    await ref
        .read(hiddifyCoreServiceProvider)
        .core
        .shutdown()
        .timeout(const Duration(seconds: 3))
        .catchError((Object e) {
          loggy.warning("error stopping the core on quit", e);
        });
    await ref
        .read(firewallNotifierProvider.notifier)
        .prepareForAppExit(persistsTunnelAfterExit: persistsAfterExit)
        .timeout(const Duration(seconds: 3))
        .catchError((Object e) {
          loggy.warning("error cleaning up firewall on quit", e);
        });
    await trayManager.destroy().catchError((Object e) {
      loggy.debug("error destroying tray on quit: $e");
    });
  }

  Future<void> exit() async {
    if (_exiting) {
      await _exitCleanupFuture;
      return;
    }
    _exiting = true;
    loggy.info("exiting application");
    await _cleanupBeforeExit();
    await ServicesBinding.instance.exitApplication(AppExitType.required);
    await windowManager.destroy();
  }
}
