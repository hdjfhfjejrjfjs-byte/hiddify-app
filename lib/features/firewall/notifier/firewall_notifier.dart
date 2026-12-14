import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/notifier/timed_domain_bypass_notifier.dart';
import 'package:hiddify/features/profile/data/profile_data_providers.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/core_interface/core_process.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/singbox/model/core_status.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final firewallNotifierProvider = NotifierProvider<FirewallNotifier, FirewallStatus>(
  FirewallNotifier.new,
);

/// Reactive single-flight state-machine controller synchronizing Hiddify's connection lifecycle,
/// active profile endpoints (with pre-connect DNS resolution), and user preferences with the Rust
/// `hiddify-firewall` engine and OS tunnel lockdown APIs.
class FirewallNotifier extends Notifier<FirewallStatus> with AppLogger {
  static const _androidPlatformChannel = MethodChannel('com.hiddify.app/platform');

  final List<Future<void> Function()> _exclusiveQueue = <Future<void> Function()>[];
  Completer<FirewallStatus>? _pendingCompleter;
  bool _pendingElevate = false;
  bool _pendingForce = false;
  Future<void>? _drainLoopFuture;

  bool _suppressAutoSync = false;
  bool _wasConnectedInSession = false;
  bool _connectPreparing = false;
  bool _nextConnectAllowElevation = true;
  bool _appExiting = false;

  String? _cachedProfileId;
  List<String> _cachedResolvedEndpoints = const <String>[];
  FirewallPolicyInput? _lastAppliedPolicy;

  @override
  FirewallStatus build() {
    final mode = ref.read(FirewallPreferences.mode);
    final useAppleNe = _usesAppleNetworkExtension();
    final isDesktopHost = PlatformUtils.isDesktop && !useAppleNe;

    // Seed `_wasConnectedInSession` if connection is already running when notifier initializes
    final initialConn = ref.read(connectionNotifierProvider).value;
    if (initialConn is Connected ||
        initialConn is HotReloading ||
        initialConn is Waiting ||
        initialConn is NoAvailableProxies) {
      _wasConnectedInSession = true;
    }

    void triggerAutoSync() {
      if (_suppressAutoSync || _appExiting) return;
      unawaited(_enqueueSync());
    }

    ref.listen(FirewallPreferences.mode, (_, _) {
      unawaited(_syncNativeKillSwitchPrefs());
      triggerAutoSync();
    });
    ref.listen(FirewallPreferences.allowLan, (_, _) {
      unawaited(_syncNativeKillSwitchPrefs());
      triggerAutoSync();
    });
    ref.listen(FirewallPreferences.holdToStop, (_, _) {
      unawaited(_syncNativeKillSwitchPrefs());
    });
    ref.listen(FirewallPreferences.blockIpv6, (_, _) => triggerAutoSync());
    ref.listen(FirewallPreferences.dnsLeakProtection, (_, _) => triggerAutoSync());
    ref.listen(FirewallPreferences.allowedCidrs, (_, _) => triggerAutoSync());
    ref.listen(
      timedDomainBypassProvider.select(collectTimedBypassResolvedIps),
      (prev, next) {
        if (listEquals(prev, next)) return;
        if (!ref.read(FirewallPreferences.mode).isEnabled) return;
        triggerAutoSync();
      },
    );
    ref.listen(FirewallPreferences.allowedDns, (_, _) => triggerAutoSync());
    ref.listen(FirewallPreferences.blockedCidrs, (_, _) => triggerAutoSync());
    ref.listen(
      blocklistNotifierProvider.select((s) => s.enabledIpCidrs),
      (prev, next) {
        if (listEquals(prev, next)) return;
        // Only sync OS host firewall automatically when KillSwitch (Soft or Strict) is enabled;
        // never force-prompt administrator elevation when KillSwitch is Off.
        if (!ref.read(FirewallPreferences.mode).isEnabled) return;
        triggerAutoSync();
      },
    );
    ref.listen(ConfigOptions.serviceMode, (_, _) => triggerAutoSync());
    ref.listen(ConfigOptions.mixedPort, (_, _) => triggerAutoSync());
    ref.listen(Preferences.startedByUser, (_, _) => triggerAutoSync());

    ref.listen(
      activeProfileProvider.select((s) => (s.asData?.value?.id, s.asData?.value?.lastUpdate)),
      (prev, next) {
        if (prev != next) {
          if (prev?.$1 != next.$1) {
            _cachedProfileId = null;
            _cachedResolvedEndpoints = const <String>[];
          }
          triggerAutoSync();
        }
      },
    );

    ref.listen(
      activeProxyNotifierProvider.select((s) => s.asData?.value.ipinfo.ip),
      (prev, next) {
        if (prev != next && next != null && next.isNotEmpty) {
          triggerAutoSync();
        }
      },
    );

    ref.listen(
      activeProxyCardProvider.select((c) => (c?.server.ipinfo.ip, c?.hop?.ipinfo.ip)),
      (prev, next) {
        if (prev != next) {
          triggerAutoSync();
        }
      },
    );

    ref.listen(connectionNotifierProvider, (prev, next) {
      final prevVal = prev?.value;
      final nextVal = next.value;
      if (prevVal == nextVal) return;

      switch (nextVal) {
        case Connected() || HotReloading() || Waiting() || NoAvailableProxies():
          _wasConnectedInSession = true;
          _connectPreparing = false;
        case Disconnected(connectionFailure: null) when !ref.read(Preferences.startedByUser):
          _wasConnectedInSession = false;
          _connectPreparing = false;
        case Disconnected():
          _connectPreparing = false;
        default:
          break;
      }

      if (_appExiting) return;
      // While `prepareForConnect` is explicitly staging pre-tunnel firewall rules + DNS resolution,
      // skip duplicate `Connecting()` listener pass.
      if (nextVal is Connecting && _connectPreparing) return;

      triggerAutoSync();
    });

    Future.microtask(_initPlatformSync);

    return FirewallStatus(
      mode: mode,
      // Only desktop host firewalls lock traffic while disconnected; Apple NE / Android VPN
      // require OS tunnel state, which is queried asynchronously.
      strictLockdown: mode == KillSwitchMode.strict && isDesktopHost,
    );
  }

