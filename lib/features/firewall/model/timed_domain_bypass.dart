import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hiddify/core/localization/translations.dart';

/// Fixed preset durations for temporary domain direct-bypass rules.
enum TimedBypassDuration {
  min5(Duration(minutes: 5), '5m'),
  min30(Duration(minutes: 30), '30m'),
  hour1(Duration(hours: 1), '1h'),
  day1(Duration(days: 1), '1d');

  const TimedBypassDuration(this.duration, this.key);

  final Duration duration;
  final String key;

  static TimedBypassDuration fromSeconds(int seconds) => switch (seconds) {
    <= 300 => TimedBypassDuration.min5,
    <= 1800 => TimedBypassDuration.min30,
    <= 3600 => TimedBypassDuration.hour1,
    _ => TimedBypassDuration.day1,
  };

  String present(Translations t) {
    final p = t.pages.settings.firewall.timedDomains.presets;
    return switch (this) {
      TimedBypassDuration.min5 => p.min5,
      TimedBypassDuration.min30 => p.min30,
      TimedBypassDuration.hour1 => p.hour1,
      TimedBypassDuration.day1 => p.day1,
    };
  }
}

enum TimedDomainValidationError {
  empty,
  invalidFormat,
  ipAddress,
}

typedef ParsedTimedDomain = ({
  String? domain,
  bool? forceSubdomains,
  TimedDomainValidationError? error,
});

/// Parses and validates a domain or pasted URL for temporary direct bypass.
///
/// Rejects IP literals and CIDR ranges with [TimedDomainValidationError.ipAddress] so permanent
/// deterministic IPs stay in the dedicated IP / CIDR allowlist.
ParsedTimedDomain parseTimedBypassDomain(String raw) {
  final trimmed = raw.trim().toLowerCase();
  if (trimmed.isEmpty) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.empty);
  }
  if (trimmed.contains(RegExp(r'\s'))) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
  }

  String candidate = trimmed;
  bool? forceSubdomains;

  if (candidate.contains('://')) {
    final uri = Uri.tryParse(candidate);
    if (uri == null || uri.host.isEmpty) {
      return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
    }
    candidate = uri.host.toLowerCase();
  } else {
    // Reject CIDR syntax explicitly as IP/CIDR rather than a malformed domain.
    final slashIdx = candidate.indexOf('/');
    if (slashIdx != -1) {
      final beforeSlash = candidate.substring(0, slashIdx);
      final afterSlash = candidate.substring(slashIdx + 1);
      if (InternetAddress.tryParse(beforeSlash) != null && int.tryParse(afterSlash) != null) {
        return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.ipAddress);
      }
      candidate = beforeSlash;
    }

    // Bare IPv6 literal check before stripping `:port`.
    if (InternetAddress.tryParse(candidate) != null) {
      return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.ipAddress);
    }

    final colonIdx = candidate.indexOf(':');
    if (colonIdx != -1) {
      if (candidate.indexOf(':', colonIdx + 1) != -1) {
        return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.ipAddress);
      }
      final port = int.tryParse(candidate.substring(colonIdx + 1));
      if (port == null || port < 1 || port > 65535) {
        return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
      }
      candidate = candidate.substring(0, colonIdx);
    }
  }

  if (candidate.startsWith('*.')) {
    forceSubdomains = true;
    candidate = candidate.substring(2);
  } else if (candidate.startsWith('.')) {
    forceSubdomains = true;
    candidate = candidate.substring(1);
  }

  while (candidate.endsWith('.')) {
    candidate = candidate.substring(0, candidate.length - 1);
  }

  if (candidate.isEmpty || candidate.length > 253) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
  }
  if (InternetAddress.tryParse(candidate) != null) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.ipAddress);
  }
  if (!candidate.contains('.')) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
  }

  final labels = candidate.split('.');
  final labelPattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  for (final label in labels) {
    if (!labelPattern.hasMatch(label)) {
      return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.invalidFormat);
    }
  }
  if (RegExp(r'^[0-9]+$').hasMatch(labels.last)) {
    return (domain: null, forceSubdomains: null, error: TimedDomainValidationError.ipAddress);
  }

  return (domain: candidate, forceSubdomains: forceSubdomains, error: null);
}

/// Formats a remaining countdown duration in compact tabular-nums form (`mm:ss`, `hh:mm:ss`, or
/// `Nd hh:mm:ss`).
String formatTimedBypassRemaining(Duration remaining, {required String dayUnit}) {
  final totalSec = remaining.inMilliseconds <= 0 ? 0 : (remaining.inMilliseconds / 1000).ceil();
  final d = totalSec ~/ 86400;
  final h = (totalSec % 86400) ~/ 3600;
  final m = (totalSec % 3600) ~/ 60;
  final s = totalSec % 60;
  String pad(int n) => n.toString().padLeft(2, '0');
  if (d > 0) return '$d$dayUnit ${pad(h)}:${pad(m)}:${pad(s)}';
  if (h > 0) return '${pad(h)}:${pad(m)}:${pad(s)}';
  return '${pad(m)}:${pad(s)}';
}

/// A temporary direct-bypass domain entry persisted with an absolute UTC expiration timestamp.
@immutable
class TimedDomainBypassEntry {
  const TimedDomainBypassEntry({
    required this.domain,
    required this.includeSubdomains,
    required this.durationSeconds,
    required this.createdAtEpochMs,
    required this.expiresAtEpochMs,
    this.resolvedIps = const <String>[],
  });

  final String domain;
  final bool includeSubdomains;
  final int durationSeconds;
  final int createdAtEpochMs;
  final int expiresAtEpochMs;
  final List<String> resolvedIps;

