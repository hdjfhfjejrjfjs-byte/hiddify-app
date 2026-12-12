import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/widget/ambient_motion.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart';

const _kHotReloadSettleDelay = Duration(milliseconds: 300);
const _kDesktopUnfocusedMinIntervalSec = 10;

/// Injectable clock for staleness & delta calculations (enables deterministic FakeAsync tests).
final liveConnectionsClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

enum _ConnPhase { disconnected, hotReloading, connected }

/// Auto-disposing Riverpod notifier for live connection graph polling, GeoIP enrichment,
/// and route/hub aggregation.
///
/// Lifecycle guarantees:
/// - Only mounted while `HomeGeoIpMap` (with `liveMapShowConnections == true`) or `LiveConnectionsSheet`
///   watches it (`autoDispose`).
/// - Cancels all timers immediately when disconnected, `liveMapRefreshEnabled == false`,
///   `enableClashApi == false`, `appSeen == false`, or disposed.
/// - Preserves the last snapshot across `HotReloading` and when dynamic refresh is paused/off.
final liveConnectionsNotifierProvider =
    NotifierProvider.autoDispose<LiveConnectionsNotifier, LiveConnectionsSnapshot>(
  LiveConnectionsNotifier.new,
);

class LiveConnectionsNotifier extends Notifier<LiveConnectionsSnapshot> with AppLogger {
  Timer? _pollTimer;
  Timer? _settleTimer;
  KeepAliveLink? _connectedKeepAlive;
  bool _inFlight = false;
  bool _pendingRefresh = false;
  bool _hasListeners = true;
  int _consecutiveFailures = 0;
  bool _unauthorizedLatched = false;
  _ConnPhase _phase = _ConnPhase.disconnected;

  final Map<String, TrafficSample> _prevTraffic = {};
  final Map<String, ({int upBps, int downBps})> _lastSpeeds = {};
  RawClashConnectionsResponse? _lastRaw;
  DateTime? _lastPollAt;
  late DestinationGeoResolver _geoResolver;

  DateTime _nowUtc() => ref.read(liveConnectionsClockProvider)().toUtc();

  bool get _isDesktopUnfocused => PlatformUtils.isDesktop && !windowFocused.value;

  bool get _isSnapshotStale {
    final last = _lastPollAt;
    if (last == null) return true;
    final baseSec = ref.read(Preferences.liveMapRefreshIntervalSeconds).clamp(1, 60);
    return _nowUtc().difference(last) >= Duration(seconds: baseSec);
  }

  void _syncKeepAlive() {
    final shouldKeep = _phase != _ConnPhase.disconnected && ref.read(Preferences.liveMapShowConnections);
    if (shouldKeep) {
      _connectedKeepAlive ??= ref.keepAlive();
    } else {
      _connectedKeepAlive?.close();
      _connectedKeepAlive = null;
    }
  }

