import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Stable name for the user-editable routing rule managed by quick IP blocking from the live map.
const String kQuickIpBlocklistRuleName = 'IP Blocklist';

/// Stable name for the dedicated domain-blocking rule (kept separate from [kQuickIpBlocklistRuleName]
/// because sing-box combines `ip_cidr` and `domain` inside a single rule with logical AND).
const String kQuickDomainBlocklistRuleName = 'Domain Blocklist';

/// Outcome of a quick-block / quick-unblock IP request.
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

/// Outcome of a quick-block / quick-unblock domain request.
enum QuickBlockDomainStatus {
  blocked,
  alreadyBlocked,
  unblocked,
  invalidDomain,
  failed,
}

@immutable
class QuickBlockDomainResult {
  const QuickBlockDomainResult({
    required this.status,
    this.domain,
  });

  final QuickBlockDomainStatus status;
  final String? domain;

  bool get isSuccess =>
      status == QuickBlockDomainStatus.blocked ||
      status == QuickBlockDomainStatus.alreadyBlocked ||
      status == QuickBlockDomainStatus.unblocked;
}

/// Snapshot of single-host CIDRs and domains currently blocked by active `Outbound.block` routing rules.
@immutable
class QuickBlocklistState {
  const QuickBlocklistState({
    this.quickBlockedCidrs = const <String>{},
    this.otherBlockedCidrs = const <String>{},
    this.quickBlockedDomains = const <String>{},
    this.otherBlockedDomains = const <String>{},
  });

  static const empty = QuickBlocklistState();

  /// Normalized `/32` or `/128` CIDRs currently active in the dedicated [kQuickIpBlocklistRuleName] rule.
  final Set<String> quickBlockedCidrs;

  /// Normalized `/32` or `/128` CIDRs currently active in any other enabled `Outbound.block` rule.
  final Set<String> otherBlockedCidrs;

  /// Normalized lowercase domains currently active in the dedicated [kQuickDomainBlocklistRuleName] rule.
  final Set<String> quickBlockedDomains;

  /// Normalized lowercase domains currently active in any other enabled `Outbound.block` rule.
  final Set<String> otherBlockedDomains;

  bool isQuickBlocked(String cidr) => quickBlockedCidrs.contains(cidr);

  bool isBlockedByOtherRule(String cidr) => otherBlockedCidrs.contains(cidr);

  bool isBlocked(String cidr) => isQuickBlocked(cidr) || isBlockedByOtherRule(cidr);

  bool isQuickDomainBlocked(String domain) => quickBlockedDomains.contains(domain);

  bool isDomainBlockedByOtherRule(String domain) => otherBlockedDomains.contains(domain);

  bool isDomainBlocked(String domain) => isQuickDomainBlocked(domain) || isDomainBlockedByOtherRule(domain);

