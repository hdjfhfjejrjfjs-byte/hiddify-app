import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartx/dartx_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/connection/data/connection_data_providers.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/singbox/model/singbox_config_option.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:json_path/json_path.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'config_option_notifier.g.dart';

@Riverpod(keepAlive: true)
class ConfigOptionNotifier extends _$ConfigOptionNotifier with AppLogger {
  @override
  Future<bool> build() async {
    final serviceRunning = ref.watch(serviceRunningProvider);
    ref.onDispose(() => _debounceTimer?.cancel());

    // If options changed while the tunnel was still in `Connecting`, apply them as soon as
    // `serviceRunning` flips to true.
    if (serviceRunning && _pendingOptions != null) {
      _scheduleApply();
    }

    ref.listen(ConfigOptions.singboxConfigOptions, (previous, next) {
      if (previous == null || next == previous) return;
      _pendingOptions = next;
      if (!ref.read(serviceRunningProvider)) return;
      _scheduleApply();
    }, fireImmediately: true);
    return false;
  }

  Timer? _debounceTimer;
  SingboxConfigOption? _pendingOptions;
  bool _applying = false;
  Future<void>? _activeApplyFuture;

  void _scheduleApply() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 60), () {
      unawaited(_runApply());
    });
  }

  /// Flushes any debounced config option change immediately and awaits the core reload/reconnect.
  /// Used by quick IP/domain blocklist actions so the new reject rule is active in the core
  /// before existing sockets are torn down (eliminating the 60ms reconnect race window).
  Future<void> flushPendingApply() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (!ref.read(serviceRunningProvider)) return;
    final latest = ref.read(ConfigOptions.singboxConfigOptions);
    final applied = ref.read(connectionRepositoryProvider).configOptionsSnapshot;
    if (_pendingOptions == null && latest != applied) {
      _pendingOptions = latest;
    }
    if (_activeApplyFuture != null) {
      await _activeApplyFuture;
    }
    if (_pendingOptions != null && ref.read(serviceRunningProvider)) {
      await _runApply();
    }
  }

  Future<void> _runApply() {
    final existing = _activeApplyFuture;
    if (existing != null) return existing;
    final fut = _applyPendingOptions();
    _activeApplyFuture = fut;
    fut.whenComplete(() {
      if (identical(_activeApplyFuture, fut)) {
        _activeApplyFuture = null;
      }
    });
    return fut;
  }

  Future<void> _applyPendingOptions() async {
    if (_applying) return;
    _applying = true;
    try {
      while (_pendingOptions != null && ref.read(serviceRunningProvider)) {
        final next = _pendingOptions!;
        _pendingOptions = null;
        // Read on every iteration: a hot reload keeps the status connected, so this
        // notifier is not rebuilt, and a snapshot taken earlier would go stale.
        final serviceSingboxOptions = ref.read(connectionRepositoryProvider).configOptionsSnapshot;
        if (next == serviceSingboxOptions) continue;

        // If ONLY `blocklist` changed and `BlocklistNotifier` already pushed it live via
        // `PUT /blocklist`, skip full config hot-reload/reconnect and just sync our snapshot.
        if (serviceSingboxOptions != null &&
            jsonEncode(serviceSingboxOptions.copyWith(blocklist: next.blocklist).toJson()) ==
                jsonEncode(next.toJson()) &&
            ref.read(blocklistNotifierProvider.notifier).wasLivePushed(next.blocklist)) {
          ref.read(connectionRepositoryProvider).updateConfigOptionsSnapshot(next);
          state = const AsyncData(false);
          continue;
        }

        // router mode readies the system (IP forwarding) only when the core starts, so a change
        // between it and VPN mode, the same TUN, is a reconnect too, never a hot reload
        if (serviceSingboxOptions?.enableTun != next.enableTun ||
            serviceSingboxOptions?.routerMode != next.routerMode) {
          loggy.debug("tun or router mode changed, reconnecting");
          final connection = ref.read(connectionNotifierProvider.notifier);
          await connection.toggleConnection();
          // The first toggle returns when the stop is sent; the status becomes Disconnected a
          // little later, through the status stream. A toggle before that finds Disconnecting
          // and does nothing, so the connection never came back: on Windows and Linux, where
          // the stop also tears down the admin service, VPN ↔ proxy modes always lost that race.
          await _untilDisconnected();
          await connection.toggleConnection();
        } else {
          final activeProfile = await ref.read(activeProfileProvider.future);
          await ref.read(connectionNotifierProvider.notifier).reconnect(activeProfile);
        }
        state = const AsyncData(false);
      }
    } finally {
      _applying = false;
      if (_pendingOptions != null && ref.read(serviceRunningProvider)) {
        _scheduleApply();
      }
    }
  }

  /// Waits for the connection to report Disconnected (or a failure), at most [_stopWait].
  Future<void> _untilDisconnected() async {
    final deadline = DateTime.now().add(_stopWait);
    while (DateTime.now().isBefore(deadline)) {
      final status = ref.read(connectionNotifierProvider);
      if (status is AsyncError || status.value is Disconnected) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    loggy.warning("the core did not report disconnected within $_stopWait; connecting anyway");
  }

  /// Longer than the stop's own bounds (12 s for a managed core), so a stop that gives up still
  /// reports first.
  static const _stopWait = Duration(seconds: 15);

  Future<String?> _exportJson(bool excludePrivate) async {
    try {
      final options = ref.read(ConfigOptions.singboxConfigOptions);
      Map map = <String, dynamic>{
        ...options.toJson(),
        'service-mode': ref.read(ConfigOptions.serviceMode).key,
      };
      if (excludePrivate) {
        for (final key in ConfigOptions.privatePreferencesKeys) {
          final query = key.split('.').map((e) => '["$e"]').join();
          final res = JsonPath('\$$query').read(map).firstOrNull;
          if (res != null) {
            map = res.pointer.remove(map)! as Map;
          }
        }
      }
      const encoder = JsonEncoder.withIndent('  ');
      return encoder.convert(map);
    } catch (e, st) {
      loggy.warning("error creating config options json", e, st);
      return null;
    }
  }

  Future<bool> exportJsonClipboard({bool excludePrivate = true}) async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final json = await _exportJson(excludePrivate);
      if (json == null) return false;
      await Clipboard.setData(ClipboardData(text: json));
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.clipboard.success);
      return true;
    } on PlatformException {
      ref.read(inAppNotificationControllerProvider).showInfoToast(t.common.msg.export.clipboard.contentTooLarge);
      return false;
    } catch (e, st) {
      loggy.warning("error exporting config options to clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.export.clipboard.failure);
      return false;
    }
  }

  Future<bool> exportJsonFile({bool excludePrivate = true}) async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final json = await _exportJson(excludePrivate);
      if (json == null) return false;
      final bytes = utf8.encode(json);
      final outputFile = await FilePicker.platform.saveFile(fileName: 'options.json', bytes: bytes);
      if (outputFile == null) return false;
      if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
        await File(outputFile).writeAsBytes(bytes);
      }
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.file.success);
      return true;
    } catch (e, st) {
      loggy.warning("error exporting config options to json file", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.export.file.failure);
      return false;
    }
  }

  Future<void> _importJson(String input) async {
    if (jsonDecode(input) case final Map<String, dynamic> map) {
      for (final option in ConfigOptions.preferences.entries) {
        final query = option.key.split('.').map((e) => '["$e"]').join();
        final res = JsonPath('\$$query').read(map).firstOrNull;
        if (res?.value case final value?) {
          try {
            final normalizedValue = value is Map || value is List ? jsonEncode(value) : value;
            await ref.read(option.value.notifier).updateRaw(normalizedValue);
            if (option.key == 'extra-security.mode' && value is String) {
              if (WarpTunnel.values.any((t) => t.key == value)) {
                await ref.read(ConfigOptions.extraSecurityWarpTunnel.notifier).updateRaw(value);
              }
            } else if (option.key == 'unblocker.mode' && value is String) {
              if (WarpTunnel.values.any((t) => t.key == value)) {
                await ref.read(ConfigOptions.unblockerWarpTunnel.notifier).updateRaw(value);
              }
            }
          } catch (e) {
            loggy.debug("error updating [${option.key}]: $e", e);
          }
        }
      }
      if (!map.containsKey('service-mode')) {
        if (map['router-mode'] == true) {
          await ref.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.router);
        } else if (map['enable-tun'] == true) {
          await ref.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.tun);
        } else if (map['set-system-proxy'] == true) {
          await ref.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.systemProxy);
        } else if (map['enable-tun'] == false && map['set-system-proxy'] == false) {
          await ref.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.proxy);
        }
      }
    }
  }

  Future<bool> importFromClipboard() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final input = await Clipboard.getData(Clipboard.kTextPlain).then((value) => value?.text);
      if (input == null) return false;
      await _importJson(input);
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing config options from clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<bool> importFromJsonFile() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final picked = (await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      ))?.files.singleOrNull;
      if (picked == null) return false;
      final bytes = picked.bytes ?? await File(picked.path!).readAsBytes();
      await _importJson(utf8.decode(bytes));
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing config options from json file", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<void> resetOption() async {
    for (final option in ConfigOptions.preferences.values) {
      await ref.read(option.notifier).reset();
    }
    ref.invalidateSelf();
  }
}
