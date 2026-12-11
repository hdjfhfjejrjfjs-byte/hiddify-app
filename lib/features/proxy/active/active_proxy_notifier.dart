import 'dart:async';

import 'package:fpdart/fpdart.dart' show unit;
import 'package:hiddify/core/haptic/haptic_service.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/utils/throttler.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/proxy/data/proxy_data_providers.dart';
import 'package:hiddify/features/proxy/data/proxy_repository.dart';
import 'package:hiddify/features/proxy/model/connection_health.dart';
import 'package:hiddify/features/proxy/model/proxy_entity.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/hiddifycore/init_signal.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:meta/meta.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:rxdart/rxdart.dart';

part 'active_proxy_notifier.g.dart';

/// Tracks the effective [ChainStatus] applied by the active profile override while connected.
class RuntimeChainStatusNotifier extends Notifier<ChainStatus?> {
  @override
  ChainStatus? build() => null;

  void apply(ChainStatus? value) {
    if (state != value) state = value;
  }
}

final runtimeChainStatusProvider = NotifierProvider<RuntimeChainStatusNotifier, ChainStatus?>(
  RuntimeChainStatusNotifier.new,
);

/// Resolves the runtime-effective [ChainStatus] (user preference or active profile override).
final effectiveChainStatusProvider = Provider<ChainStatus>((ref) {
  final runtime = ref.watch(runtimeChainStatusProvider);
  final own = ref.watch(ConfigOptions.chainStatus);
  if (runtime != null && !runtime.isOff()) return runtime;
  if (!own.isOff()) return own;
  final list = ref.watch(mainOutboundsNotifierProvider).value;
  if (list != null && list.hasChainHop()) return ChainStatus.extraSecurity;
  return own;
});

/// The core's main proxy list: each group with only the item it selected, and the active chain
/// hop. The active proxy and the home proxy card share this one stream.
@Riverpod(keepAlive: true)
class MainOutboundsNotifier extends _$MainOutboundsNotifier with AppLogger {
  @override
  Stream<OutboundGroupList> build() {
    // ref.disposeDelay(const Duration(seconds: 20));
    final serviceRunning = ref.watch(serviceRunningProvider);
    // The core is set up again when the app comes back from the background, on
    // a new gRPC channel. The stream below lives on the old one, so it has to be
    // opened again; serviceRunning stays true throughout and would not do it.
    ref.watch(coreRestartSignalProvider);
    if (serviceRunning != _lastServiceRunning) {
      _lastServiceRunning = serviceRunning;
      _wasConnectionValid = false;
      _resubscribeDelay = _minResubscribeDelay;
    }
    if (!serviceRunning) {
      // Emit an empty list, so the active proxy becomes an empty outbound (delay 0) and
      // disconnect clears the last ping. Stream.error alone kept the previous AsyncData via
      // copyWithPrevious, so the tray/dock stayed green and the UI still showed the old ms value.
      return Stream.value(OutboundGroupList());
    }
    Timer? resubscribe;
    ref.onDispose(() => resubscribe?.cancel());
    var received = 0;
    return _proxyRepo
        .watchActiveProxies()
        // A failed stream used to become an empty outbound with no delay, which the
        // connection button shows as a yellow "connecting" that never clears. The
        // tunnel itself is fine, so the last known outbound stays and the stream is
        // opened again below.
        .where((event) => event.isRight())
        .map((event) => event.getOrElse((l) => OutboundGroupList()))
        .doOnData((list) {
          // The first event is the core service's cached list, sent even when
          // the call fails; only a later one shows the stream really works.
          if (++received > 1) _resubscribeDelay = _minResubscribeDelay;
          _handleConnectionHaptic(_activeOf(list, ref.read(effectiveChainStatusProvider)).urlTestDelay);
          unawaited(_applyPendingAutoMode(list));
        })
        .doOnDone(() {
          // gRPC ends the stream when its connection drops, e.g. once iOS suspends
          // the app or the Mac sleeps. Nothing else would ever open it again.
          // While it keeps failing the wait doubles, so a core that stays
          // unreachable is not retried, and logged as an error, every 2 seconds.
          loggy.debug("active proxy stream ended, resubscribing in $_resubscribeDelay");
          resubscribe = Timer(_resubscribeDelay, ref.invalidateSelf);
          final doubled = _resubscribeDelay * 2;
          _resubscribeDelay = doubled < _maxResubscribeDelay ? doubled : _maxResubscribeDelay;
        });
  }

  ProxyRepository get _proxyRepo => ref.read(proxyRepositoryProvider);

  /// Sets the auto mode and moves the main group to the mode's group, now if the core runs, else
  /// once it does: the core keeps the main group's last pick (the lowest group, the balance group or
  /// a server) over the mode, across restarts too, so the mode alone would change nothing for a
  /// user who once picked.
  Future<void> chooseAutoMode(DefaultProxy mode) async {
    await ref.read(Preferences.autoModeSelectPending.notifier).update(true);
    await ref.read(ConfigOptions.defaultProxy.notifier).update(mode);
    if (state.value case final list?) await _applyPendingAutoMode(list);
  }

