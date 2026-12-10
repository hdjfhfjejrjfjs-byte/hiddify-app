import 'package:hiddify/core/utils/preferences_utils.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Persistent user preferences for the Firewall / KillSwitch feature.
abstract class FirewallPreferences {
  static final mode = PreferencesNotifier.create<KillSwitchMode, String>(
    'kill_switch_mode',
    KillSwitchMode.off,
    mapFrom: KillSwitchMode.fromKey,
    mapTo: (value) => value.key,
  );

  static final allowLan = PreferencesNotifier.create<bool, bool>(
    'kill_switch_allow_lan',
    true,
  );

  static final blockIpv6 = PreferencesNotifier.create<bool, bool>(
    'kill_switch_block_ipv6',
    true,
  );

  static final dnsLeakProtection = PreferencesNotifier.create<bool, bool>(
    'kill_switch_dns_protection',
    true,
  );

  static final holdToStop = PreferencesNotifier.create<bool, bool>(
    'kill_switch_hold_to_stop',
    true,
  );

  static final isEnabled = Provider<bool>((ref) => ref.watch(mode).isEnabled);

  static final holdToStopActive = Provider<bool>(
    (ref) => ref.watch(mode).isEnabled && ref.watch(holdToStop),
  );

  static final allowedCidrs = PreferencesNotifier.create<List<String>, List<String>>(
    'kill_switch_allowed_cidrs',
    <String>[],
  );

  static final allowedDns = PreferencesNotifier.create<List<String>, List<String>>(
    'kill_switch_allowed_dns',
    <String>[],
  );

  static final blockedCidrs = PreferencesNotifier.create<List<String>, List<String>>(
    'kill_switch_blocked_cidrs',
    <String>[],
  );
}
