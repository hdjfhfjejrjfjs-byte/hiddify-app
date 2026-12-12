part of 'blocklist_models.dart';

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

InternetAddress? _parseIpLiteral(String raw) {
  final cleaned = stripIpBracketsAndZone(raw);
  if (cleaned.isEmpty) return null;
  final parsed = InternetAddress.tryParse(cleaned);
  if (parsed == null) return null;
  return unwrapIpv4Mapped(parsed);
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

  final rawAddr = InternetAddress.tryParse(stripIpBracketsAndZone(ipPart));
  if (rawAddr == null) return null;

  if (rawAddr.type == InternetAddressType.IPv4) {
    if (prefix > 32) return null;
    final masked = _maskBytes(rawAddr.rawAddress, prefix);
    return (network: InternetAddress.fromRawAddress(masked), prefix: prefix);
  }

  if (prefix > 128) return null;
  final unwrapped = unwrapIpv4Mapped(rawAddr);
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
  final normTarget = unwrapIpv4Mapped(targetIp);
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
  if (!_isValidNormalizedDomainAscii(s)) {
    return null;
  }
  return s;
}

/// Pure-ASCII O(len) validator for an already-trimmed, lowercased domain string (without trailing dot).
/// Rejects empty, >253 chars, `localhost`, single-label hosts, numeric TLDs (IPv4 literals),
/// invalid label characters, and labels with leading/trailing hyphens.
bool _isValidNormalizedDomainAscii(String s) {
  final len = s.length;
  if (len < 3 || len > 253 || s == 'localhost') return false;

  var labelStart = 0;
  var labelCount = 0;
  var lastLabelHasLetter = false;

  for (var i = 0; i <= len; i++) {
    final isEnd = i == len;
    final ch = isEnd ? 0x2E : s.codeUnitAt(i);
    if (ch == 0x2E) {
      final labelLen = i - labelStart;
      if (labelLen < 1 || labelLen > 63) return false;
      final first = s.codeUnitAt(labelStart);
      final last = s.codeUnitAt(i - 1);
      if (first == 0x2D || last == 0x2D) return false;
      labelCount++;
      labelStart = i + 1;
      if (!isEnd) lastLabelHasLetter = false;
      continue;
    }
    final isLower = ch >= 0x61 && ch <= 0x7A;
    final isDigit = ch >= 0x30 && ch <= 0x39;
    final isHyphen = ch == 0x2D;
    if (!isLower && !isDigit && !isHyphen) return false;
    if (isLower) lastLabelHasLetter = true;
  }

  // At least 2 labels; final TLD must contain an ASCII letter (rules out IPv4 literals like 1.2.3.4).
  return labelCount >= 2 && lastLabelHasLetter;
}

/// Fast pure-ASCII parser for canonical dotted-quad IPv4 literals into a packed 32-bit unsigned int.
/// Returns `null` on non-IPv4 input, leading zeros (`01.2.3.4`), or out-of-range octets.
int? _tryParseIpv4ToInt(String s, [int start = 0, int? end]) {
  final limit = end ?? s.length;
  if (limit - start < 7 || limit - start > 15) return null;

  var result = 0;
  var octets = 0;
  var octet = 0;
  var digits = 0;

  for (var i = start; i <= limit; i++) {
    final isEnd = i == limit;
    final ch = isEnd ? 0x2E : s.codeUnitAt(i);
    if (ch == 0x2E) {
      if (digits == 0 || octet > 255) return null;
      result = (result << 8) | octet;
      octets++;
      if (octets > 4) return null;
      octet = 0;
      digits = 0;
      continue;
    }
    if (ch < 0x30 || ch > 0x39) return null;
    if (digits == 1 && octet == 0) return null; // Reject leading zeros (e.g. 01)
    octet = octet * 10 + (ch - 0x30);
    digits++;
    if (digits > 3) return null;
  }
  return octets == 4 ? result : null;
}

