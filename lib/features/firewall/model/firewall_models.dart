import 'package:flutter/foundation.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/utils/platform_utils.dart';

/// Firewall / KillSwitch operating mode (migrated from Amnezia VPN's Auto/Soft & Always-On/Strict).
enum KillSwitchMode {
  off('off'),
  soft('soft'),
  strict('strict');

  const KillSwitchMode(this.key);

  final String key;

  bool get isEnabled => this != KillSwitchMode.off;

  static KillSwitchMode fromKey(String? raw) => switch (raw?.trim().toLowerCase()) {
    'soft' || 'auto' || 'session' => KillSwitchMode.soft,
    'strict' || 'always' || 'always_on' || 'lockdown' => KillSwitchMode.strict,
    _ => KillSwitchMode.off,
  };

  String presentTitle(Translations t) => switch (this) {
    KillSwitchMode.off => t.pages.settings.firewall.modes.off,
    KillSwitchMode.soft => t.pages.settings.firewall.modes.soft,
    KillSwitchMode.strict => t.pages.settings.firewall.modes.strict,
  };

  String presentDescription(Translations t) => switch (this) {
    KillSwitchMode.off => t.pages.settings.firewall.modes.offDesc,
    KillSwitchMode.soft => t.pages.settings.firewall.modes.softDesc,
    KillSwitchMode.strict => t.pages.settings.firewall.modes.strictDesc,
  };

  String presentShort(Translations t) => switch (this) {
    KillSwitchMode.off => t.pages.settings.firewall.shortModes.off,
    KillSwitchMode.soft => t.pages.settings.firewall.shortModes.soft,
    KillSwitchMode.strict => t.pages.settings.firewall.shortModes.strict,
  };
}

/// Connection lifecycle phase sent to the Rust firewall state machine.
enum FirewallConnectionPhase {
  disconnected('disconnected'),
  connecting('connecting'),
  connected('connected'),
  reconnecting('reconnecting');

  const FirewallConnectionPhase(this.key);

  final String key;

  static FirewallConnectionPhase fromKey(String? raw) => switch (raw?.trim().toLowerCase()) {
    'connecting' || 'starting' => FirewallConnectionPhase.connecting,
    'connected' || 'started' => FirewallConnectionPhase.connected,
    'reconnecting' || 'waiting' => FirewallConnectionPhase.reconnecting,
    _ => FirewallConnectionPhase.disconnected,
  };
}

/// Native kernel / OS tunnel backend reported by `hiddify-firewall`.
enum FirewallBackendKind {
  macosPf('macos_pf', 'macOS PF'),
  macosNetworkExtension('macos_network_extension', 'Apple NetworkExtension'),
  linuxNftables('linux_nftables', 'Linux nftables'),
  linuxIptables('linux_iptables', 'Linux iptables'),
  windowsWfp('windows_wfp', 'Windows WFP'),
  iosNetworkExtension('ios_network_extension', 'iOS NetworkExtension'),
  androidVpnLockdown('android_vpn_lockdown', 'Android VPN Lockdown'),
  unsupported('unsupported', 'Unsupported');

  const FirewallBackendKind(this.key, this.displayLabel);

  final String key;
  final String displayLabel;

  bool get isDesktopHostFirewall =>
      this == FirewallBackendKind.macosPf ||
      this == FirewallBackendKind.linuxNftables ||
      this == FirewallBackendKind.linuxIptables ||
      this == FirewallBackendKind.windowsWfp;

  static FirewallBackendKind fromKey(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final item in FirewallBackendKind.values) {
      if (item.key == normalized) return item;
    }
    return FirewallBackendKind.unsupported;
  }
}

/// Tunnel lockdown flags computed by Rust for Apple `NEPacketTunnelProvider` & Android `VpnService`.
@immutable
class MobileTunnelPolicy {
  const MobileTunnelPolicy({
    this.includeAllNetworks = false,
    this.excludeLocalNetworks = true,
    this.enforceRoutes = false,
    this.androidAlwaysOnRecommended = false,
    this.strictLockdownNotice = false,
  });

