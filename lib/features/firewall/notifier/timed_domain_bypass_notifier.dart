import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/firewall/data/firewall_host_resolver.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/timed_domain_bypass.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Injectable wall-clock provider for deterministic expiration testing.
final timedBypassClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

final timedDomainBypassProvider =
    NotifierProvider<TimedDomainBypassNotifier, List<TimedDomainBypassEntry>>(
      TimedDomainBypassNotifier.new,
    );

final timedDomainHistoryProvider =
    NotifierProvider<TimedDomainHistoryNotifier, List<TimedDomainSavedRecord>>(
      TimedDomainHistoryNotifier.new,
    );

/// Persists previously used timed direct-bypass domains in local config preferences (and config
/// JSON export/import) so they survive expiration/revocation and can be re-enabled in one tap.
class TimedDomainHistoryNotifier extends Notifier<List<TimedDomainSavedRecord>> with AppLogger {
  static const prefsKey = 'firewall_timed_domain_history_v1';
  static const maxSavedDomains = 50;

  DateTime _now() => ref.read(timedBypassClockProvider)().toUtc();

  SharedPreferences? get _prefs => ref.read(sharedPreferencesProvider).asData?.value;

  @override
  List<TimedDomainSavedRecord> build() {
    final prefs = ref.watch(sharedPreferencesProvider).asData?.value;
    if (prefs == null) return const <TimedDomainSavedRecord>[];

    final loaded = _decodeRecords(prefs.getString(prefsKey));
    if (loaded.isNotEmpty) {
      return List<TimedDomainSavedRecord>.unmodifiable(loaded);
    }

    // One-time seed from any existing active timed-bypass entries stored before history existed.
    final legacyRaw = prefs.getString(TimedDomainBypassNotifier.prefsKey);
    if (legacyRaw == null || legacyRaw.trim().isEmpty) return const <TimedDomainSavedRecord>[];
    final seeded = _seedFromLegacyActive(legacyRaw);
    if (seeded.isNotEmpty) {
      unawaited(_persist(seeded));
    }
    return List<TimedDomainSavedRecord>.unmodifiable(seeded);
  }