  Future<void> _applyPendingAutoMode(OutboundGroupList list) async {
    if (!ref.read(Preferences.autoModeSelectPending)) return;
    final main = list.items.firstOrNull;
    if (main == null || main.tag.isEmpty) return;
    await ref.read(Preferences.autoModeSelectPending.notifier).update(false);
    final target = ref.read(ConfigOptions.defaultProxy).usesBalanceGroup ? balanceGroupTag : lowestGroupTag;
    if (main.selected == target) return;
    await _proxyRepo.selectProxy(main.tag, target).getOrElse((err) {
      // a profile of one server has neither group: there is nothing to pick
      loggy.info("auto mode: main group not moved to $target", err);
      return unit;
    }).run();
  }

  /// Whether the tunnel currently has a valid ping. Tracked so haptics fire only
  /// on real transitions (connect / timeout / recover), not on every ping update.
  bool _wasConnectionValid = false;
  bool? _lastServiceRunning;

  static const _minResubscribeDelay = Duration(seconds: 2);
  static const _maxResubscribeDelay = Duration(seconds: 30);
  Duration _resubscribeDelay = _minResubscribeDelay;

  void _handleConnectionHaptic(int urlTestDelay) {
    final isValid = ConnectionConst.isValidDelay(urlTestDelay);
    if (isValid == _wasConnectionValid) return;
    _wasConnectionValid = isValid;
    final haptic = ref.read(hapticServiceProvider.notifier);
    if (isValid) {
      // connected successfully, or recovered after a timeout
      haptic.heavyImpact();
    } else {
      // still connected but the ping timed out → medium then heavy
      haptic.mediumImpact();
      Future.delayed(const Duration(milliseconds: 150), haptic.heavyImpact);
    }
  }
}

/// The outbound the traffic leaves through, whose ping tells whether the whole path works: with
/// extra security the hop (it dials through the user's pick), else the pick, the main group's only item.
OutboundInfo _activeOf(OutboundGroupList list, ChainStatus chain) => chain.isExtraSecurity() && list.hasChainHop()
    ? list.chainHop
    : list.items.firstOrNull?.items.firstOrNull ?? OutboundInfo();

@Riverpod(keepAlive: true)
class ActiveProxyNotifier extends _$ActiveProxyNotifier with AppLogger {
  // Follows the shared list state for state, loading and error alike, so readers see what
  // they saw when this notifier owned the stream.
  @override
  AsyncValue<OutboundInfo> build() {
    final chain = ref.watch(effectiveChainStatusProvider);
    return ref.watch(mainOutboundsNotifierProvider).whenData((list) => _activeOf(list, chain));
  }

  final _urlTestThrottler = Throttler(const Duration(seconds: 1));

  Future<void> urlTest(String? groupTag_) async {
    final groupTag = groupTag_ ?? "";
    _urlTestThrottler(() {
      if (state case AsyncData()) {
        unawaited(() async {
          await ref.read(hapticServiceProvider.notifier).lightImpact();
          await ref.read(proxyRepositoryProvider).urlTest(groupTag).getOrElse((err) {
            loggy.warning("error testing group", err);
            return unit;
          }).run();
        }());
      }
    });
  }

  /// Hands [mainGroup]'s choice to the lowest-delay group.
  Future<void> switchToLowest(String mainGroup) async {
    await ref.read(hapticServiceProvider.notifier).lightImpact();
    await ref.read(proxyRepositoryProvider).selectProxy(mainGroup, lowestGroupTag).map((_) => true).getOrElse((err) {
      loggy.warning("error switching to lowest", err);
      final t = ref.read(translationsProvider).requireValue;
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.pages.proxies.switchFailed);
      return false;
    }).run();
  }
}

/// What the home proxy card shows; null until the core has sent a message.
@Riverpod(keepAlive: true)
class ActiveProxyCard extends _$ActiveProxyCard {
  /// The chain and mode whose hop is connecting, and since when.
  ({String hop, DateTime since})? _connecting;

  @visibleForTesting
  DateTime now() => DateTime.now();

  @override
  ActiveProxyCardData? build() {
    final list = ref.watch(mainOutboundsNotifierProvider).value;
    if (list == null) return null;
    final chain = ref.watch(effectiveChainStatusProvider);
    final card = ActiveProxyCardData.from(
      list,
      chain: chain,
      hopMode: ref.watch(chain.isUnblocker() ? ConfigOptions.unblockerMode : ConfigOptions.extraSecurityMode),
    );
    if (card == null || card.hopStatus != StepStatus.connecting) {
      _connecting = null;
      return card;
    }
    // Another chain or mode is another hop: its wait starts over.
    final hop = '${chain.name}/${card.hopMode.name}';
    if (_connecting?.hop != hop) _connecting = (hop: hop, since: now());
    final waited = now().difference(_connecting!.since);
    // build again when the hop turns slow, then failed
    final next = [
      ActiveProxyCardData.hopSlowAfter,
      ActiveProxyCardData.hopFailAfter,
    ].where((d) => d > waited).firstOrNull;
    if (next != null) {
      final timer = Timer(next - waited, ref.invalidateSelf);
      ref.onDispose(timer.cancel);
    }
    return card.hopWaited(waited);
  }
}

/// Each step of the path the traffic takes; null while the core is not running or has not sent
/// its list yet.
@Riverpod(keepAlive: true)
ConnectionHealth? connectionHealth(Ref ref) {
  final status = ref.watch(connectionNotifierProvider).value;
  if (status == null || !status.isRunning) return null;
  final list = ref.watch(mainOutboundsNotifierProvider).value;
  if (list == null) return null;
  return ConnectionHealth.from(status, list, ref.watch(effectiveChainStatusProvider));
}
