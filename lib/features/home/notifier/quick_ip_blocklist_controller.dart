import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Stable name for the user-editable routing rule managed by quick IP blocking from the live map.
const String kQuickIpBlocklistRuleName = 'IP Blocklist';

/// Outcome of a quick-block / quick-unblock request.
enum QuickBlockIpStatus {
  blocked,
  alreadyBlocked,
  unblocked,
  invalidIp,
  fakeIp,
  loopbackIp,
  failed,
}

@immutable
class QuickBlockIpResult {
  const QuickBlockIpResult({
    required this.status,
    this.cidr,
  });

  final QuickBlockIpStatus status;
  final String? cidr;

  bool get isSuccess =>
      status == QuickBlockIpStatus.blocked ||
      status == QuickBlockIpStatus.alreadyBlocked ||
      status == QuickBlockIpStatus.unblocked;
}

/// Snapshot of single-host CIDRs currently blocked by active `Outbound.block` routing rules.
@immutable
class QuickBlocklistState {
  const QuickBlocklistState({
    this.quickBlockedCidrs = const <String>{},
    this.otherBlockedCidrs = const <String>{},
  });

  static const empty = QuickBlocklistState();

  /// Normalized `/32` or `/128` CIDRs currently active in the dedicated [kQuickIpBlocklistRuleName] rule.
  final Set<String> quickBlockedCidrs;

  /// Normalized `/32` or `/128` CIDRs currently active in any other enabled `Outbound.block` rule.
  final Set<String> otherBlockedCidrs;

  bool isQuickBlocked(String cidr) => quickBlockedCidrs.contains(cidr);

  bool isBlockedByOtherRule(String cidr) => otherBlockedCidrs.contains(cidr);

  bool isBlocked(String cidr) => isQuickBlocked(cidr) || isBlockedByOtherRule(cidr);

  @override
  bool operator ==(Object other) =>
      other is QuickBlocklistState &&
      setEquals(other.quickBlockedCidrs, quickBlockedCidrs) &&
      setEquals(other.otherBlockedCidrs, otherBlockedCidrs);

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(quickBlockedCidrs),
        Object.hashAllUnordered(otherBlockedCidrs),
      );
}

bool _isIpv6FakeIp(Uint8List raw) {
  // sing-box default IPv6 FakeIP range: fc00::/18
  return raw.length == 16 && raw[0] == 0xfc && (raw[1] & 0xc0) == 0x00;
}

bool _isUnspecified(Uint8List raw) {
  for (final byte in raw) {
    if (byte != 0) return false;
  }
  return true;
}

InternetAddress _unwrapIpv4Mapped(InternetAddress addr) {
  if (addr.type != InternetAddressType.IPv6) return addr;
  final raw = addr.rawAddress;
  if (raw.length != 16) return addr;
  for (var i = 0; i < 10; i++) {
    if (raw[i] != 0) return addr;
  }
  if (raw[10] == 0xff && raw[11] == 0xff) {
    return InternetAddress.fromRawAddress(Uint8List.fromList(raw.sublist(12, 16)));
  }
  return addr;
}

String _stripBracketsAndZone(String raw) {
  var s = raw.trim();
  if (s.startsWith('[') && s.endsWith(']') && s.length > 2) {
    s = s.substring(1, s.length - 1).trim();
  }
  final zoneIdx = s.indexOf('%');
  if (zoneIdx > 0) {
    s = s.substring(0, zoneIdx);
  }
  return s;
}

/// Validates a destination IP from a live connection and normalizes it to a host CIDR (`/32` or `/128`).
///
/// Rejects empty/invalid addresses, synthetic FakeIP ranges (`198.18.0.0/15`, `fc00::/18`, or `dnsMode == fake-ip`),
/// loopback (`127.0.0.0/8`, `::1`), and unspecified (`0.0.0.0`, `::`).
({String? cidr, QuickBlockIpStatus? rejection}) validateBlockableIp(
  String rawIp, {
  bool isFake = false,
  String dnsMode = '',
}) {
  final cleaned = _stripBracketsAndZone(rawIp);
  if (cleaned.isEmpty) {
    return (cidr: null, rejection: isFake ? QuickBlockIpStatus.fakeIp : QuickBlockIpStatus.invalidIp);
  }
  if (isFake || isFakeIp(cleaned, dnsMode: dnsMode)) {
    return (cidr: null, rejection: QuickBlockIpStatus.fakeIp);
  }

  final parsed = InternetAddress.tryParse(cleaned);
  if (parsed == null) {
    return (cidr: null, rejection: QuickBlockIpStatus.invalidIp);
  }

  final addr = _unwrapIpv4Mapped(parsed);
  final raw = addr.rawAddress;

  if (addr.type == InternetAddressType.IPv4) {
    if (isFakeIp(addr.address)) {
      return (cidr: null, rejection: QuickBlockIpStatus.fakeIp);
    }
    if (addr.isLoopback || _isUnspecified(raw)) {
      return (cidr: null, rejection: QuickBlockIpStatus.loopbackIp);
    }
    return (cidr: '${addr.address}/32', rejection: null);
  }

  if (_isIpv6FakeIp(raw)) {
    return (cidr: null, rejection: QuickBlockIpStatus.fakeIp);
  }
  if (addr.isLoopback || _isUnspecified(raw)) {
    return (cidr: null, rejection: QuickBlockIpStatus.loopbackIp);
  }
  return (cidr: '${addr.address.toLowerCase()}/128', rejection: null);
}

