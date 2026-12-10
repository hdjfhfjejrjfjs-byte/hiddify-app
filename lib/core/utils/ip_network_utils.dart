import 'dart:io';

import 'package:flutter/foundation.dart';

const _kOriginCacheTtl = Duration(minutes: 20);
final RegExp _kDomainLabelRe = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

String _normStr(Object? raw) {
  if (raw == null) return '';
  final s = raw.toString().trim();
  return (s.isEmpty || s == 'null') ? '' : s;
}

double? _normDouble(Object? raw) {
  if (raw is num) {
    final v = raw.toDouble();
    return v.isFinite ? v : null;
  }
  if (raw is String) {
    final v = double.tryParse(raw.trim());
    return v != null && v.isFinite ? v : null;
  }
  return null;
}

(double?, double?) _normalizeCoords(double? lat, double? lon) {
  if (lat != null &&
      lon != null &&
      lat.isFinite &&
      lon.isFinite &&
      lat.abs() <= 90.0 &&
      lon.abs() <= 180.0 &&
      (lat.abs() > 0.01 || lon.abs() > 0.01)) {
    return (lat, lon);
  }
  return (null, null);
}

(double?, double?) _extractCoords(Map<String, dynamic> obj) {
  final loc = _normStr(obj['loc']);
  if (loc.contains(',')) {
    final parts = loc.split(',');
    if (parts.length >= 2) {
      final pair = _normalizeCoords(_normDouble(parts[0]), _normDouble(parts[1]));
      if (pair.$1 != null) return pair;
    }
  }
  return _normalizeCoords(
    _normDouble(obj['latitude'] ?? obj['lat']),
    _normDouble(obj['longitude'] ?? obj['lon']),
  );
}

/// Strips surrounding IPv6 brackets (`[...]`) and trailing zone IDs (`%en0`).
String stripIpBracketsAndZone(String raw) {
  var s = raw.trim();
  if (s.startsWith('[') && s.endsWith(']') && s.length > 2) {
    s = s.substring(1, s.length - 1).trim();
  }
  final zoneIdx = s.indexOf('%');
  if (zoneIdx >= 0) {
    s = s.substring(0, zoneIdx);
  }
  return s;
}

/// Zero-allocation pure-ASCII IPv4 parser returning a packed 32-bit unsigned int, or `null`.
int? tryParseIpv4Int(String ip) {
  final len = ip.length;
  if (len < 7 || len > 15) return null;
  var result = 0;
  var octets = 0;
  var octet = 0;
  var digits = 0;

  for (var i = 0; i <= len; i++) {
    final isEnd = i == len;
    final ch = isEnd ? 0x2E : ip.codeUnitAt(i);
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
    octet = octet * 10 + (ch - 0x30);
    digits++;
    if (digits > 3) return null;
  }
  return octets == 4 ? result : null;
}

/// Normalizes raw IP strings: strips brackets, IPv6 zone IDs (`%en0`), and unwraps
/// IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`).
String normalizeDestinationIp(String raw) {
  final s = stripIpBracketsAndZone(raw);
  if (s.isEmpty) return '';
  if (s.length > 7 && s.codeUnitAt(0) == 0x3A && s.codeUnitAt(1) == 0x3A) {
    final lower = s.toLowerCase();
    if (lower.startsWith('::ffff:')) {
      final mapped = s.substring(7);
      if (tryParseIpv4Int(mapped) != null) {
        return mapped;
      }
    }
  }
  return s;
}

InternetAddress unwrapIpv4Mapped(InternetAddress addr) {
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

bool isUnspecifiedIpBytes(Uint8List raw) {
  for (final byte in raw) {
    if (byte != 0) return false;
  }
  return true;
}

bool isIpv4FakeInt(int v4) {
  final a = (v4 >> 24) & 0xFF;
  final b = (v4 >> 16) & 0xFF;
  return a == 198 && (b == 18 || b == 19);
}

bool isIpv6FakeIpBytes(Uint8List raw) {
  return raw.length == 16 && raw[0] == 0xfc && raw[1] == 0x00 && (raw[2] & 0xc0) == 0x00;
}

bool isIpv4PrivateOrReservedInt(int v4) {
  final a = (v4 >> 24) & 0xFF;
  final b = (v4 >> 16) & 0xFF;
  final c = (v4 >> 8) & 0xFF;
  if (a == 0) return true;
  if (a == 10) return true;
  if (a == 100 && b >= 64 && b <= 127) return true;
  if (a == 127) return true;
  if (a == 169 && b == 254) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 0 && c == 0) return true;
  if (a == 192 && b == 0 && c == 2) return true;
  if (a == 192 && b == 168) return true;
  if (a == 198 && (b == 18 || b == 19)) return true;
  if (a == 198 && b == 51 && c == 100) return true;
  if (a == 203 && b == 0 && c == 113) return true;
  if (a >= 224) return true;
  return false;
}