  @override
  bool operator ==(Object other) =>
      other is QuickBlocklistState &&
      setEquals(other.quickBlockedCidrs, quickBlockedCidrs) &&
      setEquals(other.otherBlockedCidrs, otherBlockedCidrs) &&
      setEquals(other.quickBlockedDomains, quickBlockedDomains) &&
      setEquals(other.otherBlockedDomains, otherBlockedDomains);

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(quickBlockedCidrs),
        Object.hashAllUnordered(otherBlockedCidrs),
        Object.hashAllUnordered(quickBlockedDomains),
        Object.hashAllUnordered(otherBlockedDomains),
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

final RegExp _kDomainLabelRe = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

/// Normalizes a domain string (`EXAMPLE.COM.` -> `example.com`). Returns `null` if invalid,
/// empty, `localhost`, or an IP literal.
String? normalizeDomainEntry(String raw) {
  var s = raw.trim().toLowerCase();
  while (s.endsWith('.')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.isEmpty || s.length > 253 || s == 'localhost' || !s.contains('.')) {
    return null;
  }
  if (InternetAddress.tryParse(_stripBracketsAndZone(s)) != null) {
    return null;
  }
  final labels = s.split('.');
  if (labels.length < 2 || labels.last.length < 2) {
    return null;
  }
  for (final label in labels) {
    if (!_kDomainLabelRe.hasMatch(label)) {
      return null;
    }
  }
  return s;
}

/// Validates a host string from a live connection for quick domain blocking.
({String? domain, QuickBlockDomainStatus? rejection}) validateBlockableDomain(String rawHost) {
  final norm = normalizeDomainEntry(rawHost);
  if (norm == null) {
    return (domain: null, rejection: QuickBlockDomainStatus.invalidDomain);
  }
  return (domain: norm, rejection: null);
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

/// Finds the dedicated quick domain-blocklist rule in [rules], if present.
Rule? findQuickDomainBlocklistRule(List<Rule> rules) {
  for (final rule in rules) {
    if (rule.name == kQuickDomainBlocklistRuleName && rule.outbound == Outbound.block) {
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

/// Returns `true` if [rule] has matching criteria other than `domains`.
bool ruleHasOtherConditionsBesidesDomains(Rule rule) {
  return rule.ruleSets.isNotEmpty ||
      rule.packageNames.isNotEmpty ||
      rule.processNames.isNotEmpty ||
      rule.processPaths.isNotEmpty ||
      rule.portRanges.isNotEmpty ||
      rule.sourcePortRanges.isNotEmpty ||
      rule.protocols.isNotEmpty ||
      rule.ipCidrs.isNotEmpty ||
      rule.sourceIpCidrs.isNotEmpty ||
      rule.domainSuffixes.isNotEmpty ||
      rule.domainKeywords.isNotEmpty ||
      rule.domainRegexes.isNotEmpty;
}

/// Returns `true` when [rule] mixes IP conditions and domain conditions in the same rule,
/// which sing-box evaluates as logical AND and skips DNS blocking for.
bool ruleMixesIpAndDomainConditions(Rule rule) {
  final hasIp = rule.ipCidrs.isNotEmpty || rule.sourceIpCidrs.isNotEmpty;
  final hasDomain = rule.domains.isNotEmpty ||
      rule.domainSuffixes.isNotEmpty ||
      rule.domainKeywords.isNotEmpty ||
      rule.domainRegexes.isNotEmpty;
  return hasIp && hasDomain;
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

/// Builds a new top-priority `Outbound.block` rule for [domain].
Rule buildQuickDomainBlocklistRule(String domain) {
  return Rule(
    name: kQuickDomainBlocklistRuleName,
    enabled: true,
    outbound: Outbound.block,
    network: Network.all,
    domains: [domain],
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

/// Returns a deep-copied rule with `enabled = true` and [domain] appended if not already represented.
({Rule updatedRule, bool added}) addDomainToQuickBlocklistRule(Rule existing, String domain) {
  final copy = existing.deepCopy();
  final alreadyHas = copy.domains.any((entry) => normalizeDomainEntry(entry) == domain);
  final wasDisabled = !copy.enabled;
  copy.enabled = true;
  if (!alreadyHas) {
    copy.domains.add(domain);
  }
  return (updatedRule: copy, added: !alreadyHas || wasDisabled);
}

/// Returns a deep-copied rule with all entries matching [domain] removed.
/// If no `domains` and no other match conditions remain, sets [shouldDelete] to `true`.
({Rule? updatedRule, bool shouldDelete, bool removed}) removeDomainFromQuickBlocklistRule(
  Rule existing,
  String domain,
) {
  final copy = existing.deepCopy();
  final beforeLen = copy.domains.length;
  copy.domains.removeWhere((entry) => normalizeDomainEntry(entry) == domain);
  final removed = copy.domains.length != beforeLen;
  if (!removed) {
    return (updatedRule: null, shouldDelete: false, removed: false);
  }
  if (copy.domains.isEmpty && !ruleHasOtherConditionsBesidesDomains(copy)) {
    return (updatedRule: null, shouldDelete: true, removed: true);
  }
  return (updatedRule: copy, shouldDelete: false, removed: true);
}

/// Projects active single-host blocked CIDRs and domains from [rules].
QuickBlocklistState extractQuickBlocklistState(List<Rule> rules) {
  final quick = <String>{};
  final other = <String>{};
  final quickDomains = <String>{};
  final otherDomains = <String>{};
  for (final rule in rules) {
    if (!rule.enabled || rule.outbound != Outbound.block) continue;
    final target = rule.name == kQuickIpBlocklistRuleName ? quick : other;
    for (final entry in rule.ipCidrs) {
      final norm = normalizeSingleIpCidrEntry(entry);
      if (norm != null) {
        target.add(norm);
      }
    }
    final domainTarget = rule.name == kQuickDomainBlocklistRuleName ? quickDomains : otherDomains;
    for (final entry in rule.domains) {
      final norm = normalizeDomainEntry(entry);
      if (norm != null) {
        domainTarget.add(norm);
      }
    }
  }
  return QuickBlocklistState(
    quickBlockedCidrs: Set.unmodifiable(quick),
    otherBlockedCidrs: Set.unmodifiable(other),
    quickBlockedDomains: Set.unmodifiable(quickDomains),
    otherBlockedDomains: Set.unmodifiable(otherDomains),
  );
}

/// Abstraction for adding/removing IPs and domains in the user's routing blocklist.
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

  Future<QuickBlockDomainResult> blockDomain(String rawHost) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);

  Future<QuickBlockDomainResult> unblockDomain(String rawHost) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);
}

class _RulesQuickIpBlocklistController implements QuickIpBlocklistController {
  _RulesQuickIpBlocklistController(this._ref);

  final Ref _ref;

  Future<void> _flushCoreReloadIfRunning() async {
    try {
      if (_ref.read(serviceRunningProvider)) {
        await _ref.read(configOptionNotifierProvider.notifier).flushPendingApply();
      }
    } catch (_) {
      // Ignore if core/config notifier is unavailable (e.g. disconnected or unit tests).
    }
  }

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
        await _flushCoreReloadIfRunning();
        return QuickBlockIpResult(status: QuickBlockIpStatus.blocked, cidr: cidr);
      }

      final mutated = addCidrToQuickBlocklistRule(existing, cidr);
      if (!mutated.added) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.alreadyBlocked, cidr: cidr);
      }
      await notifier.updateRule(mutated.updatedRule);
      await _flushCoreReloadIfRunning();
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
      await _flushCoreReloadIfRunning();
      return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: normalized);
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: normalized);
    }
  }

  @override
  Future<QuickBlockDomainResult> blockDomain(String rawHost) async {
    final check = validateBlockableDomain(rawHost);
    if (check.rejection != null || check.domain == null) {
      return QuickBlockDomainResult(status: check.rejection ?? QuickBlockDomainStatus.invalidDomain);
    }
    final domain = check.domain!;

    try {
      final rules = _ref.read(rulesNotifierProvider);
      final notifier = _ref.read(rulesNotifierProvider.notifier);
      final existing = findQuickDomainBlocklistRule(rules);

      if (existing == null) {
        await notifier.addRule(buildQuickDomainBlocklistRule(domain));
        await _flushCoreReloadIfRunning();
        return QuickBlockDomainResult(status: QuickBlockDomainStatus.blocked, domain: domain);
      }

      final mutated = addDomainToQuickBlocklistRule(existing, domain);
      if (!mutated.added) {
        return QuickBlockDomainResult(status: QuickBlockDomainStatus.alreadyBlocked, domain: domain);
      }
      await notifier.updateRule(mutated.updatedRule);
      await _flushCoreReloadIfRunning();
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.blocked, domain: domain);
    } catch (_) {
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.failed, domain: domain);
    }
  }

  @override
  Future<QuickBlockDomainResult> unblockDomain(String rawHost) async {
    final normalized = normalizeDomainEntry(rawHost);
    if (normalized == null) {
      return const QuickBlockDomainResult(status: QuickBlockDomainStatus.invalidDomain);
    }

    try {
      final rules = _ref.read(rulesNotifierProvider);
      final notifier = _ref.read(rulesNotifierProvider.notifier);
      final existing = findQuickDomainBlocklistRule(rules);
      if (existing == null) {
        return QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: normalized);
      }

      final mutated = removeDomainFromQuickBlocklistRule(existing, normalized);
      if (!mutated.removed) {
        return QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: normalized);
      }
      if (mutated.shouldDelete) {
        await notifier.deleteRule(existing.listOrder);
      } else if (mutated.updatedRule != null) {
        await notifier.updateRule(mutated.updatedRule!);
      }
      await _flushCoreReloadIfRunning();
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: normalized);
    } catch (_) {
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.failed, domain: normalized);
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
