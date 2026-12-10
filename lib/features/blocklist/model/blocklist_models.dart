import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';

part 'blocklist_codec.dart';

/// Granularity of an entry in the first-class Global Blocklist.
enum BlocklistEntryKind {
  ip('ip'),
  cidr('cidr'),
  domain('domain'),
  domainSuffix('domain_suffix'),
  asn('asn'),
  org('org');

  const BlocklistEntryKind(this.wireValue);

  final String wireValue;

  bool get isIpLike => this == ip || this == cidr;
  bool get isDomainLike => this == domain || this == domainSuffix;
  bool get isCompanyLike => this == asn || this == org;

  static BlocklistEntryKind fromWire(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'ip' => BlocklistEntryKind.ip,
      'cidr' => BlocklistEntryKind.cidr,
      'domain' => BlocklistEntryKind.domain,
      'domain_suffix' || 'domainsuffix' || 'suffix' => BlocklistEntryKind.domainSuffix,
      'asn' => BlocklistEntryKind.asn,
      'org' || 'company' || 'organization' => BlocklistEntryKind.org,
      _ => BlocklistEntryKind.domain,
    };
  }
}

/// How blocked connections & DNS queries are rejected by the core.
enum BlocklistRejectMode {
  /// Fast reject: TCP RST / ICMP Unreachable + DNS REFUSED.
  defaultReject('default'),

  /// Silent blackhole: drop packets / silent timeout + drop DNS queries.
  drop('drop');

  const BlocklistRejectMode(this.wireValue);

  final String wireValue;

  static BlocklistRejectMode fromWire(String raw) {
    return raw.trim().toLowerCase() == 'drop'
        ? BlocklistRejectMode.drop
        : BlocklistRejectMode.defaultReject;
  }
}

/// Reason why a candidate blocklist entry was rejected or flagged by validation/guardrails.
enum BlocklistValidationIssue {
  invalidFormat,
  fakeIp,
  loopbackOrUnspecified,
  protectedProxyServer,
  protectedDnsServer,
}

@immutable
class ParsedBlocklistInput {
  const ParsedBlocklistInput({
    required this.kind,
    required this.value,
  });

  final BlocklistEntryKind kind;
  final String value;

  String get normalizedKey =>
      kind == BlocklistEntryKind.org ? 'org:${normalizeCompanyKey(value)}' : '${kind.wireValue}:$value';
}

@immutable
class BlocklistParseResult {
  const BlocklistParseResult.valid(this.parsed) : issue = null;
  const BlocklistParseResult.invalid(this.issue) : parsed = null;

  final ParsedBlocklistInput? parsed;
  final BlocklistValidationIssue? issue;

  bool get isValid => parsed != null && issue == null;
}

@immutable
class BlocklistAddResult {
  const BlocklistAddResult({
    required this.added,
    this.alreadyExists = false,
    this.entry,
    this.issue,
    this.conflictDetail,
    this.exemptedProtectedTargets = const <String>[],
  });

  final bool added;
  final bool alreadyExists;
  final BlocklistEntry? entry;
  final BlocklistValidationIssue? issue;
  final String? conflictDetail;

  /// Protected proxy or DNS server IPs automatically exempted at top priority so broad
  /// company/ASN/subnet blocks never sever the user's VPN tunnel.
  final List<String> exemptedProtectedTargets;

  bool get isSuccess => added || alreadyExists;
}

@immutable
class BlocklistBatchImportResult {
  const BlocklistBatchImportResult({
    required this.addedCount,
    required this.duplicateCount,
    required this.invalidCount,
    required this.guardrailBlockedCount,
  });

  final int addedCount;
  final int duplicateCount;
  final int invalidCount;
  final int guardrailBlockedCount;
}

/// Single entry inside the unified Global Blocklist.
@immutable
class BlocklistEntry {
  const BlocklistEntry({
    required this.id,
    required this.kind,
    required this.value,
    this.enabled = true,
    this.note = '',
    this.createdAtMs = 0,
    this.hits = 0,
    this.lastHitMs = 0,
    this.cachedPrefixes = const <String>[],
  });

  final String id;
  final BlocklistEntryKind kind;
  final String value;
  final bool enabled;
  final String note;
  final int createdAtMs;
  final int hits;
  final int lastHitMs;

