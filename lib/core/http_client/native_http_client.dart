import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/utils/custom_loggers.dart';

/// Structured error categories matching `DioExceptionType` for UI presentation and telemetry filters.
enum NativeHttpErrorType { timeout, badCertificate, badResponse, connectionError, cancelled, unexpected }

/// Exception thrown by [NativeHttpClient] requests and cancellations.
class NativeHttpException implements Exception {
  const NativeHttpException({required this.type, this.message, this.statusCode});

  const NativeHttpException.cancelled([String? reason])
    : type = NativeHttpErrorType.cancelled,
      message = reason,
      statusCode = null;

  final NativeHttpErrorType type;
  final String? message;
  final int? statusCode;

  bool get isCancelled => type == NativeHttpErrorType.cancelled;

  static NativeHttpErrorType parseType(String? raw) => switch (raw) {
    'timeout' => NativeHttpErrorType.timeout,
    'badCertificate' => NativeHttpErrorType.badCertificate,
    'badResponse' => NativeHttpErrorType.badResponse,
    'connectionError' => NativeHttpErrorType.connectionError,
    'cancelled' => NativeHttpErrorType.cancelled,
    _ => NativeHttpErrorType.unexpected,
  };

  @override
  String toString() =>
      'NativeHttpException(${type.name}${statusCode != null ? ', HTTP $statusCode' : ''}${message != null ? ': $message' : ''})';
}

/// Cooperative cancellation handle replacing `package:dio`'s `CancelToken`.
class NativeCancelToken {
  final Completer<NativeHttpException> _completer = Completer<NativeHttpException>();
  NativeHttpException? _cancelError;

  bool get isCancelled => _cancelError != null;

  NativeHttpException? get cancelError => _cancelError;

  Future<NativeHttpException> get whenCancel => _completer.future;

  void cancel([Object? reason]) {
    if (_cancelError != null) return;
    final err = NativeHttpException.cancelled(reason?.toString());
    _cancelError = err;
    if (!_completer.isCompleted) {
      _completer.complete(err);
    }
  }

  static bool isCancel(Object? error) => error is NativeHttpException && error.isCancelled;
}

/// Expected body representation for [NativeHttpClient.get].
enum NativeResponseType { plain, bytes }

/// Callback reporting `(receivedBytes, totalBytes)` during [NativeHttpClient.download].
typedef NativeProgressCallback = void Function(int count, int total);

/// Response returned by [NativeHttpClient.get] and [NativeHttpClient.download].
class NativeHttpResponse<T> {
  const NativeHttpResponse({required this.statusCode, required this.data, this.headers = const {}});

  final int statusCode;
  final T data;
  final Map<String, List<String>> headers;
}

bool _rustIsPortOpen(String host, int port, int timeoutMs) =>
    hiddifyRust.require(hiddifyRust.isPortOpen(host: host, port: port, timeoutMs: timeoutMs), 'isPortOpen');

Map<String, dynamic> _rustHttpGet(Map<String, dynamic> request) =>
    hiddifyRust.require(hiddifyRust.httpGet(request), 'httpGet');

Map<String, dynamic> _rustHttpDownload(Map<String, dynamic> request) =>
    hiddifyRust.require(hiddifyRust.httpDownload(request), 'httpDownload');

Map<String, List<String>> _parseHeaders(Object? raw) {
  final result = <String, List<String>>{};
  if (raw is! List) return result;
  for (final item in raw) {
    if (item is Map<String, dynamic>) {
      final name = (item['name'] as String?)?.toLowerCase();
      final value = item['value'] as String?;
      if (name != null && value != null) {
        (result[name] ??= []).add(value);
      }
    }
  }
  return result;
}

/// Rust-backed HTTP client (`hiddify-net`) replacing `DioHttpClient`.
///
/// Holds the local mixed-proxy endpoint configuration (`port`, `secret`, `userAgent`) and delegates
/// all HTTP GET, file download, User-Agent sanitization, Basic Auth, redirect handling, proxy/direct
/// fallback, retry backoff, and cancellation directly to `libhiddify_rust`.
class NativeHttpClient with InfraLogger {
  NativeHttpClient({required this.timeout, required this.userAgent, required this.debug});

  final Duration timeout;
  final bool debug;
  int port = 0;

  /// The secret of the local port, empty when it asks for none.
  String secret = "";

  String userAgent;

  static Future<bool> _isPortOpenInIsolate(String host, int port, int timeoutMs) =>
      Isolate.run(() => _rustIsPortOpen(host, port, timeoutMs));

  static Future<Map<String, dynamic>> _httpGetInIsolate(Map<String, dynamic> request) =>
      Isolate.run(() => _rustHttpGet(request));