/// Normalizes a stored `ip_cidr` entry if it represents a single host IP (`a.b.c.d`, `a.b.c.d/32`,
/// `2001:db8::1`, or `2001:db8::1/128`). Returns `null` for broader subnets (e.g. `/24`) or invalid strings.
String? normalizeSingleIpCidrEntry(String entry) {
  final trimmed = entry.trim();
  if (trimmed.isEmpty) return null;

  final slashIdx = trimmed.indexOf('/');
  String ipPart;
  int? prefix;
  if (slashIdx >= 0) {
    ipPart = trimmed.substring(0, slashIdx);
    prefix = int.tryParse(trimmed.substring(slashIdx + 1).trim());
    if (prefix == null) return null;
  } else {
    ipPart = trimmed;
  }

  final parsed = InternetAddress.tryParse(_stripBracketsAndZone(ipPart));
  if (parsed == null) return null;

  if (parsed.type == InternetAddressType.IPv4) {
    if (prefix != null && prefix != 32) return null;
    return '${parsed.address}/32';
  }

  if (prefix != null && prefix != 128) return null;
  final unwrapped = _unwrapIpv4Mapped(parsed);
  if (unwrapped.type == InternetAddressType.IPv4) {
    return '${unwrapped.address}/32';
  }
  return '${unwrapped.address.toLowerCase()}/128';
}

/// Finds the dedicated quick-blocklist rule in [rules], if present.
Rule? findQuickIpBlocklistRule(List<Rule> rules) {
  for (final rule in rules) {
    if (rule.name == kQuickIpBlocklistRuleName && rule.outbound == Outbound.block) {
      return rule;
    }
  }
  return null;
}

/// Returns `true` if [rule] has matching criteria other than `ipCidrs`.
bool ruleHasOtherConditions(Rule rule) {
  return rule.ruleSets.isNotEmpty ||
      rule.packageNames.isNotEmpty ||
      rule.processNames.isNotEmpty ||
      rule.processPaths.isNotEmpty ||
      rule.portRanges.isNotEmpty ||
      rule.sourcePortRanges.isNotEmpty ||
      rule.protocols.isNotEmpty ||
      rule.sourceIpCidrs.isNotEmpty ||
      rule.domains.isNotEmpty ||
      rule.domainSuffixes.isNotEmpty ||
      rule.domainKeywords.isNotEmpty ||
      rule.domainRegexes.isNotEmpty;
}

/// Builds a new top-priority `Outbound.block` rule for [cidr].
Rule buildQuickIpBlocklistRule(String cidr) {
  return Rule(
    name: kQuickIpBlocklistRuleName,
    enabled: true,
    outbound: Outbound.block,
    network: Network.all,
    ipCidrs: [cidr],
  );
}

/// Returns a deep-copied rule with `enabled = true` and [cidr] appended if not already represented.
({Rule updatedRule, bool added}) addCidrToQuickBlocklistRule(Rule existing, String cidr) {
  final copy = existing.deepCopy();
  final alreadyHas = copy.ipCidrs.any((entry) => normalizeSingleIpCidrEntry(entry) == cidr);
  final wasDisabled = !copy.enabled;
  copy.enabled = true;
  if (!alreadyHas) {
    copy.ipCidrs.add(cidr);
  }
  return (updatedRule: copy, added: !alreadyHas || wasDisabled);
}

/// Returns a deep-copied rule with all entries matching [cidr] removed.
/// If no `ipCidrs` and no other match conditions remain, sets [shouldDelete] to `true`.
({Rule? updatedRule, bool shouldDelete, bool removed}) removeCidrFromQuickBlocklistRule(
  Rule existing,
  String cidr,
) {
  final copy = existing.deepCopy();
  final beforeLen = copy.ipCidrs.length;
  copy.ipCidrs.removeWhere((entry) => normalizeSingleIpCidrEntry(entry) == cidr);
  final removed = copy.ipCidrs.length != beforeLen;
  if (!removed) {
    return (updatedRule: null, shouldDelete: false, removed: false);
  }
  if (copy.ipCidrs.isEmpty && !ruleHasOtherConditions(copy)) {
    return (updatedRule: null, shouldDelete: true, removed: true);
  }
  return (updatedRule: copy, shouldDelete: false, removed: true);
}

