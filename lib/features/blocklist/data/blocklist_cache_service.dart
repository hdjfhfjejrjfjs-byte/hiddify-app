import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart' as hcore;
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Canonicalizes a company / organization string for case-insensitive matching while stripping
/// noisy legal suffixes (`Inc.`, `LLC`, `Co., Ltd.`, `Corporation`, etc.) so e.g.
/// `"Cloudflare, Inc."` and `"Cloudflare"` match cleanly.
String normalizeCompanyKey(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return '';
  // Strip leading ASxxxx prefix if embedded in org string
  s = s.replaceFirst(RegExp(r'^as\d+\s+'), '');
  // Normalize punctuation to spaces
  s = s.replaceAll(RegExp(r'[,.;:()\[\]/\\-]+'), ' ');
  s = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  const legalSuffixes = [
    'company limited',
    'co ltd',
    'corp',
    'corporation',
    'incorporated',
    'inc',
    'llc',
    'ltd',
    'limited',
    'plc',
    'gmbh',
    'bv',
    'sa',
    'ag',
    'pte',
  ];
  var changed = true;
  while (changed && s.isNotEmpty) {
    changed = false;
    for (final suf in legalSuffixes) {
      if (s == suf) break; // Never reduce an entire 1-word name to empty
      if (s.endsWith(' $suf')) {
        s = s.substring(0, s.length - suf.length - 1).trim();
        changed = true;
      }
    }
  }
  return s;
}

/// Returns `true` when [candidateOrg] belongs to the blocked company [ruleOrg].
bool companyNameMatches({required String ruleOrg, required String candidateOrg}) {
  final ruleKey = normalizeCompanyKey(ruleOrg);
  final candKey = normalizeCompanyKey(candidateOrg);
  if (ruleKey.isEmpty || candKey.isEmpty) return false;
  if (ruleKey == candKey) return true;
  if (ruleKey.length >= 4) {
    // Word-boundary containment so `"Tencent"` matches `"Shenzhen Tencent Computer Systems"`
    // without `"Meta"` falsely matching `"Metanet"`!
    final pattern = RegExp('(?:^|\\s)${RegExp.escape(ruleKey)}(?:\\s|\$)');
    if (pattern.hasMatch(candKey)) return true;
  }
  if (candKey.length >= 4) {
    final revPattern = RegExp('(?:^|\\s)${RegExp.escape(candKey)}(?:\\s|\$)');
    if (revPattern.hasMatch(ruleKey)) return true;
  }
  return false;
}

@immutable
class CachedDomainIpsEntry {
  const CachedDomainIpsEntry({
    required this.domain,
    required this.ips,
    required this.updatedAtMs,
  });

  final String domain;
  final List<String> ips;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
        'ips': ips,
        'updatedAtMs': updatedAtMs,
      };

  static CachedDomainIpsEntry? fromJson(String rawDomain, Object? raw) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null || raw is! Map) return null;
    final rawIps = raw['ips'];
    final ips = <String>[];
    if (rawIps is List) {
      for (final item in rawIps) {
        final norm = normalizeDestinationIp('$item');
        if (norm.isNotEmpty && InternetAddress.tryParse(norm) != null && !ips.contains(norm)) {
          ips.add(norm);
        }
      }
    }
    if (ips.isEmpty) return null;
    final ts = raw['updatedAtMs'] is int ? raw['updatedAtMs'] as int : int.tryParse('${raw['updatedAtMs'] ?? ''}') ?? 0;
    return CachedDomainIpsEntry(domain: dom, ips: List.unmodifiable(ips), updatedAtMs: ts);
  }
}

@immutable
class CachedAsnPrefixesEntry {
  const CachedAsnPrefixesEntry({
    required this.asn,
    this.org = '',
    required this.cidrs,
    required this.updatedAtMs,
  });

  final String asn;
  final String org;
  final List<String> cidrs;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
        if (org.isNotEmpty) 'org': org,
        'cidrs': cidrs,
        'updatedAtMs': updatedAtMs,
      };

  static CachedAsnPrefixesEntry? fromJson(String rawAsn, Object? raw) {
    final asn = normalizeAsnTag(rawAsn);
    if (asn.isEmpty || raw is! Map) return null;
    final org = (raw['org'] ?? '').toString().trim();
    final cidrs = <String>[];
    final rawCidrs = raw['cidrs'];
    if (rawCidrs is List) {
      for (final item in rawCidrs) {
        final p = parseBlocklistInput('$item');
        if (p.isValid && p.parsed != null && p.parsed!.kind.isIpLike) {
          cidrs.add(p.parsed!.value);
        }
      }
    }
    if (cidrs.isEmpty) return null;
    final ts = raw['updatedAtMs'] is int ? raw['updatedAtMs'] as int : int.tryParse('${raw['updatedAtMs'] ?? ''}') ?? 0;
    return CachedAsnPrefixesEntry(
      asn: asn,
      org: org,
      cidrs: List.unmodifiable(cidrs),
      updatedAtMs: ts,
    );
  }
}