  /// Expanded IP/CIDR prefixes hydrated from `BlocklistCacheService` (BGP prefixes + learned
  /// subnets for `asn`/`org`, or cached resolved IPs for `domain`).
  final List<String> cachedPrefixes;

  String get normalizedKey =>
      kind == BlocklistEntryKind.org ? 'org:${normalizeCompanyKey(value)}' : '${kind.wireValue}:$value';

  /// Display-friendly value: removes `/32` or `/128` host suffix for single IP entries.
  String get displayValue {
    if (kind == BlocklistEntryKind.ip) {
      if (value.endsWith('/32')) return value.substring(0, value.length - 3);
      if (value.endsWith('/128')) return value.substring(0, value.length - 4);
    }
    return value;
  }

  BlocklistEntry copyWith({
    String? id,
    BlocklistEntryKind? kind,
    String? value,
    bool? enabled,
    String? note,
    int? createdAtMs,
    int? hits,
    int? lastHitMs,
    List<String>? cachedPrefixes,
  }) {
    return BlocklistEntry(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      value: value ?? this.value,
      enabled: enabled ?? this.enabled,
      note: note ?? this.note,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      hits: hits ?? this.hits,
      lastHitMs: lastHitMs ?? this.lastHitMs,
      cachedPrefixes: cachedPrefixes ?? this.cachedPrefixes,
    );
  }

  Map<String, dynamic> toStorageJson() => {
        'id': id,
        'kind': kind.wireValue,
        'value': value,
        'enabled': enabled,
        'note': note,
        'createdAtMs': createdAtMs,
      };

  Map<String, dynamic> toCoreJson() => {
        'id': id,
        'kind': kind.wireValue,
        'value': value,
        'enabled': enabled,
        'note': note,
        if (cachedPrefixes.isNotEmpty) 'prefixes': cachedPrefixes,
      };

