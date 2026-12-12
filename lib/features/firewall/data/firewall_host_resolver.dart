import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final firewallHostResolverProvider = Provider<FirewallHostResolver>(
  (_) => const FirewallHostResolver(),
);

/// Result of resolving a domain or local `/etc/hosts` alias into deterministic IP literals.
class FirewallHostResolveResult {
  const FirewallHostResolveResult({
    required this.host,
    required this.ips,
    this.fromHostsFile = false,
    this.fromDohFallback = false,
    this.loopbackOnly = false,
    this.fakeIpOnly = false,
  });

  final String host;
  final List<String> ips;
  final bool fromHostsFile;
  final bool fromDohFallback;
  final bool loopbackOnly;
  final bool fakeIpOnly;
}

typedef SystemDnsLookupFn = Future<List<InternetAddress>> Function(String host);
typedef DohLookupFn = Future<List<InternetAddress>> Function(String host);
typedef HostsFileReaderFn = Future<String?> Function();

/// Extracts a resolvable hostname (FQDN or single-label `/etc/hosts` alias) from user input.
///
/// Returns `null` when [raw] is empty, already an IP literal, a CIDR range (e.g. `192.168.1.0/24`
/// or `0.0.0.0/0`), or an invalid hostname so IP/CIDR validation handles those inputs directly.
String? extractResolvableHostname(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;

  String candidate = trimmed;
  if (candidate.contains('://')) {
    final uri = Uri.tryParse(candidate);
    if (uri == null || uri.host.isEmpty) return null;
    candidate = uri.host;
  } else {
    // Keep any slash-containing input (such as CIDR subnets) on the IP/CIDR validation path.
    if (candidate.contains('/')) return null;
    final colonIdx = candidate.indexOf(':');
    if (colonIdx != -1) {
      // Multiple colons belong to IPv6 literals, not `host:port`.
      if (candidate.indexOf(':', colonIdx + 1) != -1) return null;
      final portStr = candidate.substring(colonIdx + 1);
      final port = int.tryParse(portStr);
      if (port == null || port < 1 || port > 65535) return null;
      candidate = candidate.substring(0, colonIdx);
    }
  }

  if (candidate.endsWith('.')) {
    candidate = candidate.substring(0, candidate.length - 1);
  }
  candidate = candidate.toLowerCase();
  if (candidate.isEmpty || candidate.length > 253) return null;

  // Already an IP literal (IPv4 or IPv6).
  if (InternetAddress.tryParse(candidate) != null) return null;

  // Must include at least one ASCII letter so numeric strings like `999.999.1.1` stay IP errors.
  if (!RegExp('[a-z]').hasMatch(candidate)) return null;

  final labels = candidate.split('.');
  final labelPattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  for (final label in labels) {
    if (!labelPattern.hasMatch(label)) return null;
  }
  if (labels.length > 1 && RegExp(r'^[0-9]+$').hasMatch(labels.last)) {
    return null;
  }
  return candidate;
}

/// Parses an OS `hosts` file text (`/etc/hosts` or Windows `drivers\etc\hosts`) and returns
/// all valid IP addresses mapped to [host] (case-insensitive, trailing dot ignored).
List<InternetAddress> parseHostsFileForHost(String content, String host) {
  final target = host.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (target.isEmpty) return const <InternetAddress>[];

  final matches = <InternetAddress>[];
  for (final rawLine in const LineSplitter().convert(content)) {
    final hashIdx = rawLine.indexOf('#');
    final clean = (hashIdx == -1 ? rawLine : rawLine.substring(0, hashIdx)).trim();
    if (clean.isEmpty) continue;
    final parts = clean.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final ip = InternetAddress.tryParse(parts.first);
    if (ip == null) continue;
    for (var i = 1; i < parts.length; i++) {
      final entry = parts[i].toLowerCase().replaceFirst(RegExp(r'\.$'), '');
      if (entry == target) {
        matches.add(ip);
        break;
      }
    }
  }
  return matches;
}

/// Resolves domains and local `/etc/hosts` aliases into concrete IP addresses for one-time
/// deterministic insertion into firewall IP allowlists.
class FirewallHostResolver {
  const FirewallHostResolver({
    SystemDnsLookupFn? systemLookup,
    DohLookupFn? dohLookup,
    HostsFileReaderFn? hostsFileReader,
    this.timeout = const Duration(seconds: 4),
  }) : _systemLookup = systemLookup,
       _dohLookup = dohLookup,
       _hostsFileReader = hostsFileReader;

  static const int maxResolvedIps = 16;

  final SystemDnsLookupFn? _systemLookup;
  final DohLookupFn? _dohLookup;
  final HostsFileReaderFn? _hostsFileReader;
  final Duration timeout;