  String get displayLabel => includeSubdomains ? '*.$domain' : domain;

  bool isExpiredAt(DateTime now) => expiresAtEpochMs <= now.toUtc().millisecondsSinceEpoch;

  Duration remainingAt(DateTime now) {
    final diff = expiresAtEpochMs - now.toUtc().millisecondsSinceEpoch;
    return diff <= 0 ? Duration.zero : Duration(milliseconds: diff);
  }

  double progressAt(DateTime now) {
    if (durationSeconds <= 0) return 0;
    final remMs = remainingAt(now).inMilliseconds;
    return (remMs / (durationSeconds * 1000)).clamp(0.0, 1.0);
  }

  TimedDomainBypassEntry copyWith({
    String? domain,
    bool? includeSubdomains,
    int? durationSeconds,
    int? createdAtEpochMs,
    int? expiresAtEpochMs,
    List<String>? resolvedIps,
  }) => TimedDomainBypassEntry(
    domain: domain ?? this.domain,
    includeSubdomains: includeSubdomains ?? this.includeSubdomains,
    durationSeconds: durationSeconds ?? this.durationSeconds,
    createdAtEpochMs: createdAtEpochMs ?? this.createdAtEpochMs,
    expiresAtEpochMs: expiresAtEpochMs ?? this.expiresAtEpochMs,
    resolvedIps: resolvedIps ?? this.resolvedIps,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'domain': domain,
    'includeSubdomains': includeSubdomains,
    'durationSeconds': durationSeconds,
    'createdAtEpochMs': createdAtEpochMs,
    'expiresAtEpochMs': expiresAtEpochMs,
    if (resolvedIps.isNotEmpty) 'resolvedIps': resolvedIps,
  };

  static TimedDomainBypassEntry? fromJson(Map<String, dynamic> json) {
    final rawDomain = (json['domain'] as String?)?.trim().toLowerCase() ?? '';
    final parsed = parseTimedBypassDomain(rawDomain);
    if (parsed.domain == null) return null;

    final expires = (json['expiresAtEpochMs'] as num?)?.toInt();
    if (expires == null || expires <= 0) return null;

    final created = (json['createdAtEpochMs'] as num?)?.toInt() ?? expires;
    final durationSec = (json['durationSeconds'] as num?)?.toInt() ??
        ((expires - created) ~/ 1000).clamp(60, 86400 * 30);
    final includeSub = json['includeSubdomains'] == true;
    final rawIps = json['resolvedIps'];
    final ips = rawIps is List
        ? rawIps.whereType<String>().map((e) => e.trim()).where((e) => e.isNotEmpty).toList(growable: false)
        : const <String>[];

    return TimedDomainBypassEntry(
      domain: parsed.domain!,
      includeSubdomains: includeSub,
      durationSeconds: durationSec,
      createdAtEpochMs: created,
      expiresAtEpochMs: expires,
      resolvedIps: List<String>.unmodifiable(ips),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TimedDomainBypassEntry &&
      other.domain == domain &&
      other.includeSubdomains == includeSubdomains &&
      other.durationSeconds == durationSeconds &&
      other.createdAtEpochMs == createdAtEpochMs &&
      other.expiresAtEpochMs == expiresAtEpochMs &&
      listEquals(other.resolvedIps, resolvedIps);

  @override
  int get hashCode => Object.hash(
    domain,
    includeSubdomains,
    durationSeconds,
    createdAtEpochMs,
    expiresAtEpochMs,
    Object.hashAll(resolvedIps),
  );
}

/// A remembered domain template persisted locally and included in exported/imported config files
/// so users can re-enable previously used timed direct-bypass domains in one tap.
@immutable
class TimedDomainSavedRecord {
  const TimedDomainSavedRecord({
    required this.domain,
    required this.includeSubdomains,
    required this.lastDurationSeconds,
    required this.lastUsedAtEpochMs,
  });

  final String domain;
  final bool includeSubdomains;
  final int lastDurationSeconds;
  final int lastUsedAtEpochMs;

  String get displayLabel => includeSubdomains ? '*.$domain' : domain;

  TimedBypassDuration get lastDurationPreset => TimedBypassDuration.fromSeconds(lastDurationSeconds);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'domain': domain,
    'includeSubdomains': includeSubdomains,
    'lastDurationSeconds': lastDurationSeconds,
    'lastUsedAtEpochMs': lastUsedAtEpochMs,
  };

  static TimedDomainSavedRecord? fromJson(Map<String, dynamic> json) {
    final rawDomain = (json['domain'] as String?)?.trim().toLowerCase() ?? '';
    final parsed = parseTimedBypassDomain(rawDomain);
    if (parsed.domain == null) return null;

    final includeSub = json['includeSubdomains'] == true || parsed.forceSubdomains == true;
    final durationSec = ((json['lastDurationSeconds'] as num?)?.toInt() ?? TimedBypassDuration.min30.duration.inSeconds)
        .clamp(60, 86400 * 30);
    final lastUsed = (json['lastUsedAtEpochMs'] as num?)?.toInt() ?? 0;

    return TimedDomainSavedRecord(
      domain: parsed.domain!,
      includeSubdomains: includeSub,
      lastDurationSeconds: durationSec,
      lastUsedAtEpochMs: lastUsed,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TimedDomainSavedRecord &&
      other.domain == domain &&
      other.includeSubdomains == includeSubdomains &&
      other.lastDurationSeconds == lastDurationSeconds &&
      other.lastUsedAtEpochMs == lastUsedAtEpochMs;

  @override
  int get hashCode => Object.hash(domain, includeSubdomains, lastDurationSeconds, lastUsedAtEpochMs);
}
