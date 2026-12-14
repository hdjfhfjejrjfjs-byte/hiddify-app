import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartx/dartx_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/utils/proxy_secret.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_mode.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/connection/data/connection_data_providers.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/model/timed_domain_bypass.dart';
import 'package:hiddify/features/firewall/notifier/timed_domain_bypass_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/singbox/model/singbox_config_option.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:json_path/json_path.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'config_option_notifier.g.dart';

@Riverpod(keepAlive: true)
class ConfigOptionNotifier extends _$ConfigOptionNotifier with AppLogger {
  @override
  Future<bool> build() async {
    final serviceRunning = ref.watch(serviceRunningProvider);
    ref.onDispose(() => _debounceTimer?.cancel());

    if (serviceRunning) {
      _lastRawOptions ??= ref.read(ConfigOptions.singboxConfigOptions);
    } else {
      _lastRawOptions = null;
      _pendingSplitTunnelRestart = false;
    }

    // If options changed while the tunnel was still in `Connecting`, apply them as soon as
    // `serviceRunning` flips to true.
    if (serviceRunning && (_pendingOptions != null || _pendingSplitTunnelRestart)) {
      _scheduleApply();
    }

    ref.listen(ConfigOptions.singboxConfigOptions, (previous, next) {
      if (previous == null || next == previous) return;
      _pendingOptions = next;
      if (!ref.read(serviceRunningProvider)) return;
      _scheduleApply();
    }, fireImmediately: true);

    if (PlatformUtils.isAndroid) {
      void onAndroidSplitTunnelChanged() {
        if (!ref.read(serviceRunningProvider)) return;
        ref.read(hiddifyCoreServiceProvider).core.requestTunnelRestart();
        _pendingSplitTunnelRestart = true;
        _pendingOptions ??= ref.read(ConfigOptions.singboxConfigOptions);
        _scheduleApply();
      }

      ref.listen<bool>(Preferences.perAppProxyEnabled, (prev, next) {
        if (prev != null && prev != next) onAndroidSplitTunnelChanged();
      });
      ref.listen<AppProxyMode>(Preferences.perAppProxyMode, (prev, next) {
        if (prev != null && prev != next) onAndroidSplitTunnelChanged();
      });
      ref.listen<List<String>>(Preferences.includeApps, (prev, next) {
        if (prev != null && !listEquals(prev, next)) onAndroidSplitTunnelChanged();
      });
      ref.listen<List<String>>(Preferences.excludeApps, (prev, next) {
        if (prev != null && !listEquals(prev, next)) onAndroidSplitTunnelChanged();
      });
    }

    return false;
  }

