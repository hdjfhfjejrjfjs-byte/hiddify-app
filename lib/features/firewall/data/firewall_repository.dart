import 'dart:io';
import 'dart:isolate';

import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final firewallRepositoryProvider = Provider<FirewallRepository>((ref) {
  return const RustFirewallRepository();
});

/// Repository interface wrapping `libhiddify_rust`'s `hiddify-firewall` engine.
abstract interface class FirewallRepository {
  Future<FirewallStatus> status({
    required String workingDir,
    bool useAppleNetworkExtension = false,
  });

  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy);

  Future<FirewallStatus> disable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  });

  Future<FirewallStatus> emergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  });

  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request);

  Future<FirewallRulePreview> previewRules(
    FirewallPolicyInput policy, {
    String? overrideBackend,
  });

  Future<List<String>> extractEndpointsFromConfigFile(String configFilePath);

  Future<List<String>> resolveEndpointsFromConfigFile(
    String configFilePath, {
    int timeoutMs = 2500,
  });

  Future<bool> stopDaemon(String workingDir);

  bool validateIpOrCidr(String input, {bool singleIpOnly = false});
}

/// Production `dart:ffi` implementation executing all blocking OS / kernel calls on a background isolate.
class RustFirewallRepository implements FirewallRepository {
  const RustFirewallRepository();

  static FirewallBackendKind _fallbackBackend(bool useAppleNe) {
    if (Platform.isIOS) return FirewallBackendKind.iosNetworkExtension;
    if (Platform.isAndroid) return FirewallBackendKind.androidVpnLockdown;
    if (Platform.isMacOS) {
      return useAppleNe ? FirewallBackendKind.macosNetworkExtension : FirewallBackendKind.macosPf;
    }
    if (Platform.isLinux) return FirewallBackendKind.linuxNftables;
    if (Platform.isWindows) return FirewallBackendKind.windowsWfp;
    return FirewallBackendKind.unsupported;
  }

  @override
  Future<FirewallStatus> status({
    required String workingDir,
    bool useAppleNetworkExtension = false,
  }) async {
    final map = await Isolate.run(
      () => hiddifyRust.firewallStatus(
        workingDir: workingDir,
        useAppleNetworkExtension: useAppleNetworkExtension,
      ),
    );
    if (map == null) {
      return FirewallStatus(
        supported: false,
        backend: _fallbackBackend(useAppleNetworkExtension),
      );
    }
    return FirewallStatus.fromJson(map);
  }

