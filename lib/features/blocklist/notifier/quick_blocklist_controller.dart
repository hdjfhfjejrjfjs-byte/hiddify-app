import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/route_rules/model/route_rule_predicates.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/core/utils/ip_network_utils.dart'
    show normalizeDomainEntry, normalizeSingleIpCidrEntry;
export 'package:hiddify/features/route_rules/model/route_rule_predicates.dart'
    show kQuickDomainBlocklistRuleName, kQuickIpBlocklistRuleName, ruleMixesIpAndDomainConditions;

enum QuickBlockIpStatus {
  blocked,
  alreadyBlocked,
  unblocked,
  invalidIp,
  fakeIp,
  loopbackIp,
  protectedServer,
  failed,
}

@immutable
class QuickBlockIpResult {
  const QuickBlockIpResult({
    required this.status,
    this.cidr,
    this.conflictDetail,
  });

  final QuickBlockIpStatus status;
  final String? cidr;
  final String? conflictDetail;

  bool get isSuccess =>
      status == QuickBlockIpStatus.blocked ||
      status == QuickBlockIpStatus.alreadyBlocked ||
      status == QuickBlockIpStatus.unblocked;
}

enum QuickBlockDomainStatus {
  blocked,
  alreadyBlocked,
  unblocked,
  invalidDomain,
  protectedServer,
  failed,
}

@immutable
class QuickBlockDomainResult {
  const QuickBlockDomainResult({
    required this.status,
    this.domain,
    this.conflictDetail,
  });

  final QuickBlockDomainStatus status;
  final String? domain;
  final String? conflictDetail;

  bool get isSuccess =>
      status == QuickBlockDomainStatus.blocked ||
      status == QuickBlockDomainStatus.alreadyBlocked ||
      status == QuickBlockDomainStatus.unblocked;
}

enum QuickBlockCompanyStatus {
  blocked,
  alreadyBlocked,
  unblocked,
  invalidCompany,
  failed,
}

@immutable
class QuickBlockCompanyResult {
  const QuickBlockCompanyResult({
    required this.status,
    this.label,
    this.exemptedTargets = const <String>[],
  });

  final QuickBlockCompanyStatus status;
  final String? label;
  final List<String> exemptedTargets;

  bool get isSuccess =>
      status == QuickBlockCompanyStatus.blocked ||
      status == QuickBlockCompanyStatus.alreadyBlocked ||
      status == QuickBlockCompanyStatus.unblocked;
}

@immutable
class ActiveBlockMatch {
  const ActiveBlockMatch({
    required this.kind,
    required this.value,
    this.entryId = '',
    this.note = '',
    this.isCustomRouteRule = false,
  });

  final BlocklistEntryKind kind;
  final String value;
  final String entryId;
  final String note;
  final bool isCustomRouteRule;

  String get normalizedKey =>
      kind == BlocklistEntryKind.org ? 'org:${normalizeCompanyKey(value)}' : '${kind.wireValue}:$value';

  String get displayTarget => switch (kind) {
        BlocklistEntryKind.ip => value.endsWith('/32')
            ? value.substring(0, value.length - 3)
            : (value.endsWith('/128') ? value.substring(0, value.length - 4) : value),
        BlocklistEntryKind.domainSuffix => value.startsWith('.') ? '*$value' : '*.$value',
        _ => value,
      };

  @override
  bool operator ==(Object other) =>
      other is ActiveBlockMatch &&
      other.kind == kind &&
      other.value == value &&
      other.entryId == entryId &&
      other.isCustomRouteRule == isCustomRouteRule;

  @override
  int get hashCode => Object.hash(kind, value, entryId, isCustomRouteRule);
}

int _cidrPrefixLength(String cidr) {
  final slash = cidr.lastIndexOf('/');
  if (slash <= 0 || slash == cidr.length - 1) return 0;
  return int.tryParse(cidr.substring(slash + 1)) ?? 0;
}

