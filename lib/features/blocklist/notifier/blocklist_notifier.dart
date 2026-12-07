import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/notifier/quick_ip_blocklist_controller.dart';
import 'package:hiddify/features/profile/data/profile_data_providers.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const String _kBlocklistMigratedKey = 'global_blocklist_migrated_v1';

final blocklistNotifierProvider = NotifierProvider<BlocklistNotifier, GlobalBlocklistState>(
  BlocklistNotifier.new,
);

/// Single source of truth for the first-class Global Blocklist.
///
/// - Persisted independently in `${baseDir}/blocklist.json`.
/// - Always enforced at highest priority in sing-box (before all routing & DNS rules).
/// - Synchronized live to the running core via authenticated Clash API `PUT /blocklist` in <2ms
///   without triggering a full config rebuild or wiping remote GeoIP/GeoSite rule-sets.
/// - Enabled IP/CIDR entries are automatically mirrored into `hiddify-firewall` when KillSwitch is on.
class BlocklistNotifier extends Notifier<GlobalBlocklistState> with AppLogger {
  File? _file;
  String? _lastLivePushedCoreJsonEncoded;
  bool _migrationAttempted = false;

  @override
  GlobalBlocklistState build() {
    final dirs = ref.watch(appDirectoriesProvider).value;
    _file = dirs == null ? null : File('${dirs.baseDir.path}/blocklist.json');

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

    if (!_migrationAttempted) {
      _migrationAttempted = true;
      Future<void>.microtask(_migrateLegacyBlocklistsIfNeeded);
    }

    return initial;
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

    // 1. Configured direct & remote DNS server IPs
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

    return (proxyIps: proxyIps, dnsIps: dnsIps, proxyDomains: proxyDomains);
  }

  /// Validates and adds an entry to the Global Blocklist, persists it, and pushes live to the core.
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

    if (!allowProtectedOverride) {
      final protected = await collectProtectedTargets();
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
        await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
        return BlocklistAddResult(added: true, entry: updated);
      }
      return BlocklistAddResult(added: false, alreadyExists: true, entry: existing);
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
    await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
    return BlocklistAddResult(added: true, entry: entry);
  }

  /// Toggles an existing entry on/off and pushes live to the core.
  Future<void> toggleEntry(String id, bool enabled) async {
    var changed = false;
    final nextEntries = <BlocklistEntry>[
      for (final e in state.entries)
        if (e.id == id && e.enabled != enabled)
          (() {
            changed = true;
            return e.copyWith(enabled: enabled);
          })()
        else
          e,
    ];
    if (!changed) return;
    await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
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
    await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
  }

  /// Removes an entry by [id] and pushes live to the core.
  Future<bool> removeEntry(String id) async {
    final nextEntries = state.entries.where((e) => e.id != id).toList(growable: false);
    if (nextEntries.length == state.entries.length) return false;
    await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
    return true;
  }

  /// Removes an entry by normalized `(kind, value)`.
  Future<bool> removeByNormalized(BlocklistEntryKind kind, String normalizedValue) async {
    final targetKey = '${kind.wireValue}:$normalizedValue';
    final nextEntries = state.entries.where((e) => e.normalizedKey != targetKey).toList(growable: false);
    if (nextEntries.length == state.entries.length) return false;
    await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
    return true;
  }

  /// Switches the rejection mode (`default` fast reject vs `drop` silent blackhole).
  Future<void> setRejectMode(BlocklistRejectMode mode) async {
    if (state.rejectMode == mode) return;
    await _commit(state.copyWith(rejectMode: mode));
  }

  /// Batch-imports plain-text lines (IP, CIDR, domain, suffix) with deduplication & guardrails.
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
      if (!existingKeys.add(parsed.normalizedKey)) {
        duplicateCount++;
        continue;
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
      await _commit(state.copyWith(entries: List.unmodifiable(nextEntries)));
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

  /// Pulls live per-entry hit counts & blocked-event total from Clash API `GET /blocklist`.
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
        hitsByKey['${kind.wireValue}:$val'] = (hits: hits, lastHitMs: lastHitMs);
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
    await _persist(nextState);
    await _syncToRunningCore(nextState);
  }

  Future<void> _persist(GlobalBlocklistState target) async {
    final f = _file;
    if (f == null) return;
    try {
      if (!f.parent.existsSync()) {
        await f.parent.create(recursive: true);
      }
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(target.toStorageJson()));
      await tmp.rename(f.path);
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

    // 1. Migrate legacy `'IP Blocklist'` and `'Domain Blocklist'` user rules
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

    // 2. Migrate legacy `FirewallPreferences.blockedCidrs`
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
      final next = state.copyWith(
        entries: List.unmodifiable(<BlocklistEntry>[...migrated, ...state.entries]),
      );
      await _commit(next);
    }

    // Clean up migrated legacy sources so Global Blocklist is the single source of truth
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