  @override
  LiveConnectionsSnapshot build() {
    _geoResolver = ref.watch(destinationGeoResolverProvider);
    final cache = ref.watch(blocklistCacheServiceProvider);
    _geoResolver.hydrateFromDisk(cache.exportWarmGeoPrefixes());
    _geoResolver.onResolvedCacheEntry ??= cache.recordGeoPrefix;

    void onAppSeenChanged() {
      if (!ref.mounted || !_hasListeners) return;
      if (!appSeen.value) {
        _cancelTimers();
        _geoResolver.pause();
      } else {
        if (!_isDesktopUnfocused) _geoResolver.resume();
        _syncPolling(triggerImmediate: _isSnapshotStale);
      }
    }

    void onWindowFocusedChanged() {
      if (!ref.mounted || !_hasListeners || !PlatformUtils.isDesktop) return;
      if (!windowFocused.value) {
        _geoResolver.pause();
        // Reschedule existing timer cleanly to the throttled >=10s unfocused cadence without fetching.
        _syncPolling(triggerImmediate: false);
      } else if (appSeen.value) {
        _geoResolver.resume();
        _syncPolling(triggerImmediate: _isSnapshotStale);
      }
    }

    appSeen.addListener(onAppSeenChanged);
    windowFocused.addListener(onWindowFocusedChanged);
    _hasListeners = true;
    ref.onCancel(() {
      _hasListeners = false;
      _cancelTimers();
      _geoResolver.pause();
    });
    ref.onResume(() {
      _hasListeners = true;
      // Riverpod forbids calling ref.read() synchronously inside onResume (runs during widget build).
      Future<void>.microtask(() {
        if (!ref.mounted || !_hasListeners) return;
        if (appSeen.value && !_isDesktopUnfocused) {
          _geoResolver.resume();
        }
        _syncPolling(triggerImmediate: _isSnapshotStale);
      });
    });
    ref.onDispose(() {
      appSeen.removeListener(onAppSeenChanged);
      windowFocused.removeListener(onWindowFocusedChanged);
      _connectedKeepAlive?.close();
      _connectedKeepAlive = null;
      _cancelTimers();
      _geoResolver.pause();
      _prevTraffic.clear();
      _lastSpeeds.clear();
      _lastRaw = null;
      _lastPollAt = null;
    });

    // Connection lifecycle listener (preserves snapshot on HotReloading, clears on Disconnected).
    ref.listen<AsyncValue<ConnectionStatus>>(connectionNotifierProvider, (prev, next) {
      _handleConnectionPhase(_phaseOf(next.value));
    });

    // When the user disables live connections on the map, release keepAlive so autoDispose tears down.
    ref.listen<bool>(Preferences.liveMapShowConnections, (_, _) {
      _syncKeepAlive();
    });

    // Dynamic refresh toggle: turning OFF cancels timer immediately while keeping frozen snapshot.
    ref.listen<bool>(Preferences.liveMapRefreshEnabled, (_, enabled) {
      if (!enabled) {
        _cancelTimers();
        _geoResolver.pause();
      } else {
        _consecutiveFailures = 0;
        if (appSeen.value && !_isDesktopUnfocused) _geoResolver.resume();
        _syncPolling(triggerImmediate: true);
      }
    });

    // Refresh interval change: reschedule timer cleanly without touching core config.
    ref.listen<int>(Preferences.liveMapRefreshIntervalSeconds, (_, _) {
      _syncPolling(triggerImmediate: false);
    });

    // Clash API settings changes.
    ref.listen<bool>(ConfigOptions.enableClashApi, (_, enabled) {
      if (!enabled) {
        _cancelTimers();
        _geoResolver.pause();
        if (_phase == _ConnPhase.connected) {
          state = state.copyWith(
            isRefreshing: false,
            error: LiveConnectionsError.clashApiDisabled,
          );
        }
      } else {
        _unauthorizedLatched = false;
        _consecutiveFailures = 0;
        if (appSeen.value && !_isDesktopUnfocused) _geoResolver.resume();
        _syncPolling(triggerImmediate: true);
      }
    });

    ref.listen<int>(ConfigOptions.clashApiPort, (_, _) {
      _unauthorizedLatched = false;
      _consecutiveFailures = 0;
      _syncPolling(triggerImmediate: true);
    });

    ref.listen<String>(ConfigOptions.clashApiSecret, (_, _) {
      _unauthorizedLatched = false;
      _consecutiveFailures = 0;
      _syncPolling(triggerImmediate: true);
    });

    // Keep fetcher & closer alive for the notifier's lifetime so keep-alive HttpClient is reused.
    ref.watch(clashConnectionsFetcherProvider);
    ref.watch(clashConnectionCloserProvider);

    // Initialize current connection phase.
    _phase = _phaseOf(ref.read(connectionNotifierProvider).value);
    _syncKeepAlive();
    if (_phase == _ConnPhase.connected) {
      if (!ref.read(ConfigOptions.enableClashApi)) {
        return const LiveConnectionsSnapshot(error: LiveConnectionsError.clashApiDisabled);
      }
      if (ref.read(Preferences.liveMapRefreshEnabled) && appSeen.value) {
        if (!_isDesktopUnfocused) {
          _geoResolver.resume();
        } else {
          _geoResolver.pause();
        }
        Future<void>.microtask(() {
          if (!ref.mounted) return;
          _syncPolling(triggerImmediate: true);
        });
      }
    }

    return LiveConnectionsSnapshot.empty;
  }