@immutable
class CachedOrgIntelEntry {
  const CachedOrgIntelEntry({
    required this.companyKey,
    required this.displayName,
    required this.asns,
    required this.learnedCidrs,
    required this.updatedAtMs,
  });

  final String companyKey;
  final String displayName;
  final List<String> asns;
  final List<String> learnedCidrs;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
        'displayName': displayName,
        'asns': asns,
        'learnedCidrs': learnedCidrs,
        'updatedAtMs': updatedAtMs,
      };

  static CachedOrgIntelEntry? fromJson(String key, Object? raw) {
    final normKey = normalizeCompanyKey(key);
    if (normKey.isEmpty || raw is! Map) return null;
    final display = (raw['displayName'] ?? key).toString().trim();
    final asns = <String>[];
    if (raw['asns'] is List) {
      for (final a in raw['asns'] as List) {
        final normAsn = normalizeAsnTag(a);
        if (normAsn.isNotEmpty && !asns.contains(normAsn)) asns.add(normAsn);
      }
    }
    final cidrs = <String>[];
    if (raw['learnedCidrs'] is List) {
      for (final c in raw['learnedCidrs'] as List) {
        final p = parseBlocklistInput('$c');
        if (p.isValid && p.parsed != null && p.parsed!.kind.isIpLike && !cidrs.contains(p.parsed!.value)) {
          cidrs.add(p.parsed!.value);
        }
      }
    }
    final ts = raw['updatedAtMs'] is int ? raw['updatedAtMs'] as int : int.tryParse('${raw['updatedAtMs'] ?? ''}') ?? 0;
    return CachedOrgIntelEntry(
      companyKey: normKey,
      displayName: display.isEmpty ? normKey : display,
      asns: List.unmodifiable(asns),
      learnedCidrs: List.unmodifiable(cidrs),
      updatedAtMs: ts,
    );
  }
}