  factory MobileTunnelPolicy.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const MobileTunnelPolicy();
    return MobileTunnelPolicy(
      includeAllNetworks: json['includeAllNetworks'] == true,
      excludeLocalNetworks: json['excludeLocalNetworks'] != false,
      enforceRoutes: json['enforceRoutes'] == true,
      androidAlwaysOnRecommended: json['androidAlwaysOnRecommended'] == true,
      strictLockdownNotice: json['strictLockdownNotice'] == true,
    );
  }

  final bool includeAllNetworks;
  final bool excludeLocalNetworks;
  final bool enforceRoutes;
  final bool androidAlwaysOnRecommended;
  final bool strictLockdownNotice;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MobileTunnelPolicy &&
          includeAllNetworks == other.includeAllNetworks &&
          excludeLocalNetworks == other.excludeLocalNetworks &&
          enforceRoutes == other.enforceRoutes &&
          androidAlwaysOnRecommended == other.androidAlwaysOnRecommended &&
          strictLockdownNotice == other.strictLockdownNotice;

  @override
  int get hashCode => Object.hash(
    includeAllNetworks,
    excludeLocalNetworks,
    enforceRoutes,
    androidAlwaysOnRecommended,
    strictLockdownNotice,
  );
}

/// Immutable declarative policy payload sent across FFI to `hiddify_firewall_apply_policy_json`.
@immutable
class FirewallPolicyInput {
  const FirewallPolicyInput({
    required this.workingDir,
    required this.mode,
    required this.phase,
    this.userInitiatedDisconnect = true,
    this.serviceMode = 'tun',
    this.allowLan = true,
    this.blockIpv6 = true,
    this.dnsLeakProtection = true,
    this.tunInterface,
    this.tunAdapterLuid,
    this.allowedEndpoints = const <String>[],
    this.allowedCidrs = const <String>[],
    this.blockedCidrs = const <String>[],
    this.allowedDns = const <String>[],
    this.coreExecutablePath,
    this.coreExecutablePaths = const <String>[],
    this.localProxyPort,
    this.useAppleNetworkExtension = false,
    this.elevateIfNeeded = false,
    this.helperBinaryPath,
  });

  final String workingDir;
  final KillSwitchMode mode;
  final FirewallConnectionPhase phase;
  final bool userInitiatedDisconnect;
  final String serviceMode;
  final bool allowLan;
  final bool blockIpv6;
  final bool dnsLeakProtection;
  final String? tunInterface;
  final int? tunAdapterLuid;
  final List<String> allowedEndpoints;
  final List<String> allowedCidrs;
  final List<String> blockedCidrs;
  final List<String> allowedDns;
  final String? coreExecutablePath;
  final List<String> coreExecutablePaths;
  final int? localProxyPort;
  final bool useAppleNetworkExtension;
  final bool elevateIfNeeded;
  final String? helperBinaryPath;