  static _ConnPhase _phaseOf(ConnectionStatus? status) => switch (status) {
        Connected() => _ConnPhase.connected,
        HotReloading() => _ConnPhase.hotReloading,
        _ => _ConnPhase.disconnected,
      };

  void _handleConnectionPhase(_ConnPhase next) {
    final prev = _phase;
    _phase = next;
    _syncKeepAlive();

    switch (next) {
      case _ConnPhase.disconnected:
        _cancelTimers();
        _geoResolver.pause();
        _prevTraffic.clear();
        _lastSpeeds.clear();
        _lastRaw = null;
        _lastPollAt = null;
        _consecutiveFailures = 0;
        _unauthorizedLatched = false;
        state = LiveConnectionsSnapshot.empty;

      case _ConnPhase.hotReloading:
        // Pause timer without clearing snapshot to avoid map flicker during hot-reload.
        _cancelTimers();

      case _ConnPhase.connected:
        _unauthorizedLatched = false;
        _consecutiveFailures = 0;
        if (!ref.read(ConfigOptions.enableClashApi)) {
          _cancelTimers();
          _geoResolver.pause();
          state = state.copyWith(
            isRefreshing: false,
            error: LiveConnectionsError.clashApiDisabled,
          );
          return;
        }
        if (appSeen.value && !_isDesktopUnfocused) {
          _geoResolver.resume();
        }
        if (prev == _ConnPhase.hotReloading) {
          _cancelTimers();
          if (ref.read(Preferences.liveMapRefreshEnabled) && appSeen.value && _hasListeners) {
            _settleTimer = Timer(_kHotReloadSettleDelay, () {
              _settleTimer = null;
              if (ref.mounted) _syncPolling(triggerImmediate: true);
            });
          }
        } else {
          _syncPolling(triggerImmediate: true);
        }
    }
  }

  bool get _canAutoPoll =>
      _hasListeners &&
      _phase == _ConnPhase.connected &&
      ref.read(ConfigOptions.enableClashApi) &&
      ref.read(Preferences.liveMapRefreshEnabled) &&
      appSeen.value &&
      !_unauthorizedLatched;

  Duration _currentInterval() {
    final baseSec = ref.read(Preferences.liveMapRefreshIntervalSeconds).clamp(1, 60);
    final effectiveBase = _isDesktopUnfocused
        ? math.max(baseSec, _kDesktopUnfocusedMinIntervalSec)
        : baseSec;
    if (_consecutiveFailures < 3) {
      return Duration(seconds: effectiveBase);
    }
    final shift = math.min(_consecutiveFailures - 2, 3);
    final backedOff = math.min(10, effectiveBase * (1 << shift));
    return Duration(seconds: math.max(effectiveBase, backedOff));
  }

  void _syncPolling({required bool triggerImmediate}) {
    _pollTimer?.cancel();
    _pollTimer = null;

    if (!_canAutoPoll) return;

    if (triggerImmediate) {
      unawaited(refreshNow());
    }
    _scheduleNextTick();
  }