String _extractBlocklistRulePayload(String rawRule) {
  final s = rawRule.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('blocklist(') && s.endsWith(')') && s.length > 11) {
    return s.substring(10, s.length - 1).trim();
  }
  return '';
}

@immutable
class QuickBlocklistState {
  const QuickBlocklistState({
    this.quickBlockedCidrs = const <String>{},
    this.otherBlockedCidrs = const <String>{},
    this.quickBlockedDomains = const <String>{},
    this.otherBlockedDomains = const <String>{},
    this.quickBlockedSubnets = const <String>{},
    this.quickBlockedSuffixes = const <String>{},
    this.quickBlockedAsns = const <String>{},
    this.quickBlockedOrgs = const <String>{},
    this.expandedBlockedPrefixes = const <String>{},
    this.enabledEntries = const <BlocklistEntry>[],
    this.exemptIps = const <String>{},
  });

  static const empty = QuickBlocklistState();

  final Set<String> quickBlockedCidrs;
  final Set<String> otherBlockedCidrs;
  final Set<String> quickBlockedDomains;
  final Set<String> otherBlockedDomains;
  final Set<String> quickBlockedSubnets;
  final Set<String> quickBlockedSuffixes;
  final Set<String> quickBlockedAsns;
  final Set<String> quickBlockedOrgs;
  final Set<String> expandedBlockedPrefixes;
  final List<BlocklistEntry> enabledEntries;
  final Set<String> exemptIps;

  bool isQuickBlocked(String cidr) => quickBlockedCidrs.contains(cidr) || quickBlockedSubnets.contains(cidr);
  bool isBlockedByOtherRule(String cidr) => otherBlockedCidrs.contains(cidr);
  bool isBlocked(String cidr) => isQuickBlocked(cidr) || isBlockedByOtherRule(cidr);

  bool isCompanyBlocked({String asn = '', String org = ''}) {
    final normAsn = normalizeAsnTag(asn);
    if (normAsn.isNotEmpty && quickBlockedAsns.contains(normAsn)) return true;
    if (org.trim().isNotEmpty) {
      for (final blockedOrg in quickBlockedOrgs) {
        if (companyNameMatches(ruleOrg: blockedOrg, candidateOrg: org)) {
          return true;
        }
      }
    }
    return false;
  }

  bool isIpCovered(String rawIp) {
    final parsed = InternetAddress.tryParse(stripIpBracketsAndZone(rawIp));
    if (parsed != null && exemptIps.contains(parsed.address)) return false;
    final norm = normalizeSingleIpCidrEntry(rawIp);
    if (norm != null && (isBlocked(norm) || expandedBlockedPrefixes.contains(norm))) return true;
    if (parsed == null) return false;
    for (final subnet in quickBlockedSubnets) {
      if (cidrContainsIp(subnet, parsed)) return true;
    }
    for (final prefix in expandedBlockedPrefixes) {
      if (cidrContainsIp(prefix, parsed)) return true;
    }
    return false;
  }