String ipv4GeoCacheKeyFromInt(int v4) =>
    'v4:${(v4 >> 24) & 0xFF}.${(v4 >> 16) & 0xFF}.${(v4 >> 8) & 0xFF}';

/// Returns true if [ip] or [dnsMode] indicates a sing-box FakeIP (`198.18.0.0/15`, `fc00::/18`, or `fake-ip`).
bool isFakeIp(String ip, {String dnsMode = ''}) {
  if (dnsMode.isNotEmpty && dnsMode.trim().toLowerCase() == 'fake-ip') return true;
  final norm = normalizeDestinationIp(ip);
  if (norm.isEmpty) return false;
  final v4 = tryParseIpv4Int(norm);
  if (v4 != null) return isIpv4FakeInt(v4);
  final addr = InternetAddress.tryParse(norm);
  if (addr != null && addr.type == InternetAddressType.IPv6) {
    final unwrapped = unwrapIpv4Mapped(addr);
    if (unwrapped.type == InternetAddressType.IPv4) {
      final mappedV4 = tryParseIpv4Int(unwrapped.address);
      return mappedV4 != null && isIpv4FakeInt(mappedV4);
    }
    return isIpv6FakeIpBytes(unwrapped.rawAddress);
  }
  return false;
}

/// Returns true if [ip] is loopback, private/LAN (RFC1918 / ULA), CGNAT, link-local,
/// multicast, broadcast, or otherwise non-routable on the public internet.
bool isPrivateOrReservedIp(String ip) {
  final norm = normalizeDestinationIp(ip);
  if (norm.isEmpty) return false;

  final v4 = tryParseIpv4Int(norm);
  if (v4 != null) return isIpv4PrivateOrReservedInt(v4);

  final addr = InternetAddress.tryParse(norm);
  if (addr == null || addr.type != InternetAddressType.IPv6) return false;
  final bytes = addr.rawAddress;
  if (bytes.length != 16) return false;

  var allZeroPrefix = true;
  for (var i = 0; i < 15; i++) {
    if (bytes[i] != 0) {
      allZeroPrefix = false;
      break;
    }
  }
  if (allZeroPrefix && (bytes[15] == 0 || bytes[15] == 1)) return true;

  var isV4Mapped = true;
  for (var i = 0; i < 10; i++) {
    if (bytes[i] != 0) {
      isV4Mapped = false;
      break;
    }
  }
  if (isV4Mapped && bytes[10] == 0xff && bytes[11] == 0xff) {
    final mappedInt = (bytes[12] << 24) | (bytes[13] << 16) | (bytes[14] << 8) | bytes[15];
    return isIpv4PrivateOrReservedInt(mappedInt);
  }

  final b0 = bytes[0];
  final b1 = bytes[1];
  if ((b0 & 0xfe) == 0xfc) return true;
  if (b0 == 0xfe && (b1 & 0xc0) == 0x80) return true;
  if (b0 == 0xff) return true;
  if (b0 == 0x20 && b1 == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) return true;
  return false;
}

/// Computes a coalesced GeoIP cache prefix key:
/// - Public IPv4 -> `/24` (`"v4:a.b.c"`)
/// - Public IPv6 -> `/48` (`"v6:hhhh:hhhh:hhhh"`)
String? ipGeoCacheKey(String ip, {String dnsMode = ''}) {
  if (dnsMode.isNotEmpty && dnsMode.trim().toLowerCase() == 'fake-ip') return null;
  final norm = normalizeDestinationIp(ip);
  if (norm.isEmpty) return null;

  final v4 = tryParseIpv4Int(norm);
  if (v4 != null) {
    if (isIpv4FakeInt(v4) || isIpv4PrivateOrReservedInt(v4)) return null;
    return ipv4GeoCacheKeyFromInt(v4);
  }

  if (isPrivateOrReservedIp(norm)) return null;
  final addr = InternetAddress.tryParse(norm);
  if (addr != null && addr.type == InternetAddressType.IPv6) {
    final b = addr.rawAddress;
    if (b.length == 16) {
      final h0 = ((b[0] << 8) | b[1]).toRadixString(16);
      final h1 = ((b[2] << 8) | b[3]).toRadixString(16);
      final h2 = ((b[4] << 8) | b[5]).toRadixString(16);
      return 'v6:$h0:$h1:$h2';
    }
  }
  return null;
}