bool _isCacheableResolvedIp(String normIp) {
  if (normIp.isEmpty || isFakeIp(normIp)) return false;
  final addr = InternetAddress.tryParse(normIp);
  if (addr == null || addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return false;
  if (addr.rawAddress.every((b) => b == 0)) return false;
  if (addr.type == InternetAddressType.IPv4) {
    final b = addr.rawAddress;
    // Exclude RFC1918 LAN (`10/8`, `172.16/12`, `192.168/16`), keep public & RFC5737 test ranges
    if (b[0] == 10) return false;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return false;
    if (b[0] == 192 && b[1] == 168) return false;
  } else {
    final b0 = addr.rawAddress[0];
    if ((b0 & 0xfe) == 0xfc) return false; // ULA / IPv6 FakeIP
  }
  return true;
}

/// Persistent + in-memory 3-in-1 cache powering zero-latency Global Blocklist enforcement:
/// 1. Bidirectional `Domain <-> IP` cache (warm startup seed + reverse IP->Domain lookup)
/// 2. `Prefix (/24 & /48) -> Geo / ASN / Org` cache (hydrating `DestinationGeoResolver`)
/// 3. `ASN -> BGP Announced CIDR Prefixes` + `Org -> Multi-ASN & Learned Subnets` cache
class BlocklistCacheService {
  BlocklistCacheService({
    this.file,
    this.maxDomains = 512,
    this.maxGeoPrefixes = 1024,
    this.maxAsns = 128,
    this.maxOrgs = 512,
    this.domainTtl = const Duration(days: 3),
    this.geoTtl = const Duration(days: 7),
    this.asnTtl = const Duration(days: 3),
    DateTime Function()? clockFn,
  }) : _clock = clockFn ?? DateTime.now {
    _loadFromDiskSync();
  }

  final File? file;
  final int maxDomains;
  final int maxGeoPrefixes;
  final int maxAsns;
  final int maxOrgs;
  final Duration domainTtl;
  final Duration geoTtl;
  final Duration asnTtl;
  final DateTime Function() _clock;

  final LinkedHashMap<String, CachedDomainIpsEntry> _domainToIps = LinkedHashMap();
  final Map<String, String> _ipToDomain = {};
  final LinkedHashMap<String, ({DestinationGeo geo, int updatedAtMs})> _prefixGeo = LinkedHashMap();
  final LinkedHashMap<String, CachedAsnPrefixesEntry> _asnPrefixes = LinkedHashMap();
  final LinkedHashMap<String, CachedOrgIntelEntry> _orgIntel = LinkedHashMap();

  Timer? _persistDebounce;
  Future<void>? _writeChain;
  int _writeSeq = 0;
  bool _dirty = false;
  bool _disposed = false;
  int _lastRefreshCompletedMs = 0;

  int get cachedDomainCount => _domainToIps.length;
  int get cachedIpReverseCount => _ipToDomain.length;
  int get cachedGeoPrefixCount => _prefixGeo.length;
  int get cachedAsnCount => _asnPrefixes.length;
  int get lastRefreshCompletedMs => _lastRefreshCompletedMs;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  void _loadFromDiskSync() {
    final f = file;
    if (f == null || !f.existsSync()) return;
    try {
      final raw = jsonDecode(f.readAsStringSync());
      if (raw is! Map) return;
      final nowMs = _nowMs();
      _lastRefreshCompletedMs =
          raw['lastRefreshMs'] is int ? raw['lastRefreshMs'] as int : int.tryParse('${raw['lastRefreshMs'] ?? ''}') ?? 0;

      final domCutoff = nowMs - domainTtl.inMilliseconds;
      final rawDomains = raw['domains'];
      if (rawDomains is Map) {
        for (final entry in rawDomains.entries) {
          final parsed = CachedDomainIpsEntry.fromJson('${entry.key}', entry.value);
          if (parsed != null && (parsed.updatedAtMs == 0 || parsed.updatedAtMs >= domCutoff)) {
            _domainToIps[parsed.domain] = parsed;
            for (final ip in parsed.ips) {
              _ipToDomain[ip] = parsed.domain;
            }
          }
        }
        _trimDomainMap();
      }

      final geoCutoff = nowMs - geoTtl.inMilliseconds;
      final rawGeo = raw['prefixGeo'];
      if (rawGeo is Map) {
        for (final entry in rawGeo.entries) {
          final key = '${entry.key}'.trim();
          final val = entry.value;
          if (key.isEmpty || val is! Map) continue;
          final map = val is Map<String, dynamic> ? val : Map<String, dynamic>.from(val);
          final ts = map['updatedAtMs'] is int ? map['updatedAtMs'] as int : int.tryParse('${map['updatedAtMs'] ?? ''}') ?? 0;
          if (ts > 0 && ts < geoCutoff) continue;
          final geo = DestinationGeo.fromJson(map);
          if (geo != null) {
            _prefixGeo[key] = (geo: geo, updatedAtMs: ts);
          }
        }
        _trimLinkedMap(_prefixGeo, maxGeoPrefixes);
      }

      // Keep ASN prefixes even past TTL (stale-while-revalidate) so cold start still enforces immediately.
      final rawAsns = raw['asnPrefixes'];
      if (rawAsns is Map) {
        for (final entry in rawAsns.entries) {
          final parsed = CachedAsnPrefixesEntry.fromJson('${entry.key}', entry.value);
          if (parsed != null) {
            _asnPrefixes[parsed.asn] = parsed;
          }
        }
        _trimLinkedMap(_asnPrefixes, maxAsns);
      }

      final rawOrgs = raw['orgIntel'];
      if (rawOrgs is Map) {
        for (final entry in rawOrgs.entries) {
          final parsed = CachedOrgIntelEntry.fromJson('${entry.key}', entry.value);
          if (parsed != null && (parsed.updatedAtMs == 0 || parsed.updatedAtMs >= geoCutoff)) {
            _orgIntel[parsed.companyKey] = parsed;
          }
        }
        _trimLinkedMap(_orgIntel, maxOrgs);
      }
    } catch (_) {
      // Ignore corrupt cache file; fresh entries will overwrite it cleanly.
    }
  }

  static void _trimLinkedMap<K, V>(LinkedHashMap<K, V> map, int limit) {
    while (map.length > limit) {
      map.remove(map.keys.first);
    }
  }

  void _trimDomainMap() {
    while (_domainToIps.length > maxDomains) {
      final oldestKey = _domainToIps.keys.first;
      final evicted = _domainToIps.remove(oldestKey);
      if (evicted != null) {
        for (final ip in evicted.ips) {
          if (_ipToDomain[ip] == oldestKey) {
            _ipToDomain.remove(ip);
          }
        }
      }
    }
  }

  /// Exports positive GeoIP / ASN / Org entries to warm `DestinationGeoResolver` at `T = 0ms`.
  Map<String, DestinationGeo> exportWarmGeoPrefixes() => {
        for (final e in _prefixGeo.entries) e.key: e.value.geo,
      };

  /// Records a `/24` or `/48` GeoIP + ASN + Org entry and learns `Org <-> ASN` association.
  void recordGeoPrefix(String prefixKey, DestinationGeo geo) {
    if (_disposed || prefixKey.isEmpty || !geo.isResolved) return;
    final now = _nowMs();
    _prefixGeo.remove(prefixKey);
    _prefixGeo[prefixKey] = (geo: geo, updatedAtMs: now);
    _trimLinkedMap(_prefixGeo, maxGeoPrefixes);
    if (geo.org.isNotEmpty && geo.asn.isNotEmpty) {
      recordCompanyObservation(org: geo.org, asn: geo.asn);
    }
    _markDirty();
  }

  /// `O(1)` lookup of a domain previously resolved to [rawIp].
  String? lookupDomainForIp(String rawIp) {
    final norm = normalizeDestinationIp(rawIp);
    if (norm.isEmpty) return null;
    return _ipToDomain[norm];
  }

  /// `O(1)` lookup of cached IPs for [rawDomain].
  List<String> lookupIpsForDomain(String rawDomain) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return const [];
    return _domainToIps[dom]?.ips ?? const [];
  }

  bool isDomainCacheFresh(String rawDomain, {Duration? maxAge}) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return false;
    final entry = _domainToIps[dom];
    if (entry == null || entry.ips.isEmpty || entry.updatedAtMs <= 0) return false;
    final ttl = maxAge ?? const Duration(hours: 6);
    return (_nowMs() - entry.updatedAtMs) < ttl.inMilliseconds;
  }

  /// Records or updates `domain -> [ips]` and refreshes the reverse `IP -> domain` index.
  bool recordDomainIps(String rawDomain, Iterable<String> rawIps) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return false;
    final cleanIps = <String>[];
    for (final raw in rawIps) {
      final norm = normalizeDestinationIp(raw);
      if (!_isCacheableResolvedIp(norm)) continue;
      if (!cleanIps.contains(norm)) {
        cleanIps.add(norm);
      }
    }
    if (cleanIps.isEmpty) return false;

    final prev = _domainToIps[dom];
    final changed = prev == null || !listEquals(prev.ips, cleanIps);
    if (prev != null) {
      for (final oldIp in prev.ips) {
        if (!cleanIps.contains(oldIp) && _ipToDomain[oldIp] == dom) {
          _ipToDomain.remove(oldIp);
        }
      }
    }
    _domainToIps.remove(dom);
    _domainToIps[dom] = CachedDomainIpsEntry(
      domain: dom,
      ips: List.unmodifiable(cleanIps),
      updatedAtMs: _nowMs(),
    );
    _trimDomainMap();
    for (final ip in cleanIps) {
      _ipToDomain[ip] = dom;
    }
    if (changed) {
      _markDirty();
    }
    return changed;
  }

  /// Records a single live-observed `(domain, ip)` pair from `/connections` without clobbering
  /// multi-IP CDN entries for [rawDomain], and only marks the disk cache dirty when a new IP is added.
  bool observeLiveDomainIp(String rawDomain, String rawIp, {int maxIpsPerDomain = 16}) {
    final dom = normalizeBlocklistDomain(rawDomain);
    if (dom == null) return false;
    final normIp = normalizeDestinationIp(rawIp);
    if (!_isCacheableResolvedIp(normIp)) return false;

    final prev = _domainToIps[dom];
    if (prev != null && prev.ips.contains(normIp)) {
      _ipToDomain[normIp] = dom;
      return false;
    }

    final merged = <String>[normIp];
    if (prev != null) {
      for (final existing in prev.ips) {
        if (existing != normIp && !merged.contains(existing)) {
          if (merged.length >= maxIpsPerDomain) {
            if (_ipToDomain[existing] == dom) {
              _ipToDomain.remove(existing);
            }
            continue;
          }
          merged.add(existing);
        }
      }
    }

    _domainToIps.remove(dom);
    _domainToIps[dom] = CachedDomainIpsEntry(
      domain: dom,
      ips: List.unmodifiable(merged),
      updatedAtMs: _nowMs(),
    );
    _trimDomainMap();
    _ipToDomain[normIp] = dom;
    _markDirty();
    return true;
  }

  /// Merges the `"domainIpCache"` map exported by `sing-box` Clash API (`GET /blocklist`).
  bool mergeCoreDomainIpCache(Object? rawMap) {
    if (rawMap is! Map || rawMap.isEmpty) return false;
    var anyChanged = false;
    for (final entry in rawMap.entries) {
      final val = entry.value;
      if (val is List) {
        if (recordDomainIps('${entry.key}', val.map((e) => '$e'))) {
          anyChanged = true;
        }
      }
    }
    return anyChanged;
  }

  /// Exports warm `domain -> [ip, ...]` map to seed `sing-box` (`seed_domain_ips`), prioritizing
  /// enabled blocked domains first and most recently active domains next.
  Map<String, List<String>> exportSeedDomainIps({
    Iterable<String> priorityDomains = const [],
    int limit = 256,
  }) {
    final out = <String, List<String>>{};
    for (final rawDom in priorityDomains) {
      if (out.length >= limit) break;
      final dom = normalizeBlocklistDomain(rawDom);
      if (dom == null) continue;
      final cached = _domainToIps[dom];
      if (cached != null && cached.ips.isNotEmpty) {
        out[dom] = cached.ips;
      }
    }
    if (out.length < limit) {
      for (final key in _domainToIps.keys.toList().reversed) {
        if (out.length >= limit) break;
        if (out.containsKey(key)) continue;
        final cached = _domainToIps[key];
        if (cached != null && cached.ips.isNotEmpty) {
          out[key] = cached.ips;
        }
      }
    }
    return out;
  }

  /// Returns cached BGP CIDR prefixes for [rawAsn] (e.g. `"AS13335"`), even if stale (stale-while-revalidate).
  CachedAsnPrefixesEntry? getAsnPrefixes(String rawAsn) {
    final asn = normalizeAsnTag(rawAsn);
    if (asn.isEmpty) return null;
    return _asnPrefixes[asn];
  }

  bool isAsnCacheFresh(String rawAsn) {
    final entry = getAsnPrefixes(rawAsn);
    if (entry == null || entry.cidrs.isEmpty || entry.updatedAtMs <= 0) return false;
    return (_nowMs() - entry.updatedAtMs) < asnTtl.inMilliseconds;
  }

  /// Stores authoritative BGP CIDR prefixes for [rawAsn].
  bool recordAsnPrefixes({
    required String rawAsn,
    required Iterable<String> rawCidrs,
    String org = '',
  }) {
    final asn = normalizeAsnTag(rawAsn);
    if (asn.isEmpty) return false;
    final normalized = <String>[];
    final seen = <String>{};
    for (final raw in rawCidrs) {
      final parsed = parseBlocklistInput(raw);
      if (parsed.isValid && parsed.parsed != null && parsed.parsed!.kind.isIpLike) {
        if (seen.add(parsed.parsed!.value)) {
          normalized.add(parsed.parsed!.value);
        }
      }
    }
    if (normalized.isEmpty) return false;
    normalized.sort();

    final prev = _asnPrefixes[asn];
    final effectiveOrg = org.trim().isNotEmpty ? org.trim() : (prev?.org ?? '');
    final changed = prev == null || !listEquals(prev.cidrs, normalized);

    _asnPrefixes.remove(asn);
    _asnPrefixes[asn] = CachedAsnPrefixesEntry(
      asn: asn,
      org: effectiveOrg,
      cidrs: List.unmodifiable(normalized),
      updatedAtMs: _nowMs(),
    );
    _trimLinkedMap(_asnPrefixes, maxAsns);
    if (effectiveOrg.isNotEmpty) {
      recordCompanyObservation(org: effectiveOrg, asn: asn);
    }
    _markDirty();
    return changed;
  }

  /// Associates an observed `asn` and/or `cidr` (`/24` or `/48` or `/32`) with a company (`org`).
  /// Returns `true` if a new ASN or CIDR was learned for that company.
  bool recordCompanyObservation({
    required String org,
    String asn = '',
    Iterable<String> cidrs = const [],
  }) {
    final key = normalizeCompanyKey(org);
    if (key.isEmpty) return false;
    final prev = _orgIntel[key];
    final asns = <String>[...?prev?.asns];
    final learnedCidrs = <String>[...?prev?.learnedCidrs];
    var changed = false;

    final normAsn = normalizeAsnTag(asn);
    if (normAsn.isNotEmpty && !asns.contains(normAsn)) {
      asns.add(normAsn);
      changed = true;
    }

    for (final rawCidr in cidrs) {
      final p = parseBlocklistInput(rawCidr);
      if (p.isValid && p.parsed != null && p.parsed!.kind.isIpLike) {
        final v = p.parsed!.value;
        if (!learnedCidrs.contains(v)) {
          learnedCidrs.add(v);
          changed = true;
        }
      }
    }

    if (prev == null || changed) {
      _orgIntel.remove(key);
      _orgIntel[key] = CachedOrgIntelEntry(
        companyKey: key,
        displayName: prev?.displayName ?? org.trim(),
        asns: List.unmodifiable(asns),
        learnedCidrs: List.unmodifiable(learnedCidrs),
        updatedAtMs: _nowMs(),
      );
      _trimLinkedMap(_orgIntel, maxOrgs);
      _markDirty();
    }
    return changed;
  }

  /// Collects all currently known CIDRs & ASNs for an `asn` or `org` entry by combining:
  /// 1. Cached BGP prefixes for the ASN (or all ASNs associated with the company);
  /// 2. Learned subnets stored in `_orgIntel`;
  /// 3. Already-observed `/24` & `/48` GeoIP cache prefixes matching the ASN or company name!
  ({List<String> cidrs, Set<String> asns}) resolveCompiledCompanyTargets({
    String asn = '',
    String org = '',
  }) {
    final normAsn = normalizeAsnTag(asn);
    final asns = <String>{if (normAsn.isNotEmpty) normAsn};
    final cidrs = <String>{};

    // 1. Scan matching `_orgIntel` buckets (supports multi-ASN companies like Tencent / Google / Meta)
    if (org.trim().isNotEmpty) {
      for (final intel in _orgIntel.values) {
        if (companyNameMatches(ruleOrg: org, candidateOrg: intel.displayName)) {
          asns.addAll(intel.asns);
          cidrs.addAll(intel.learnedCidrs);
        }
      }
    }

    // 2. Scan warm `_prefixGeo` (`/24` & `/48` subnets already observed in Live Map!)
    for (final entry in _prefixGeo.entries) {
      final g = entry.value.geo;
      final asnMatch = normAsn.isNotEmpty && g.asn.isNotEmpty && g.asn == normAsn;
      final orgMatch = org.trim().isNotEmpty &&
          g.org.isNotEmpty &&
          companyNameMatches(ruleOrg: org, candidateOrg: g.org);
      if (asnMatch || orgMatch) {
        if (g.asn.isNotEmpty) asns.add(g.asn);
        final subnet = geoCacheKeyToSubnetCidr(entry.key);
        if (subnet != null) cidrs.add(subnet);
      }
    }

    // 3. Expand all discovered ASNs via cached BGP prefix tables
    for (final a in asns) {
      final bgp = _asnPrefixes[a];
      if (bgp != null) {
        cidrs.addAll(bgp.cidrs);
      }
    }

    final sorted = cidrs.toList()..sort();
    return (cidrs: sorted, asns: asns);
  }

  void markRefreshCompleted() {
    _lastRefreshCompletedMs = _nowMs();
    _markDirty();
  }

  void _markDirty() {
    if (_disposed || file == null) return;
    _dirty = true;
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      Future<void>.microtask(flushToDisk);
      return;
    }
    if (_persistDebounce?.isActive == true) return;
    _persistDebounce = Timer(const Duration(milliseconds: 600), () {
      _persistDebounce = null;
      unawaited(flushToDisk());
    });
  }

  Future<void> flushToDisk() async {
    final f = file;
    if (_disposed || !_dirty || f == null) return;
    _dirty = false;
    try {
      final payload = <String, dynamic>{
        'version': 1,
        'lastRefreshMs': _lastRefreshCompletedMs,
        'domains': {
          for (final e in _domainToIps.entries) e.key: e.value.toJson(),
        },
        'prefixGeo': {
          for (final e in _prefixGeo.entries)
            e.key: {
              ...e.value.geo.toJson(),
              'updatedAtMs': e.value.updatedAtMs,
            },
        },
        'asnPrefixes': {
          for (final e in _asnPrefixes.entries) e.key: e.value.toJson(),
        },
        'orgIntel': {
          for (final e in _orgIntel.entries) e.key: e.value.toJson(),
        },
      };
      final encoded = jsonEncode(payload);
      if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
        if (!f.parent.existsSync()) {
          f.parent.createSync(recursive: true);
        }
        final tmp = File('${f.path}.tmp');
        tmp.writeAsStringSync(encoded);
        tmp.renameSync(f.path);
      } else {
        final seq = ++_writeSeq;
        final nextWrite = (_writeChain ?? Future<void>.value()).then((_) async {
          final tmp = File('${f.path}.$seq.tmp');
          try {
            if (!f.parent.existsSync()) {
              await f.parent.create(recursive: true);
            }
            await tmp.writeAsString(encoded);
            await tmp.rename(f.path);
          } catch (_) {
            try {
              if (tmp.existsSync()) await tmp.delete();
            } catch (_) {}
          }
        });
        _writeChain = nextWrite;
        await nextWrite;
      }
    } catch (_) {
      // Best-effort disk cache write.
    }
  }

  void dispose() {
    _disposed = true;
    _persistDebounce?.cancel();
    _persistDebounce = null;
  }
}