  List<TimedDomainSavedRecord> _decodeRecords(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <TimedDomainSavedRecord>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <TimedDomainSavedRecord>[];
      final byDomain = <String, TimedDomainSavedRecord>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        final record = TimedDomainSavedRecord.fromJson(Map<String, dynamic>.from(item));
        if (record == null) continue;
        final existing = byDomain[record.domain];
        if (existing == null || record.lastUsedAtEpochMs > existing.lastUsedAtEpochMs) {
          byDomain[record.domain] = record;
        }
      }
      final out = byDomain.values.toList()
        ..sort((a, b) => b.lastUsedAtEpochMs.compareTo(a.lastUsedAtEpochMs));
      return out.length > maxSavedDomains ? out.sublist(0, maxSavedDomains) : out;
    } catch (e) {
      loggy.warning('Failed to decode saved timed bypass domains: $e');
      return const <TimedDomainSavedRecord>[];
    }
  }

  List<TimedDomainSavedRecord> _seedFromLegacyActive(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <TimedDomainSavedRecord>[];
      final out = <TimedDomainSavedRecord>[];
      final seen = <String>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        final entry = TimedDomainBypassEntry.fromJson(Map<String, dynamic>.from(item));
        if (entry != null && seen.add(entry.domain)) {
          out.add(
            TimedDomainSavedRecord(
              domain: entry.domain,
              includeSubdomains: entry.includeSubdomains,
              lastDurationSeconds: entry.durationSeconds,
              lastUsedAtEpochMs: entry.createdAtEpochMs,
            ),
          );
        }
      }
      out.sort((a, b) => b.lastUsedAtEpochMs.compareTo(a.lastUsedAtEpochMs));
      return out.length > maxSavedDomains ? out.sublist(0, maxSavedDomains) : out;
    } catch (_) {
      return const <TimedDomainSavedRecord>[];
    }
  }

  Future<void> _persist(List<TimedDomainSavedRecord> records) async {
    final prefs = _prefs;
    if (prefs == null) return;
    if (records.isEmpty) {
      await prefs.remove(prefsKey);
    } else {
      await prefs.setString(
        prefsKey,
        jsonEncode(records.map((e) => e.toJson()).toList(growable: false)),
      );
    }
  }

  /// Saves or refreshes a domain's template at the front of the remembered list.
  Future<void> record({
    required String domain,
    required bool includeSubdomains,
    required Duration duration,
  }) async {
    final parsed = parseTimedBypassDomain(domain);
    final normalized = parsed.domain;
    if (normalized == null || duration.inSeconds <= 0) return;

    final item = TimedDomainSavedRecord(
      domain: normalized,
      includeSubdomains: parsed.forceSubdomains == true || includeSubdomains,
      lastDurationSeconds: duration.inSeconds,
      lastUsedAtEpochMs: _now().millisecondsSinceEpoch,
    );
    final next = <TimedDomainSavedRecord>[
      item,
      for (final existing in state)
        if (existing.domain != normalized) existing,
    ];
    final capped = next.length > maxSavedDomains ? next.sublist(0, maxSavedDomains) : next;
    state = List<TimedDomainSavedRecord>.unmodifiable(capped);
    await _persist(state);
  }

  /// Removes a single saved domain from the remembered list.
  Future<void> remove(String domain) async {
    final next = state.where((e) => e.domain != domain).toList(growable: false);
    if (next.length == state.length) return;
    state = List<TimedDomainSavedRecord>.unmodifiable(next);
    await _persist(state);
  }

  /// Merges saved domain templates imported from a config JSON file without wiping existing entries.
  Future<void> importRecords(Iterable<TimedDomainSavedRecord> incoming) async {
    final byDomain = <String, TimedDomainSavedRecord>{
      for (final existing in state) existing.domain: existing,
    };
    var changed = false;
    for (final rec in incoming) {
      final prev = byDomain[rec.domain];
      if (prev == null || rec.lastUsedAtEpochMs >= prev.lastUsedAtEpochMs) {
        if (prev != rec) {
          byDomain[rec.domain] = rec;
          changed = true;
        }
      }
    }
    if (!changed) return;
    final merged = byDomain.values.toList()
      ..sort((a, b) => b.lastUsedAtEpochMs.compareTo(a.lastUsedAtEpochMs));
    final capped = merged.length > maxSavedDomains ? merged.sublist(0, maxSavedDomains) : merged;
    state = List<TimedDomainSavedRecord>.unmodifiable(capped);
    await _persist(state);
  }
}

/// Manages temporary domain direct-bypass entries with wall-clock expiration, sleep-safe
/// reconciliation, and persistence across app restarts.
class TimedDomainBypassNotifier extends Notifier<List<TimedDomainBypassEntry>> with AppLogger {
  static const prefsKey = 'firewall_timed_domain_bypass_v1';

  /// Cap each timer wake at 60s so OS sleep/clock-jump drift is always caught promptly.
  static const _maxTimerStep = Duration(seconds: 60);

  Timer? _expiryTimer;
  AppLifecycleListener? _lifecycleListener;

  DateTime _now() => ref.read(timedBypassClockProvider)().toUtc();

  SharedPreferences? get _prefs => ref.read(sharedPreferencesProvider).asData?.value;

  @override
  List<TimedDomainBypassEntry> build() {
    ref.onDispose(() {
      _expiryTimer?.cancel();
      _expiryTimer = null;
      _lifecycleListener?.dispose();
      _lifecycleListener = null;
    });

    try {
      if (WidgetsBinding.instance.lifecycleState != null) {
        _lifecycleListener = AppLifecycleListener(
          onResume: () => unawaited(pruneExpired()),
        );
      }
    } catch (_) {
      // Pure unit test without Flutter widget binding initialized.
    }

    final prefs = ref.watch(sharedPreferencesProvider).asData?.value;
    if (prefs == null) return const <TimedDomainBypassEntry>[];

    final loaded = _decodeEntries(prefs.getString(prefsKey));
    final now = _now();
    final active = loaded.where((e) => !e.isExpiredAt(now)).toList(growable: false);
    if (active.length != loaded.length) {
      unawaited(_persist(active));
    }
    _rescheduleTimer(active);
    return List<TimedDomainBypassEntry>.unmodifiable(active);
  }

