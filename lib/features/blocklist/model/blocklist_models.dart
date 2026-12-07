import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';

/// Granularity of an entry in the first-class Global Blocklist.
enum BlocklistEntryKind {
  ip('ip'),
  cidr('cidr'),
  domain('domain'),
  domainSuffix('domain_suffix');

  const BlocklistEntryKind(this.wireValue);

  final String wireValue;

  bool get isIpLike => this == ip || this == cidr;
  bool get isDomainLike => this == domain || this == domainSuffix;

  static BlocklistEntryKind fromWire(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'ip' => BlocklistEntryKind.ip,
      'cidr' => BlocklistEntryKind.cidr,
      'domain' => BlocklistEntryKind.domain,
      'domain_suffix' || 'domainsuffix' || 'suffix' => BlocklistEntryKind.domainSuffix,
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

  String get normalizedKey => '${kind.wireValue}:$value';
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
  });

  final bool added;
  final bool alreadyExists;
  final BlocklistEntry? entry;
  final BlocklistValidationIssue? issue;
  final String? conflictDetail;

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
  });

  final String id;
  final BlocklistEntryKind kind;
  final String value;
  final bool enabled;
  final String note;
  final int createdAtMs;
  final int hits;
  final int lastHitMs;

  String get normalizedKey => '${kind.wireValue}:$value';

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
      };

  static BlocklistEntry? fromJson(Map<String, dynamic> json) {
    final rawValue = (json['value'] ?? '').toString().trim();
    if (rawValue.isEmpty) return null;
    final rawKind = (json['kind'] ?? '').toString().trim();
    final kind = rawKind.isEmpty ? null : BlocklistEntryKind.fromWire(rawKind);
    final parsed = parseBlocklistInput(rawValue, forcedKind: kind);
    if (!parsed.isValid || parsed.parsed == null) return null;
    final p = parsed.parsed!;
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
      other.lastHitMs == lastHitMs;

  @override
  int get hashCode => Object.hash(id, kind, value, enabled, note, createdAtMs, hits, lastHitMs);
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
  });

  static const empty = GlobalBlocklistState();

  final BlocklistRejectMode rejectMode;
  final List<BlocklistEntry> entries;
  final int totalHits;
  final int blockedEventsTotal;
  final List<BlockedEventRecord> recentBlockedEvents;

  int get enabledCount => entries.where((e) => e.enabled).length;
  int get enabledIpCount => entries.where((e) => e.enabled && e.kind.isIpLike).length;
  int get enabledDomainCount => entries.where((e) => e.enabled && e.kind.isDomainLike).length;

  /// Canonical sorted list of enabled IP/CIDR entries synchronized to the desktop OS firewall
  /// whenever KillSwitch (Soft or Strict) is active.
  List<String> get enabledIpCidrs {
    final set = <String>{};
    for (final entry in entries) {
      if (entry.enabled && entry.kind.isIpLike) {
        set.add(entry.value);
      }
    }
    return set.toList()..sort();
  }

  BlocklistEntry? findByNormalized(BlocklistEntryKind kind, String value) {
    final key = '${kind.wireValue}:$value';
    for (final entry in entries) {
      if (entry.normalizedKey == key) return entry;
    }
    return null;
  }

  /// Returns the matching enabled entry if [rawIp] is covered by any active IP or CIDR entry.
  BlocklistEntry? matchEnabledIp(String rawIp) {
    final parsed = _parseIpLiteral(rawIp);
    if (parsed == null) return null;
    for (final entry in entries) {
      if (!entry.enabled || !entry.kind.isIpLike) continue;
      if (cidrContainsIp(entry.value, parsed)) return entry;
    }
    return null;
  }

  /// Returns the matching enabled entry if [rawDomain] is covered by any active domain or suffix entry.
  BlocklistEntry? matchEnabledDomain(String rawDomain) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return null;
    for (final entry in entries) {
      if (!entry.enabled || !entry.kind.isDomainLike) continue;
      if (entry.kind == BlocklistEntryKind.domain && entry.value == dom) {
        return entry;
      }
      if (entry.kind == BlocklistEntryKind.domainSuffix &&
          blocklistDomainSuffixMatches(dom, entry.value)) {
        return entry;
      }
    }
    return null;
  }

  Map<String, dynamic> toCoreJson() => {
        'reject_mode': rejectMode.wireValue,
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
  }) {
    return GlobalBlocklistState(
      rejectMode: rejectMode ?? this.rejectMode,
      entries: entries ?? this.entries,
      totalHits: totalHits ?? this.totalHits,
      blockedEventsTotal: blockedEventsTotal ?? this.blockedEventsTotal,
      recentBlockedEvents: recentBlockedEvents ?? this.recentBlockedEvents,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GlobalBlocklistState &&
      other.rejectMode == rejectMode &&
      listEquals(other.entries, entries) &&
      other.totalHits == totalHits &&
      other.blockedEventsTotal == blockedEventsTotal &&
      listEquals(other.recentBlockedEvents, recentBlockedEvents);

  @override
  int get hashCode => Object.hash(
        rejectMode,
        Object.hashAll(entries),
        totalHits,
        blockedEventsTotal,
        Object.hashAll(recentBlockedEvents),
      );
}

// ---------------------------------------------------------------------------
// Normalization, Parsing, Subnetting, Registrable Domain & Self-Lockout Logic
// ---------------------------------------------------------------------------

final RegExp _kDomainLabelRe = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

const Set<String> _kMultiPartPublicSuffixes = {
  'co.uk',
  'org.uk',
  'gov.uk',
  'ac.uk',
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'edu.cn',
  'com.hk',
  'com.tw',
  'org.tw',
  'edu.tw',
  'co.jp',
  'ne.jp',
  'or.jp',
  'go.jp',
  'ac.jp',
  'com.au',
  'net.au',
  'org.au',
  'com.sg',
  'com.br',
  'net.br',
  'org.br',
  'co.kr',
  'or.kr',
  'com.tr',
  'co.in',
  'net.in',
  'org.in',
  'com.mx',
  'co.za',
  'co.nz',
  'com.my',
  'com.ar',
  'com.ua',
  'com.vn',
  'co.id',
  'co.th',
  'com.ph',
};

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

bool _isIpv6FakeIp(Uint8List raw) =>
    raw.length == 16 && raw[0] == 0xfc && (raw[1] & 0xc0) == 0x00;

bool _isUnspecified(Uint8List raw) => raw.every((b) => b == 0);

InternetAddress? _parseIpLiteral(String raw) {
  final cleaned = _stripBracketsAndZone(raw);
  if (cleaned.isEmpty) return null;
  final parsed = InternetAddress.tryParse(cleaned);
  if (parsed == null) return null;
  return _unwrapIpv4Mapped(parsed);
}

Uint8List _maskBytes(Uint8List raw, int prefixLen) {
  final out = Uint8List.fromList(raw);
  final fullBytes = prefixLen ~/ 8;
  final remBits = prefixLen % 8;
  if (fullBytes < out.length) {
    if (remBits > 0) {
      final mask = (0xff << (8 - remBits)) & 0xff;
      out[fullBytes] = out[fullBytes] & mask;
      for (var i = fullBytes + 1; i < out.length; i++) {
        out[i] = 0;
      }
    } else {
      for (var i = fullBytes; i < out.length; i++) {
        out[i] = 0;
      }
    }
  }
  return out;
}

/// Parses an IP or CIDR string into `(canonicalNetworkAddr, prefixLen)` or `null`.
({InternetAddress network, int prefix})? _parseIpOrCidrNetwork(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final slashIdx = trimmed.indexOf('/');
  if (slashIdx < 0) {
    final addr = _parseIpLiteral(trimmed);
    if (addr == null) return null;
    final prefix = addr.type == InternetAddressType.IPv4 ? 32 : 128;
    return (network: addr, prefix: prefix);
  }

  final ipPart = trimmed.substring(0, slashIdx).trim();
  final prefixStr = trimmed.substring(slashIdx + 1).trim();
  final prefix = int.tryParse(prefixStr);
  if (prefix == null || prefix < 0) return null;

  final rawAddr = InternetAddress.tryParse(_stripBracketsAndZone(ipPart));
  if (rawAddr == null) return null;

  if (rawAddr.type == InternetAddressType.IPv4) {
    if (prefix > 32) return null;
    final masked = _maskBytes(rawAddr.rawAddress, prefix);
    return (network: InternetAddress.fromRawAddress(masked), prefix: prefix);
  }

  if (prefix > 128) return null;
  final unwrapped = _unwrapIpv4Mapped(rawAddr);
  if (unwrapped.type == InternetAddressType.IPv4 && prefix >= 96) {
    final v4Prefix = prefix - 96;
    final masked = _maskBytes(unwrapped.rawAddress, v4Prefix);
    return (network: InternetAddress.fromRawAddress(masked), prefix: v4Prefix);
  }
  final masked = _maskBytes(rawAddr.rawAddress, prefix);
  return (network: InternetAddress.fromRawAddress(masked), prefix: prefix);
}

/// Returns `true` if [cidr] contains [targetIp] (with IPv4-mapped IPv6 unwrapping).
bool cidrContainsIp(String cidr, InternetAddress targetIp) {
  final net = _parseIpOrCidrNetwork(cidr);
  if (net == null) return false;
  final normTarget = _unwrapIpv4Mapped(targetIp);
  if (net.network.type != normTarget.type) return false;
  final maskedTarget = _maskBytes(normTarget.rawAddress, net.prefix);
  final netBytes = net.network.rawAddress;
  for (var i = 0; i < netBytes.length; i++) {
    if (maskedTarget[i] != netBytes[i]) return false;
  }
  return true;
}

/// Normalizes a domain string (`EXAMPLE.COM.` -> `example.com`). Returns `null` if invalid.
String? normalizeBlocklistDomain(String raw) {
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
  if (labels.length < 2) return null;
  for (final label in labels) {
    if (!_kDomainLabelRe.hasMatch(label)) return null;
  }
  return s;
}

/// Matches [domain] against sing-box `domain_suffix` semantics:
/// - Leading `.` (`.example.com`): matches subdomains (`a.example.com`) only, NOT apex `example.com`.
/// - Bare suffix (`example.com`): matches apex `example.com` AND any subdomain (`a.example.com`).
bool blocklistDomainSuffixMatches(String domain, String suffix) {
  final dom = domain.trim().toLowerCase();
  final suf = suffix.trim().toLowerCase();
  if (dom.isEmpty || suf.isEmpty) return false;
  if (suf.startsWith('.')) {
    final bare = suf.substring(1);
    return bare.isNotEmpty && dom.endsWith(suf);
  }
  return dom == suf || dom.endsWith('.$suf');
}

/// Extracts the registrable root domain (eTLD+1) from a hostname for quick suffix blocking.
/// Example: `api.v2.doubleclick.net` -> `doubleclick.net`, `cdn.bbc.co.uk` -> `bbc.co.uk`.
String? extractRegistrableDomain(String rawHost) {
  final dom = normalizeBlocklistDomain(rawHost);
  if (dom == null) return null;
  final parts = dom.split('.');
  if (parts.length <= 2) return dom;
  final lastTwo = '${parts[parts.length - 2]}.${parts[parts.length - 1]}';
  if (_kMultiPartPublicSuffixes.contains(lastTwo)) {
    if (parts.length <= 3) return dom;
    return '${parts[parts.length - 3]}.$lastTwo';
  }
  return lastTwo;
}

/// Converts a single IP address into its covering `/24` (IPv4) or `/48` (IPv6) subnet CIDR.
String? toSubnetCidr(String rawIp) {
  final addr = _parseIpLiteral(rawIp);
  if (addr == null) return null;
  if (addr.type == InternetAddressType.IPv4) {
    final masked = _maskBytes(addr.rawAddress, 24);
    return '${InternetAddress.fromRawAddress(masked).address}/24';
  }
  final masked = _maskBytes(addr.rawAddress, 48);
  return '${InternetAddress.fromRawAddress(masked).address.toLowerCase()}/48';
}

String _stripUrlAndPortIfPresent(String raw) {
  var s = raw.trim();
  if (s.contains('://')) {
    final uri = Uri.tryParse(s);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host;
    }
  }
  // Strip path if someone pasted `example.com/path` (but NOT CIDR `1.2.3.0/24`!)
  final slashIdx = s.indexOf('/');
  if (slashIdx > 0) {
    final afterSlash = s.substring(slashIdx + 1);
    if (int.tryParse(afterSlash) == null) {
      s = s.substring(0, slashIdx);
    }
  }
  // Strip `:port` for host:port (avoid mangling IPv6 addresses)
  if (!s.startsWith('[') && ':'.allMatches(s).length == 1) {
    final idx = s.indexOf(':');
    if (int.tryParse(s.substring(idx + 1)) != null) {
      s = s.substring(0, idx);
    }
  }
  return s.trim();
}