  bool sameEffectivePolicy(FirewallPolicyInput other) =>
      workingDir == other.workingDir &&
      mode == other.mode &&
      phase == other.phase &&
      userInitiatedDisconnect == other.userInitiatedDisconnect &&
      serviceMode == other.serviceMode &&
      allowLan == other.allowLan &&
      blockIpv6 == other.blockIpv6 &&
      dnsLeakProtection == other.dnsLeakProtection &&
      tunInterface == other.tunInterface &&
      tunAdapterLuid == other.tunAdapterLuid &&
      listEquals(allowedEndpoints, other.allowedEndpoints) &&
      listEquals(allowedCidrs, other.allowedCidrs) &&
      listEquals(blockedCidrs, other.blockedCidrs) &&
      listEquals(allowedDns, other.allowedDns) &&
      coreExecutablePath == other.coreExecutablePath &&
      listEquals(coreExecutablePaths, other.coreExecutablePaths) &&
      localProxyPort == other.localProxyPort &&
      useAppleNetworkExtension == other.useAppleNetworkExtension;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'workingDir': workingDir,
    'mode': mode.key,
    'phase': phase.key,
    'userInitiatedDisconnect': userInitiatedDisconnect,
    'serviceMode': switch (serviceMode) {
      'vpn' || 'tun' || 'router' => 'tun',
      'systemProxy' || 'system-proxy' || 'system_proxy' => 'system_proxy',
      _ => 'proxy_only',
    },
    'allowLan': allowLan,
    'blockIpv6': blockIpv6,
    'dnsLeakProtection': dnsLeakProtection,
    if (tunInterface != null) 'tunInterface': tunInterface,
    if (tunAdapterLuid != null) 'tunAdapterLuid': tunAdapterLuid,
    'allowedEndpoints': allowedEndpoints,
    'allowedCidrs': allowedCidrs,
    'blockedCidrs': blockedCidrs,
    'allowedDns': allowedDns,
    if (coreExecutablePath != null) 'coreExecutablePath': coreExecutablePath,
    if (coreExecutablePaths.isNotEmpty) 'coreExecutablePaths': coreExecutablePaths,
    if (localProxyPort != null) 'localProxyPort': localProxyPort,
    'useAppleNetworkExtension': useAppleNetworkExtension,
    'elevateIfNeeded': elevateIfNeeded,
    if (helperBinaryPath != null) 'helperBinaryPath': helperBinaryPath,
  };
}

/// Live status snapshot returned by the Rust firewall engine.
@immutable
class FirewallStatus {
  const FirewallStatus({
    this.ok = true,
    this.supported = true,
    this.active = false,
    this.installedInKernel = false,
    this.hasPrivilege = false,
    this.elevationAvailable = false,
    this.backend = FirewallBackendKind.unsupported,
    this.mode = KillSwitchMode.off,
    this.phase = FirewallConnectionPhase.disconnected,
    this.strictLockdown = false,
    this.leftoverRecovered = false,
    this.activeRuleCount = 0,
    this.allowedEndpoints = const <String>[],
    this.mobilePolicy = const MobileTunnelPolicy(),
    this.updatedAtUnixMs = 0,
    this.lastError,
  });

  factory FirewallStatus.fromJson(Map<String, dynamic> json) {
    return FirewallStatus(
      ok: json['ok'] != false,
      supported: json['supported'] != false,
      active: json['active'] == true,
      installedInKernel: json['installedInKernel'] == true,
      hasPrivilege: json['hasPrivilege'] == true,
      elevationAvailable: json['elevationAvailable'] == true,
      backend: FirewallBackendKind.fromKey(json['backend'] as String?),
      mode: KillSwitchMode.fromKey(json['mode'] as String?),
      phase: FirewallConnectionPhase.fromKey(json['phase'] as String?),
      strictLockdown: json['strictLockdown'] == true,
      leftoverRecovered: json['leftoverRecovered'] == true,
      activeRuleCount: ((json['activeRuleCount'] ?? 0) as num).toInt(),
      allowedEndpoints: [
        for (final item in (json['allowedEndpoints'] as List<dynamic>? ?? const []))
          if (item is String) item,
      ],
      mobilePolicy: MobileTunnelPolicy.fromJson(json['mobilePolicy'] as Map<String, dynamic>?),
      updatedAtUnixMs: ((json['updatedAtUnixMs'] ?? 0) as num).toInt(),
      lastError: json['lastError'] as String?,
    );
  }

  final bool ok;
  final bool supported;
  final bool active;
  final bool installedInKernel;
  final bool hasPrivilege;
  final bool elevationAvailable;
  final FirewallBackendKind backend;
  final KillSwitchMode mode;
  final FirewallConnectionPhase phase;
  final bool strictLockdown;
  final bool leftoverRecovered;
  final int activeRuleCount;
  final List<String> allowedEndpoints;
  final MobileTunnelPolicy mobilePolicy;
  final int updatedAtUnixMs;
  final String? lastError;

  bool get needsDesktopPrivilege =>
      mode.isEnabled && backend.isDesktopHostFirewall && !hasPrivilege && !active;

  bool get isElevationRefused {
    final err = (lastError ?? '').toLowerCase();
    return err.contains('elevation refused') || err.contains('user canceled') || err.contains('-128');
  }