typedef AsnPrefixesFetcher = Future<List<String>?> Function(
  String asn, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
});

typedef BlockedDomainIpsFetcher = Future<List<String>?> Function(
  String domain, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
});

typedef TunnelUrlTextFetcher = Future<String?> Function(
  String url, {
  String accept,
  Duration timeout,
});

Future<String?> fetchUrlTextOverBgCore(
  Ref ref,
  String url, {
  String accept = 'application/json',
  Duration timeout = const Duration(seconds: 4),
}) async {
  try {
    final resp = await ref
        .read(hiddifyCoreServiceProvider)
        .core
        .bgClient
        .fetchUrl(
          hcore.FetchUrlRequest(
            url: url,
            userAgent: 'Hiddify',
            timeoutMs: timeout.inMilliseconds,
            headers: [hcore.HttpHeader(name: 'accept', value: accept)],
          ),
        )
        .timeout(timeout + const Duration(seconds: 1));
    if (resp.error == hcore.FetchUrlError.FETCH_URL_ERROR_NONE && resp.statusCode == HttpStatus.ok) {
      return utf8.decode(resp.body, allowMalformed: true);
    }
  } catch (_) {}
  return null;
}

Future<List<String>?> fetchRemoteAsnPrefixes(
  String rawAsn, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
  TunnelUrlTextFetcher? coreTunnelGet,
}) async {
  if (kIsWeb) return null;
  final asn = normalizeAsnTag(rawAsn);
  if (asn.isEmpty) return null;

  try {
    final url = 'https://stat.ripe.net/data/announced-prefixes/data.json?resource=${Uri.encodeQueryComponent(asn)}';
    final String body;
    if (coreTunnelGet != null) {
      final fetched = await coreTunnelGet(
        url,
        accept: 'application/json',
        timeout: const Duration(seconds: 6),
      );
      if (fetched == null) return null;
      body = fetched;
    } else {
      final client = SharedTunnelHttpClientPool.acquire(
        useSystemProxy: useSystemProxy,
        mixedPort: mixedPort,
        localProxyAuth: localProxyAuth,
        proxyPassword: proxyPassword,
      );
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.userAgentHeader, 'Hiddify');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 6));
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final data = decoded['data'];
    if (data is! Map) return null;
    final rawPrefixes = data['prefixes'];
    if (rawPrefixes is! List) return null;

    final out = <String>[];
    final seen = <String>{};
    for (final item in rawPrefixes) {
      final rawPrefix = item is Map ? '${item['prefix'] ?? ''}' : '$item';
      final parsed = parseBlocklistInput(rawPrefix);
      if (parsed.isValid && parsed.parsed != null && parsed.parsed!.kind.isIpLike) {
        if (seen.add(parsed.parsed!.value)) {
          out.add(parsed.parsed!.value);
          if (out.length >= 4096) break;
        }
      }
    }
    return out.isEmpty ? null : out;
  } catch (_) {
    return null;
  }
}