  static Future<Map<String, dynamic>> _httpDownloadInIsolate(Map<String, dynamic> request) =>
      Isolate.run(() => _rustHttpDownload(request));

  Future<bool> isPortOpen(String host, int port, {Duration timeout = const Duration(seconds: 5)}) =>
      _isPortOpenInIsolate(host, port, timeout.inMilliseconds);

  void setProxyPort(int port) {
    this.port = port;
    loggy.debug("setting proxy port: [$port]");
  }

  Future<NativeHttpResponse<T>> get<T>(
    String url, {
    NativeCancelToken? cancelToken,
    String? userAgent,
    ({String username, String password})? credentials,
    bool proxyOnly = false,
    bool directOnly = false,
    NativeResponseType? responseType,
    bool retry = true,
  }) async {
    if (cancelToken?.cancelError case final cancellation?) throw cancellation;

    final taskId = hiddifyRust.require(hiddifyRust.createTask(), 'createTask');
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) => hiddifyRust.cancelTask(taskId)));
    }

    final wantsBytes = responseType == NativeResponseType.bytes;
    final request = <String, dynamic>{
      'url': url,
      'defaultUserAgent': this.userAgent,
      if (userAgent != null) 'userAgent': userAgent,
      if (credentials != null) ...{'username': credentials.username, 'password': credentials.password},
      'proxyPort': directOnly ? 0 : port,
      'proxySecret': directOnly ? '' : secret,
      'proxyOnly': proxyOnly && !directOnly,
      'timeoutMs': timeout.inMilliseconds,
      'retry': retry,
      'responseType': wantsBytes ? 'bytes' : 'plain',
      'cancelTaskId': taskId,
    };

    try {
      final outcome = await _httpGetInIsolate(request);
      if (cancelToken?.cancelError case final cancellation?) throw cancellation;

      final statusCode = ((outcome['statusCode'] ?? 0) as num).toInt();
      if (outcome['ok'] != true) {
        throw NativeHttpException(
          type: NativeHttpException.parseType(outcome['errorType'] as String?),
          statusCode: statusCode > 0 ? statusCode : null,
          message: outcome['message'] as String?,
        );
      }

      final headers = _parseHeaders(outcome['headers']);
      final Object data = wantsBytes
          ? base64.decode((outcome['bodyB64'] as String?) ?? '')
          : ((outcome['bodyText'] as String?) ?? '');
      return NativeHttpResponse<T>(statusCode: statusCode, data: data as T, headers: headers);
    } finally {
      hiddifyRust.removeTask(taskId);
    }
  }

  Future<NativeHttpResponse<void>> download(
    String url,
    String path, {
    NativeCancelToken? cancelToken,
    String? userAgent,
    ({String username, String password})? credentials,
    bool proxyOnly = false,
    NativeProgressCallback? onReceiveProgress,
    bool retry = true,
  }) async {
    if (cancelToken?.cancelError case final cancellation?) throw cancellation;

    final taskId = hiddifyRust.require(hiddifyRust.createTask(), 'createTask');
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) => hiddifyRust.cancelTask(taskId)));
    }

    Timer? progressTimer;
    if (onReceiveProgress != null) {
      progressTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
        final snap = hiddifyRust.taskProgress(taskId);
        if (snap != null && snap.receivedBytes > 0) {
          onReceiveProgress(snap.receivedBytes, snap.totalBytes);
        }
      });
    }

    final request = <String, dynamic>{
      'url': url,
      'destinationPath': path,
      'defaultUserAgent': this.userAgent,
      if (userAgent != null) 'userAgent': userAgent,
      if (credentials != null) ...{'username': credentials.username, 'password': credentials.password},
      'proxyPort': port,
      'proxySecret': secret,
      'proxyOnly': proxyOnly,
      'timeoutMs': timeout.inMilliseconds,
      'retry': retry,
      'cancelTaskId': taskId,
    };

    try {
      final outcome = await _httpDownloadInIsolate(request);
      if (cancelToken?.cancelError case final cancellation?) throw cancellation;

      final statusCode = ((outcome['statusCode'] ?? 0) as num).toInt();
      if (outcome['ok'] != true) {
        throw NativeHttpException(
          type: NativeHttpException.parseType(outcome['errorType'] as String?),
          statusCode: statusCode > 0 ? statusCode : null,
          message: outcome['message'] as String?,
        );
      }

      final bytesWritten = ((outcome['bytesWritten'] ?? 0) as num).toInt();
      onReceiveProgress?.call(bytesWritten, bytesWritten);
      return NativeHttpResponse<void>(statusCode: statusCode, data: null, headers: _parseHeaders(outcome['headers']));
    } finally {
      progressTimer?.cancel();
      hiddifyRust.removeTask(taskId);
    }
  }
}