  /// Canonical backend platform classification shared across Firewall & Blocklist UI.
  bool get isAppleNeBackend =>
      backend == FirewallBackendKind.iosNetworkExtension ||
      backend == FirewallBackendKind.macosNetworkExtension ||
      PlatformUtils.isIOS;

  bool get isAndroidBackend =>
      backend == FirewallBackendKind.androidVpnLockdown || PlatformUtils.isAndroid;

  bool get isHostFirewallBackend => !isAppleNeBackend && !isAndroidBackend;

  FirewallStatus copyWith({
    bool? ok,
    bool? supported,
    bool? active,
    bool? installedInKernel,
    bool? hasPrivilege,
    bool? elevationAvailable,
    FirewallBackendKind? backend,
    KillSwitchMode? mode,
    FirewallConnectionPhase? phase,
    bool? strictLockdown,
    bool? leftoverRecovered,
    int? activeRuleCount,
    List<String>? allowedEndpoints,
    MobileTunnelPolicy? mobilePolicy,
    int? updatedAtUnixMs,
    String? lastError,
    bool clearError = false,
  }) {
    return FirewallStatus(
      ok: ok ?? this.ok,
      supported: supported ?? this.supported,
      active: active ?? this.active,
      installedInKernel: installedInKernel ?? this.installedInKernel,
      hasPrivilege: hasPrivilege ?? this.hasPrivilege,
      elevationAvailable: elevationAvailable ?? this.elevationAvailable,
      backend: backend ?? this.backend,
      mode: mode ?? this.mode,
      phase: phase ?? this.phase,
      strictLockdown: strictLockdown ?? this.strictLockdown,
      leftoverRecovered: leftoverRecovered ?? this.leftoverRecovered,
      activeRuleCount: activeRuleCount ?? this.activeRuleCount,
      allowedEndpoints: allowedEndpoints ?? this.allowedEndpoints,
      mobilePolicy: mobilePolicy ?? this.mobilePolicy,
      updatedAtUnixMs: updatedAtUnixMs ?? this.updatedAtUnixMs,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Single anchor/chain preview inside [FirewallRulePreview].
@immutable
class RuleAnchorPreview {
  const RuleAnchorPreview({
    required this.name,
    required this.description,
    required this.enabled,
    required this.content,
  });

  factory RuleAnchorPreview.fromJson(Map<String, dynamic> json) {
    return RuleAnchorPreview(
      name: (json['name'] as String?) ?? '',
      description: (json['description'] as String?) ?? '',
      enabled: json['enabled'] == true,
      content: (json['content'] as String?) ?? '',
    );
  }

  final String name;
  final String description;
  final bool enabled;
  final String content;
}

/// Rendered platform ruleset preview returned by `hiddify_firewall_preview_rules_json`.
@immutable
class FirewallRulePreview {
  const FirewallRulePreview({
    required this.ok,
    required this.backend,
    required this.shouldActivate,
    required this.anchors,
    required this.renderedScript,
    required this.mobilePolicy,
    this.error,
  });

  factory FirewallRulePreview.fromJson(Map<String, dynamic> json) {
    return FirewallRulePreview(
      ok: json['ok'] != false,
      backend: FirewallBackendKind.fromKey(json['backend'] as String?),
      shouldActivate: json['shouldActivate'] == true,
      anchors: [
        for (final item in (json['anchors'] as List<dynamic>? ?? const []))
          if (item is Map<String, dynamic>) RuleAnchorPreview.fromJson(item),
      ],
      renderedScript: (json['renderedScript'] as String?) ?? '',
      mobilePolicy: MobileTunnelPolicy.fromJson(json['mobilePolicy'] as Map<String, dynamic>?),
      error: json['error'] as String?,
    );
  }

  final bool ok;
  final FirewallBackendKind backend;
  final bool shouldActivate;
  final List<RuleAnchorPreview> anchors;
  final String renderedScript;
  final MobileTunnelPolicy mobilePolicy;
  final String? error;
}