/// Resolves A & AAAA records for an enabled blocked [rawDomain] over tunnel-routed DoH JSON
/// so post-start cache refresh never leaks blocked domain names to the local ISP.
Future<List<String>?> fetchBlockedDomainIpsOverTunnel(
  String rawDomain, {
  required bool useSystemProxy,
  required int mixedPort,
  required bool localProxyAuth,
  required String proxyPassword,
  TunnelUrlTextFetcher? coreTunnelGet,
}) async {
  if (kIsWeb) return null;
  final dom = normalizeBlocklistDomain(rawDomain);
  if (dom == null) return null;

  final HttpClient? client = coreTunnelGet != null
      ? null
      : SharedTunnelHttpClientPool.acquire(
          useSystemProxy: useSystemProxy,
          mixedPort: mixedPort,
          localProxyAuth: localProxyAuth,
          proxyPassword: proxyPassword,
          timeout: const Duration(seconds: 4),
        );
  final ips = <String>[];
  for (final qtype in const ['A', 'AAAA']) {
    try {
      final url = 'https://cloudflare-dns.com/dns-query?name=${Uri.encodeQueryComponent(dom)}&type=$qtype';
      final String body;
      if (coreTunnelGet != null) {
        final fetched = await coreTunnelGet(
          url,
          accept: 'application/dns-json',
          timeout: const Duration(seconds: 4),
        );
        if (fetched == null) continue;
        body = fetched;
      } else {
        final req = await client!.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
        req.headers.set(HttpHeaders.userAgentHeader, 'Hiddify');
        final res = await req.close().timeout(const Duration(seconds: 4));
        if (res.statusCode != HttpStatus.ok) {
          await res.drain<void>();
          continue;
        }
        body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 4));
      }
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['Answer'] is List) {
        for (final ans in decoded['Answer'] as List) {
          if (ans is! Map) continue;
          final data = normalizeDestinationIp('${ans['data'] ?? ''}');
          if (_isCacheableResolvedIp(data) && !ips.contains(data)) {
            ips.add(data);
          }
        }
      }
    } catch (_) {}
  }
  return ips.isEmpty ? null : ips;
}