/// Converts a GeoIP prefix cache key (`"v4:a.b.c"` or `"v6:hhhh:hhhh:hhhh"`) back into a
/// canonical CIDR subnet (`"a.b.c.0/24"` or `"hhhh:hhhh:hhhh::/48"`), or `null` if malformed.
String? geoCacheKeyToSubnetCidr(String key) {
  if (key.startsWith('v4:')) {
    final prefix = key.substring(3).trim();
    if (tryParseIpv4Int('$prefix.0') != null) {
      return '$prefix.0/24';
    }
    return null;
  }
  if (key.startsWith('v6:')) {
    final prefix = key.substring(3).trim();
    final candidate = '$prefix::';
    final parsed = InternetAddress.tryParse(candidate);
    if (parsed != null && parsed.type == InternetAddressType.IPv6) {
      return '${parsed.address.toLowerCase()}/48';
    }
  }
  return null;
}

/// Normalizes a stored `ip_cidr` entry if it represents a single host IP (`a.b.c.d`, `a.b.c.d/32`,
/// `2001:db8::1`, or `2001:db8::1/128`). Returns `null` for broader subnets or invalid strings.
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

  final parsed = InternetAddress.tryParse(stripIpBracketsAndZone(ipPart));
  if (parsed == null) return null;

  if (parsed.type == InternetAddressType.IPv4) {
    if (prefix != null && prefix != 32) return null;
    return '${parsed.address}/32';
  }

  if (prefix != null && prefix != 128) return null;
  final unwrapped = unwrapIpv4Mapped(parsed);
  if (unwrapped.type == InternetAddressType.IPv4) {
    return '${unwrapped.address}/32';
  }
  return '${unwrapped.address.toLowerCase()}/128';
}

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
  if (InternetAddress.tryParse(stripIpBracketsAndZone(s)) != null) {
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

/// Normalizes heterogeneous ASN values (`13335`, `"13335"`, `"as13335"`, `"AS13335 Cloudflare"`)
/// into canonical `"AS13335"`, or `""` when absent/invalid.
String normalizeAsnTag(Object? raw) {
  if (raw == null) return '';
  if (raw is int) return raw > 0 ? 'AS$raw' : '';
  if (raw is num) {
    final v = raw.toInt();
    return v > 0 ? 'AS$v' : '';
  }
  final s = raw.toString().trim();
  if (s.isEmpty || s == 'null') return '';
  final m = RegExp(r'^(?:AS|as)?\s*(\d{1,10})(?:\b|$)').firstMatch(s);
  if (m == null) return '';
  final n = int.tryParse(m.group(1)!);
  if (n == null || n <= 0) return '';
  return 'AS$n';
}

/// Resolved destination geolocation metadata for a connection or IP prefix.
@immutable
class DestinationGeo {
  const DestinationGeo({
    this.countryCode = '',
    this.city = '',
    this.latitude,
    this.longitude,
    this.asn = '',
    this.org = '',
    this.isEstimated = false,
    this.isLocal = false,
  });

  static const local = DestinationGeo(isLocal: true);
  static const unknown = DestinationGeo();

  final String countryCode;
  final String city;
  final double? latitude;
  final double? longitude;
  final String asn;
  final String org;
  final bool isEstimated;
  final bool isLocal;

  bool get hasCoordinates =>
      latitude != null &&
      longitude != null &&
      latitude!.isFinite &&
      longitude!.isFinite &&
      latitude!.abs() <= 90.0 &&
      longitude!.abs() <= 180.0 &&
      (latitude!.abs() > 0.01 || longitude!.abs() > 0.01);

  bool get isResolved => !isLocal && (countryCode.isNotEmpty || hasCoordinates || asn.isNotEmpty || org.isNotEmpty);

  Map<String, dynamic> toJson() => {
        if (countryCode.isNotEmpty) 'cc': countryCode,
        if (city.isNotEmpty) 'city': city,
        if (hasCoordinates) 'lat': latitude,
        if (hasCoordinates) 'lon': longitude,
        if (asn.isNotEmpty) 'asn': asn,
        if (org.isNotEmpty) 'org': org,
      };

  static DestinationGeo? fromJson(Map<String, dynamic> json) {
    final cc = _normStr(json['cc']).toUpperCase();
    final city = _normStr(json['city']);
    final lat = _normDouble(json['lat']);
    final lon = _normDouble(json['lon']);
    final asn = normalizeAsnTag(json['asn']);
    final org = _normStr(json['org']);
    final geo = DestinationGeo(
      countryCode: cc,
      city: city,
      latitude: lat,
      longitude: lon,
      asn: asn,
      org: org,
    );
    return geo.isResolved ? geo : null;
  }

  @override
  bool operator ==(Object other) =>
      other is DestinationGeo &&
      other.countryCode == countryCode &&
      other.city == city &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.asn == asn &&
      other.org == org &&
      other.isEstimated == isEstimated &&
      other.isLocal == isLocal;

  @override
  int get hashCode => Object.hash(countryCode, city, latitude, longitude, asn, org, isEstimated, isLocal);
}

/// The user's real (pre-proxy) origin geolocation fetched directly outside the tunnel.
@immutable
class OriginGeoInfo {
  const OriginGeoInfo({
    required this.ip,
    required this.countryCode,
    this.region = '',
    this.city = '',
    this.asn = '',
    this.org = '',
    this.latitude,
    this.longitude,
    this.fetchedAt,
  });

  final String ip;
  final String countryCode;
  final String region;
  final String city;
  final String asn;
  final String org;
  final double? latitude;
  final double? longitude;
  final DateTime? fetchedAt;

  bool get hasCoordinates =>
      latitude != null &&
      longitude != null &&
      latitude!.isFinite &&
      longitude!.isFinite &&
      latitude!.abs() <= 90.0 &&
      longitude!.abs() <= 180.0 &&
      (latitude!.abs() > 0.01 || longitude!.abs() > 0.01);

  bool get isFresh {
    final ts = fetchedAt;
    if (ts == null) return false;
    return DateTime.now().difference(ts) < _kOriginCacheTtl;
  }

  Map<String, dynamic> toJson() => {
    'ip': ip,
    'countryCode': countryCode,
    if (region.isNotEmpty) 'region': region,
    if (city.isNotEmpty) 'city': city,
    if (asn.isNotEmpty) 'asn': asn,
    if (org.isNotEmpty) 'org': org,
    if (hasCoordinates) 'latitude': latitude,
    if (hasCoordinates) 'longitude': longitude,
    if (fetchedAt != null) 'fetchedAt': fetchedAt!.toUtc().toIso8601String(),
  };

  static OriginGeoInfo? fromJson(Map<String, dynamic> json) {
    final ip = _normStr(json['ip']);
    final rawCode = _normStr(json['countryCode']).toUpperCase();
    final countryCode = rawCode == 'UK' ? 'GB' : rawCode;
    if (ip.isEmpty && countryCode.length != 2) return null;
    final (lat, lon) = _normalizeCoords(
      _normDouble(json['latitude']),
      _normDouble(json['longitude']),
    );
    return OriginGeoInfo(
      ip: ip,
      countryCode: countryCode,
      region: _normStr(json['region']),
      city: _normStr(json['city']),
      asn: normalizeAsnTag(json['asn']),
      org: _normStr(json['org']),
      latitude: lat,
      longitude: lon,
      fetchedAt: DateTime.tryParse(_normStr(json['fetchedAt'])),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OriginGeoInfo &&
      other.ip == ip &&
      other.countryCode == countryCode &&
      other.region == region &&
      other.city == city &&
      other.asn == asn &&
      other.org == org &&
      other.latitude == latitude &&
      other.longitude == longitude;

  @override
  int get hashCode => Object.hash(ip, countryCode, region, city, asn, org, latitude, longitude);
}

/// Parses heterogeneous GeoIP JSON responses (`ipwho.is`, `api.ip.sb`, `ipinfo.io`, `ipapi.co`, `ifconfig.co`)
/// into [OriginGeoInfo], preserving exact latitude/longitude and canonical ASN when reported.
OriginGeoInfo? parseOriginGeoPayload(String format, Map<String, dynamic> obj, {DateTime? now}) {
  if (format == 'ipwhois' && obj['success'] == false) return null;
  final ip = _normStr(obj['ip']);
  if (ip.isEmpty) return null;

  var rawCode = switch (format) {
    'ipinfo' => _normStr(obj['country']).isNotEmpty ? _normStr(obj['country']) : _normStr(obj['country_code']),
    'ifconfig' =>
      _normStr(obj['country_iso']).isNotEmpty ? _normStr(obj['country_iso']) : _normStr(obj['country_code']),
    'ipapi' =>
      _normStr(obj['country_code']).length == 2 ? _normStr(obj['country_code']) : _normStr(obj['country']),
    _ => _normStr(obj['country_code']).isNotEmpty
        ? _normStr(obj['country_code'])
        : (_normStr(obj['country_iso']).isNotEmpty ? _normStr(obj['country_iso']) : _normStr(obj['country'])),
  };
  rawCode = rawCode.toUpperCase();
  if (rawCode == 'UK') rawCode = 'GB';
  if (rawCode.length != 2) return null;

  String asn = '';
  String org = '';
  if (format == 'ipwhois' && obj['connection'] is Map) {
    final conn = obj['connection'] as Map;
    asn = normalizeAsnTag(conn['asn'] ?? obj['asn']);
    org = _normStr(conn['org']).isNotEmpty ? _normStr(conn['org']) : _normStr(conn['isp']);
  } else if (format == 'ipsb') {
    asn = normalizeAsnTag(obj['asn']);
    org = _normStr(obj['asn_organization']).isNotEmpty
        ? _normStr(obj['asn_organization'])
        : _normStr(obj['organization']);
  } else if (format == 'ifconfig') {
    asn = normalizeAsnTag(obj['asn']);
    org = _normStr(obj['asn_org']).isNotEmpty ? _normStr(obj['asn_org']) : _normStr(obj['org']);
  } else if (format == 'ipinfo') {
    final rawOrg = _normStr(obj['org']);
    final m = RegExp(r'^(AS\d+)\s+(.*)$', caseSensitive: false).firstMatch(rawOrg);
    if (m != null) {
      asn = normalizeAsnTag(m.group(1));
      org = m.group(2)!.trim();
    } else {
      asn = normalizeAsnTag(obj['asn'] ?? rawOrg);
      org = rawOrg;
    }
  } else {
    asn = normalizeAsnTag(obj['asn']);
    final rawOrg = _normStr(obj['org']).isNotEmpty ? _normStr(obj['org']) : _normStr(obj['asn_organization']);
    final m = RegExp(r'^(AS\d+)\s+(.*)$', caseSensitive: false).firstMatch(rawOrg);
    if (m != null) {
      if (asn.isEmpty) asn = normalizeAsnTag(m.group(1));
      org = m.group(2)!.trim();
    } else {
      org = rawOrg;
    }
  }

  final region = _normStr(obj['region']).isNotEmpty ? _normStr(obj['region']) : _normStr(obj['region_name']);
  final city = _normStr(obj['city']);
  final (lat, lon) = _extractCoords(obj);

  return OriginGeoInfo(
    ip: ip,
    countryCode: rawCode,
    region: region,
    city: city,
    asn: asn,
    org: org,
    latitude: lat,
    longitude: lon,
    fetchedAt: (now ?? DateTime.now()).toUtc(),
  );
}

/// Reusable keep-alive [HttpClient] pool keyed by proxy routing settings so batch DoH, RIPE BGP,
/// and GeoIP lookups reuse TLS sessions instead of opening/tearing down a new client per request.
class SharedTunnelHttpClientPool {
  SharedTunnelHttpClientPool._();

  static String? _activeConfigKey;
  static HttpClient? _client;

  static HttpClient acquire({
    required bool useSystemProxy,
    required int mixedPort,
    required bool localProxyAuth,
    required String proxyPassword,
    Duration timeout = const Duration(seconds: 6),
  }) {
    final key = '$useSystemProxy|$mixedPort|$localProxyAuth|$proxyPassword';
    if (_client != null && _activeConfigKey == key) {
      return _client!;
    }
    _client?.close();
    final next = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 4;
    if (useSystemProxy && mixedPort > 0) {
      next.findProxy = (_) => 'PROXY 127.0.0.1:$mixedPort';
      if (localProxyAuth && proxyPassword.isNotEmpty) {
        next.addProxyCredentials(
          '127.0.0.1',
          mixedPort,
          '',
          HttpClientBasicCredentials('hiddify', proxyPassword),
        );
      }
    }
    _activeConfigKey = key;
    _client = next;
    return next;
  }
}