/// Parses and normalizes user input into one of the 4 Global Blocklist entry kinds.
/// Rejects invalid syntax, loopback/unspecified addresses, and synthetic FakeIP ranges.
BlocklistParseResult parseBlocklistInput(
  String rawInput, {
  BlocklistEntryKind? forcedKind,
}) {
  var s = rawInput.trim();
  if (s.isEmpty) {
    return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
  }

  // Optional explicit kind prefixes for batch import (`ip:`, `cidr:`, `domain:`, `suffix:`)
  var kind = forcedKind;
  if (kind == null) {
    final lower = s.toLowerCase();
    if (lower.startsWith('ip:')) {
      kind = BlocklistEntryKind.ip;
      s = s.substring(3).trim();
    } else if (lower.startsWith('cidr:')) {
      kind = BlocklistEntryKind.cidr;
      s = s.substring(5).trim();
    } else if (lower.startsWith('domain:')) {
      kind = BlocklistEntryKind.domain;
      s = s.substring(7).trim();
    } else if (lower.startsWith('domain_suffix:')) {
      kind = BlocklistEntryKind.domainSuffix;
      s = s.substring(14).trim();
    } else if (lower.startsWith('suffix:')) {
      kind = BlocklistEntryKind.domainSuffix;
      s = s.substring(7).trim();
    }
  }

  // Wildcard prefix `*.example.com` -> bare suffix `example.com` (apex + subdomains)
  var wildcardApexIncluded = false;
  if (s.startsWith('*.')) {
    wildcardApexIncluded = true;
    kind ??= BlocklistEntryKind.domainSuffix;
    s = s.substring(2).trim();
  }

  final cleaned = _stripUrlAndPortIfPresent(s);
  if (cleaned.isEmpty) {
    return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
  }

  // Try IP / CIDR parsing when kind is unset or IP-like
  if (kind == null || kind.isIpLike) {
    final net = _parseIpOrCidrNetwork(cleaned);
    if (net != null) {
      final addr = net.network;
      final prefix = net.prefix;
      final isV4 = addr.type == InternetAddressType.IPv4;
      final hostBits = isV4 ? 32 : 128;

      if (prefix == 0) {
        return const BlocklistParseResult.invalid(BlocklistValidationIssue.loopbackOrUnspecified);
      }

      if (isV4) {
        if (isFakeIp(addr.address) || cidrContainsIp('${addr.address}/$prefix', InternetAddress('198.18.0.1'))) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.fakeIp);
        }
        if (addr.isLoopback ||
            _isUnspecified(addr.rawAddress) ||
            cidrContainsIp('${addr.address}/$prefix', InternetAddress.loopbackIPv4)) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.loopbackOrUnspecified);
        }
      } else {
        if (_isIpv6FakeIp(addr.rawAddress)) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.fakeIp);
        }
        if (addr.isLoopback ||
            _isUnspecified(addr.rawAddress) ||
            cidrContainsIp('${addr.address}/$prefix', InternetAddress.loopbackIPv6)) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.loopbackOrUnspecified);
        }
      }

      final resolvedKind = prefix == hostBits ? BlocklistEntryKind.ip : BlocklistEntryKind.cidr;
      final formatted = isV4
          ? '${addr.address}/$prefix'
          : '${addr.address.toLowerCase()}/$prefix';
      return BlocklistParseResult.valid(ParsedBlocklistInput(kind: resolvedKind, value: formatted));
    }
    if (kind != null && kind.isIpLike) {
      return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
    }
  }

  // Domain / Domain Suffix parsing
  final hasLeadingDot = cleaned.startsWith('.') && !wildcardApexIncluded;
  final strippedForCheck = hasLeadingDot ? cleaned.substring(1) : cleaned;
  final normDomain = normalizeBlocklistDomain(strippedForCheck);
  if (normDomain == null) {
    return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
  }

  final resolvedKind = kind ??
      (hasLeadingDot || wildcardApexIncluded
          ? BlocklistEntryKind.domainSuffix
          : BlocklistEntryKind.domain);
  final finalValue = (resolvedKind == BlocklistEntryKind.domainSuffix && hasLeadingDot)
      ? '.$normDomain'
      : normDomain;

  return BlocklistParseResult.valid(ParsedBlocklistInput(kind: resolvedKind, value: finalValue));
}