final asnPrefixesFetcherProvider = Provider<AsnPrefixesFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return (
      _, {
      required bool useSystemProxy,
      required int mixedPort,
      required bool localProxyAuth,
      required String proxyPassword,
    }) async =>
        null;
  }
  return (
    rawAsn, {
    required bool useSystemProxy,
    required int mixedPort,
    required bool localProxyAuth,
    required String proxyPassword,
  }) =>
      fetchRemoteAsnPrefixes(
        rawAsn,
        useSystemProxy: useSystemProxy,
        mixedPort: mixedPort,
        localProxyAuth: localProxyAuth,
        proxyPassword: proxyPassword,
        coreTunnelGet: (!kIsWeb && Platform.isAndroid && !useSystemProxy)
            ? (url, {accept = 'application/json', timeout = const Duration(seconds: 6)}) =>
                fetchUrlTextOverBgCore(ref, url, accept: accept, timeout: timeout)
            : null,
      );
});

final blockedDomainIpsFetcherProvider = Provider<BlockedDomainIpsFetcher>((ref) {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
    return (
      _, {
      required bool useSystemProxy,
      required int mixedPort,
      required bool localProxyAuth,
      required String proxyPassword,
    }) async =>
        null;
  }
  return (
    rawDomain, {
    required bool useSystemProxy,
    required int mixedPort,
    required bool localProxyAuth,
    required String proxyPassword,
  }) =>
      fetchBlockedDomainIpsOverTunnel(
        rawDomain,
        useSystemProxy: useSystemProxy,
        mixedPort: mixedPort,
        localProxyAuth: localProxyAuth,
        proxyPassword: proxyPassword,
        coreTunnelGet: (!kIsWeb && Platform.isAndroid && !useSystemProxy)
            ? (url, {accept = 'application/dns-json', timeout = const Duration(seconds: 4)}) =>
                fetchUrlTextOverBgCore(ref, url, accept: accept, timeout: timeout)
            : null,
      );
});

/// Singleton persistent blocklist cache service.
final blocklistCacheServiceProvider = Provider<BlocklistCacheService>((ref) {
  final dirs = ref.watch(appDirectoriesProvider).value;
  final file = dirs == null ? null : File('${dirs.baseDir.path}/blocklist_cache.json');
  final cache = BlocklistCacheService(file: file);
  ref.onDispose(cache.dispose);
  return cache;
});