  List<ActiveBlockMatch> resolveMatches({
    String destinationIp = '',
    String host = '',
    String asn = '',
    String org = '',
    String rule = '',
    String rawRulePayload = '',
  }) {
    final parsedIp = destinationIp.trim().isEmpty
        ? null
        : InternetAddress.tryParse(stripIpBracketsAndZone(destinationIp));
    final isExempt = parsedIp != null && exemptIps.contains(parsedIp.address);
    final normSingleIp = isExempt ? null : normalizeSingleIpCidrEntry(destinationIp);
    final normDomain = normalizeDomainEntry(host);
    final normAsn = normalizeAsnTag(asn);
    final cleanOrg = org.trim();
    final payloadHint = rawRulePayload.trim().isNotEmpty
        ? rawRulePayload.trim()
        : _extractBlocklistRulePayload(rule);

    final matches = <ActiveBlockMatch>[];
    final seenKeys = <String>{};
    void addMatch(ActiveBlockMatch m) {
      if (seenKeys.add(m.normalizedKey)) {
        matches.add(m);
      }
    }

    if (enabledEntries.isNotEmpty) {
      final ipMatches = <ActiveBlockMatch>[];
      final cidrMatches = <ActiveBlockMatch>[];
      final domainMatches = <ActiveBlockMatch>[];
      final suffixMatches = <ActiveBlockMatch>[];
      final orgMatches = <ActiveBlockMatch>[];
      final asnMatches = <ActiveBlockMatch>[];

      for (final entry in enabledEntries) {
        if (!entry.enabled) continue;
        switch (entry.kind) {
          case BlocklistEntryKind.ip:
            if ((!isExempt && normSingleIp != null && entry.value == normSingleIp) ||
                (payloadHint.isNotEmpty && (entry.value == payloadHint || entry.displayValue == payloadHint))) {
              ipMatches.add(ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note));
            }
          case BlocklistEntryKind.cidr:
            if ((!isExempt && parsedIp != null && cidrContainsIp(entry.value, parsedIp)) ||
                (payloadHint.isNotEmpty && entry.value == payloadHint)) {
              cidrMatches.add(
                ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note),
              );
            }
          case BlocklistEntryKind.domain:
            final matchesHost = normDomain != null && entry.value == normDomain;
            final matchesPayload = payloadHint.isNotEmpty && entry.value == payloadHint.toLowerCase();
            final matchesCachedIp = !isExempt &&
                parsedIp != null &&
                entry.cachedPrefixes.any((p) => cidrContainsIp(p, parsedIp));
            if (matchesHost || matchesPayload || matchesCachedIp) {
              domainMatches.add(
                ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note),
              );
            }
          case BlocklistEntryKind.domainSuffix:
            final matchesHost = normDomain != null && blocklistDomainSuffixMatches(normDomain, entry.value);
            final matchesPayload = payloadHint.isNotEmpty &&
                (entry.value == payloadHint.toLowerCase() || '*.${entry.value}' == payloadHint.toLowerCase());
            if (matchesHost || matchesPayload) {
              suffixMatches.add(
                ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note),
              );
            }
          case BlocklistEntryKind.org:
            final matchesOrg = cleanOrg.isNotEmpty && companyNameMatches(ruleOrg: entry.value, candidateOrg: cleanOrg);
            final matchesHintAsn = normAsn.isNotEmpty && normalizeAsnTag(entry.note) == normAsn;
            final matchesPayload = payloadHint.isNotEmpty &&
                normalizeCompanyKey(entry.value) == normalizeCompanyKey(payloadHint);
            final matchesCachedIp = !isExempt &&
                parsedIp != null &&
                entry.cachedPrefixes.any((p) => cidrContainsIp(p, parsedIp));
            if (matchesOrg || matchesHintAsn || matchesPayload || matchesCachedIp) {
              orgMatches.add(
                ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note),
              );
            }
          case BlocklistEntryKind.asn:
            final matchesAsn = normAsn.isNotEmpty && entry.value == normAsn;
            final matchesPayload = payloadHint.isNotEmpty && normalizeAsnTag(payloadHint) == entry.value;
            final matchesCachedIp = !isExempt &&
                parsedIp != null &&
                entry.cachedPrefixes.any((p) => cidrContainsIp(p, parsedIp));
            if (matchesAsn || matchesPayload || matchesCachedIp) {
              asnMatches.add(
                ActiveBlockMatch(kind: entry.kind, value: entry.value, entryId: entry.id, note: entry.note),
              );
            }
        }
      }

      cidrMatches.sort((a, b) => _cidrPrefixLength(b.value).compareTo(_cidrPrefixLength(a.value)));
      suffixMatches.sort((a, b) => b.value.length.compareTo(a.value.length));
      for (final m in [...ipMatches, ...cidrMatches, ...domainMatches, ...suffixMatches, ...orgMatches, ...asnMatches]) {
        addMatch(m);
      }
      return matches;
    }

    if (normSingleIp != null && quickBlockedCidrs.contains(normSingleIp)) {
      addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.ip, value: normSingleIp));
    }
    if (!isExempt && parsedIp != null) {
      final cidrs = [
        for (final c in quickBlockedSubnets)
          if (cidrContainsIp(c, parsedIp)) c,
      ]..sort((a, b) => _cidrPrefixLength(b).compareTo(_cidrPrefixLength(a)));
      for (final c in cidrs) {
        addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.cidr, value: c));
      }
    }
    if (normDomain != null && quickBlockedDomains.contains(normDomain)) {
      addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.domain, value: normDomain));
    }
    if (normDomain != null) {
      final sufs = [
        for (final s in quickBlockedSuffixes)
          if (blocklistDomainSuffixMatches(normDomain, s)) s,
      ]..sort((a, b) => b.length.compareTo(a.length));
      for (final s in sufs) {
        addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.domainSuffix, value: s));
      }
    }
    if (cleanOrg.isNotEmpty) {
      for (final blockedOrg in quickBlockedOrgs) {
        if (companyNameMatches(ruleOrg: blockedOrg, candidateOrg: cleanOrg)) {
          addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.org, value: blockedOrg));
        }
      }
    }
    if (normAsn.isNotEmpty && quickBlockedAsns.contains(normAsn)) {
      addMatch(ActiveBlockMatch(kind: BlocklistEntryKind.asn, value: normAsn));
    }
    return matches;
  }

  bool isQuickDomainBlocked(String domain) => quickBlockedDomains.contains(domain);
  bool isQuickSuffixBlocked(String suffix) => quickBlockedSuffixes.contains(suffix);
  bool isDomainBlockedByOtherRule(String domain) => otherBlockedDomains.contains(domain);

  bool isDomainBlocked(String domain) {
    if (isQuickDomainBlocked(domain) || isDomainBlockedByOtherRule(domain)) return true;
    for (final suf in quickBlockedSuffixes) {
      if (blocklistDomainSuffixMatches(domain, suf)) return true;
    }
    return false;
  }

  @override
  bool operator ==(Object other) =>
      other is QuickBlocklistState &&
      setEquals(other.quickBlockedCidrs, quickBlockedCidrs) &&
      setEquals(other.otherBlockedCidrs, otherBlockedCidrs) &&
      setEquals(other.quickBlockedDomains, quickBlockedDomains) &&
      setEquals(other.otherBlockedDomains, otherBlockedDomains) &&
      setEquals(other.quickBlockedSubnets, quickBlockedSubnets) &&
      setEquals(other.quickBlockedSuffixes, quickBlockedSuffixes) &&
      setEquals(other.quickBlockedAsns, quickBlockedAsns) &&
      setEquals(other.quickBlockedOrgs, quickBlockedOrgs) &&
      setEquals(other.expandedBlockedPrefixes, expandedBlockedPrefixes) &&
      listEquals(other.enabledEntries, enabledEntries) &&
      setEquals(other.exemptIps, exemptIps);

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(quickBlockedCidrs),
        Object.hashAllUnordered(otherBlockedCidrs),
        Object.hashAllUnordered(quickBlockedDomains),
        Object.hashAllUnordered(otherBlockedDomains),
        Object.hashAllUnordered(quickBlockedSubnets),
        Object.hashAllUnordered(quickBlockedSuffixes),
        Object.hashAllUnordered(quickBlockedAsns),
        Object.hashAllUnordered(quickBlockedOrgs),
        Object.hashAllUnordered(expandedBlockedPrefixes),
        Object.hashAll(enabledEntries),
        Object.hashAllUnordered(exemptIps),
      );
}

