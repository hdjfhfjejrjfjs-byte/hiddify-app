import 'dart:async';
import 'dart:isolate';

import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/crash_report/data/diagnostics_exporter.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final _log = appLogger('DiagnosticsSender');

final diagnosticsSenderProvider = Provider<DiagnosticsSender>(
  (ref) => DiagnosticsSender(appInfo: () => ref.read(appInfoProvider).value),
);

/// Uploads the diagnostics zip to the developers' Sentry as the attachment of one Envelope event,
/// streamed directly from disk in 64 KiB chunks via `hiddify-net::sentry_upload` (C-ABI v8).
class DiagnosticsSender {
  DiagnosticsSender({
    required AppInfoEntity? Function() appInfo,
    String? dsnOverride,
    Duration timeout = _defaultTimeout,
  }) : _appInfo = appInfo,
       _dsnOverride = dsnOverride,
       _timeout = timeout;

  final AppInfoEntity? Function() _appInfo;
  final String? _dsnOverride;
  final Duration _timeout;

  /// Whether a build can upload at all: one without a DSN (a debug or a local build) cannot.
  static bool get available => Environment.sentryDSN.isNotEmpty;

  /// Sentry's own limit for one attachment (`20 MiB`).
  static const maxSize = 20 * 1024 * 1024;

  static const _defaultTimeout = Duration(minutes: 3);

  static Future<({bool ok, String status, String eventId, int fileSize, String? error})> _sendDiagnosticsInIsolate(
    Map<String, dynamic> request,
  ) => Isolate.run(() => hiddifyRust.require(hiddifyRust.sendDiagnosticsToSentry(request), 'sendDiagnosticsToSentry'));

  Future<bool> send(DiagnosticsReport report, {String? crashName, String? description, String? crashText}) async {
    final dsn = _dsnOverride ?? Environment.sentryDSN;
    if (dsn.isEmpty) {
      _log.warning('no Sentry DSN in this build, the report cannot be uploaded');
      return false;
    }

    hiddifyRust.ensureAvailable('sendDiagnosticsToSentry');
    final name = report.file.uri.pathSegments.last;
    final info = _appInfo();
    final request = <String, dynamic>{
      'dsn': dsn,
      'zipPath': report.file.path,
      'encrypted': report.encrypted,
      if (crashName != null) 'crashName': crashName,
      if (description != null) 'description': description,
      if (crashText != null) 'crashText': crashText,
      if (info != null)
        'appInfo': {
          'version': info.version,
          'buildNumber': info.buildNumber,
          'releaseName': info.release.name,
          'environmentName': info.environment.name,
          'operatingSystem': info.operatingSystem,
          'operatingSystemVersion': info.operatingSystemVersion,
        },
      'timeoutMs': _timeout.inMilliseconds,
    };

    final out = await _sendDiagnosticsInIsolate(request);

    if (out.ok) {
      _log.info('report $name sent to Sentry as ${out.eventId}');
      return true;
    }

    switch (out.status) {
      case 'too_large':
        _log.warning('report $name is ${out.fileSize} bytes, over the $maxSize Sentry takes, not sent');
      case 'prepare_failed':
        _log.warning('preparing the report for Sentry failed: ${out.error}');
      case 'rejected':
        _log.warning('Sentry did not take report $name (${out.error})');
      case 'timeout':
        _log.warning('sending report $name to Sentry timed out after $_timeout');
      default:
        _log.warning('sending report $name to Sentry failed: ${out.error}');
    }
    return false;
  }
}