  Future<FirewallHostResolveResult> resolve(
    String rawHost, {
    bool Function(String ip)? validator,
  }) async {
    final host = extractResolvableHostname(rawHost) ?? rawHost.trim().toLowerCase();
    if (host.isEmpty) {
      return const FirewallHostResolveResult(host: '', ips: <String>[]);
    }

    var sawLoopback = false;
    var sawFakeIp = false;

    List<String> filterAddresses(Iterable<InternetAddress> addresses) {
      final v4 = <String>[];
      final v6 = <String>[];
      final seen = <String>{};
      for (final rawAddr in addresses) {
        final addr = unwrapIpv4Mapped(rawAddr);
        final ip = addr.address;
        if (addr.isLoopback) {
          sawLoopback = true;
          continue;
        }
        if (ip == '0.0.0.0' || ip == '::') continue;
        if (isFakeIp(ip)) {
          sawFakeIp = true;
          continue;
        }
        if (validator != null && !validator(ip)) continue;
        if (!seen.add(ip)) continue;
        if (addr.type == InternetAddressType.IPv4) {
          v4.add(ip);
        } else {
          v6.add(ip);
        }
      }
      final combined = <String>[...v4, ...v6];
      if (combined.length > maxResolvedIps) {
        return combined.sublist(0, maxResolvedIps);
      }
      return combined;
    }

    // 1. Check local OS hosts file first so `/etc/hosts` mappings resolve deterministically
    // even when FakeDNS or strict firewall DNS blocking is active.
    final hostsContent = await _readHostsFile();
    if (hostsContent != null && hostsContent.isNotEmpty) {
      final hostAddrs = parseHostsFileForHost(hostsContent, host);
      if (hostAddrs.isNotEmpty) {
        final filtered = filterAddresses(hostAddrs);
        return FirewallHostResolveResult(
          host: host,
          ips: filtered,
          fromHostsFile: true,
          loopbackOnly: filtered.isEmpty && sawLoopback,
        );
      }
    }

    // 2. Query OS resolver (`getaddrinfo`), which also handles mDNS / LAN DNS / hosts.
    try {
      final lookup = _systemLookup ?? _defaultSystemLookup;
      final sysAddrs = await lookup(host).timeout(timeout);
      final filtered = filterAddresses(sysAddrs);
      if (filtered.isNotEmpty) {
        return FirewallHostResolveResult(host: host, ips: filtered);
      }
    } catch (_) {
      // Fall through to DoH fallback for public FQDNs when local DNS fails or times out.
    }

    // 3. When system DNS returned FakeIP (FakeDNS active) or failed on a public FQDN,
    // query DoH JSON endpoints to obtain real public A/AAAA records.
    if (host.contains('.')) {
      try {
        final doh = _dohLookup ?? _defaultDohLookup;
        final dohAddrs = await doh(host).timeout(timeout);
        final filtered = filterAddresses(dohAddrs);
        if (filtered.isNotEmpty) {
          return FirewallHostResolveResult(
            host: host,
            ips: filtered,
            fromDohFallback: true,
          );
        }
      } catch (_) {
        // Leave empty and surface diagnostic flags below.
      }
    }

    return FirewallHostResolveResult(
      host: host,
      ips: const <String>[],
      loopbackOnly: sawLoopback && !sawFakeIp,
      fakeIpOnly: sawFakeIp,
    );
  }

  Future<String?> _readHostsFile() async {
    if (_hostsFileReader != null) {
      try {
        return await _hostsFileReader();
      } catch (_) {
        return null;
      }
    }
    final path = Platform.isWindows
        ? '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}\\System32\\drivers\\etc\\hosts'
        : '/etc/hosts';
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<List<InternetAddress>> _defaultSystemLookup(String host) => InternetAddress.lookup(host);

  Future<List<InternetAddress>> _defaultDohLookup(String host) async {
    const endpoints = <String>[
      'https://1.1.1.1/dns-query',
      'https://dns.google/resolve',
    ];
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      for (final base in endpoints) {
        final results = <InternetAddress>[];
        for (final recordType in const <String>['A', 'AAAA']) {
          try {
            final uri = Uri.parse(base).replace(
              queryParameters: <String, String>{'name': host, 'type': recordType},
            );
            final req = await client.getUrl(uri).timeout(const Duration(seconds: 3));
            req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
            final resp = await req.close().timeout(const Duration(seconds: 3));
            if (resp.statusCode != 200) {
              await resp.drain<void>();
              continue;
            }
            final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
            final decoded = jsonDecode(body);
            if (decoded is! Map<String, dynamic>) continue;
            final answers = decoded['Answer'];
            if (answers is! List) continue;
            for (final item in answers) {
              if (item is! Map) continue;
              final type = item['type'];
              final data = item['data'];
              if ((type == 1 || type == 28) && data is String) {
                final ip = InternetAddress.tryParse(data.trim());
                if (ip != null) results.add(ip);
              }
            }
          } catch (_) {
            // Try next record type / endpoint.
          }
        }
        if (results.isNotEmpty) return results;
      }
      return const <InternetAddress>[];
    } finally {
      client.close(force: true);
    }
  }
}