/// Projects active single-host blocked CIDRs from [rules].
QuickBlocklistState extractQuickBlocklistState(List<Rule> rules) {
  final quick = <String>{};
  final other = <String>{};
  for (final rule in rules) {
    if (!rule.enabled || rule.outbound != Outbound.block) continue;
    final target = rule.name == kQuickIpBlocklistRuleName ? quick : other;
    for (final entry in rule.ipCidrs) {
      final norm = normalizeSingleIpCidrEntry(entry);
      if (norm != null) {
        target.add(norm);
      }
    }
  }
  return QuickBlocklistState(
    quickBlockedCidrs: Set.unmodifiable(quick),
    otherBlockedCidrs: Set.unmodifiable(other),
  );
}

/// Abstraction for adding/removing IPs in the user's routing blocklist.
/// Injectable for widget tests that run without native `hiddifyRust` FFI or disk directories.
abstract class QuickIpBlocklistController {
  Future<QuickBlockIpResult> blockIp(
    String rawIp, {
    bool isFake = false,
    String dnsMode = '',
  });

  Future<QuickBlockIpResult> unblockIp(
    String rawIp, {
    bool isFake = false,
    String dnsMode = '',
  });
}

class _RulesQuickIpBlocklistController implements QuickIpBlocklistController {
  _RulesQuickIpBlocklistController(this._ref);

  final Ref _ref;

  @override
  Future<QuickBlockIpResult> blockIp(
    String rawIp, {
    bool isFake = false,
    String dnsMode = '',
  }) async {
    final check = validateBlockableIp(rawIp, isFake: isFake, dnsMode: dnsMode);
    if (check.rejection != null || check.cidr == null) {
      return QuickBlockIpResult(status: check.rejection ?? QuickBlockIpStatus.invalidIp);
    }
    final cidr = check.cidr!;

    try {
      final rules = _ref.read(rulesNotifierProvider);
      final notifier = _ref.read(rulesNotifierProvider.notifier);
      final existing = findQuickIpBlocklistRule(rules);

      if (existing == null) {
        await notifier.addRule(buildQuickIpBlocklistRule(cidr));
        return QuickBlockIpResult(status: QuickBlockIpStatus.blocked, cidr: cidr);
      }

      final mutated = addCidrToQuickBlocklistRule(existing, cidr);
      if (!mutated.added) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.alreadyBlocked, cidr: cidr);
      }
      await notifier.updateRule(mutated.updatedRule);
      return QuickBlockIpResult(status: QuickBlockIpStatus.blocked, cidr: cidr);
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: cidr);
    }
  }

  @override
  Future<QuickBlockIpResult> unblockIp(
    String rawIp, {
    bool isFake = false,
    String dnsMode = '',
  }) async {
    final normalized = normalizeSingleIpCidrEntry(rawIp) ??
        validateBlockableIp(rawIp, isFake: isFake, dnsMode: dnsMode).cidr;
    if (normalized == null) {
      return const QuickBlockIpResult(status: QuickBlockIpStatus.invalidIp);
    }

    try {
      final rules = _ref.read(rulesNotifierProvider);
      final notifier = _ref.read(rulesNotifierProvider.notifier);
      final existing = findQuickIpBlocklistRule(rules);
      if (existing == null) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: normalized);
      }

      final mutated = removeCidrFromQuickBlocklistRule(existing, normalized);
      if (!mutated.removed) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: normalized);
      }
      if (mutated.shouldDelete) {
        await notifier.deleteRule(existing.listOrder);
      } else if (mutated.updatedRule != null) {
        await notifier.updateRule(mutated.updatedRule!);
      }
      return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: normalized);
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: normalized);
    }
  }
}

/// Reactive view of currently blocked single-host CIDRs from active routing rules.
final quickBlockedIpsProvider = Provider<QuickBlocklistState>((ref) {
  if (!hiddifyRust.isAvailable) return QuickBlocklistState.empty;
  final dirs = ref.watch(appDirectoriesProvider);
  if (!dirs.hasValue) return QuickBlocklistState.empty;
  final rules = ref.watch(rulesNotifierProvider);
  return extractQuickBlocklistState(rules);
});

/// Controller used by the live connection inspector to add/remove IPs in the `IP Blocklist` routing rule.
final quickIpBlocklistControllerProvider = Provider<QuickIpBlocklistController>(
  _RulesQuickIpBlocklistController.new,
);