int _ipv4MaskForPrefix(int prefix) =>
    prefix <= 0 ? 0 : ((0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF);

bool _isIpv4FakeOrLoopbackOrZero(int ipInt) {
  if (ipInt == 0) return true;
  final b0 = (ipInt >> 24) & 0xFF;
  if (b0 == 127) return true; // 127.0.0.0/8 loopback
  final b1 = (ipInt >> 16) & 0xFF;
  if (b0 == 198 && (b1 == 18 || b1 == 19)) return true; // 198.18.0.0/15 FakeIP
  return false;
}

/// Fast path for canonical already-normalized entries loaded from disk storage (`blocklist.json`).
/// Returns `null` for IPv6, non-canonical casing/formatting, or any ambiguous input so the full
/// [parseBlocklistInput] pipeline handles it identically.
ParsedBlocklistInput? _tryFastParseCanonicalEntry(BlocklistEntryKind kind, String value) {
  switch (kind) {
    case BlocklistEntryKind.ip:
      final slashIdx = value.indexOf('/');
      if (slashIdx <= 0) return null;
      if (value.length - slashIdx != 3 ||
          value.codeUnitAt(slashIdx + 1) != 0x33 ||
          value.codeUnitAt(slashIdx + 2) != 0x32) {
        return null; // Not canonical IPv4 `/32`
      }
      final ipInt = _tryParseIpv4ToInt(value, 0, slashIdx);
      if (ipInt == null || _isIpv4FakeOrLoopbackOrZero(ipInt)) return null;
      return ParsedBlocklistInput(kind: BlocklistEntryKind.ip, value: value);

    case BlocklistEntryKind.cidr:
      final slashIdx = value.indexOf('/');
      if (slashIdx <= 0 || slashIdx >= value.length - 1) return null;
      final ipInt = _tryParseIpv4ToInt(value, 0, slashIdx);
      if (ipInt == null) return null;
      final prefix = int.tryParse(value.substring(slashIdx + 1));
      if (prefix == null || prefix < 1 || prefix > 32) return null;
      final mask = _ipv4MaskForPrefix(prefix);
      if ((ipInt & mask) != ipInt) return null; // Unmasked host bits -> fall back
      if (_isIpv4FakeOrLoopbackOrZero(ipInt)) return null;
      return ParsedBlocklistInput(
        kind: prefix == 32 ? BlocklistEntryKind.ip : BlocklistEntryKind.cidr,
        value: value,
      );

    case BlocklistEntryKind.domain:
      if (!_isValidNormalizedDomainAscii(value)) return null;
      return ParsedBlocklistInput(kind: BlocklistEntryKind.domain, value: value);

    case BlocklistEntryKind.domainSuffix:
      final check = value.startsWith('.') ? value.substring(1) : value;
      if (!_isValidNormalizedDomainAscii(check)) return null;
      return ParsedBlocklistInput(kind: BlocklistEntryKind.domainSuffix, value: value);

    case BlocklistEntryKind.asn:
      final asn = normalizeAsnTag(value);
      if (asn.isEmpty) return null;
      return ParsedBlocklistInput(kind: BlocklistEntryKind.asn, value: asn);

    case BlocklistEntryKind.org:
      final clean = value.trim();
      if (clean.isEmpty || normalizeCompanyKey(clean).isEmpty) return null;
      return ParsedBlocklistInput(kind: BlocklistEntryKind.org, value: clean);
  }
}

class _IndexedEntry {
  const _IndexedEntry(this.order, this.entry);
  final int order;
  final BlocklistEntry entry;
}

class _IndexedIpv4Cidr {
  const _IndexedIpv4Cidr(this.order, this.networkInt, this.maskInt, this.entry);
  final int order;
  final int networkInt;
  final int maskInt;
  final BlocklistEntry entry;
}

class _IndexedIpv6Cidr {
  const _IndexedIpv6Cidr(this.order, this.networkBytes, this.fullBytes, this.remMask, this.entry);
  final int order;
  final Uint8List networkBytes;
  final int fullBytes;
  final int remMask;
  final BlocklistEntry entry;

  bool contains(Uint8List targetBytes) {
    for (var i = 0; i < fullBytes; i++) {
      if (targetBytes[i] != networkBytes[i]) return false;
    }
    if (remMask != 0) {
      if ((targetBytes[fullBytes] & remMask) != networkBytes[fullBytes]) return false;
    }
    return true;
  }
}

/// Lazily compiled O(1)/integer-masked lookup index for [GlobalBlocklistState].
/// Preserves exact first-match precedence by entry list order.
class _CompiledBlocklistIndex {
  _CompiledBlocklistIndex._({
    required this.byNormalizedKey,
    required this.exactIpv4,
    required this.ipv4Cidrs,
    required this.exactIpv6,
    required this.ipv6Cidrs,
    required this.exactDomains,
    required this.bareSuffixes,
    required this.dotSuffixes,
    required this.exemptIpv4,
    required this.exemptIpv6,
  });

  factory _CompiledBlocklistIndex.build(
    List<BlocklistEntry> entries, {
    List<String> exemptIps = const <String>[],
  }) {
    final byNormalizedKey = <String, BlocklistEntry>{};
    final exactIpv4 = <int, _IndexedEntry>{};
    final ipv4Cidrs = <_IndexedIpv4Cidr>[];
    final exactIpv6 = <String, _IndexedEntry>{};
    final ipv6Cidrs = <_IndexedIpv6Cidr>[];
    final exactDomains = <String, _IndexedEntry>{};
    final bareSuffixes = <String, _IndexedEntry>{};
    final dotSuffixes = <String, _IndexedEntry>{};
    final exemptIpv4 = <int>{};
    final exemptIpv6 = <String>{};

    for (final rawEx in exemptIps) {
      final addr = _parseIpLiteral(rawEx);
      if (addr == null) continue;
      if (addr.type == InternetAddressType.IPv4) {
        final r = addr.rawAddress;
        exemptIpv4.add((r[0] << 24) | (r[1] << 16) | (r[2] << 8) | r[3]);
      } else {
        exemptIpv6.add(addr.address.toLowerCase());
      }
    }

    void indexIpOrCidrString(String v, int order, BlocklistEntry entry) {
      final slashIdx = v.indexOf('/');
      final v4Ip = slashIdx < 0 ? _tryParseIpv4ToInt(v) : _tryParseIpv4ToInt(v, 0, slashIdx);
      if (v4Ip != null) {
        final prefix = slashIdx < 0 ? 32 : int.tryParse(v.substring(slashIdx + 1));
        if (prefix != null && prefix >= 0 && prefix <= 32) {
          if (prefix == 32) {
            exactIpv4.putIfAbsent(v4Ip, () => _IndexedEntry(order, entry));
          } else {
            final mask = _ipv4MaskForPrefix(prefix);
            ipv4Cidrs.add(_IndexedIpv4Cidr(order, v4Ip & mask, mask, entry));
          }
          return;
        }
      }
      final net = _parseIpOrCidrNetwork(v);
      if (net == null) return;
      if (net.network.type == InternetAddressType.IPv4) {
        final raw = net.network.rawAddress;
        final ipInt = (raw[0] << 24) | (raw[1] << 16) | (raw[2] << 8) | raw[3];
        if (net.prefix == 32) {
          exactIpv4.putIfAbsent(ipInt, () => _IndexedEntry(order, entry));
        } else {
          final mask = _ipv4MaskForPrefix(net.prefix);
          ipv4Cidrs.add(_IndexedIpv4Cidr(order, ipInt & mask, mask, entry));
        }
      } else if (net.prefix == 128) {
        exactIpv6.putIfAbsent(net.network.address.toLowerCase(), () => _IndexedEntry(order, entry));
      } else {
        final fullBytes = net.prefix ~/ 8;
        final remBits = net.prefix % 8;
        final remMask = remBits > 0 ? ((0xFF << (8 - remBits)) & 0xFF) : 0;
        ipv6Cidrs.add(_IndexedIpv6Cidr(order, net.network.rawAddress, fullBytes, remMask, entry));
      }
    }

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      byNormalizedKey.putIfAbsent(entry.normalizedKey, () => entry);
      if (!entry.enabled) continue;

      switch (entry.kind) {
        case BlocklistEntryKind.ip:
        case BlocklistEntryKind.cidr:
          indexIpOrCidrString(entry.value, i, entry);

        case BlocklistEntryKind.domain:
          exactDomains.putIfAbsent(entry.value, () => _IndexedEntry(i, entry));

        case BlocklistEntryKind.domainSuffix:
          if (entry.value.startsWith('.')) {
            final bare = entry.value.substring(1);
            if (bare.isNotEmpty) {
              dotSuffixes.putIfAbsent(bare, () => _IndexedEntry(i, entry));
            }
          } else {
            bareSuffixes.putIfAbsent(entry.value, () => _IndexedEntry(i, entry));
          }

        case BlocklistEntryKind.asn:
        case BlocklistEntryKind.org:
          break;
      }

      for (final p in entry.cachedPrefixes) {
        indexIpOrCidrString(p, i, entry);
      }
    }

    return _CompiledBlocklistIndex._(
      byNormalizedKey: byNormalizedKey,
      exactIpv4: exactIpv4,
      ipv4Cidrs: ipv4Cidrs,
      exactIpv6: exactIpv6,
      ipv6Cidrs: ipv6Cidrs,
      exactDomains: exactDomains,
      bareSuffixes: bareSuffixes,
      dotSuffixes: dotSuffixes,
      exemptIpv4: exemptIpv4,
      exemptIpv6: exemptIpv6,
    );
  }

  final Map<String, BlocklistEntry> byNormalizedKey;
  final Map<int, _IndexedEntry> exactIpv4;
  final List<_IndexedIpv4Cidr> ipv4Cidrs;
  final Map<String, _IndexedEntry> exactIpv6;
  final List<_IndexedIpv6Cidr> ipv6Cidrs;
  final Map<String, _IndexedEntry> exactDomains;
  final Map<String, _IndexedEntry> bareSuffixes;
  final Map<String, _IndexedEntry> dotSuffixes;
  final Set<int> exemptIpv4;
  final Set<String> exemptIpv6;

  bool get hasEnabledIp =>
      exactIpv4.isNotEmpty || ipv4Cidrs.isNotEmpty || exactIpv6.isNotEmpty || ipv6Cidrs.isNotEmpty;

  bool get hasEnabledDomain =>
      exactDomains.isNotEmpty || bareSuffixes.isNotEmpty || dotSuffixes.isNotEmpty;

  BlocklistEntry? matchIpv4Int(int ipInt) {
    final exact = exactIpv4[ipInt];
    var bestOrder = exact?.order ?? 0x7fffffff;
    BlocklistEntry? best = exact?.entry;

    for (var i = 0; i < ipv4Cidrs.length; i++) {
      final c = ipv4Cidrs[i];
      if (c.order >= bestOrder) break; // ipv4Cidrs is ordered ascending by entry index!
      if ((ipInt & c.maskInt) == c.networkInt) {
        bestOrder = c.order;
        best = c.entry;
        break;
      }
    }
    return best;
  }

  BlocklistEntry? matchIpv6(InternetAddress addr) {
    final exact = exactIpv6[addr.address.toLowerCase()];
    var bestOrder = exact?.order ?? 0x7fffffff;
    BlocklistEntry? best = exact?.entry;

    if (ipv6Cidrs.isNotEmpty) {
      final raw = addr.rawAddress;
      for (var i = 0; i < ipv6Cidrs.length; i++) {
        final c = ipv6Cidrs[i];
        if (c.order >= bestOrder) break;
        if (c.contains(raw)) {
          bestOrder = c.order;
          best = c.entry;
          break;
        }
      }
    }
    return best;
  }

  BlocklistEntry? matchDomain(String dom) {
    var bestOrder = 0x7fffffff;
    BlocklistEntry? best;

    void consider(_IndexedEntry? cand) {
      if (cand != null && cand.order < bestOrder) {
        bestOrder = cand.order;
        best = cand.entry;
      }
    }

    consider(exactDomains[dom]);
    consider(bareSuffixes[dom]);

    if (bareSuffixes.isNotEmpty || dotSuffixes.isNotEmpty) {
      var dotIdx = dom.indexOf('.');
      while (dotIdx >= 0 && dotIdx + 1 < dom.length) {
        final sub = dom.substring(dotIdx + 1);
        consider(bareSuffixes[sub]);
        consider(dotSuffixes[sub]);
        dotIdx = dom.indexOf('.', dotIdx + 1);
      }
    }
    return best;
  }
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

  // Optional explicit kind prefixes for batch import (`ip:`, `cidr:`, `domain:`, `suffix:`, `asn:`, `org:`)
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
    } else if (lower.startsWith('asn:')) {
      kind = BlocklistEntryKind.asn;
      s = s.substring(4).trim();
    } else if (lower.startsWith('org:')) {
      kind = BlocklistEntryKind.org;
      s = s.substring(4).trim();
    } else if (lower.startsWith('company:')) {
      kind = BlocklistEntryKind.org;
      s = s.substring(8).trim();
    }
  }

  if (kind == BlocklistEntryKind.asn) {
    final normAsn = normalizeAsnTag(s);
    if (normAsn.isEmpty) {
      return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
    }
    return BlocklistParseResult.valid(ParsedBlocklistInput(kind: BlocklistEntryKind.asn, value: normAsn));
  }

  if (kind == BlocklistEntryKind.org) {
    final collapsed = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    if (collapsed.isEmpty ||
        _parseIpOrCidrNetwork(collapsed) != null ||
        normalizeCompanyKey(collapsed).isEmpty) {
      return const BlocklistParseResult.invalid(BlocklistValidationIssue.invalidFormat);
    }
    return BlocklistParseResult.valid(ParsedBlocklistInput(kind: BlocklistEntryKind.org, value: collapsed));
  }

  // Auto-detect bare `AS15169` / `as45090` when `forcedKind` is null
  if (kind == null && RegExp(r'^(?:AS|as)\d{1,10}$').hasMatch(s)) {
    final normAsn = normalizeAsnTag(s);
    if (normAsn.isNotEmpty) {
      return BlocklistParseResult.valid(ParsedBlocklistInput(kind: BlocklistEntryKind.asn, value: normAsn));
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

      if (prefix < 4) {
        return const BlocklistParseResult.invalid(BlocklistValidationIssue.loopbackOrUnspecified);
      }

      if (isV4) {
        if (isFakeIp(addr.address) || cidrContainsIp('${addr.address}/$prefix', InternetAddress('198.18.0.1'))) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.fakeIp);
        }
        if (addr.isLoopback ||
            isUnspecifiedIpBytes(addr.rawAddress) ||
            cidrContainsIp('${addr.address}/$prefix', InternetAddress.loopbackIPv4)) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.loopbackOrUnspecified);
        }
      } else {
        if (isIpv6FakeIpBytes(addr.rawAddress) || cidrContainsIp('${addr.address}/$prefix', InternetAddress('fc00::1'))) {
          return const BlocklistParseResult.invalid(BlocklistValidationIssue.fakeIp);
        }
        if (addr.isLoopback ||
            isUnspecifiedIpBytes(addr.rawAddress) ||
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
  if (parsed.kind.isCompanyLike) {
    // Company / ASN rules rely on top-priority `exempt_ips` auto-exemption rather than hard failure.
    return (issue: null, conflictTarget: null);
  }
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
    ..writeln('# Formats: ip, cidr, domain, suffix:domain, AS12345, org:Company Name');
  for (final e in entries) {
    final prefix = switch (e.kind) {
      BlocklistEntryKind.ip => '',
      BlocklistEntryKind.cidr => '',
      BlocklistEntryKind.domain => '',
      BlocklistEntryKind.domainSuffix => e.value.startsWith('.') ? '' : 'suffix:',
      BlocklistEntryKind.asn => '',
      BlocklistEntryKind.org => 'org:',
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