  @override
  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy) async {
    final payload = policy.toJson();
    final map = await Isolate.run(() => hiddifyRust.firewallApplyPolicy(payload));
    if (map == null) {
      return FirewallStatus(
        ok: false,
        supported: false,
        backend: _fallbackBackend(policy.useAppleNetworkExtension),
        mode: policy.mode,
        phase: policy.phase,
        lastError: 'libhiddify_rust firewall FFI is unavailable',
      );
    }
    return FirewallStatus.fromJson(map);
  }

  @override
  Future<FirewallStatus> disable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async {
    final map = await Isolate.run(
      () => hiddifyRust.firewallDisable(
        workingDir: workingDir,
        elevateIfNeeded: elevateIfNeeded,
        helperBinaryPath: helperBinaryPath,
      ),
    );
    if (map == null) return const FirewallStatus(supported: false);
    return FirewallStatus.fromJson(map);
  }

  @override
  Future<FirewallStatus> emergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async {
    final map = await Isolate.run(
      () => hiddifyRust.firewallEmergencyReset(
        workingDir: workingDir,
        elevateIfNeeded: elevateIfNeeded,
        helperBinaryPath: helperBinaryPath,
      ),
    );
    if (map == null) return const FirewallStatus(supported: false);
    return FirewallStatus.fromJson(map);
  }

  @override
  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request) async {
    final map = await Isolate.run(() => hiddifyRust.firewallReconcileStartup(request));
    if (map == null) return const FirewallStatus(supported: false);
    return FirewallStatus.fromJson(map);
  }

  @override
  Future<FirewallRulePreview> previewRules(
    FirewallPolicyInput policy, {
    String? overrideBackend,
  }) async {
    final payload = <String, dynamic>{
      ...policy.toJson(),
      if (overrideBackend != null) 'overrideBackend': overrideBackend,
    };
    final map = await Isolate.run(() => hiddifyRust.firewallPreviewRules(payload));
    if (map == null) {
      return FirewallRulePreview(
        ok: false,
        backend: _fallbackBackend(policy.useAppleNetworkExtension),
        shouldActivate: false,
        anchors: const [],
        renderedScript: '',
        mobilePolicy: const MobileTunnelPolicy(),
        error: 'libhiddify_rust firewall FFI is unavailable',
      );
    }
    return FirewallRulePreview.fromJson(map);
  }

  @override
  Future<List<String>> extractEndpointsFromConfigFile(String configFilePath) {
    return Isolate.run(() {
      final file = File(configFilePath);
      if (!file.existsSync()) return const <String>[];
      final raw = file.readAsStringSync();
      if (raw.isEmpty) return const <String>[];
      return hiddifyRust.firewallExtractEndpoints(raw) ?? const <String>[];
    });
  }

  @override
  Future<List<String>> resolveEndpointsFromConfigFile(
    String configFilePath, {
    int timeoutMs = 2500,
  }) {
    return Isolate.run(() {
      final file = File(configFilePath);
      if (!file.existsSync()) return const <String>[];
      final raw = file.readAsStringSync();
      if (raw.isEmpty) return const <String>[];
      return hiddifyRust.firewallResolveEndpoints(raw, timeoutMs: timeoutMs) ??
          hiddifyRust.firewallExtractEndpoints(raw) ??
          const <String>[];
    });
  }

  @override
  Future<bool> stopDaemon(String workingDir) {
    if (workingDir.trim().isEmpty) return Future<bool>.value(false);
    return Isolate.run(() => hiddifyRust.firewallStopDaemon(workingDir));
  }

  @override
  bool validateIpOrCidr(String input, {bool singleIpOnly = false}) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return false;
    if (singleIpOnly && trimmed.contains('/')) return false;

    final rustValid = hiddifyRust.isIpCidr(trimmed);
    final syntaxOk = rustValid ?? _pureDartIpCidrCheck(trimmed);
    if (!syntaxOk) return false;

    final parts = trimmed.split('/');
    final parsed = InternetAddress.tryParse(parts.first);
    if (parsed == null) return false;

    final raw = List<int>.from(parsed.rawAddress);
    if (parts.length == 2) {
      final prefix = int.tryParse(parts[1]);
      // Reject broad whole-internet prefixes (< /4, e.g. 0.0.0.0/0, 128.0.0.0/1, 8000::/1, 2000::/3)
      if (prefix == null || prefix < 4) return false;
      var bitsLeft = prefix;
      for (var i = 0; i < raw.length; i++) {
        if (bitsLeft >= 8) {
          bitsLeft -= 8;
        } else if (bitsLeft > 0) {
          final mask = (0xFF << (8 - bitsLeft)) & 0xFF;
          raw[i] &= mask;
          bitsLeft = 0;
        } else {
          raw[i] = 0;
        }
      }
    }
    if (raw.every((b) => b == 0)) return false;
    return true;
  }

  static bool _pureDartIpCidrCheck(String input) {
    final parts = input.split('/');
    if (parts.length > 2) return false;
    final addr = InternetAddress.tryParse(parts[0]);
    if (addr == null) return false;
    if (parts.length == 1) return true;
    final prefix = int.tryParse(parts[1]);
    if (prefix == null || prefix < 0) return false;
    final max = addr.type == InternetAddressType.IPv6 ? 128 : 32;
    return prefix <= max;
  }
}