  Timer? _debounceTimer;
  SingboxConfigOption? _pendingOptions;
  SingboxConfigOption? _lastRawOptions;
  bool _pendingSplitTunnelRestart = false;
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
    final baseline = _lastRawOptions ?? ref.read(connectionRepositoryProvider).configOptionsSnapshot;
    if (_pendingOptions == null && latest != baseline) {
      _pendingOptions = latest;
    }
    if (_activeApplyFuture != null) {
      await _activeApplyFuture;
    }
    if ((_pendingOptions != null || _pendingSplitTunnelRestart) && ref.read(serviceRunningProvider)) {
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
      while ((_pendingOptions != null || _pendingSplitTunnelRestart) && ref.read(serviceRunningProvider)) {
        final SingboxConfigOption next = _pendingOptions ?? ref.read(ConfigOptions.singboxConfigOptions);
        _pendingOptions = null;
        final splitRestart = _pendingSplitTunnelRestart;
        _pendingSplitTunnelRestart = false;

        final repo = ref.read(connectionRepositoryProvider);
        var serviceSingboxOptions = repo.configOptionsSnapshot;
        if (serviceSingboxOptions == null) {
          final activeProfile = await ref.read(activeProfileProvider.future);
          serviceSingboxOptions = await repo.ensureSnapshotForRunningTunnel(activeProfile);
          if (!ref.read(serviceRunningProvider)) break;
        }
        final baseline = _lastRawOptions ?? serviceSingboxOptions;
        if (!splitRestart && baseline != null && next == baseline) {
          _lastRawOptions = next;
          continue;
        }

        // If ONLY `blocklist` changed and `BlocklistNotifier` already pushed (or is pushing) it
        // live via `PUT /blocklist`, wait for the in-flight live push before deciding to reload.
        if (!splitRestart &&
            baseline != null &&
            jsonEncode(baseline.copyWith(blocklist: next.blocklist).toJson()) ==
                jsonEncode(next.toJson())) {
          final blocklistNotifier = ref.read(blocklistNotifierProvider.notifier);
          await blocklistNotifier.waitForPendingLiveSync();
          if (blocklistNotifier.wasLivePushed(next.blocklist)) {
            _lastRawOptions = next;
            if (serviceSingboxOptions != null) {
              repo.updateConfigOptionsSnapshot(serviceSingboxOptions.copyWith(blocklist: next.blocklist));
            }
            state = const AsyncData(false);
            continue;
          }
        }

        // router mode readies the system (IP forwarding) only when the core starts, so a change
        // between it and VPN mode, the same TUN, is a reconnect too, never a hot reload
        if (!splitRestart &&
            baseline != null &&
            (baseline.enableTun != next.enableTun || baseline.routerMode != next.routerMode)) {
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
        _lastRawOptions = next;
        state = const AsyncData(false);
      }
    } finally {
      _applying = false;
      if ((_pendingOptions != null || _pendingSplitTunnelRestart) && ref.read(serviceRunningProvider)) {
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
      final options = ref.read(ConfigOptions.rawSingboxConfigOptions);
      final prefs = ref.read(sharedPreferencesProvider).value;
      final hasCustomUrlTestInterval = prefs?.containsKey('url-test-interval') ?? false;
      Map map = <String, dynamic>{
        ...options.toJson(),
        'service-mode': ref.read(ConfigOptions.serviceMode).key,
        'block-quic': ref.read(ConfigOptions.blockQuic).key,
        'upload-test-size': ref.read(ConfigOptions.uploadTestSize),
        'upload-test-limit': ref.read(ConfigOptions.uploadTestLimit),
        'speed-test-direction': ref.read(ConfigOptions.speedTestDirection).name,
      };
      final savedTimedDomains = ref.read(timedDomainHistoryProvider);
      if (savedTimedDomains.isNotEmpty) {
        map['firewall-timed-domains'] = savedTimedDomains.map((e) => e.toJson()).toList(growable: false);
      }
      if (!hasCustomUrlTestInterval) {
        map.remove('url-test-interval');
      }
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
      if (map.containsKey('block-quic') && map['block-quic'] == null) {
        await ref.read(ConfigOptions.blockQuic.notifier).reset();
      }
      if (map['unblocker'] case final Map unblockerMap) {
        if (unblockerMap['warp'] case final Map warpMap) {
          if (warpMap.containsKey('scanner') && warpMap['scanner'] == null) {
            await ref.read(ConfigOptions.unblockerWarpScanner.notifier).reset();
          }
          if (warpMap.containsKey('masque') && warpMap['masque'] == null) {
            await ref.read(ConfigOptions.unblockerWarpMasque.notifier).reset();
          }
          if (warpMap.containsKey('awg') && warpMap['awg'] == null) {
            await ref.read(ConfigOptions.unblockerWarpAwg.notifier).reset();
          }
        }
      }
      for (final option in ConfigOptions.preferences.entries) {
        final query = option.key.split('.').map((e) => '["$e"]').join();
        final res = JsonPath('\$$query').read(map).firstOrNull;
        if (res?.value case final value?) {
          try {
            final Object normalizedValue;
            if (option.key == 'block-quic' && value is bool) {
              normalizedValue = value ? BlockQuicMode.on.key : BlockQuicMode.off.key;
            } else if (value is Map || value is List) {
              normalizedValue = jsonEncode(value);
            } else {
              normalizedValue = value;
            }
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
      if (map['firewall-timed-domains'] case final List rawSavedDomains) {
        final imported = <TimedDomainSavedRecord>[];
        for (final item in rawSavedDomains) {
          if (item is Map) {
            final record = TimedDomainSavedRecord.fromJson(Map<String, dynamic>.from(item));
            if (record != null) imported.add(record);
          }
        }
        if (imported.isNotEmpty) {
          await ref.read(timedDomainHistoryProvider.notifier).importRecords(imported);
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
    await ref.read(ConfigOptions.lanSharingPassword.notifier).update(generateProxySecret());
  }
}
