import 'dart:async';
import 'dart:isolate';

import 'package:fpdart/fpdart.dart';
import 'package:hiddify/core/http_client/native_http_client.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/core/utils/exception_handler.dart';
import 'package:hiddify/features/proxy/model/ip_info_entity.dart';
import 'package:hiddify/features/proxy/model/proxy_failure.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart' hide IpInfo;
import 'package:hiddify/hiddifycore/hiddify_core_service.dart';
import 'package:hiddify/utils/custom_loggers.dart';

abstract interface class ProxyRepository {
  Stream<Either<ProxyFailure, OutboundGroup?>> watchProxies();
  Stream<Either<ProxyFailure, OutboundGroupList>> watchActiveProxies();
  TaskEither<ProxyFailure, IpInfo> getCurrentIpInfo(NativeCancelToken cancelToken, {String? customIpInfoUrl});
  TaskEither<ProxyFailure, Unit> selectProxy(String groupTag, String outboundTag);
  TaskEither<ProxyFailure, Unit> urlTest(String groupTag);

  /// Tests the proxies [tags], a few at a time, also the ones keep top left at rest.
  TaskEither<ProxyFailure, Unit> urlTestProxies(List<String> tags);
  TaskEither<ProxyFailure, Unit> uploadTest(String tag, int bytes);
  TaskEither<ProxyFailure, Unit> downloadTest(String tag, int bytes);
  TaskEither<ProxyFailure, Unit> clearSpeedTests();

  /// Asks the search of [tag] (WARP endpoint, Psiphon route), which found nothing in its time, to
  /// search on with no time limit.
  TaskEither<ProxyFailure, Unit> startDeepSearch(String tag);
}

class ProxyRepositoryImpl with ExceptionHandler, InfraLogger implements ProxyRepository {
  ProxyRepositoryImpl({required this.singbox, required this.client});

  final HiddifyCoreService singbox;
  final NativeHttpClient client;

  @override
  Stream<Either<ProxyFailure, OutboundGroup?>> watchProxies() {
    return singbox.watchGroup().handleExceptions((error, stackTrace) {
      loggy.error("error watching proxies", error, stackTrace);
      return ProxyUnexpectedFailure(error, stackTrace);
    });
  }

  @override
  Stream<Either<ProxyFailure, OutboundGroupList>> watchActiveProxies() {
    return singbox.watchActiveGroups().handleExceptions((error, stackTrace) {
      loggy.error("error watching active proxies", error, stackTrace);
      return ProxyUnexpectedFailure(error, stackTrace);
    });
  }

  @override
  TaskEither<ProxyFailure, Unit> selectProxy(String groupTag, String outboundTag) {
    return exceptionHandler(
      () => singbox.selectOutbound(groupTag, outboundTag).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> urlTest(String groupTag) {
    return exceptionHandler(
      () => singbox.urlTest(groupTag).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> urlTestProxies(List<String> tags) {
    return exceptionHandler(
      () => singbox.urlTest('', tags: tags).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> uploadTest(String tag, int bytes) {
    return exceptionHandler(
      () => singbox.speedTest(tag, bytes, download: false).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> downloadTest(String tag, int bytes) {
    return exceptionHandler(
      () => singbox.speedTest(tag, bytes, download: true).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> clearSpeedTests() {
    return exceptionHandler(
      () => singbox.clearSpeedTests().mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  @override
  TaskEither<ProxyFailure, Unit> startDeepSearch(String tag) {
    return exceptionHandler(
      () => singbox.startDeepSearch(tag).mapLeft(ProxyUnexpectedFailure.new).run(),
      ProxyUnexpectedFailure.new,
    );
  }

  static Future<Map<String, dynamic>> _lookupIpInfoInIsolate(Map<String, dynamic> request) =>
      Isolate.run(() => hiddifyRust.require(hiddifyRust.lookupIpInfo(request), 'lookupIpInfo'));

  @override
  TaskEither<ProxyFailure, IpInfo> getCurrentIpInfo(NativeCancelToken cancelToken, {String? customIpInfoUrl}) {
    return TaskEither.tryCatch(() async {
      final taskId = hiddifyRust.require(hiddifyRust.createTask(), 'createTask');
      if (cancelToken.isCancelled) {
        hiddifyRust.cancelTask(taskId);
      } else {
        unawaited(cancelToken.whenCancel.then((_) => hiddifyRust.cancelTask(taskId)));
      }
      final request = <String, dynamic>{
        if (customIpInfoUrl != null && customIpInfoUrl.trim().isNotEmpty) 'customUrl': customIpInfoUrl.trim(),
        'userAgent': client.userAgent,
        'proxyPort': client.port,
        'proxySecret': client.secret,
        'proxyOnly': true,
        'timeoutMs': 15000,
        'cancelTaskId': taskId,
      };
      try {
        final outcome = await _lookupIpInfoInIsolate(request);
        if (outcome['ok'] == true && outcome['info'] is Map<String, dynamic>) {
          return IpInfo.fromRustMap(outcome['info'] as Map<String, dynamic>);
        }
        throw UnableToRetrieveIp(outcome['error'], StackTrace.current);
      } finally {
        hiddifyRust.removeTask(taskId);
      }
    }, ProxyUnexpectedFailure.new);
  }
}