  void _scheduleNextTick() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_canAutoPoll) return;

    _pollTimer = Timer(_currentInterval(), () {
      _pollTimer = null;
      if (!ref.mounted || !_canAutoPoll) return;
      unawaited(
        refreshNow().whenComplete(() {
          if (ref.mounted && _canAutoPoll) {
            _scheduleNextTick();
          }
        }),
      );
    });
  }

  /// Fetches a fresh `/connections` snapshot once. Works even when dynamic refresh is OFF
  /// so the user can manually inspect an up-to-date snapshot on demand.
  ///
  /// When [queueIfInFlight] is true (e.g., right after closing a connection), a concurrent
  /// call schedules one trailing refresh once the in-flight poll finishes so the closed row
  /// disappears reliably.
  Future<void> refreshNow({bool queueIfInFlight = false}) async {
    if (!ref.mounted) return;
    if (_inFlight) {
      if (queueIfInFlight) _pendingRefresh = true;
      return;
    }
    if (_phase != _ConnPhase.connected) return;

    if (!ref.read(ConfigOptions.enableClashApi)) {
      state = state.copyWith(
        isRefreshing: false,
        error: LiveConnectionsError.clashApiDisabled,
      );
      return;
    }

    _inFlight = true;
    state = state.copyWith(isRefreshing: true);

    try {
      final port = ref.read(ConfigOptions.clashApiPort);
      final secret = ref.read(ConfigOptions.clashApiSecret);
      final fetcher = ref.read(clashConnectionsFetcherProvider);

      final result = await fetcher(port: port, secret: secret);
      if (!ref.mounted) return;
      if (_phase != _ConnPhase.connected) {
        if (state.isRefreshing) {
          state = state.copyWith(isRefreshing: false);
        }
        return;
      }

      switch (result) {
        case ClashFetchSuccess(:final response):
          _consecutiveFailures = 0;
          _unauthorizedLatched = false;
          _lastRaw = response;
          _applyResponse(response, allowGeoSchedule: true);

        case ClashFetchFailure(:final error, :final detail):
          loggy.debug('live connections fetch failed: $error ($detail)');
          if (error == LiveConnectionsError.unauthorized) {
            _unauthorizedLatched = true;
            _cancelTimers();
          } else {
            _consecutiveFailures++;
          }
          state = state.copyWith(
            isRefreshing: false,
            error: error,
          );
      }
    } catch (e, st) {
      loggy.debug('live connections poll exception', e, st);
      if (!ref.mounted) return;
      _consecutiveFailures++;
      state = state.copyWith(
        isRefreshing: false,
        error: LiveConnectionsError.unreachable,
      );
    } finally {
      _inFlight = false;
      if (_pendingRefresh) {
        _pendingRefresh = false;
        if (ref.mounted && _phase == _ConnPhase.connected) {
          unawaited(refreshNow());
        }
      }
    }
  }

  /// Closes a single active connection via Clash API `DELETE /connections/{id}` and triggers
  /// an immediate snapshot refresh (coalesced if a poll is already in flight).
  Future<bool> closeConnection(String connectionId) async {
    if (!ref.mounted || _phase != _ConnPhase.connected) return false;
    if (!ref.read(ConfigOptions.enableClashApi)) return false;

    final port = ref.read(ConfigOptions.clashApiPort);
    final secret = ref.read(ConfigOptions.clashApiSecret);
    final closer = ref.read(clashConnectionCloserProvider);

    final closed = await closer(port: port, secret: secret, connectionId: connectionId);
    if (!ref.mounted) return closed;
    if (closed) {
      _prevTraffic.remove(connectionId);
      _lastSpeeds.remove(connectionId);
      await refreshNow(queueIfInFlight: true);
    }
    return closed;
  }

  void _applyResponse(
    RawClashConnectionsResponse response, {
    required bool allowGeoSchedule,
  }) {
    final activeCard = ref.read(activeProxyCardProvider);
    final fallbackActive = ref.read(activeProxyNotifierProvider).value;
    final chainStatus = ref.read(effectiveChainStatusProvider);
    final exitOutbound =
        (chainStatus == ChainStatus.extraSecurity && activeCard?.hop != null)
            ? activeCard!.hop
            : (activeCard?.server ?? fallbackActive);

    final clashApiPort = ref.read(ConfigOptions.clashApiPort);
    final mixedPort = ref.read(ConfigOptions.mixedPort);

    final now = allowGeoSchedule ? _nowUtc() : (_lastPollAt ?? _nowUtc());
    if (allowGeoSchedule) {
      _lastPollAt = now;
    }

    final cache = ref.read(blocklistCacheServiceProvider);
    if (allowGeoSchedule) {
      for (final conn in response.connections) {
        if (conn.host.isNotEmpty &&
            conn.destinationIp.isNotEmpty &&
            !isFakeIp(conn.destinationIp, dnsMode: conn.dnsMode)) {
          cache.observeLiveDomainIp(conn.host, conn.destinationIp);
        }
      }
    }

    final aggregated = aggregateLiveConnections(
      response: response,
      prevTraffic: _prevTraffic,
      lastSpeeds: _lastSpeeds,
      isFreshPoll: allowGeoSchedule,
      geoResolver: _geoResolver,
      mapData: WorldVectorMapData.cached,
      activeExitTag: exitOutbound?.tag ?? '',
      globalChainActive: chainStatus != ChainStatus.off,
      clashApiPort: clashApiPort,
      mixedPort: mixedPort,
      reverseIpDomainLookup: cache.lookupDomainForIp,
      now: now,
    );

    state = aggregated.snapshot;

    // Runtime multi-ASN company catch-all: if any active unblocked connection resolved to a
    // blocked company/ASN on a newly seen subnet, learn it immediately and sever the connection.
    final blocklistState = ref.read(blocklistNotifierProvider);
    if (blocklistState.enabledCompanyCount > 0) {
      for (final entry in aggregated.snapshot.connections) {
        if (entry.routeKind == LiveRouteKind.block) continue;
        if (entry.asn.isEmpty && entry.org.isEmpty) continue;
        if (blocklistState.matchEnabledCompany(asn: entry.asn, org: entry.org) != null &&
            blocklistState.matchEnabledIp(entry.destinationIp) == null) {
          unawaited(
            ref
                .read(blocklistNotifierProvider.notifier)
                .learnLiveConnectionCompanyMatch(
                  ip: entry.destinationIp,
                  asn: entry.asn,
                  org: entry.org,
                )
                .then((learned) {
                  if (learned && ref.mounted && _phase == _ConnPhase.connected) {
                    unawaited(closeConnection(entry.id));
                  }
                }),
          );
        }
      }
    }

    if (allowGeoSchedule &&
        aggregated.unresolvedPublicIps.isNotEmpty &&
        appSeen.value &&
        !_isDesktopUnfocused) {
      final allowRemote = ref.read(Preferences.autoCheckIp);
      final mode = ref.read(ConfigOptions.serviceMode);
      final isTun = mode == ServiceMode.tun || mode == ServiceMode.router;
      final enableMixed = ref.read(ConfigOptions.enableMixedPort);
      final localProxyOpen = isTun
          ? (enableMixed && ref.read(ConfigOptions.localProxyInVpn) && mixedPort > 0)
          : (enableMixed && mixedPort > 0);
      final canRouteThroughTunnel = isTun || localProxyOpen;
      if (allowRemote && canRouteThroughTunnel) {
        _geoResolver.resume();
        final localProxyAuth = ref.read(ConfigOptions.localProxyAuth);
        final proxyPassword = ref.read(ConfigOptions.lanSharingPassword);
        final factory = ref.read(destinationGeoLookupFactoryProvider);
        final geoFetcher = factory(
          useSystemProxy: Platform.isAndroid ? localProxyOpen : (!isTun && localProxyOpen),
          mixedPort: mixedPort,
          localProxyAuth: localProxyAuth,
          proxyPassword: proxyPassword,
        );

        _geoResolver.scheduleLookups(
          aggregated.unresolvedPublicIps,
          allowRemote: true,
          fetcher: geoFetcher,
          onResolved: _reaggregateFromLastRaw,
        );
      }
    }
  }

  void _reaggregateFromLastRaw() {
    if (!ref.mounted || _phase != _ConnPhase.connected) return;
    final raw = _lastRaw;
    if (raw == null) return;
    _applyResponse(raw, allowGeoSchedule: false);
  }

  void _cancelTimers() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _settleTimer?.cancel();
    _settleTimer = null;
    _geoResolver.cancelPendingTimers();
  }
}