/// Checks whether adding [parsed] would lock out the user's active proxy server or configured DNS server.
({BlocklistValidationIssue? issue, String? conflictTarget}) checkSelfLockout({
  required ParsedBlocklistInput parsed,
  Set<String> protectedProxyIps = const <String>{},
  Set<String> protectedDnsIps = const <String>{},
  Set<String> protectedProxyDomains = const <String>{},
}) {
  if (parsed.kind.isIpLike) {
    for (final rawIp in protectedProxyIps) {
      final ip = _parseIpLiteral(rawIp);
      if (ip != null && cidrContainsIp(parsed.value, ip)) {
        return (issue: BlocklistValidationIssue.protectedProxyServer, conflictTarget: ip.address);
      }
    }
    for (final rawIp in protectedDnsIps) {
      final ip = _parseIpLiteral(rawIp);
      if (ip != null && cidrContainsIp(parsed.value, ip)) {
        return (issue: BlocklistValidationIssue.protectedDnsServer, conflictTarget: ip.address);
      }
    }
  } else {
    for (final rawDom in protectedProxyDomains) {
      final dom = normalizeBlocklistDomain(rawDom);
      if (dom == null) continue;
      final matches = parsed.kind == BlocklistEntryKind.domain
          ? parsed.value == dom
          : blocklistDomainSuffixMatches(dom, parsed.value);
      if (matches) {
        return (issue: BlocklistValidationIssue.protectedProxyServer, conflictTarget: dom);
      }
    }
  }
  return (issue: null, conflictTarget: null);
}