({String? cidr, QuickBlockIpStatus? rejection}) validateBlockableIp(
  String rawIp, {
  bool isFake = false,
  String dnsMode = '',
}) {
  final cleaned = stripIpBracketsAndZone(rawIp);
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

  final addr = unwrapIpv4Mapped(parsed);
  final raw = addr.rawAddress;

  if (addr.type == InternetAddressType.IPv4) {
    if (isFakeIp(addr.address)) {
      return (cidr: null, rejection: QuickBlockIpStatus.fakeIp);
    }
    if (addr.isLoopback || isUnspecifiedIpBytes(raw)) {
      return (cidr: null, rejection: QuickBlockIpStatus.loopbackIp);
    }
    return (cidr: '${addr.address}/32', rejection: null);
  }

  if (isIpv6FakeIpBytes(raw)) {
    return (cidr: null, rejection: QuickBlockIpStatus.fakeIp);
  }
  if (addr.isLoopback || isUnspecifiedIpBytes(raw)) {
    return (cidr: null, rejection: QuickBlockIpStatus.loopbackIp);
  }
  return (cidr: '${addr.address.toLowerCase()}/128', rejection: null);
}

({String? domain, QuickBlockDomainStatus? rejection}) validateBlockableDomain(String rawHost) {
  final norm = normalizeDomainEntry(rawHost);
  if (norm == null) {
    return (domain: null, rejection: QuickBlockDomainStatus.invalidDomain);
  }
  return (domain: norm, rejection: null);
}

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

  Future<QuickBlockIpResult> blockCidr(String rawCidr) async =>
      const QuickBlockIpResult(status: QuickBlockIpStatus.failed);

  Future<QuickBlockIpResult> unblockCidr(String rawCidr) async =>
      const QuickBlockIpResult(status: QuickBlockIpStatus.failed);

  Future<QuickBlockDomainResult> blockDomain(String rawHost) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);

  Future<QuickBlockDomainResult> unblockDomain(String rawHost) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);

  Future<QuickBlockDomainResult> blockDomainSuffix(String rawSuffix) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);

  Future<QuickBlockDomainResult> unblockDomainSuffix(String rawSuffix) async =>
      const QuickBlockDomainResult(status: QuickBlockDomainStatus.failed);

  Future<QuickBlockCompanyResult> blockCompany({
    String asn = '',
    String org = '',
    String sampleIp = '',
  }) async =>
      const QuickBlockCompanyResult(status: QuickBlockCompanyStatus.failed);

  Future<QuickBlockCompanyResult> unblockCompany({
    String asn = '',
    String org = '',
    String sampleIp = '',
  }) async =>
      const QuickBlockCompanyResult(status: QuickBlockCompanyStatus.failed);

  Future<bool> unblockMatch(ActiveBlockMatch match) async {
    if (match.isCustomRouteRule) return false;
    return switch (match.kind) {
      BlocklistEntryKind.ip => (await unblockIp(match.value)).isSuccess,
      BlocklistEntryKind.cidr => (await unblockCidr(match.value)).isSuccess,
      BlocklistEntryKind.domain => (await unblockDomain(match.value)).isSuccess,
      BlocklistEntryKind.domainSuffix => (await unblockDomainSuffix(match.value)).isSuccess,
      BlocklistEntryKind.org => (await unblockCompany(org: match.value)).isSuccess,
      BlocklistEntryKind.asn => (await unblockCompany(asn: match.value)).isSuccess,
    };
  }

  Future<int> unblockAllMatches(Iterable<ActiveBlockMatch> matches) async {
    var removed = 0;
    for (final m in matches) {
      if (await unblockMatch(m)) removed++;
    }
    return removed;
  }
}