  List<TimedDomainBypassEntry> _decodeEntries(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <TimedDomainBypassEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <TimedDomainBypassEntry>[];
      final out = <TimedDomainBypassEntry>[];
      final seen = <String>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        final entry = TimedDomainBypassEntry.fromJson(Map<String, dynamic>.from(item));
        if (entry != null && seen.add(entry.domain)) {
          out.add(entry);
        }
      }
      return out;
    } catch (e) {
      loggy.warning('Failed to decode timed domain bypass entries: $e');
      return const <TimedDomainBypassEntry>[];
    }
  }

  Future<void> _persist(List<TimedDomainBypassEntry> entries) async {
    final prefs = _prefs;
    if (prefs == null) return;
    if (entries.isEmpty) {
      await prefs.remove(prefsKey);
    } else {
      await prefs.setString(
        prefsKey,
        jsonEncode(entries.map((e) => e.toJson()).toList(growable: false)),
      );
    }
  }

  void _rescheduleTimer(List<TimedDomainBypassEntry> entries) {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (entries.isEmpty) return;

    final nowMs = _now().millisecondsSinceEpoch;
    var earliestMs = entries.first.expiresAtEpochMs;
    for (final e in entries.skip(1)) {
      if (e.expiresAtEpochMs < earliestMs) {
        earliestMs = e.expiresAtEpochMs;
      }
    }
    final remainingMs = earliestMs - nowMs;
    final wait = remainingMs <= 0
        ? const Duration(milliseconds: 50)
        : (remainingMs > _maxTimerStep.inMilliseconds
              ? _maxTimerStep
              : Duration(milliseconds: remainingMs + 50));

    _expiryTimer = Timer(wait, () {
      if (!ref.mounted) return;
      unawaited(pruneExpired());
    });
  }

  /// Adds or updates a temporary direct-bypass domain entry, immediately enabling routing direct
  /// bypass and asynchronously resolving IPs for the host firewall allowlist.
  Future<TimedDomainBypassEntry?> addOrUpdate({
    required String rawInput,
    required bool includeSubdomains,
    required Duration duration,
    bool resolveFirewallIps = true,
  }) async {
    final parsed = parseTimedBypassDomain(rawInput);
    final domain = parsed.domain;
    if (domain == null || duration.inSeconds <= 0) return null;

    final effectiveSub = parsed.forceSubdomains == true || includeSubdomains;
    final now = _now();
    final nowMs = now.millisecondsSinceEpoch;
    final expiresMs = nowMs + duration.inMilliseconds;

    final existingIdx = state.indexWhere((e) => e.domain == domain);
    final preservedIps = existingIdx >= 0 ? state[existingIdx].resolvedIps : const <String>[];

    final entry = TimedDomainBypassEntry(
      domain: domain,
      includeSubdomains: effectiveSub,
      durationSeconds: duration.inSeconds,
      createdAtEpochMs: nowMs,
      expiresAtEpochMs: expiresMs,
      resolvedIps: preservedIps,
    );

    final next = <TimedDomainBypassEntry>[
      entry,
      for (final e in state)
        if (e.domain != domain && !e.isExpiredAt(now)) e,
    ];
    state = List<TimedDomainBypassEntry>.unmodifiable(next);
    _rescheduleTimer(state);
    await _persist(state);
    await ref
        .read(timedDomainHistoryProvider.notifier)
        .record(domain: domain, includeSubdomains: effectiveSub, duration: duration);

    if (resolveFirewallIps) {
      unawaited(resolveIpsForDomain(domain));
    }
    return entry;
  }

  /// Re-enables a previously saved domain template using its remembered subdomain scope and duration.
  Future<TimedDomainBypassEntry?> reEnable(
    TimedDomainSavedRecord record, {
    Duration? durationOverride,
    bool resolveFirewallIps = true,
  }) => addOrUpdate(
    rawInput: record.domain,
    includeSubdomains: record.includeSubdomains,
    duration: durationOverride ?? record.lastDurationPreset.duration,
    resolveFirewallIps: resolveFirewallIps,
  );

  /// Resolves concrete IPv4/IPv6 addresses for an active [domain] and attaches them to the entry
  /// so the OS host firewall also permits outbound packets during lockdown.
  @visibleForTesting
  Future<void> resolveIpsForDomain(String domain) async {
    try {
      final repo = ref.read(firewallRepositoryProvider);
      final resolver = ref.read(firewallHostResolverProvider);
      final result = await resolver.resolve(
        domain,
        validator: (ip) => repo.validateIpOrCidr(ip),
      );
      if (!ref.mounted || result.ips.isEmpty) return;

      final now = _now();
      final idx = state.indexWhere((e) => e.domain == domain && !e.isExpiredAt(now));
      if (idx == -1) return;
      final current = state[idx];
      if (listEquals(current.resolvedIps, result.ips)) return;

      final next = List<TimedDomainBypassEntry>.from(state);
      next[idx] = current.copyWith(resolvedIps: List<String>.unmodifiable(result.ips));
      state = List<TimedDomainBypassEntry>.unmodifiable(next);
      await _persist(state);
    } catch (e) {
      loggy.debug('Best-effort IP resolution for timed bypass domain $domain skipped: $e');
    }
  }

  /// Extends an active entry's expiration by [by] (default +30 minutes).
  Future<void> extend(String domain, {Duration by = const Duration(minutes: 30)}) async {
    final now = _now();
    final idx = state.indexWhere((e) => e.domain == domain);
    if (idx == -1) return;

    final current = state[idx];
    final baseMs = current.expiresAtEpochMs > now.millisecondsSinceEpoch
        ? current.expiresAtEpochMs
        : now.millisecondsSinceEpoch;
    final nextExpiresMs = baseMs + by.inMilliseconds;
    final remSec = ((nextExpiresMs - now.millisecondsSinceEpoch) / 1000).ceil();
    final nextDurationSec = remSec > current.durationSeconds ? remSec : current.durationSeconds;

    final next = List<TimedDomainBypassEntry>.from(state);
    next[idx] = current.copyWith(
      durationSeconds: nextDurationSec,
      expiresAtEpochMs: nextExpiresMs,
    );
    state = List<TimedDomainBypassEntry>.unmodifiable(next);
    _rescheduleTimer(state);
    await _persist(state);
  }

  /// Immediately revokes a single temporary bypass domain.
  Future<void> revoke(String domain) async {
    final next = state.where((e) => e.domain != domain).toList(growable: false);
    if (next.length == state.length) return;
    state = List<TimedDomainBypassEntry>.unmodifiable(next);
    _rescheduleTimer(state);
    await _persist(state);
  }

  /// Immediately revokes all active temporary bypass domains.
  Future<void> revokeAll() async {
    if (state.isEmpty) return;
    state = const <TimedDomainBypassEntry>[];
    _rescheduleTimer(state);
    await _persist(state);
  }

  /// Removes all entries whose wall-clock expiration has passed and re-arms the next timer.
  Future<List<TimedDomainBypassEntry>> pruneExpired({bool notify = true}) async {
    if (state.isEmpty) {
      _rescheduleTimer(state);
      return const <TimedDomainBypassEntry>[];
    }
    final now = _now();
    final expired = <TimedDomainBypassEntry>[];
    final active = <TimedDomainBypassEntry>[];
    for (final entry in state) {
      if (entry.isExpiredAt(now)) {
        expired.add(entry);
      } else {
        active.add(entry);
      }
    }
    if (expired.isEmpty) {
      _rescheduleTimer(active);
      return const <TimedDomainBypassEntry>[];
    }

    state = List<TimedDomainBypassEntry>.unmodifiable(active);
    _rescheduleTimer(state);
    await _persist(state);

    if (notify) {
      final t = ref.read(translationsProvider).asData?.value;
      if (t != null) {
        final names = expired.map((e) => e.displayLabel).join(', ');
        ref
            .read(inAppNotificationControllerProvider)
            .showInfoToast(t.pages.settings.firewall.timedDomains.expiredToast(domains: names));
      }
    }
    return expired;
  }
}

/// Collects sorted, deduplicated resolved IPs from all active timed bypass entries for host firewall sync.
List<String> collectTimedBypassResolvedIps(Iterable<TimedDomainBypassEntry> entries) {
  final ips = <String>{};
  for (final e in entries) {
    for (final ip in e.resolvedIps) {
      if (ip.isNotEmpty) ips.add(ip);
    }
  }
  final out = ips.toList()..sort();
  return out;
}