  Future<void> _initPlatformSync() async {
    // Android relies exclusively on OS-level "Always-on VPN" & "Block connections without VPN".
    // Clear any legacy app-level kill-switch state so upgrading Android users are never trapped
    // in soft/hold-to-stop without UI controls.
    if (PlatformUtils.isAndroid) {
      _suppressAutoSync = true;
      try {
        if (ref.read(FirewallPreferences.mode) != KillSwitchMode.off) {
          await ref.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.off);
        }
        if (ref.read(ConfigOptions.killSwitch)) {
          await ref.read(ConfigOptions.killSwitch.notifier).update(false);
        }
        await _syncNativeKillSwitchPrefs();
      } finally {
        _suppressAutoSync = false;
      }
      await _refreshStatusSilently();
      return;
    }

    // Migrate legacy iOS "Always-on VPN" toggle or legacy v6.0.0 boolean "kill-switch" into Firewall
    // so FirewallPreferences.mode is the single source of truth across desktop & Apple platforms.
    if (PlatformUtils.isIOS &&
        ref.read(Preferences.alwaysOnVpn) &&
        ref.read(FirewallPreferences.mode) == KillSwitchMode.off) {
      await setMode(KillSwitchMode.strict);
      return;
    }
    if (ref.read(ConfigOptions.killSwitch) &&
        ref.read(FirewallPreferences.mode) == KillSwitchMode.off) {
      await setMode(KillSwitchMode.soft);
      return;
    }
    await _syncNativeKillSwitchPrefs();
    await _refreshStatusSilently();
  }

  Future<void> _syncNativeKillSwitchPrefs() async {
    try {
      final enabled = ref.read(FirewallPreferences.mode).isEnabled;
      final allowLan = ref.read(FirewallPreferences.allowLan);
      final hold = ref.read(FirewallPreferences.holdToStop);
      if (ref.read(ConfigOptions.killSwitch) != enabled) {
        await ref.read(ConfigOptions.killSwitch.notifier).update(enabled);
      }
      if (ref.read(ConfigOptions.killSwitchAllowLan) != allowLan) {
        await ref.read(ConfigOptions.killSwitchAllowLan.notifier).update(allowLan);
      }
      if (ref.read(ConfigOptions.killSwitchHold) != hold) {
        await ref.read(ConfigOptions.killSwitchHold.notifier).update(hold);
      }
      if (enabled) {
        final svcMode = ref.read(ConfigOptions.serviceMode);
        if (svcMode != ServiceMode.tun &&
            svcMode != ServiceMode.router &&
            ServiceMode.choices.contains(ServiceMode.tun)) {
          await ref.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.tun);
        }
      }
      if (PlatformUtils.isAndroid || _usesAppleNetworkExtension()) {
        await ref
            .read(hiddifyCoreServiceProvider)
            .core
            .killSwitchChanged(on: enabled, allowLan: allowLan);
      }
    } catch (e) {
      loggy.debug('syncNativeKillSwitchPrefs skipped: $e');
    }
  }

  FirewallRepository get _repo => ref.read(firewallRepositoryProvider);

  String? _workingDirOrNull() => ref.read(appDirectoriesProvider).value?.workingDir.path;

  bool _usesAppleNetworkExtension() {
    if (PlatformUtils.isIOS) return true;
    if (!PlatformUtils.isMacOS) return false;
    try {
      final core = ref.read(hiddifyCoreServiceProvider).core;
      return core.hasVpnProfile || core.killSwitchBySystem;
    } catch (_) {
      return false;
    }
  }

  /// Marks that a user or startup connection attempt is beginning so `Connecting()` does not race
  /// ahead of `prepareForConnect`, and records whether interactive elevation is permitted.
  void beginConnectAttempt({bool allowElevation = true}) {
    _connectPreparing = true;
    _nextConnectAllowElevation = allowElevation;
  }

  /// Marks that the desktop application is shutting down so `abortConnection()` does not mistake
  /// exit teardown for an unexpected mid-session VPN crash.
  void markAppExiting() {
    _appExiting = true;
  }

  Future<FirewallStatus> _enqueueSync({
    bool elevateIfNeeded = false,
    bool force = false,
  }) {
    _pendingElevate = _pendingElevate || elevateIfNeeded;
    _pendingForce = _pendingForce || force;
    final completer = _pendingCompleter ??= Completer<FirewallStatus>();
    _drainLoopFuture ??= _runDrainLoop();
    return completer.future;
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _exclusiveQueue.add(() async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _drainLoopFuture ??= _runDrainLoop();
    return completer.future;
  }

  Future<void> _runDrainLoop() async {
    try {
      while (_pendingCompleter != null || _exclusiveQueue.isNotEmpty) {
        if (_exclusiveQueue.isNotEmpty) {
          final task = _exclusiveQueue.removeAt(0);
          await task();
          continue;
        }

        // Coalesce synchronous listener bursts within the same microtask turn into one apply pass.
        await Future<void>.microtask(() {});
        if (_exclusiveQueue.isNotEmpty) {
          continue;
        }

        final completer = _pendingCompleter;
        if (completer == null) break;
        final elevate = _pendingElevate;
        final force = _pendingForce;
        _pendingCompleter = null;
        _pendingElevate = false;
        _pendingForce = false;

        try {
          final result = await _executeSyncPass(elevateIfNeeded: elevate, force: force);
          if (!completer.isCompleted) completer.complete(result);
        } catch (e, st) {
          if (!completer.isCompleted) completer.completeError(e, st);
        }
      }
    } finally {
      _drainLoopFuture = null;
      if (_pendingCompleter != null || _exclusiveQueue.isNotEmpty) {
        _drainLoopFuture = _runDrainLoop();
      }
    }
  }

  (FirewallConnectionPhase, bool) _currentPhaseAndIntent() {
    if (_appExiting) {
      return (FirewallConnectionPhase.disconnected, true);
    }
    final conn = ref.read(connectionNotifierProvider).value;
    final startedByUser = ref.read(Preferences.startedByUser);
    return switch (conn) {
      Connecting() => (FirewallConnectionPhase.connecting, false),
      Connected() || HotReloading() => (FirewallConnectionPhase.connected, false),
      Waiting() || NoAvailableProxies() => (FirewallConnectionPhase.reconnecting, false),
      Disconnecting() => (
        FirewallConnectionPhase.disconnected,
        !startedByUser || !_wasConnectedInSession,
      ),
      Disconnected(:final connectionFailure) => (
        FirewallConnectionPhase.disconnected,
        (!startedByUser && connectionFailure == null) || !_wasConnectedInSession,
      ),
      null => (FirewallConnectionPhase.disconnected, !_wasConnectedInSession),
    };
  }

  FirewallConnectionPhase _phaseFromCoreStatus() {
    try {
      final coreState = ref.read(hiddifyCoreServiceProvider).currentState;
      return switch (coreState) {
        CoreStarted() || CoreHotReloading() => FirewallConnectionPhase.connected,
        CoreStarting() => FirewallConnectionPhase.connecting,
        CoreWaiting() || CoreNoAvailableProxies() => FirewallConnectionPhase.reconnecting,
        _ => FirewallConnectionPhase.disconnected,
      };
    } catch (_) {
      return FirewallConnectionPhase.disconnected;
    }
  }

  List<String> _resolveDesktopCoreExecutables() {
    if (!PlatformUtils.isDesktop) return const <String>[];
    final paths = <String>{};
    try {
      final launcher = CoreProcess.executablePath();
      if (launcher != null && launcher.trim().isNotEmpty) {
        paths.add(launcher.trim());
      }
    } catch (_) {}

    try {
      final resolvedExe = Platform.resolvedExecutable;
      final exeDir = File(resolvedExe).parent;
      if (Platform.isWindows) {
        // Only whitelist dedicated sing-box / core engine executables on Windows (never GUI Hiddify.exe).
        for (final name in const ['HiddifyCore.exe', 'HiddifyCli.exe', 'HiddifyAdmin.exe', 'HiddifyCoreEngine.exe']) {
          final candidate = File('${exeDir.path}${Platform.pathSeparator}$name');
          if (candidate.existsSync()) {
            paths.add(candidate.path);
          }
        }
      } else if (Platform.isMacOS) {
        final helper = File('${exeDir.parent.path}/Helpers/Hiddify Core.app/Contents/MacOS/Hiddify');
        if (helper.existsSync()) {
          paths.add(helper.path);
        } else if (resolvedExe.isNotEmpty) {
          paths.add(resolvedExe);
        }
      } else if (Platform.isLinux) {
        final cli = File('${exeDir.path}/HiddifyCli');
        if (cli.existsSync()) {
          paths.add(cli.path);
        }
        if (paths.isEmpty && resolvedExe.isNotEmpty) {
          paths.add(resolvedExe);
        }
      }
    } catch (_) {}

    return paths.toList();
  }

  Future<List<String>> _resolveActiveEndpoints({
    ProfileEntity? overrideProfile,
    bool resolveDomains = false,
  }) async {
    final endpoints = <String>{};
    try {
      final profile = overrideProfile ?? ref.read(activeProfileProvider).value;
      if (profile != null) {
        final cfgFile = ref.read(profilePathResolverProvider).file(profile.id);
        if (resolveDomains) {
          final resolved = await _repo.resolveEndpointsFromConfigFile(cfgFile.path);
          _cachedProfileId = profile.id;
          _cachedResolvedEndpoints = resolved;
          endpoints.addAll(resolved);
        } else {
          if (_cachedProfileId == profile.id && _cachedResolvedEndpoints.isNotEmpty) {
            endpoints.addAll(_cachedResolvedEndpoints);
          }
          final extracted = await _repo.extractEndpointsFromConfigFile(cfgFile.path);
          endpoints.addAll(extracted);
        }
      }
    } catch (e) {
      loggy.debug('firewall endpoint extraction skipped: $e');
    }

    try {
      for (final dnsRaw in [ref.read(ConfigOptions.remoteDnsAddress), ref.read(ConfigOptions.directDnsAddress)]) {
        final normalized = dnsRaw.trim();
        if (normalized.isEmpty || normalized == 'local') continue;
        final uri = Uri.tryParse(normalized.contains('://') ? normalized : 'udp://$normalized');
        final host = uri?.host.trim() ?? '';
        if (host.isNotEmpty && _repo.validateIpOrCidr(host, singleIpOnly: true)) {
          endpoints.add(host);
        }
      }

      final card = ref.read(activeProxyCardProvider);
      for (final ob in [card?.server, card?.hop, ref.read(activeProxyNotifierProvider).value]) {
        final ip = ob?.ipinfo.ip.trim();
        if (ip != null && ip.isNotEmpty && _repo.validateIpOrCidr(ip, singleIpOnly: true)) {
          endpoints.add(ip);
        }
      }
    } catch (_) {}

    return endpoints.toList()..sort();
  }

  Future<FirewallPolicyInput?> _buildPolicyInput({
    bool elevateIfNeeded = false,
    FirewallConnectionPhase? overridePhase,
    bool? overrideUserInitiatedDisconnect,
    ProfileEntity? overrideProfile,
    bool resolveDomains = false,
  }) async {
    final workingDir = _workingDirOrNull();
    if (workingDir == null || workingDir.isEmpty) return null;

    final (currentPhase, currentIntent) = _currentPhaseAndIntent();
    final phase = overridePhase ?? currentPhase;
    final userInitiatedDisconnect = overrideUserInitiatedDisconnect ?? currentIntent;
    final endpoints = await _resolveActiveEndpoints(
      overrideProfile: overrideProfile,
      resolveDomains: resolveDomains,
    );
    final serviceMode = ref.read(ConfigOptions.serviceMode);
    final mixedPort = ref.read(ConfigOptions.mixedPort);
    final useAppleNe = _usesAppleNetworkExtension();
    final corePaths = _resolveDesktopCoreExecutables();

    final unifiedAllowedCidrs = <String>{
      ...ref.read(FirewallPreferences.allowedCidrs),
      ...collectTimedBypassResolvedIps(ref.read(timedDomainBypassProvider)),
    }.toList()
      ..sort();

    final unifiedBlockedCidrs = <String>{
      ...ref.read(FirewallPreferences.blockedCidrs),
      ...ref.read(blocklistNotifierProvider).enabledIpCidrs,
    }.toList()
      ..sort();

    return FirewallPolicyInput(
      workingDir: workingDir,
      mode: ref.read(FirewallPreferences.mode),
      phase: phase,
      userInitiatedDisconnect: userInitiatedDisconnect,
      serviceMode: serviceMode.name,
      allowLan: ref.read(FirewallPreferences.allowLan),
      blockIpv6: ref.read(FirewallPreferences.blockIpv6),
      dnsLeakProtection: ref.read(FirewallPreferences.dnsLeakProtection),
      allowedEndpoints: endpoints,
      allowedCidrs: unifiedAllowedCidrs,
      blockedCidrs: unifiedBlockedCidrs,
      allowedDns: ref.read(FirewallPreferences.allowedDns),
      coreExecutablePath: corePaths.firstOrNull,
      coreExecutablePaths: corePaths,
      localProxyPort: mixedPort,
      useAppleNetworkExtension: useAppleNe,
      elevateIfNeeded: elevateIfNeeded,
    );
  }

  Future<FirewallStatus> _augmentPlatformStatus(FirewallStatus status, KillSwitchMode mode) async {
    if (!PlatformUtils.isAndroid) return status;
    try {
      final map = await _androidPlatformChannel.invokeMapMethod<String, dynamic>(
        'get_vpn_lockdown_status',
      );
      if (map != null) {
        final isLockdown = map['isLockdownEnabled'] == true;
        return status.copyWith(
          // On Android only system-enforced "Block connections without VPN" provides real KillSwitch.
          active: isLockdown,
          strictLockdown: isLockdown,
        );
      }
    } catch (e) {
      loggy.debug('get_vpn_lockdown_status skipped: $e');
    }
    return status.copyWith(active: false, strictLockdown: false);
  }

  /// Re-queries platform-managed KillSwitch status (e.g. after returning from Android VPN settings).
  Future<void> refreshPlatformStatus() async {
    await _runExclusive(() async {
      final workingDir = _workingDirOrNull();
      final configuredMode = ref.read(FirewallPreferences.mode);
      final base = workingDir == null || workingDir.isEmpty
          ? state
          : await _repo.status(
              workingDir: workingDir,
              useAppleNetworkExtension: _usesAppleNetworkExtension(),
            );
      state = await _augmentPlatformStatus(base.copyWith(mode: configuredMode), configuredMode);
    });
  }

  Future<void> _pushMobileTunnelFlags(
    MobileTunnelPolicy mp,
    KillSwitchMode mode, {
    bool triggerReconnectIfActive = true,
  }) async {
    if (!PlatformUtils.isIOS && !PlatformUtils.isMacOS && !PlatformUtils.isAndroid) return;
    try {
      final strictAlwaysOn = mode == KillSwitchMode.strict;
      if (PlatformUtils.isIOS && ref.read(Preferences.alwaysOnVpn) != strictAlwaysOn) {
        await ref.read(Preferences.alwaysOnVpn.notifier).update(strictAlwaysOn);
      }
      final needsRestart = await ref.read(hiddifyCoreServiceProvider).core.setTunnelKillSwitchFlags(
        includeAllNetworks: mp.includeAllNetworks,
        excludeLocalNetworks: mp.excludeLocalNetworks,
        enforceRoutes: mp.enforceRoutes,
        strictAlwaysOn: strictAlwaysOn,
      );
      if (needsRestart && triggerReconnectIfActive && !_connectPreparing && !_appExiting) {
        final conn = ref.read(connectionNotifierProvider).value;
        final profile = ref.read(activeProfileProvider).value;
        if (conn != null && conn.isRunning && profile != null) {
          unawaited(ref.read(connectionNotifierProvider.notifier).reconnect(profile));
        }
      }
    } catch (e) {
      loggy.debug('setTunnelKillSwitchFlags skipped: $e');
    }
  }

  Future<void> _refreshStatusSilently() async {
    await _runExclusive(() async {
      if (_lastAppliedPolicy != null || _appExiting) return;
      final workingDir = _workingDirOrNull();
      if (workingDir == null || workingDir.isEmpty) return;
      final st = await _repo.status(
        workingDir: workingDir,
        useAppleNetworkExtension: _usesAppleNetworkExtension(),
      );
      if (_lastAppliedPolicy != null || _appExiting) return;
      final configuredMode = ref.read(FirewallPreferences.mode);
      final augmented = await _augmentPlatformStatus(
        st.copyWith(mode: configuredMode),
        configuredMode,
      );
      state = augmented;
      await _pushMobileTunnelFlags(
        augmented.mobilePolicy,
        configuredMode,
        triggerReconnectIfActive: false,
      );
    });
  }

  Future<FirewallStatus> _executeSyncPass({
    required bool elevateIfNeeded,
    required bool force,
  }) async {
    final activeProfile = ref.read(activeProfileProvider).value;
    final configuredMode = ref.read(FirewallPreferences.mode);
    final needDomainResolution =
        configuredMode.isEnabled &&
        activeProfile != null &&
        (_cachedProfileId != activeProfile.id ||
            _cachedResolvedEndpoints.isEmpty ||
            _lastAppliedPolicy == null ||
            _lastAppliedPolicy!.mode == KillSwitchMode.off);
    final policy = await _buildPolicyInput(
      elevateIfNeeded: elevateIfNeeded,
      resolveDomains: needDomainResolution,
    );
    if (policy == null) return state;

    if (!force &&
        !elevateIfNeeded &&
        _lastAppliedPolicy != null &&
        policy.sameEffectivePolicy(_lastAppliedPolicy!) &&
        state.ok) {
      return state;
    }

    final rawNext = await _repo.applyPolicy(policy);
    final next = await _augmentPlatformStatus(rawNext, policy.mode);
    if (next.ok) {
      _lastAppliedPolicy = policy;
    }
    state = next;
    await _pushMobileTunnelFlags(next.mobilePolicy, policy.mode);
    return next;
  }

  /// Synchronously awaited by `ConnectionRepository` BEFORE `singbox.start(...)` so proxy domain
  /// endpoints are resolved over system DNS while internet is still open and firewall rules are armed
  /// before the first tunnel packet leaves.
  Future<FirewallStatus> prepareForConnect(
    ProfileEntity profile, {
    bool? allowElevation,
  }) {
    final shouldElevate = allowElevation ?? _nextConnectAllowElevation;
    _connectPreparing = true;
    return _runExclusive(() async {
      try {
        final mode = ref.read(FirewallPreferences.mode);
        if (!mode.isEnabled) {
          await _pushMobileTunnelFlags(
            const MobileTunnelPolicy(),
            KillSwitchMode.off,
            triggerReconnectIfActive: false,
          );
          return state;
        }
        final policy = await _buildPolicyInput(
          elevateIfNeeded: shouldElevate,
          overridePhase: FirewallConnectionPhase.connecting,
          overrideUserInitiatedDisconnect: false,
          overrideProfile: profile,
          resolveDomains: true,
        );
        if (policy == null) return state;

        final rawNext = await _repo.applyPolicy(policy);
        final next = await _augmentPlatformStatus(rawNext, policy.mode);
        if (next.ok) {
          _lastAppliedPolicy = policy;
        }
        state = next;
        await _pushMobileTunnelFlags(
          next.mobilePolicy,
          policy.mode,
          triggerReconnectIfActive: false,
        );
        return next;
      } finally {
        _connectPreparing = false;
        _nextConnectAllowElevation = true;
      }
    });
  }

  /// Updates firewall endpoint allowlists (including DNS-resolved domains) prior to switching profiles
  /// or reconnecting an active tunnel.
  Future<FirewallStatus> prepareForReconnect(ProfileEntity profile) {
    return _runExclusive(() async {
      final mode = ref.read(FirewallPreferences.mode);
      if (!mode.isEnabled) return state;
      final policy = await _buildPolicyInput(
        overridePhase: FirewallConnectionPhase.reconnecting,
        overrideUserInitiatedDisconnect: false,
        overrideProfile: profile,
        resolveDomains: true,
      );
      if (policy == null) return state;
      final rawNext = await _repo.applyPolicy(policy);
      final next = await _augmentPlatformStatus(rawNext, policy.mode);
      if (next.ok) {
        _lastAppliedPolicy = policy;
      }
      state = next;
      await _pushMobileTunnelFlags(
        next.mobilePolicy,
        policy.mode,
        triggerReconnectIfActive: false,
      );
      return next;
    });
  }

  /// Cleans up session-bound `Soft` firewall rules and terminates any privileged session daemon
  /// during graceful desktop app exit without altering `Preferences.startedByUser`.
  Future<void> prepareForAppExit({required bool persistsTunnelAfterExit}) {
    _appExiting = true;
    return _runExclusive(() async {
      final workingDir = _workingDirOrNull();
      if (workingDir == null || workingDir.isEmpty) return;

      final mode = ref.read(FirewallPreferences.mode);
      if (!persistsTunnelAfterExit && mode != KillSwitchMode.strict) {
        try {
          final st = await _repo.disable(workingDir: workingDir);
          state = st.copyWith(mode: mode);
        } catch (e) {
          loggy.warning('failed disabling soft firewall on app exit', e);
        }
      }
      try {
        await _repo.stopDaemon(workingDir);
      } catch (e) {
        loggy.debug('stopDaemon on exit skipped: $e');
      }
    });
  }

  /// Called once during `bootstrap.dart` to clean up orphaned crash rules or enforce `Strict` lockdown,
  /// while respecting any tunnel that is already running (e.g. macOS NE / mobile background VPN).
  Future<FirewallStatus> reconcileStartup() {
    return _runExclusive(() async {
      final workingDir = _workingDirOrNull();
      if (workingDir == null || workingDir.isEmpty) return state;

      final mode = ref.read(FirewallPreferences.mode);
      final useAppleNe = _usesAppleNetworkExtension();
      final livePhase = _phaseFromCoreStatus();
      if (livePhase != FirewallConnectionPhase.disconnected) {
        _wasConnectedInSession = true;
      }
      final endpoints = mode.isEnabled
          ? await _resolveActiveEndpoints(resolveDomains: mode == KillSwitchMode.strict)
          : const <String>[];
      final corePaths = _resolveDesktopCoreExecutables();
      final serviceMode = ref.read(ConfigOptions.serviceMode);

      final unifiedBlockedCidrs = <String>{
        ...ref.read(FirewallPreferences.blockedCidrs),
        ...ref.read(blocklistNotifierProvider).enabledIpCidrs,
      }.toList()
        ..sort();

      final rawSt = await _repo.reconcileStartup({
        'workingDir': workingDir,
        'configuredMode': mode.key,
        'currentPhase': livePhase.key,
        'serviceMode': switch (serviceMode.name) {
          'vpn' || 'tun' || 'router' => 'tun',
          'systemProxy' || 'system-proxy' || 'system_proxy' => 'system_proxy',
          _ => 'proxy_only',
        },
        'allowLan': ref.read(FirewallPreferences.allowLan),
        'blockIpv6': ref.read(FirewallPreferences.blockIpv6),
        'dnsLeakProtection': ref.read(FirewallPreferences.dnsLeakProtection),
        'allowedEndpoints': endpoints,
        'allowedCidrs': <String>{
          ...ref.read(FirewallPreferences.allowedCidrs),
          ...collectTimedBypassResolvedIps(ref.read(timedDomainBypassProvider)),
        }.toList()
          ..sort(),
        'blockedCidrs': unifiedBlockedCidrs,
        'allowedDns': ref.read(FirewallPreferences.allowedDns),
        if (corePaths.isNotEmpty) 'coreExecutablePaths': corePaths,
        'localProxyPort': ref.read(ConfigOptions.mixedPort),
        'useAppleNetworkExtension': useAppleNe,
        'elevateIfNeeded': false,
      });
      final st = await _augmentPlatformStatus(rawSt, mode);
      state = st;
      await _pushMobileTunnelFlags(
        st.mobilePolicy,
        mode,
        triggerReconnectIfActive: false,
      );
      return st;
    });
  }

  Future<FirewallStatus> setMode(KillSwitchMode mode, {bool elevateIfNeeded = false}) async {
    _suppressAutoSync = true;
    try {
      await ref.read(FirewallPreferences.mode.notifier).update(mode);
      await _syncNativeKillSwitchPrefs();
    } finally {
      _suppressAutoSync = false;
    }
    return _enqueueSync(elevateIfNeeded: elevateIfNeeded, force: true);
  }

  Future<FirewallStatus> requestElevationAndApply() {
    return _enqueueSync(elevateIfNeeded: true, force: true);
  }

  Future<void> setAllowLan(bool value) async {
    await ref.read(FirewallPreferences.allowLan.notifier).update(value);
  }

  Future<void> setBlockIpv6(bool value) async {
    await ref.read(FirewallPreferences.blockIpv6.notifier).update(value);
  }

  Future<void> setDnsLeakProtection(bool value) async {
    await ref.read(FirewallPreferences.dnsLeakProtection.notifier).update(value);
  }

  Future<void> setHoldToStop(bool value) async {
    await ref.read(FirewallPreferences.holdToStop.notifier).update(value);
    await _syncNativeKillSwitchPrefs();
  }

  Future<bool> addAllowedCidr(String raw) async {
    final trimmed = raw.trim();
    if (!_repo.validateIpOrCidr(trimmed)) return false;
    await addAllowedCidrs(<String>[trimmed]);
    return true;
  }

  Future<int> addAllowedCidrs(Iterable<String> entries) async {
    final current = List<String>.from(ref.read(FirewallPreferences.allowedCidrs));
    var validCount = 0;
    var changed = false;
    for (final raw in entries) {
      final trimmed = raw.trim();
      if (!_repo.validateIpOrCidr(trimmed)) continue;
      validCount++;
      if (!current.contains(trimmed)) {
        current.add(trimmed);
        changed = true;
      }
    }
    if (changed) {
      await ref.read(FirewallPreferences.allowedCidrs.notifier).update(current);
    }
    return validCount;
  }

  Future<void> removeAllowedCidr(String entry) async {
    final next = ref.read(FirewallPreferences.allowedCidrs).where((e) => e != entry).toList();
    await ref.read(FirewallPreferences.allowedCidrs.notifier).update(next);
  }

  Future<bool> addAllowedDns(String raw) async {
    final trimmed = raw.trim();
    if (!_repo.validateIpOrCidr(trimmed, singleIpOnly: true)) return false;
    await addAllowedDnsEntries(<String>[trimmed]);
    return true;
  }

  Future<int> addAllowedDnsEntries(Iterable<String> entries) async {
    final current = List<String>.from(ref.read(FirewallPreferences.allowedDns));
    var validCount = 0;
    var changed = false;
    for (final raw in entries) {
      final trimmed = raw.trim();
      if (!_repo.validateIpOrCidr(trimmed, singleIpOnly: true)) continue;
      validCount++;
      if (!current.contains(trimmed)) {
        current.add(trimmed);
        changed = true;
      }
    }
    if (changed) {
      await ref.read(FirewallPreferences.allowedDns.notifier).update(current);
    }
    return validCount;
  }

  Future<void> removeAllowedDns(String entry) async {
    final next = ref.read(FirewallPreferences.allowedDns).where((e) => e != entry).toList();
    await ref.read(FirewallPreferences.allowedDns.notifier).update(next);
  }

  /// Clears all kernel rules immediately and resets mode to `Off` only after teardown succeeds.
  Future<FirewallStatus> emergencyReset({bool elevateIfNeeded = true}) {
    return _runExclusive(() async {
      // Cancel any queued stale sync that preceded emergency reset
      final superseded = _pendingCompleter;
      _pendingCompleter = null;
      _pendingElevate = false;
      _pendingForce = false;
      _lastAppliedPolicy = null;

      final workingDir = _workingDirOrNull();
      if (workingDir == null || workingDir.isEmpty) {
        _suppressAutoSync = true;
        try {
          await ref.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.off);
          await _syncNativeKillSwitchPrefs();
        } finally {
          _suppressAutoSync = false;
        }
        state = const FirewallStatus();
        if (superseded != null && !superseded.isCompleted) {
          superseded.complete(state);
        }
        return state;
      }

      final st = await _repo.emergencyReset(
        workingDir: workingDir,
        elevateIfNeeded: elevateIfNeeded,
      );
      final cleared = st.ok && !st.installedInKernel;
      if (cleared) {
        _suppressAutoSync = true;
        try {
          await ref.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.off);
          await _syncNativeKillSwitchPrefs();
        } finally {
          _suppressAutoSync = false;
        }
        state = st.copyWith(mode: KillSwitchMode.off);
        await _pushMobileTunnelFlags(
          const MobileTunnelPolicy(),
          KillSwitchMode.off,
          triggerReconnectIfActive: false,
        );
      } else {
        final currentMode = ref.read(FirewallPreferences.mode);
        state = st.copyWith(mode: currentMode);
      }
      if (superseded != null && !superseded.isCompleted) {
        superseded.complete(state);
      }
      return state;
    });
  }

  Future<FirewallRulePreview> previewCurrentRules({String? overrideBackend}) async {
    final policy = await _buildPolicyInput() ??
        FirewallPolicyInput(
          workingDir: '.',
          mode: ref.read(FirewallPreferences.mode),
          phase: FirewallConnectionPhase.connected,
        );
    return _repo.previewRules(policy, overrideBackend: overrideBackend);
  }
}