  static BlocklistEntry? fromJson(Map<String, dynamic> json) {
    final rawValue = (json['value'] ?? '').toString().trim();
    if (rawValue.isEmpty) return null;
    final rawKind = (json['kind'] ?? '').toString().trim();
    final kind = rawKind.isEmpty ? null : BlocklistEntryKind.fromWire(rawKind);

    final ParsedBlocklistInput p;
    final fastParsed = kind != null ? _tryFastParseCanonicalEntry(kind, rawValue) : null;
    if (fastParsed != null) {
      p = fastParsed;
    } else {
      final parsed = parseBlocklistInput(rawValue, forcedKind: kind);
      if (!parsed.isValid || parsed.parsed == null) return null;
      p = parsed.parsed!;
    }

    final rawId = (json['id'] ?? '').toString().trim();
    return BlocklistEntry(
      id: rawId.isEmpty ? p.normalizedKey : rawId,
      kind: p.kind,
      value: p.value,
      enabled: json['enabled'] is! bool || (json['enabled'] as bool),
      note: (json['note'] ?? '').toString(),
      createdAtMs: json['createdAtMs'] is int
          ? json['createdAtMs'] as int
          : int.tryParse('${json['createdAtMs'] ?? ''}') ?? 0,
      hits: json['hits'] is int ? json['hits'] as int : int.tryParse('${json['hits'] ?? ''}') ?? 0,
      lastHitMs: json['lastHitMs'] is int
          ? json['lastHitMs'] as int
          : int.tryParse('${json['lastHitMs'] ?? ''}') ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BlocklistEntry &&
      other.id == id &&
      other.kind == kind &&
      other.value == value &&
      other.enabled == enabled &&
      other.note == note &&
      other.createdAtMs == createdAtMs &&
      other.hits == hits &&
      other.lastHitMs == lastHitMs &&
      listEquals(other.cachedPrefixes, cachedPrefixes);

  @override
  int get hashCode => Object.hash(
        id,
        kind,
        value,
        enabled,
        note,
        createdAtMs,
        hits,
        lastHitMs,
        Object.hashAll(cachedPrefixes),
      );
}

/// Snapshot of a recent connection/DNS attempt rejected by the Global Blocklist.
@immutable
class BlockedEventRecord {
  const BlockedEventRecord({
    required this.id,
    required this.timestampMs,
    required this.target,
    this.destinationIp = '',
    this.destinationPort = '',
    this.network = '',
    this.processName = '',
    this.rulePayload = '',
    this.rejectMode = '',
  });

  final String id;
  final int timestampMs;
  final String target;
  final String destinationIp;
  final String destinationPort;
  final String network;
  final String processName;
  final String rulePayload;
  final String rejectMode;

  static BlockedEventRecord? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim();
    final tsRaw = json['timestampMs'] ?? json['startTimeUnixMs'] ?? 0;
    final timestampMs = tsRaw is int ? tsRaw : int.tryParse('$tsRaw') ?? 0;
    final meta = json['metadata'] is Map ? Map<String, dynamic>.from(json['metadata'] as Map) : const <String, dynamic>{};
    final host = (meta['host'] ?? '').toString().trim();
    final dstIp = (meta['destinationIP'] ?? meta['destinationIp'] ?? '').toString().trim();
    final dstPort = (meta['destinationPort'] ?? '').toString().trim();
    final network = (meta['network'] ?? '').toString().trim();
    final procRaw = (meta['processPath'] ?? meta['process'] ?? '').toString().trim();
    final procName = procRaw.isEmpty
        ? ''
        : procRaw.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? procRaw;
    final rulePayload = (json['rulePayload'] ?? '').toString().trim();
    final rejectMode = (json['rejectMode'] ?? '').toString().trim();
    final target = host.isNotEmpty ? host : (dstIp.isNotEmpty ? dstIp : rulePayload);
    if (target.isEmpty) return null;
    return BlockedEventRecord(
      id: id.isNotEmpty ? id : '$timestampMs:$target:$dstPort',
      timestampMs: timestampMs,
      target: target,
      destinationIp: dstIp,
      destinationPort: dstPort,
      network: network,
      processName: procName,
      rulePayload: rulePayload,
      rejectMode: rejectMode,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BlockedEventRecord &&
      other.id == id &&
      other.timestampMs == timestampMs &&
      other.target == target &&
      other.destinationIp == destinationIp &&
      other.destinationPort == destinationPort &&
      other.network == network &&
      other.processName == processName &&
      other.rulePayload == rulePayload &&
      other.rejectMode == rejectMode;

  @override
  int get hashCode => Object.hash(
        id,
        timestampMs,
        target,
        destinationIp,
        destinationPort,
        network,
        processName,
        rulePayload,
        rejectMode,
      );
}

/// Complete reactive state of the unified Global Blocklist.
@immutable
class GlobalBlocklistState {
  const GlobalBlocklistState({
    this.rejectMode = BlocklistRejectMode.defaultReject,
    this.entries = const <BlocklistEntry>[],
    this.totalHits = 0,
    this.blockedEventsTotal = 0,
    this.recentBlockedEvents = const <BlockedEventRecord>[],
    this.exemptIps = const <String>[],
    this.seedDomainIps = const <String, List<String>>{},
    this.isRefreshingCache = false,
    this.lastCacheRefreshMs = 0,
  });

  static const empty = GlobalBlocklistState();

  static const _kMaxFirewallMirroredCidrs = 512;

  final BlocklistRejectMode rejectMode;
  final List<BlocklistEntry> entries;
  final int totalHits;
  final int blockedEventsTotal;
  final List<BlockedEventRecord> recentBlockedEvents;

  /// Top-priority exempted proxy & DNS server IPs passed to `sing-box` (`exempt_ips`) and
  /// excluded from OS firewall `blocked_cidrs` so broad blocks never lock out the tunnel.
  final List<String> exemptIps;

  /// Warm `domain -> [ip, ...]` seed map passed to `sing-box` (`seed_domain_ips`) for `T = 0ms`
  /// cold-start `Domain <-> IP` enforcement.
  final Map<String, List<String>> seedDomainIps;

  final bool isRefreshingCache;
  final int lastCacheRefreshMs;

  int get enabledCount => entries.where((e) => e.enabled).length;
  int get enabledIpCount => entries.where((e) => e.enabled && e.kind.isIpLike).length;
  int get enabledDomainCount => entries.where((e) => e.enabled && e.kind.isDomainLike).length;
  int get enabledCompanyCount => entries.where((e) => e.enabled && e.kind.isCompanyLike).length;

  /// Canonical sorted list of enabled IP/CIDR entries (plus cached domain/company prefixes that do
  /// not cover any protected `exemptIps`) synchronized to the desktop OS firewall when KillSwitch is active.
  List<String> get enabledIpCidrs {
    final parsedExempt = <InternetAddress>[
      for (final raw in exemptIps)
        if (_parseIpLiteral(raw) case final addr?) addr,
    ];
    bool coversExempt(String cidr) {
      for (final ex in parsedExempt) {
        if (cidrContainsIp(cidr, ex)) return true;
      }
      return false;
    }

    final set = <String>{};
    for (final entry in entries) {
      if (!entry.enabled || !entry.kind.isIpLike) continue;
      if (!coversExempt(entry.value)) {
        set.add(entry.value);
      }
    }
    for (final entry in entries) {
      if (!entry.enabled || entry.cachedPrefixes.isEmpty) continue;
      for (final prefix in entry.cachedPrefixes) {
        if (set.length >= _kMaxFirewallMirroredCidrs) break;
        if (!coversExempt(prefix)) {
          set.add(prefix);
        }
      }
      if (set.length >= _kMaxFirewallMirroredCidrs) break;
    }
    return set.toList()..sort();
  }

  static final Expando<_CompiledBlocklistIndex> _indexCache = Expando<_CompiledBlocklistIndex>(
    'GlobalBlocklistStateIndex',
  );

  _CompiledBlocklistIndex get _index =>
      _indexCache[this] ?? (_indexCache[this] = _CompiledBlocklistIndex.build(entries, exemptIps: exemptIps));

  BlocklistEntry? findByNormalized(BlocklistEntryKind kind, String value) {
    final key = kind == BlocklistEntryKind.org ? 'org:${normalizeCompanyKey(value)}' : '${kind.wireValue}:$value';
    return _index.byNormalizedKey[key];
  }

  /// Returns the matching enabled `asn` or `org` entry for `(asn, org)`, or `null` if not blocked.
  BlocklistEntry? matchEnabledCompany({String asn = '', String org = ''}) {
    if (entries.isEmpty) return null;
    final normAsn = normalizeAsnTag(asn);
    final hasOrg = org.trim().isNotEmpty;
    if (normAsn.isEmpty && !hasOrg) return null;

    for (final entry in entries) {
      if (!entry.enabled || !entry.kind.isCompanyLike) continue;
      if (entry.kind == BlocklistEntryKind.asn) {
        if (normAsn.isNotEmpty && entry.value == normAsn) return entry;
      } else if (entry.kind == BlocklistEntryKind.org) {
        if (hasOrg && companyNameMatches(ruleOrg: entry.value, candidateOrg: org)) {
          return entry;
        }
        if (normAsn.isNotEmpty && normalizeAsnTag(entry.note) == normAsn) {
          return entry;
        }
      }
    }
    return null;
  }

  /// Returns the matching enabled entry if [rawIp] is covered by any active IP, CIDR, or
  /// expanded company/ASN/domain prefix (and is not in [exemptIps]).
  BlocklistEntry? matchEnabledIp(String rawIp) {
    if (entries.isEmpty) return null;
    final trimmed = rawIp.trim();
    if (trimmed.isEmpty) return null;
    final idx = _index;
    if (!idx.hasEnabledIp) return null;

    // Fast path for plain IPv4 literals (zero InternetAddress allocation or FFI).
    final v4Int = _tryParseIpv4ToInt(trimmed);
    if (v4Int != null) {
      if (idx.exemptIpv4.contains(v4Int)) return null;
      return idx.matchIpv4Int(v4Int);
    }

    final parsed = _parseIpLiteral(trimmed);
    if (parsed == null) return null;
    if (parsed.type == InternetAddressType.IPv4) {
      final raw = parsed.rawAddress;
      final ipInt = (raw[0] << 24) | (raw[1] << 16) | (raw[2] << 8) | raw[3];
      if (idx.exemptIpv4.contains(ipInt)) return null;
      return idx.matchIpv4Int(ipInt);
    }
    if (idx.exemptIpv6.contains(parsed.address.toLowerCase())) return null;
    return idx.matchIpv6(parsed);
  }

  /// Returns the matching enabled entry if [rawDomain] is covered by any active domain or suffix entry.
  BlocklistEntry? matchEnabledDomain(String rawDomain) {
    if (entries.isEmpty) return null;
    final idx = _index;
    if (!idx.hasEnabledDomain) return null;
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return null;
    return idx.matchDomain(dom);
  }

  Map<String, dynamic> toCoreJson() => {
        'reject_mode': rejectMode.wireValue,
        if (exemptIps.isNotEmpty) 'exempt_ips': exemptIps,
        if (seedDomainIps.isNotEmpty) 'seed_domain_ips': seedDomainIps,
        'entries': [for (final e in entries) e.toCoreJson()],
      };

  Map<String, dynamic> toStorageJson() => {
        'version': 1,
        'rejectMode': rejectMode.wireValue,
        'entries': [for (final e in entries) e.toStorageJson()],
      };

  factory GlobalBlocklistState.fromStorageJson(Map<String, dynamic> json) {
    final rejectMode = BlocklistRejectMode.fromWire(
      (json['rejectMode'] ?? json['reject_mode'] ?? 'default').toString(),
    );
    final rawEntries = json['entries'];
    final seen = <String>{};
    final parsed = <BlocklistEntry>[];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          final map = item is Map<String, dynamic> ? item : Map<String, dynamic>.from(item);
          final entry = BlocklistEntry.fromJson(map);
          if (entry != null && seen.add(entry.normalizedKey)) {
            parsed.add(entry);
          }
        }
      }
    }
    return GlobalBlocklistState(
      rejectMode: rejectMode,
      entries: List.unmodifiable(parsed),
    );
  }