/// Parses plain-text lines (supports `#` comments and inline `# note`) for batch import.
List<({String raw, String note})> parseBatchBlocklistLines(String text) {
  final out = <({String raw, String note})>[];
  for (final line in text.split(RegExp(r'\r?\n'))) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final hashIdx = trimmed.indexOf('#');
    if (hashIdx > 0) {
      final raw = trimmed.substring(0, hashIdx).trim();
      final note = trimmed.substring(hashIdx + 1).trim();
      if (raw.isNotEmpty) out.add((raw: raw, note: note));
    } else {
      out.add((raw: trimmed, note: ''));
    }
  }
  return out;
}

/// Formats blocklist entries into clean plain-text lines for clipboard/file export.
String exportBatchBlocklistLines(List<BlocklistEntry> entries) {
  final buf = StringBuffer()
    ..writeln('# Hiddify Global Blocklist (${entries.length} entries)')
    ..writeln('# Formats: ip, cidr, domain, suffix:domain (or .domain for subdomains only)');
  for (final e in entries) {
    final prefix = switch (e.kind) {
      BlocklistEntryKind.ip => '',
      BlocklistEntryKind.cidr => '',
      BlocklistEntryKind.domain => '',
      BlocklistEntryKind.domainSuffix => e.value.startsWith('.') ? '' : 'suffix:',
    };
    final lineVal = '$prefix${e.displayValue}';
    final noteSuffix = e.note.trim().isEmpty ? '' : ' # ${e.note.trim()}';
    if (!e.enabled) {
      buf.writeln('# [disabled] $lineVal$noteSuffix');
    } else {
      buf.writeln('$lineVal$noteSuffix');
    }
  }
  return buf.toString();
}