class _GlobalBlocklistQuickController implements QuickIpBlocklistController {
  _GlobalBlocklistQuickController(this._ref);

  final Ref _ref;

  QuickBlockIpStatus _mapIpIssue(BlocklistValidationIssue? issue) {
    return switch (issue) {
      BlocklistValidationIssue.fakeIp => QuickBlockIpStatus.fakeIp,
      BlocklistValidationIssue.loopbackOrUnspecified => QuickBlockIpStatus.loopbackIp,
      BlocklistValidationIssue.protectedProxyServer ||
      BlocklistValidationIssue.protectedDnsServer =>
        QuickBlockIpStatus.protectedServer,
      BlocklistValidationIssue.invalidFormat => QuickBlockIpStatus.invalidIp,
      null => QuickBlockIpStatus.failed,
    };
  }

  QuickBlockDomainStatus _mapDomainIssue(BlocklistValidationIssue? issue) {
    return switch (issue) {
      BlocklistValidationIssue.protectedProxyServer ||
      BlocklistValidationIssue.protectedDnsServer =>
        QuickBlockDomainStatus.protectedServer,
      BlocklistValidationIssue.invalidFormat => QuickBlockDomainStatus.invalidDomain,
      _ => QuickBlockDomainStatus.failed,
    };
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
      final res = await _ref.read(blocklistNotifierProvider.notifier).addEntry(
            rawInput: cidr,
            forcedKind: BlocklistEntryKind.ip,
          );
      if (res.added) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.blocked, cidr: res.entry?.value ?? cidr);
      }
      if (res.alreadyExists) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.alreadyBlocked, cidr: res.entry?.value ?? cidr);
      }
      return QuickBlockIpResult(
        status: _mapIpIssue(res.issue),
        cidr: cidr,
        conflictDetail: res.conflictDetail,
      );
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
      await _ref
          .read(blocklistNotifierProvider.notifier)
          .removeByNormalized(BlocklistEntryKind.ip, normalized);
      return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: normalized);
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: normalized);
    }
  }

  @override
  Future<QuickBlockIpResult> blockCidr(String rawCidr) async {
    try {
      final res = await _ref.read(blocklistNotifierProvider.notifier).addEntry(
            rawInput: rawCidr,
            forcedKind: BlocklistEntryKind.cidr,
          );
      if (res.added) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.blocked, cidr: res.entry?.value ?? rawCidr);
      }
      if (res.alreadyExists) {
        return QuickBlockIpResult(status: QuickBlockIpStatus.alreadyBlocked, cidr: res.entry?.value ?? rawCidr);
      }
      return QuickBlockIpResult(
        status: _mapIpIssue(res.issue),
        cidr: rawCidr,
        conflictDetail: res.conflictDetail,
      );
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: rawCidr);
    }
  }

  @override
  Future<QuickBlockIpResult> unblockCidr(String rawCidr) async {
    final parsed = parseBlocklistInput(rawCidr, forcedKind: BlocklistEntryKind.cidr);
    if (!parsed.isValid || parsed.parsed == null) {
      return const QuickBlockIpResult(status: QuickBlockIpStatus.invalidIp);
    }
    final p = parsed.parsed!;
    try {
      await _ref.read(blocklistNotifierProvider.notifier).removeByNormalized(p.kind, p.value);
      return QuickBlockIpResult(status: QuickBlockIpStatus.unblocked, cidr: p.value);
    } catch (_) {
      return QuickBlockIpResult(status: QuickBlockIpStatus.failed, cidr: p.value);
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
      final res = await _ref.read(blocklistNotifierProvider.notifier).addEntry(
            rawInput: domain,
            forcedKind: BlocklistEntryKind.domain,
          );
      if (res.added) {
        return QuickBlockDomainResult(status: QuickBlockDomainStatus.blocked, domain: res.entry?.value ?? domain);
      }
      if (res.alreadyExists) {
        return QuickBlockDomainResult(
          status: QuickBlockDomainStatus.alreadyBlocked,
          domain: res.entry?.value ?? domain,
        );
      }
      return QuickBlockDomainResult(
        status: _mapDomainIssue(res.issue),
        domain: domain,
        conflictDetail: res.conflictDetail,
      );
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
      await _ref
          .read(blocklistNotifierProvider.notifier)
          .removeByNormalized(BlocklistEntryKind.domain, normalized);
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: normalized);
    } catch (_) {
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.failed, domain: normalized);
    }
  }

  @override
  Future<QuickBlockDomainResult> blockDomainSuffix(String rawSuffix) async {
    try {
      final res = await _ref.read(blocklistNotifierProvider.notifier).addEntry(
            rawInput: rawSuffix,
            forcedKind: BlocklistEntryKind.domainSuffix,
          );
      if (res.added) {
        return QuickBlockDomainResult(
          status: QuickBlockDomainStatus.blocked,
          domain: res.entry?.value ?? rawSuffix,
        );
      }
      if (res.alreadyExists) {
        return QuickBlockDomainResult(
          status: QuickBlockDomainStatus.alreadyBlocked,
          domain: res.entry?.value ?? rawSuffix,
        );
      }
      return QuickBlockDomainResult(
        status: _mapDomainIssue(res.issue),
        domain: rawSuffix,
        conflictDetail: res.conflictDetail,
      );
    } catch (_) {
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.failed, domain: rawSuffix);
    }
  }

  @override
  Future<QuickBlockDomainResult> unblockDomainSuffix(String rawSuffix) async {
    final parsed = parseBlocklistInput(rawSuffix, forcedKind: BlocklistEntryKind.domainSuffix);
    if (!parsed.isValid || parsed.parsed == null) {
      return const QuickBlockDomainResult(status: QuickBlockDomainStatus.invalidDomain);
    }
    final p = parsed.parsed!;
    try {
      await _ref.read(blocklistNotifierProvider.notifier).removeByNormalized(p.kind, p.value);
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.unblocked, domain: p.value);
    } catch (_) {
      return QuickBlockDomainResult(status: QuickBlockDomainStatus.failed, domain: p.value);
    }
  }

  @override
  Future<QuickBlockCompanyResult> blockCompany({
    String asn = '',
    String org = '',
    String sampleIp = '',
  }) async {
    final normAsn = normalizeAsnTag(asn);
    final cleanOrg = org.trim();
    if (normAsn.isEmpty && cleanOrg.isEmpty) {
      return const QuickBlockCompanyResult(status: QuickBlockCompanyStatus.invalidCompany);
    }
    final display = cleanOrg.isNotEmpty && normAsn.isNotEmpty
        ? '$cleanOrg ($normAsn)'
        : (cleanOrg.isNotEmpty ? cleanOrg : normAsn);
    try {
      final res = await _ref.read(blocklistNotifierProvider.notifier).addCompanyEntry(
            asn: normAsn,
            org: cleanOrg,
            sampleIp: sampleIp,
          );
      if (res.added) {
        return QuickBlockCompanyResult(
          status: QuickBlockCompanyStatus.blocked,
          label: res.entry?.value ?? display,
          exemptedTargets: res.exemptedProtectedTargets,
        );
      }
      if (res.alreadyExists) {
        return QuickBlockCompanyResult(
          status: QuickBlockCompanyStatus.alreadyBlocked,
          label: res.entry?.value ?? display,
          exemptedTargets: res.exemptedProtectedTargets,
        );
      }
      return QuickBlockCompanyResult(
        status: res.issue == BlocklistValidationIssue.invalidFormat
            ? QuickBlockCompanyStatus.invalidCompany
            : QuickBlockCompanyStatus.failed,
        label: display,
      );
    } catch (_) {
      return QuickBlockCompanyResult(status: QuickBlockCompanyStatus.failed, label: display);
    }
  }

  @override
  Future<QuickBlockCompanyResult> unblockCompany({
    String asn = '',
    String org = '',
    String sampleIp = '',
  }) async {
    final normAsn = normalizeAsnTag(asn);
    final cleanOrg = org.trim();
    final cleanIp = sampleIp.trim();
    if (normAsn.isEmpty && cleanOrg.isEmpty && cleanIp.isEmpty) {
      return const QuickBlockCompanyResult(status: QuickBlockCompanyStatus.invalidCompany);
    }
    final display = cleanOrg.isNotEmpty ? cleanOrg : (normAsn.isNotEmpty ? normAsn : cleanIp);
    try {
      final removed = await _ref
          .read(blocklistNotifierProvider.notifier)
          .removeMatchingCompany(asn: normAsn, org: cleanOrg, ip: cleanIp);
      return QuickBlockCompanyResult(
        status: removed ? QuickBlockCompanyStatus.unblocked : QuickBlockCompanyStatus.failed,
        label: display,
      );
    } catch (_) {
      return QuickBlockCompanyResult(status: QuickBlockCompanyStatus.failed, label: display);
    }
  }

  @override
  Future<bool> unblockMatch(ActiveBlockMatch match) async {
    if (match.isCustomRouteRule) return false;
    final notifier = _ref.read(blocklistNotifierProvider.notifier);
    try {
      if (match.entryId.isNotEmpty) {
        final ok = await notifier.removeEntry(match.entryId);
        if (ok) return true;
      }
      return await notifier.removeByNormalized(match.kind, match.value);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<int> unblockAllMatches(Iterable<ActiveBlockMatch> matches) async {
    final list = matches.where((m) => !m.isCustomRouteRule).toList(growable: false);
    if (list.isEmpty) return 0;
    final notifier = _ref.read(blocklistNotifierProvider.notifier);
    final ids = <String>{
      for (final m in list)
        if (m.entryId.isNotEmpty) m.entryId,
    };
    var removed = 0;
    if (ids.isNotEmpty) {
      removed += await notifier.removeEntriesByIds(ids);
    }
    for (final m in list) {
      if (m.entryId.isEmpty) {
        if (await notifier.removeByNormalized(m.kind, m.value)) {
          removed++;
        }
      }
    }
    return removed;
  }
}

final quickBlockedIpsProvider = Provider<QuickBlocklistState>((ref) {
  final global = ref.watch(blocklistNotifierProvider);
  final quickCidrs = <String>{};
  final quickSubnets = <String>{};
  final quickDomains = <String>{};
  final quickSuffixes = <String>{};
  final quickAsns = <String>{};
  final quickOrgs = <String>{};
  final expandedPrefixes = <String>{};
  final enabledEntries = <BlocklistEntry>[];

  for (final entry in global.entries) {
    if (!entry.enabled) continue;
    enabledEntries.add(entry);
    switch (entry.kind) {
      case BlocklistEntryKind.ip:
        quickCidrs.add(entry.value);
      case BlocklistEntryKind.cidr:
        quickSubnets.add(entry.value);
      case BlocklistEntryKind.domain:
        quickDomains.add(entry.value);
      case BlocklistEntryKind.domainSuffix:
        quickSuffixes.add(entry.value);
      case BlocklistEntryKind.asn:
        quickAsns.add(entry.value);
      case BlocklistEntryKind.org:
        quickOrgs.add(entry.value);
        final hintAsn = normalizeAsnTag(entry.note);
        if (hintAsn.isNotEmpty) quickAsns.add(hintAsn);
    }
    for (final p in entry.cachedPrefixes) {
      expandedPrefixes.add(p);
    }
  }

  final otherCidrs = <String>{};
  final otherDomains = <String>{};
  if (hiddifyRust.isAvailable) {
    final dirs = ref.watch(appDirectoriesProvider);
    if (dirs.hasValue) {
      final rules = ref.watch(rulesNotifierProvider);
      final fromRules = extractQuickBlocklistState(rules);
      otherCidrs.addAll(fromRules.otherBlockedCidrs);
      otherDomains.addAll(fromRules.otherBlockedDomains);
    }
  }

  return QuickBlocklistState(
    quickBlockedCidrs: Set.unmodifiable(quickCidrs),
    otherBlockedCidrs: Set.unmodifiable(otherCidrs),
    quickBlockedDomains: Set.unmodifiable(quickDomains),
    otherBlockedDomains: Set.unmodifiable(otherDomains),
    quickBlockedSubnets: Set.unmodifiable(quickSubnets),
    quickBlockedSuffixes: Set.unmodifiable(quickSuffixes),
    quickBlockedAsns: Set.unmodifiable(quickAsns),
    quickBlockedOrgs: Set.unmodifiable(quickOrgs),
    expandedBlockedPrefixes: Set.unmodifiable(expandedPrefixes),
    enabledEntries: List.unmodifiable(enabledEntries),
    exemptIps: Set.unmodifiable(global.exemptIps.toSet()),
  );
});

final quickIpBlocklistControllerProvider = Provider<QuickIpBlocklistController>(
  _GlobalBlocklistQuickController.new,
);