  GlobalBlocklistState copyWith({
    BlocklistRejectMode? rejectMode,
    List<BlocklistEntry>? entries,
    int? totalHits,
    int? blockedEventsTotal,
    List<BlockedEventRecord>? recentBlockedEvents,
    List<String>? exemptIps,
    Map<String, List<String>>? seedDomainIps,
    bool? isRefreshingCache,
    int? lastCacheRefreshMs,
  }) {
    return GlobalBlocklistState(
      rejectMode: rejectMode ?? this.rejectMode,
      entries: entries ?? this.entries,
      totalHits: totalHits ?? this.totalHits,
      blockedEventsTotal: blockedEventsTotal ?? this.blockedEventsTotal,
      recentBlockedEvents: recentBlockedEvents ?? this.recentBlockedEvents,
      exemptIps: exemptIps ?? this.exemptIps,
      seedDomainIps: seedDomainIps ?? this.seedDomainIps,
      isRefreshingCache: isRefreshingCache ?? this.isRefreshingCache,
      lastCacheRefreshMs: lastCacheRefreshMs ?? this.lastCacheRefreshMs,
    );
  }

  static bool _seedMapEquals(Map<String, List<String>> a, Map<String, List<String>> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      final other = b[e.key];
      if (other == null || !listEquals(e.value, other)) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is GlobalBlocklistState &&
      other.rejectMode == rejectMode &&
      listEquals(other.entries, entries) &&
      other.totalHits == totalHits &&
      other.blockedEventsTotal == blockedEventsTotal &&
      listEquals(other.recentBlockedEvents, recentBlockedEvents) &&
      listEquals(other.exemptIps, exemptIps) &&
      _seedMapEquals(other.seedDomainIps, seedDomainIps) &&
      other.isRefreshingCache == isRefreshingCache &&
      other.lastCacheRefreshMs == lastCacheRefreshMs;

  @override
  int get hashCode => Object.hash(
        rejectMode,
        Object.hashAll(entries),
        totalHits,
        blockedEventsTotal,
        Object.hashAll(recentBlockedEvents),
        Object.hashAll(exemptIps),
        seedDomainIps.length,
        isRefreshingCache,
        lastCacheRefreshMs,
      );
}

// ---------------------------------------------------------------------------
// Normalization, Parsing, Subnetting, Registrable Domain & Self-Lockout Logic
// ---------------------------------------------------------------------------
