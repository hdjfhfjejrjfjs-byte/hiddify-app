import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/blocklist/data/clash_blocklist_client.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/blocklist/notifier/quick_blocklist_controller.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/profile/data/profile_data_providers.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const String _kBlocklistMigratedKey = 'global_blocklist_migrated_v1';
const Duration _kPostStartCacheRefreshDelay = Duration(milliseconds: 2200);

/// Controls whether `BlocklistNotifier` automatically arms its delayed post-start background
/// cache refresh timer (`false` by default under `FLUTTER_TEST` so unrelated widget tests never
/// leave pending timers, while dedicated cache-lifecycle tests can override it to `true`).
final blocklistAutoPostStartRefreshProvider = Provider<bool>(
  (_) => !(!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')),
);

final blocklistNotifierProvider = NotifierProvider<BlocklistNotifier, GlobalBlocklistState>(
  BlocklistNotifier.new,
);

/// Single source of truth for the first-class Global Blocklist.
///
/// - Persisted independently in `${baseDir}/blocklist.json`, backed by warm `Domain <-> IP` and
///   `ASN / Company -> CIDR` caches in `${baseDir}/blocklist_cache.json`.
/// - Always enforced at highest priority in sing-box (`<0.05ms` zero-blocking cache-first hot path).
/// - Synchronized live to the running core via authenticated Clash API `PUT /blocklist` in `<2ms`
///   without triggering a full config rebuild or wiping unrelated DNS / GeoIP caches.
/// - Automatically refreshes domain IPs & ASN BGP prefixes asynchronously after connection starts.
/// - Exempts active proxy node & configured DNS server IPs at top priority to prevent self-lockout.
class BlocklistNotifier extends Notifier<GlobalBlocklistState> with AppLogger {
  File? _file;
  String? _lastLivePushedCoreJsonEncoded;
  Future<void>? _pendingLiveSync;

  /// Waits for any in-flight `_commit` disk persist + `PUT /blocklist` sync so
  /// `ConfigOptionNotifier` never mistakes an active live push for a stale reload.
  Future<void> waitForPendingLiveSync() async {
    final pending = _pendingLiveSync;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
  }
  bool _migrationAttempted = false;
  Future<void>? _activeRefreshFuture;
  Timer? _postStartRefreshTimer;
  Set<String> _extraProtectedEndpointIps = const <String>{};

  static bool _isServicesBindingReady() {
    try {
      ServicesBinding.instance;
      return true;
    } on Object {
      return false;
    }
  }

  @override
  GlobalBlocklistState build() {
    final dirs = _isServicesBindingReady() ? ref.watch(appDirectoriesProvider).value : null;
    _file = dirs == null ? null : File('${dirs.baseDir.path}/blocklist.json');
    final cache = ref.watch(blocklistCacheServiceProvider);

    ref.onDispose(() {
      _postStartRefreshTimer?.cancel();
      _postStartRefreshTimer = null;
    });

    if (dirs == null) {
      return GlobalBlocklistState.empty;
    }

    var initial = GlobalBlocklistState.empty;
    final f = _file;
    if (f != null && f.existsSync()) {
      try {
        final raw = jsonDecode(f.readAsStringSync());
        if (raw is Map) {
          final map = raw is Map<String, dynamic> ? raw : Map<String, dynamic>.from(raw);
          initial = GlobalBlocklistState.fromStorageJson(map);
        }
      } catch (e, st) {
        loggy.warning('failed to read blocklist.json; starting with empty blocklist', e, st);
      }
    }

    initial = _hydrateWithCache(initial, cache);

    // Automatically refresh `exemptIps` whenever the active proxy node or DNS server changes
    // so broad ASN / Company / subnet blocks never cut off a newly selected proxy server.
    void onProtectedEndpointsMightChange() {
      if (!ref.mounted) return;
      final nextExempt = _collectSyncProtectedIps();
      if (!listEquals(nextExempt, state.exemptIps)) {
        final next = state.copyWith(exemptIps: nextExempt);
        state = next;
        unawaited(_syncToRunningCore(next));
      }
    }

    ref.listen(activeProxyNotifierProvider.select((s) => s.asData?.value.ipinfo.ip), (_, _) {
      onProtectedEndpointsMightChange();
    });
    ref.listen(activeProxyCardProvider.select((c) => (c?.server.ipinfo.ip, c?.hop?.ipinfo.ip)), (_, _) {
      onProtectedEndpointsMightChange();
    });
    ref.listen(ConfigOptions.remoteDnsAddress, (_, _) => onProtectedEndpointsMightChange());
    ref.listen(ConfigOptions.directDnsAddress, (_, _) => onProtectedEndpointsMightChange());

    // Lifecycle hook: "启动限制后，后台更新缓存"
    ref.listen<bool>(serviceRunningProvider, (prev, running) {
      _postStartRefreshTimer?.cancel();
      _postStartRefreshTimer = null;
      if (!running) {
        clearLivePushWatermark();
        return;
      }
      if (prev != true && running) {
        _schedulePostStartCacheRefresh();
      }
    });

    if (ref.read(serviceRunningProvider)) {
      _schedulePostStartCacheRefresh();
    }

    if (!_migrationAttempted) {
      _migrationAttempted = true;
      Future<void>.microtask(_migrateLegacyBlocklistsIfNeeded);
    }

    return initial;
  }

  void _schedulePostStartCacheRefresh() {
    if (!ref.read(blocklistAutoPostStartRefreshProvider)) return;
    _postStartRefreshTimer?.cancel();
    _postStartRefreshTimer = Timer(_kPostStartCacheRefreshDelay, () {
      _postStartRefreshTimer = null;
      if (!ref.mounted || !ref.read(serviceRunningProvider)) return;
      unawaited(refreshCachesInBackground());
    });
  }

  List<String> _collectSyncProtectedIps() {
    final ips = <String>{..._extraProtectedEndpointIps};
    try {
      for (final rawDns in [
        ref.read(ConfigOptions.remoteDnsAddress),
        ref.read(ConfigOptions.directDnsAddress),
      ]) {
        final trimmed = rawDns.trim();
        if (trimmed.isEmpty || trimmed == 'local') continue;
        final uri = Uri.tryParse(trimmed.contains('://') ? trimmed : 'udp://$trimmed');
        final host = uri?.host.trim() ?? '';
        if (host.isNotEmpty && InternetAddress.tryParse(host) != null) {
          ips.add(host);
        }
      }
    } catch (_) {}

    try {
      final card = ref.read(activeProxyCardProvider);
      final active = ref.read(activeProxyNotifierProvider).value;
      for (final ob in [card?.server, card?.hop, active]) {
        final ip = ob?.ipinfo.ip.trim();
        if (ip != null && ip.isNotEmpty && InternetAddress.tryParse(ip) != null) {
          ips.add(ip);
        }
      }
    } catch (_) {}

    return (ips.toList()..sort());
  }

  GlobalBlocklistState _hydrateWithCache(GlobalBlocklistState base, [BlocklistCacheService? cacheOverride]) {
    final BlocklistCacheService cache = cacheOverride ?? ref.read(blocklistCacheServiceProvider);
    final hydratedEntries = <BlocklistEntry>[];
    final priorityDomains = <String>[];

    for (final entry in base.entries) {
      if (entry.kind == BlocklistEntryKind.domain) {
        if (entry.enabled) priorityDomains.add(entry.value);
        final ips = cache.lookupIpsForDomain(entry.value);
        final cidrs = <String>[
          for (final ip in ips)
            if (validateBlockableIp(ip).cidr case final c?) c,
        ];
        hydratedEntries.add(entry.copyWith(cachedPrefixes: List.unmodifiable(cidrs)));
      } else if (entry.kind == BlocklistEntryKind.asn) {
        final resolved = cache.resolveCompiledCompanyTargets(
          asn: entry.value,
          org: entry.note,
        );
        hydratedEntries.add(entry.copyWith(cachedPrefixes: List.unmodifiable(resolved.cidrs)));
      } else if (entry.kind == BlocklistEntryKind.org) {
        final resolved = cache.resolveCompiledCompanyTargets(
          org: entry.value,
          asn: normalizeAsnTag(entry.note),
        );
        hydratedEntries.add(entry.copyWith(cachedPrefixes: List.unmodifiable(resolved.cidrs)));
      } else {
        hydratedEntries.add(
          entry.cachedPrefixes.isEmpty ? entry : entry.copyWith(cachedPrefixes: const <String>[]),
        );
      }
    }

    final seedMap = cache.exportSeedDomainIps(priorityDomains: priorityDomains);
    final exemptIps = _collectSyncProtectedIps();

    return base.copyWith(
      entries: List.unmodifiable(hydratedEntries),
      exemptIps: List.unmodifiable(exemptIps),
      seedDomainIps: Map.unmodifiable(seedMap),
      lastCacheRefreshMs: cache.lastRefreshCompletedMs,
    );
  }

  /// Returns `true` if [coreJson] was already pushed live to the running core via `PUT /blocklist`,
  /// allowing `ConfigOptionNotifier` to skip a redundant full config reload.
  bool wasLivePushed(Map<String, dynamic> coreJson) {
    final pushed = _lastLivePushedCoreJsonEncoded;
    if (pushed == null) return false;
    return pushed == jsonEncode(coreJson);
  }

  /// Resets the live-push watermark when the core disconnects/restarts.
  void clearLivePushWatermark() {
    _lastLivePushedCoreJsonEncoded = null;
  }

  /// Collects currently protected proxy server IPs/domains and configured direct/remote DNS IPs
  /// so users cannot accidentally lock themselves out of their own VPN tunnel or DNS resolver.
  Future<({Set<String> proxyIps, Set<String> dnsIps, Set<String> proxyDomains})>
      collectProtectedTargets() async {
    final proxyIps = <String>{};
    final dnsIps = <String>{};
    final proxyDomains = <String>{};

    // 1. Configured direct & remote DNS server IPs & DoH/DoT domains
    try {
      for (final rawDns in [
        ref.read(ConfigOptions.remoteDnsAddress),
        ref.read(ConfigOptions.directDnsAddress),
      ]) {
        final trimmed = rawDns.trim();
        if (trimmed.isEmpty || trimmed == 'local') continue;
        final uri = Uri.tryParse(trimmed.contains('://') ? trimmed : 'udp://$trimmed');
        final host = uri?.host.trim() ?? '';
        if (host.isEmpty) continue;
        if (InternetAddress.tryParse(host) != null) {
          dnsIps.add(host);
        } else {
          final normDom = normalizeBlocklistDomain(host);
          if (normDom != null) {
            proxyDomains.add(normDom);
          }
        }
      }
    } catch (_) {}

    // 2. Currently active proxy server & chain hop IPs
    try {
      final card = ref.read(activeProxyCardProvider);
      final active = ref.read(activeProxyNotifierProvider).value;
      for (final ob in [card?.server, card?.hop, active]) {
        final ip = ob?.ipinfo.ip.trim();
        if (ip != null && ip.isNotEmpty && InternetAddress.tryParse(ip) != null) {
          proxyIps.add(ip);
        }
      }
    } catch (_) {}

    // 3. Static endpoints from active profile config file (best-effort)
    try {
      final profile = ref.read(activeProfileProvider).value;
      if (profile != null) {
        final cfgFile = ref.read(profilePathResolverProvider).file(profile.id);
        final endpoints =
            await ref.read(firewallRepositoryProvider).extractEndpointsFromConfigFile(cfgFile.path);
        for (final ep in endpoints) {
          final cleaned = ep.trim();
          if (cleaned.isEmpty) continue;
          if (InternetAddress.tryParse(cleaned) != null) {
            proxyIps.add(cleaned);
          } else {
            final dom = normalizeBlocklistDomain(cleaned);
            if (dom != null) proxyDomains.add(dom);
          }
        }
      }
    } catch (_) {}

    _extraProtectedEndpointIps = Set.unmodifiable(proxyIps);
    return (proxyIps: proxyIps, dnsIps: dnsIps, proxyDomains: proxyDomains);
  }

  List<String> _findCoveredProtectedIps(
    Iterable<String> cidrs,
    Set<String> protectedProxyIps,
    Set<String> protectedDnsIps,
  ) {
    final allProtected = <String>{...protectedProxyIps, ...protectedDnsIps};
    if (allProtected.isEmpty || cidrs.isEmpty) return const [];
    final exempted = <String>{};
    for (final rawIp in allProtected) {
      final addr = InternetAddress.tryParse(rawIp.trim());
      if (addr == null) continue;
      for (final cidr in cidrs) {
        if (cidrContainsIp(cidr, addr)) {
          exempted.add(addr.address);
          break;
        }
      }
    }
    return exempted.toList()..sort();
  }

  /// Validates and adds an entry to the Global Blocklist, persists it, and pushes live to the core.
  ///
  /// - Exact single-host IP or exact domain conflicts against active proxy/DNS endpoints are
  ///   blocked (since exempting an exact `/32` rule would leave a dead no-op rule).
  /// - Broad `asn`, `org`, and `cidr` subnet rules **auto-exempt** active proxy & DNS server IPs
  ///   at highest priority and report them in [BlocklistAddResult.exemptedProtectedTargets].
  Future<BlocklistAddResult> addEntry({
    required String rawInput,
    BlocklistEntryKind? forcedKind,
    String note = '',
    bool allowProtectedOverride = false,
  }) async {
    final parsedResult = parseBlocklistInput(rawInput, forcedKind: forcedKind);
    if (!parsedResult.isValid || parsedResult.parsed == null) {
      return BlocklistAddResult(added: false, issue: parsedResult.issue);
    }
    final parsed = parsedResult.parsed!;
    final protected = await collectProtectedTargets();

    // Exact host IP or domain self-lockout guardrail; broad CIDR / ASN / Org use top-priority auto-exemption.
    if (!allowProtectedOverride &&
        parsed.kind != BlocklistEntryKind.cidr &&
        !parsed.kind.isCompanyLike) {
      final lockout = checkSelfLockout(
        parsed: parsed,
        protectedProxyIps: protected.proxyIps,
        protectedDnsIps: protected.dnsIps,
        protectedProxyDomains: protected.proxyDomains,
      );
      if (lockout.issue != null) {
        return BlocklistAddResult(
          added: false,
          issue: lockout.issue,
          conflictDetail: lockout.conflictTarget,
        );
      }
    }

    final cache = ref.read(blocklistCacheServiceProvider);
    if (parsed.kind == BlocklistEntryKind.org && note.trim().isNotEmpty) {
      final hintAsn = normalizeAsnTag(note);
      if (hintAsn.isNotEmpty) {
        cache.recordCompanyObservation(org: parsed.value, asn: hintAsn);
      }
    }

    final existing = state.findByNormalized(parsed.kind, parsed.value);
    if (existing != null) {
      if (!existing.enabled) {
        final updated = existing.copyWith(
          enabled: true,
          note: note.trim().isNotEmpty ? note.trim() : existing.note,
        );
        final nextEntries = [
          for (final e in state.entries)
            if (e.id == existing.id) updated else e,
        ];
        final hydrated = _hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries)), cache);
        await _commit(hydrated);
        final hydratedEntry = hydrated.findByNormalized(parsed.kind, parsed.value) ?? updated;
        final exempted = _findCoveredProtectedIps(
          [if (parsed.kind == BlocklistEntryKind.cidr) parsed.value, ...hydratedEntry.cachedPrefixes],
          protected.proxyIps,
          protected.dnsIps,
        );
        if (parsed.kind.isCompanyLike || parsed.kind == BlocklistEntryKind.domain) {
          unawaited(refreshCachesInBackground());
        }
        return BlocklistAddResult(
          added: true,
          entry: hydratedEntry,
          exemptedProtectedTargets: exempted,
        );
      }
      final exempted = _findCoveredProtectedIps(
        [if (parsed.kind == BlocklistEntryKind.cidr) parsed.value, ...existing.cachedPrefixes],
        protected.proxyIps,
        protected.dnsIps,
      );
      return BlocklistAddResult(
        added: false,
        alreadyExists: true,
        entry: existing,
        exemptedProtectedTargets: exempted,
      );
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final entry = BlocklistEntry(
      id: '${parsed.normalizedKey}#$nowMs',
      kind: parsed.kind,
      value: parsed.value,
      note: note.trim(),
      createdAtMs: nowMs,
    );
    final nextEntries = <BlocklistEntry>[entry, ...state.entries];
    final hydrated = _hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries)), cache);
    await _commit(hydrated);

    final hydratedEntry = hydrated.findByNormalized(parsed.kind, parsed.value) ?? entry;
    final exempted = _findCoveredProtectedIps(
      [if (parsed.kind == BlocklistEntryKind.cidr) parsed.value, ...hydratedEntry.cachedPrefixes],
      protected.proxyIps,
      protected.dnsIps,
    );

    if (parsed.kind.isCompanyLike || parsed.kind == BlocklistEntryKind.domain) {
      unawaited(refreshCachesInBackground());
    }

    return BlocklistAddResult(
      added: true,
      entry: hydratedEntry,
      exemptedProtectedTargets: exempted,
    );
  }

  /// One-click Company / ASN blocking from Live Connections Inspector:
  /// 1. Immediately seeds `sampleIp`'s `/24` or `/48` subnet into the company cache (`<1ms` block);
  /// 2. Adds an `org` rule (with `asn` associated) when `org` is available, or an `asn` rule otherwise;
  /// 3. Asynchronously expands full BGP prefixes for the ASN in the background and live-pushes them.
  Future<BlocklistAddResult> addCompanyEntry({
    String asn = '',
    String org = '',
    String sampleIp = '',
  }) async {
    final normAsn = normalizeAsnTag(asn);
    final cleanOrg = org.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    if (normAsn.isEmpty && cleanOrg.isEmpty) {
      return const BlocklistAddResult(added: false, issue: BlocklistValidationIssue.invalidFormat);
    }

    final cache = ref.read(blocklistCacheServiceProvider);
    final sampleSubnet = sampleIp.trim().isNotEmpty ? toSubnetCidr(sampleIp) : null;
    if (cleanOrg.isNotEmpty) {
      cache.recordCompanyObservation(
        org: cleanOrg,
        asn: normAsn,
        cidrs: [if (sampleSubnet != null) sampleSubnet],
      );
      return addEntry(
        rawInput: cleanOrg,
        forcedKind: BlocklistEntryKind.org,
        note: normAsn,
      );
    }

    if (sampleSubnet != null) {
      cache.recordCompanyObservation(
        org: normAsn,
        asn: normAsn,
        cidrs: [sampleSubnet],
      );
    }
    return addEntry(
      rawInput: normAsn,
      forcedKind: BlocklistEntryKind.asn,
    );
  }

  /// Runtime multi-ASN catch-all: when Live Map resolves a public IP whose `(asn, org)` belongs to
  /// an enabled blocked company/ASN but whose subnet was not yet in `cachedPrefixes`, learns the
  /// subnet (and secondary ASN), pushes live in `<2ms` (which also closes the active connection),
  /// and triggers background BGP prefix expansion if a new ASN was discovered.
  Future<bool> learnLiveConnectionCompanyMatch({
    required String ip,
    required String asn,
    required String org,
  }) async {
    if (state.enabledCompanyCount == 0) return false;
    final matched = state.matchEnabledCompany(asn: asn, org: org);
    if (matched == null) return false;

    final check = validateBlockableIp(ip);
    if (check.cidr == null) return false;
    final rawAddr = InternetAddress.tryParse(ip.trim());
    if (rawAddr != null && state.exemptIps.contains(rawAddr.address)) {
      return false;
    }
    if (state.matchEnabledIp(ip) != null) {
      return false;
    }

    final cache = ref.read(blocklistCacheServiceProvider);
    final subnet = toSubnetCidr(ip) ?? check.cidr!;
    final normAsn = normalizeAsnTag(asn);
    final targetOrg = matched.kind == BlocklistEntryKind.org
        ? matched.value
        : (org.trim().isNotEmpty ? org.trim() : matched.value);

    final learned = cache.recordCompanyObservation(
      org: targetOrg,
      asn: normAsn,
      cidrs: [subnet],
    );
    if (!learned) return false;

    final hydrated = _hydrateWithCache(state, cache);
    state = hydrated;
    await _syncToRunningCore(hydrated);

    if (normAsn.isNotEmpty && !cache.isAsnCacheFresh(normAsn)) {
      unawaited(refreshCachesInBackground());
    }
    return true;
  }

  /// Asynchronously refreshes `Domain <-> IP` mappings and `ASN -> BGP Announced Prefixes` in the
  /// background after restriction/connection starts (or when triggered manually on `BlocklistPage`).
  Future<void> refreshCachesInBackground({bool force = false}) async {
    if (!ref.mounted) return;
    if (_activeRefreshFuture != null) {
      if (!force) return _activeRefreshFuture!;
      await _activeRefreshFuture;
      if (!ref.mounted) return;
    }
    final fut = _performBackgroundCacheRefresh(force: force);
    _activeRefreshFuture = fut;
    try {
      await fut;
    } finally {
      if (identical(_activeRefreshFuture, fut)) {
        _activeRefreshFuture = null;
      }
    }
  }

  Future<void> _performBackgroundCacheRefresh({required bool force}) async {
    if (!ref.mounted) return;
    state = state.copyWith(isRefreshingCache: true);

    try {
      final cache = ref.read(blocklistCacheServiceProvider);

      // 1. Harvest tunnel-resolved `domainIpCache` & live hit counters from running core (`GET /blocklist`)
      if (ref.read(serviceRunningProvider) && ref.read(ConfigOptions.enableClashApi)) {
        await refreshLiveStats();
        if (!ref.mounted) return;
      }

      // Refresh protected targets (active proxy node, profile endpoints, DNS servers)
      final protected = await collectProtectedTargets();
      if (!ref.mounted) return;

      final running = ref.read(serviceRunningProvider);
      final mode = ref.read(ConfigOptions.serviceMode);
      final isTun = mode == ServiceMode.tun || mode == ServiceMode.router;
      final enableMixed = ref.read(ConfigOptions.enableMixedPort);
      final mixedPort = ref.read(ConfigOptions.mixedPort);
      final localProxyOpen = isTun
          ? (enableMixed && ref.read(ConfigOptions.localProxyInVpn) && mixedPort > 0)
          : (enableMixed && mixedPort > 0);
      final canRouteThroughTunnel = running && (isTun || localProxyOpen);
      final useSystemProxy = Platform.isAndroid ? localProxyOpen : (!isTun && localProxyOpen);
      final localProxyAuth = ref.read(ConfigOptions.localProxyAuth);
      final proxyPassword = ref.read(ConfigOptions.lanSharingPassword);

      // 2. Refresh enabled `domain` entries -> latest resolved IPs strictly over the active tunnel
      if (canRouteThroughTunnel) {
        final domFetcher = ref.read(blockedDomainIpsFetcherProvider);
        final domainsToRefresh = <String>[
          for (final e in state.entries)
            if (e.enabled &&
                e.kind == BlocklistEntryKind.domain &&
                (force || !cache.isDomainCacheFresh(e.value)))
              e.value,
        ];
        for (final dom in domainsToRefresh) {
          if (!ref.mounted) return;
          final ips = await domFetcher(
            dom,
            useSystemProxy: useSystemProxy,
            mixedPort: mixedPort,
            localProxyAuth: localProxyAuth,
            proxyPassword: proxyPassword,
          );
          if (ips != null && ips.isNotEmpty) {
            cache.recordDomainIps(dom, ips);
          }
        }

        // 3. Refresh enabled `asn` & `org` entries -> BGP announced CIDR prefixes over the active tunnel
        final asnsToRefresh = <String>{};
        for (final e in state.entries) {
          if (!e.enabled || !e.kind.isCompanyLike) continue;
          if (e.kind == BlocklistEntryKind.asn) {
            asnsToRefresh.add(e.value);
          } else {
            final hintAsn = normalizeAsnTag(e.note);
            if (hintAsn.isNotEmpty) asnsToRefresh.add(hintAsn);
            final resolved = cache.resolveCompiledCompanyTargets(org: e.value, asn: hintAsn);
            asnsToRefresh.addAll(resolved.asns);
          }
        }

        final asnFetcher = ref.read(asnPrefixesFetcherProvider);
        for (final asn in asnsToRefresh) {
          if (!ref.mounted) return;
          if (!force && cache.isAsnCacheFresh(asn)) continue;
          final cidrs = await asnFetcher(
            asn,
            useSystemProxy: useSystemProxy,
            mixedPort: mixedPort,
            localProxyAuth: localProxyAuth,
            proxyPassword: proxyPassword,
          );
          if (cidrs != null && cidrs.isNotEmpty) {
            cache.recordAsnPrefixes(rawAsn: asn, rawCidrs: cidrs);
          }
        }
      }

      cache.markRefreshCompleted();
      await cache.flushToDisk();
      if (!ref.mounted) return;

      final prevCoreJson = jsonEncode(state.toCoreJson());
      final hydrated = _hydrateWithCache(
        state.copyWith(
          isRefreshingCache: false,
          exemptIps: List.unmodifiable(
            <String>{...protected.proxyIps, ...protected.dnsIps}.toList()..sort(),
          ),
        ),
        cache,
      );
      state = hydrated;
      if (jsonEncode(hydrated.toCoreJson()) != prevCoreJson) {
        await _syncToRunningCore(hydrated);
      }
    } catch (e, st) {
      loggy.debug('background blocklist cache refresh skipped: $e', e, st);
      if (ref.mounted) {
        state = state.copyWith(isRefreshingCache: false);
      }
    } finally {
      if (ref.mounted && state.isRefreshingCache) {
        state = state.copyWith(isRefreshingCache: false);
      }
    }
  }

  /// Toggles an existing entry on/off and pushes live to the core.
  Future<void> toggleEntry(String id, bool enabled) async {
    var changed = false;
    BlocklistEntry? toggledEntry;
    final nextEntries = <BlocklistEntry>[
      for (final e in state.entries)
        if (e.id == id && e.enabled != enabled)
          (() {
            changed = true;
            toggledEntry = e.copyWith(enabled: enabled);
            return toggledEntry!;
          })()
        else
          e,
    ];
    if (!changed) return;
    final hydrated = _hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries)));
    await _commit(hydrated);
    if (enabled &&
        toggledEntry != null &&
        (toggledEntry!.kind.isCompanyLike || toggledEntry!.kind == BlocklistEntryKind.domain)) {
      unawaited(refreshCachesInBackground());
    }
  }

  /// Updates the note of an entry.
  Future<void> updateNote(String id, String note) async {
    var changed = false;
    final trimmed = note.trim();
    final nextEntries = <BlocklistEntry>[
      for (final e in state.entries)
        if (e.id == id && e.note != trimmed)
          (() {
            changed = true;
            return e.copyWith(note: trimmed);
          })()
        else
          e,
    ];
    if (!changed) return;
    await _commit(_hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries))));
  }

  /// Removes an entry by [id] and pushes live to the core.
  Future<bool> removeEntry(String id) async {
    final nextEntries = state.entries.where((e) => e.id != id).toList(growable: false);
    if (nextEntries.length == state.entries.length) return false;
    await _commit(_hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries))));
    return true;
  }

  /// Atomically removes multiple entries by [ids] in a single disk write and live core push.
  Future<int> removeEntriesByIds(Set<String> ids) async {
    if (ids.isEmpty) return 0;
    final before = state.entries.length;
    final nextEntries = state.entries.where((e) => !ids.contains(e.id)).toList(growable: false);
    final removedCount = before - nextEntries.length;
    if (removedCount <= 0) return 0;
    await _commit(_hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries))));
    return removedCount;
  }

  /// Removes an entry by normalized `(kind, value)`.
  Future<bool> removeByNormalized(BlocklistEntryKind kind, String normalizedValue) async {
    final targetKey = kind == BlocklistEntryKind.org
        ? 'org:${normalizeCompanyKey(normalizedValue)}'
        : '${kind.wireValue}:$normalizedValue';
    final nextEntries = state.entries.where((e) => e.normalizedKey != targetKey).toList(growable: false);
    if (nextEntries.length == state.entries.length) return false;
    await _commit(_hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries))));
    return true;
  }

  /// Removes all enabled company/ASN rules matching `(asn, org)` (or covering [ip] via cached company prefixes).
  Future<bool> removeMatchingCompany({String asn = '', String org = '', String ip = ''}) async {
    final normAsn = normalizeAsnTag(asn);
    final hasOrg = org.trim().isNotEmpty;
    final parsedIp = ip.trim().isEmpty ? null : InternetAddress.tryParse(ip.trim());
    final isExempt = parsedIp != null && state.exemptIps.contains(parsedIp.address);

    final idsToRemove = <String>{};
    for (final entry in state.entries) {
      if (!entry.enabled || !entry.kind.isCompanyLike) continue;
      if (entry.kind == BlocklistEntryKind.asn) {
        if (normAsn.isNotEmpty && entry.value == normAsn) {
          idsToRemove.add(entry.id);
          continue;
        }
      } else if (entry.kind == BlocklistEntryKind.org) {
        if (hasOrg && companyNameMatches(ruleOrg: entry.value, candidateOrg: org)) {
          idsToRemove.add(entry.id);
          continue;
        }
        if (normAsn.isNotEmpty && normalizeAsnTag(entry.note) == normAsn) {
          idsToRemove.add(entry.id);
          continue;
        }
      }
      if (!isExempt && parsedIp != null && entry.cachedPrefixes.any((p) => cidrContainsIp(p, parsedIp))) {
        idsToRemove.add(entry.id);
      }
    }
    if (idsToRemove.isEmpty) return false;
    return (await removeEntriesByIds(idsToRemove)) > 0;
  }

  /// Switches the rejection mode (`default` fast reject vs `drop` silent blackhole).
  Future<void> setRejectMode(BlocklistRejectMode mode) async {
    if (state.rejectMode == mode) return;
    await _commit(state.copyWith(rejectMode: mode));
  }

  /// Batch-imports plain-text lines (IP, CIDR, domain, suffix, ASxxxx, org:Company) with deduplication & guardrails.
  Future<BlocklistBatchImportResult> importBatchText(String text) async {
    final lines = parseBatchBlocklistLines(text);
    if (lines.isEmpty) {
      return const BlocklistBatchImportResult(
        addedCount: 0,
        duplicateCount: 0,
        invalidCount: 0,
        guardrailBlockedCount: 0,
      );
    }

    final protected = await collectProtectedTargets();
    final existingKeys = {for (final e in state.entries) e.normalizedKey};
    final toAdd = <BlocklistEntry>[];
    var duplicateCount = 0;
    var invalidCount = 0;
    var guardrailBlockedCount = 0;
    var needsBgExpand = false;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    for (var i = 0; i < lines.length; i++) {
      final item = lines[i];
      final parsedRes = parseBlocklistInput(item.raw);
      if (!parsedRes.isValid || parsedRes.parsed == null) {
        if (parsedRes.issue == BlocklistValidationIssue.fakeIp ||
            parsedRes.issue == BlocklistValidationIssue.loopbackOrUnspecified) {
          guardrailBlockedCount++;
        } else {
          invalidCount++;
        }
        continue;
      }
      final parsed = parsedRes.parsed!;
      if (parsed.kind != BlocklistEntryKind.cidr && !parsed.kind.isCompanyLike) {
        final lockout = checkSelfLockout(
          parsed: parsed,
          protectedProxyIps: protected.proxyIps,
          protectedDnsIps: protected.dnsIps,
          protectedProxyDomains: protected.proxyDomains,
        );
        if (lockout.issue != null) {
          guardrailBlockedCount++;
          continue;
        }
      }
      if (!existingKeys.add(parsed.normalizedKey)) {
        duplicateCount++;
        continue;
      }
      if (parsed.kind.isCompanyLike || parsed.kind == BlocklistEntryKind.domain) {
        needsBgExpand = true;
      }
      toAdd.add(
        BlocklistEntry(
          id: '${parsed.normalizedKey}#${nowMs + i}',
          kind: parsed.kind,
          value: parsed.value,
          note: item.note,
          createdAtMs: nowMs + i,
        ),
      );
    }

    if (toAdd.isNotEmpty) {
      final nextEntries = <BlocklistEntry>[...toAdd, ...state.entries];
      final hydrated = _hydrateWithCache(state.copyWith(entries: List.unmodifiable(nextEntries)));
      await _commit(hydrated);
      if (needsBgExpand) {
        unawaited(refreshCachesInBackground());
      }
    }

    return BlocklistBatchImportResult(
      addedCount: toAdd.length,
      duplicateCount: duplicateCount,
      invalidCount: invalidCount,
      guardrailBlockedCount: guardrailBlockedCount,
    );
  }

  /// Exports all current entries as plain text for clipboard/file sharing.
  String exportBatchText() => exportBatchBlocklistLines(state.entries);

  /// Pulls live per-entry hit counts, blocked-event total, and `domainIpCache` from Clash API `GET /blocklist`.
  Future<void> refreshLiveStats() async {
    if (!ref.read(serviceRunningProvider) || !ref.read(ConfigOptions.enableClashApi)) {
      return;
    }
    final port = ref.read(ConfigOptions.clashApiPort);
    final secret = ref.read(ConfigOptions.clashApiSecret);
    final fetcher = ref.read(clashBlocklistFetcherProvider);
    final payload = await fetcher(port: port, secret: secret);
    if (payload == null || !ref.mounted) return;
    _mergeLiveStatsPayload(payload);
  }

  /// Clears recent blocked events ring buffer in the running core (`DELETE /blocklist/events`).
  Future<bool> clearBlockedEvents() async {
    if (!ref.read(serviceRunningProvider) || !ref.read(ConfigOptions.enableClashApi)) {
      return false;
    }
    final port = ref.read(ConfigOptions.clashApiPort);
    final secret = ref.read(ConfigOptions.clashApiSecret);
    final ok = await ref.read(clashBlockedEventsClearerProvider)(port: port, secret: secret);
    if (ok && ref.mounted) {
      state = state.copyWith(
        blockedEventsTotal: 0,
        recentBlockedEvents: const <BlockedEventRecord>[],
      );
    }
    return ok;
  }

  void _mergeLiveStatsPayload(Map<String, dynamic> payload) {
    // Harvest tunnel-resolved `Domain <-> IP` mappings from `sing-box` into persistent cache!
    if (payload['domainIpCache'] != null) {
      ref.read(blocklistCacheServiceProvider).mergeCoreDomainIpCache(payload['domainIpCache']);
    }

    final totalHits = payload['totalHits'] is int
        ? payload['totalHits'] as int
        : int.tryParse('${payload['totalHits'] ?? ''}') ?? state.totalHits;
    final blockedTotal = payload['blockedTotal'] is int
        ? payload['blockedTotal'] as int
        : int.tryParse('${payload['blockedTotal'] ?? ''}') ?? state.blockedEventsTotal;

    final parsedRecent = <BlockedEventRecord>[];
    final rawRecent = payload['recentBlocked'];
    if (rawRecent is List) {
      for (final item in rawRecent) {
        if (item is! Map) continue;
        final map = item is Map<String, dynamic> ? item : Map<String, dynamic>.from(item);
        final rec = BlockedEventRecord.fromJson(map);
        if (rec != null) parsedRecent.add(rec);
      }
    }

    final hitsByKey = <String, ({int hits, int lastHitMs})>{};
    final rawEntries = payload['entries'];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is! Map) continue;
        final kind = BlocklistEntryKind.fromWire('${item['kind'] ?? ''}');
        final val = '${item['value'] ?? ''}'.trim();
        if (val.isEmpty) continue;
        final hits = item['hits'] is int ? item['hits'] as int : int.tryParse('${item['hits'] ?? ''}') ?? 0;
        final lastHitMs = item['lastHitMs'] is int
            ? item['lastHitMs'] as int
            : int.tryParse('${item['lastHitMs'] ?? ''}') ?? 0;
        final key = kind == BlocklistEntryKind.org
            ? 'org:${normalizeCompanyKey(val)}'
            : '${kind.wireValue}:$val';
        hitsByKey[key] = (hits: hits, lastHitMs: lastHitMs);
      }
    }

    final updatedEntries = <BlocklistEntry>[
      for (final e in state.entries)
        if (hitsByKey[e.normalizedKey] case final stat?)
          e.copyWith(hits: stat.hits, lastHitMs: stat.lastHitMs)
        else
          e,
    ];
    state = state.copyWith(
      entries: List.unmodifiable(updatedEntries),
      totalHits: totalHits,
      blockedEventsTotal: blockedTotal,
      recentBlockedEvents: rawRecent is List ? List.unmodifiable(parsedRecent) : state.recentBlockedEvents,
    );
  }

  Future<void> _commit(GlobalBlocklistState nextState) async {
    state = nextState;
    final syncFuture = () async {
      await _persist(nextState);
      await _syncToRunningCore(nextState);
    }();
    _pendingLiveSync = syncFuture;
    try {
      await syncFuture;
    } finally {
      if (identical(_pendingLiveSync, syncFuture)) {
        _pendingLiveSync = null;
      }
    }
  }

  Future<void> _persist(GlobalBlocklistState target) async {
    final f = _file;
    if (f == null) return;
    try {
      final tmp = File('${f.path}.tmp');
      final encoded = const JsonEncoder.withIndent('  ').convert(target.toStorageJson());
      if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
        if (!f.parent.existsSync()) {
          f.parent.createSync(recursive: true);
        }
        tmp.writeAsStringSync(encoded);
        tmp.renameSync(f.path);
      } else {
        if (!f.parent.existsSync()) {
          await f.parent.create(recursive: true);
        }
        await tmp.writeAsString(encoded);
        await tmp.rename(f.path);
      }
    } catch (e, st) {
      loggy.warning('failed to persist blocklist.json', e, st);
    }
  }

  Future<void> _syncToRunningCore(GlobalBlocklistState target) async {
    final isRunning = ref.read(serviceRunningProvider);
    if (!isRunning) {
      _lastLivePushedCoreJsonEncoded = null;
      return;
    }

    final coreJson = target.toCoreJson();
    if (ref.read(ConfigOptions.enableClashApi)) {
      final port = ref.read(ConfigOptions.clashApiPort);
      final secret = ref.read(ConfigOptions.clashApiSecret);
      final resp = await ref.read(clashBlocklistPusherProvider)(
        port: port,
        secret: secret,
        payload: coreJson,
      );
      if (resp != null && ref.mounted) {
        _lastLivePushedCoreJsonEncoded = jsonEncode(coreJson);
        _mergeLiveStatsPayload(resp);
        return;
      }
    }

    // Fallback when Clash API is disabled or unreachable: flush standard core config reload.
    _lastLivePushedCoreJsonEncoded = null;
    try {
      await ref.read(configOptionNotifierProvider.notifier).flushPendingApply();
    } catch (e, st) {
      loggy.debug('fallback config flush for blocklist skipped: $e', e, st);
    }
  }

  /// One-time automatic migration from legacy magic-named `'IP Blocklist'` / `'Domain Blocklist'`
  /// route rules and legacy `FirewallPreferences.blockedCidrs` into the unified Global Blocklist.
  Future<void> _migrateLegacyBlocklistsIfNeeded() async {
    if (!ref.mounted) return;
    final prefs = ref.read(sharedPreferencesProvider).value;
    if (prefs == null) return;
    if (prefs.getBool(_kBlocklistMigratedKey) == true) return;

    final existingKeys = {for (final e in state.entries) e.normalizedKey};
    final migrated = <BlocklistEntry>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var counter = 0;

    void tryAdd(String raw, {BlocklistEntryKind? kind, required bool enabled, String note = ''}) {
      final parsedRes = parseBlocklistInput(raw, forcedKind: kind);
      if (!parsedRes.isValid || parsedRes.parsed == null) return;
      final parsed = parsedRes.parsed!;
      if (!existingKeys.add(parsed.normalizedKey)) return;
      migrated.add(
        BlocklistEntry(
          id: '${parsed.normalizedKey}#mig${nowMs + counter++}',
          kind: parsed.kind,
          value: parsed.value,
          enabled: enabled,
          note: note,
          createdAtMs: nowMs,
        ),
      );
    }

    final legacyListOrdersToRemove = <int>[];
    try {
      final rules = ref.read(rulesNotifierProvider);
      for (final rule in rules) {
        if (rule.outbound != Outbound.block) continue;
        final isLegacyQuickRule = rule.name == kQuickIpBlocklistRuleName ||
            rule.name == kQuickDomainBlocklistRuleName;
        if (!isLegacyQuickRule) continue;

        final enabled = rule.enabled;
        for (final rawCidr in rule.ipCidrs) {
          tryAdd(rawCidr, enabled: enabled, note: 'Migrated from ${rule.name}');
        }
        for (final rawDom in rule.domains) {
          tryAdd(rawDom, kind: BlocklistEntryKind.domain, enabled: enabled, note: 'Migrated from ${rule.name}');
        }
        for (final rawSuf in rule.domainSuffixes) {
          tryAdd(rawSuf, kind: BlocklistEntryKind.domainSuffix, enabled: enabled, note: 'Migrated from ${rule.name}');
        }
        legacyListOrdersToRemove.add(rule.listOrder);
      }
    } catch (e) {
      loggy.debug('legacy route-rule blocklist migration skipped: $e');
    }

    var hadLegacyFirewallCidrs = false;
    try {
      final legacyFwCidrs = ref.read(FirewallPreferences.blockedCidrs);
      if (legacyFwCidrs.isNotEmpty) {
        hadLegacyFirewallCidrs = true;
        for (final rawCidr in legacyFwCidrs) {
          tryAdd(rawCidr, enabled: true, note: 'Migrated from Firewall');
        }
      }
    } catch (e) {
      loggy.debug('legacy firewall blockedCidrs migration skipped: $e');
    }

    if (migrated.isNotEmpty) {
      final next = _hydrateWithCache(
        state.copyWith(
          entries: List.unmodifiable(<BlocklistEntry>[...migrated, ...state.entries]),
        ),
      );
      await _commit(next);
    }

    if (legacyListOrdersToRemove.isNotEmpty) {
      try {
        final rulesNotifier = ref.read(rulesNotifierProvider.notifier);
        legacyListOrdersToRemove.sort((a, b) => b.compareTo(a));
        for (final order in legacyListOrdersToRemove) {
          await rulesNotifier.deleteRule(order);
        }
      } catch (e) {
        loggy.debug('legacy blocklist rule cleanup skipped: $e');
      }
    }
    if (hadLegacyFirewallCidrs) {
      try {
        await ref.read(FirewallPreferences.blockedCidrs.notifier).update(const <String>[]);
      } catch (_) {}
    }

    await prefs.setBool(_kBlocklistMigratedKey, true);
  }
}
