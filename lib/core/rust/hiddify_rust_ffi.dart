// ignore_for_file: avoid_private_typedef_functions

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

part 'hiddify_rust_bindings.dart';

/// Cross-platform `dart:ffi` loader and typed wrapper for `libhiddify_rust` across
/// iOS (`XCFramework`), Android (`jniLibs`), macOS (`dylib`), Windows (`dll`), and Linux (`bundle/lib`).
class HiddifyRustNative {
  HiddifyRustNative._() : _bindings = _tryLoad();

  static final HiddifyRustNative instance = HiddifyRustNative._();

  final _Bindings? _bindings;

  bool get isAvailable => _bindings != null;

  static _Bindings? _tryLoad() {
    for (final candidate in _candidateLibraries()) {
      try {
        final lib = candidate();
        final abiVersion = lib.lookupFunction<_AbiVersionNative, _AbiVersionDart>(
          'hiddify_rust_abi_version',
        );
        if (abiVersion() != 11) {
          continue;
        }
        return _Bindings(lib);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  static Iterable<ffi.DynamicLibrary Function()> _candidateLibraries() sync* {
    final envPath = Platform.environment['HIDDIFY_RUST_LIB_PATH'];
    if (envPath != null && envPath.isNotEmpty) {
      yield () => ffi.DynamicLibrary.open(envPath);
    }

    if (Platform.isIOS) {
      yield () => ffi.DynamicLibrary.open('HiddifyRust.framework/HiddifyRust');
      yield ffi.DynamicLibrary.process;
      yield ffi.DynamicLibrary.executable;
      return;
    }

    if (Platform.isAndroid) {
      yield () => ffi.DynamicLibrary.open('libhiddify_rust.so');
      return;
    }

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final cwd = Directory.current.path;

    if (Platform.isMacOS) {
      yield () => ffi.DynamicLibrary.open('$exeDir/../Frameworks/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('libhiddify_rust.dylib');
      yield ffi.DynamicLibrary.process;
      yield () => ffi.DynamicLibrary.open('$cwd/macos/Frameworks/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/dist/macos/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/target/release/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('$cwd/../../macos/Frameworks/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/dist/macos/libhiddify_rust.dylib');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/target/release/libhiddify_rust.dylib');
      return;
    }

    if (Platform.isLinux) {
      yield () => ffi.DynamicLibrary.open('$exeDir/lib/libhiddify_rust.so');
      yield () => ffi.DynamicLibrary.open('libhiddify_rust.so');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/dist/linux/libhiddify_rust.so');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/target/release/libhiddify_rust.so');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/dist/linux/libhiddify_rust.so');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/target/release/libhiddify_rust.so');
      return;
    }

    if (Platform.isWindows) {
      yield () => ffi.DynamicLibrary.open('$exeDir/hiddify_rust.dll');
      yield () => ffi.DynamicLibrary.open('hiddify_rust.dll');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/dist/windows/hiddify_rust.dll');
      yield () => ffi.DynamicLibrary.open('$cwd/rust/target/release/hiddify_rust.dll');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/dist/windows/hiddify_rust.dll');
      yield () => ffi.DynamicLibrary.open('$cwd/../../rust/target/release/hiddify_rust.dll');
    }
  }

  String? _readAndFree(ffi.Pointer<Utf8> ptr) {
    if (ptr == ffi.nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _bindings!.freeString(ptr);
    }
  }

  bool? _toBool(int code) => code == 1 ? true : (code == 0 ? false : null);

  bool? _callStrBool(_StrToBoolDart fn, String input) {
    return using((arena) => _toBool(fn(input.toNativeUtf8(allocator: arena))));
  }

  String? _callStrToStr(_StrToStrDart fn, String input) {
    return using((arena) => _readAndFree(fn(input.toNativeUtf8(allocator: arena))));
  }

  // --- 1. Crypto ---

  ({String certificatePem, String privateKeyPem})? generateIdentity() {
    final b = _bindings;
    if (b == null) return null;
    final raw = _readAndFree(b.generateIdentityJson());
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (certificatePem: map['certificatePem'] as String, privateKeyPem: map['privateKeyPem'] as String);
  }

  ({String certificatePem, String privateKeyPem})? loadOrCreateIdentity(String directoryPath) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.loadOrCreateIdentityJson, directoryPath);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (certificatePem: map['certificatePem'] as String, privateKeyPem: map['privateKeyPem'] as String);
  }

  bool? verifyPinnedCert(Uint8List presentedDer, String presentedPem, String expectedServerPem, String host) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final derPtr = arena<ffi.Uint8>(presentedDer.isEmpty ? 1 : presentedDer.length);
      if (presentedDer.isNotEmpty) {
        derPtr.asTypedList(presentedDer.length).setAll(0, presentedDer);
      }
      final code = b.verifyPinnedCert(
        presentedDer.isEmpty ? ffi.nullptr : derPtr,
        presentedDer.length,
        presentedPem.toNativeUtf8(allocator: arena),
        expectedServerPem.toNativeUtf8(allocator: arena),
        host.toNativeUtf8(allocator: arena),
      );
      return _toBool(code);
    });
  }

  String? generateProxySecret(int length) {
    final b = _bindings;
    if (b == null) return null;
    return _readAndFree(b.generateProxySecret(length));
  }

  String? generateAlphanumericSecret(int length) =>
      _bindings == null ? null : _readAndFree(_bindings.generateAlphanumericSecret(length));

  bool? isValidSha256Digest(String digest) {
    final b = _bindings;
    if (b == null) return null;
    return _callStrBool(b.isValidSha256Digest, digest);
  }

  bool? verifyFileSha256(String filePath, int expectedSize, String expectedDigest) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final code = b.verifyFileSha256(
        filePath.toNativeUtf8(allocator: arena),
        expectedSize,
        expectedDigest.toNativeUtf8(allocator: arena),
      );
      return _toBool(code);
    });
  }

  // --- 2. Net ---

  bool? isUrl(String input) => _bindings == null ? null : _callStrBool(_bindings.isUrl, input);
  bool? isPort(String input) => _bindings == null ? null : _callStrBool(_bindings.isPort, input);
  bool? isPortOrPortRange(String input) => _bindings == null ? null : _callStrBool(_bindings.isPortOrPortRange, input);
  bool? isProcessName(String input) => _bindings == null ? null : _callStrBool(_bindings.isProcessName, input);
  bool? isProcessPath(String input) => _bindings == null ? null : _callStrBool(_bindings.isProcessPath, input);
  bool? isIpCidr(String input) => _bindings == null ? null : _callStrBool(_bindings.isIpCidr, input);
  bool? isDomain(String input) => _bindings == null ? null : _callStrBool(_bindings.isDomain, input);
  bool? isDomainSuffix(String input) => _bindings == null ? null : _callStrBool(_bindings.isDomainSuffix, input);
  String? obscureIp(String ip) => _bindings == null ? null : _callStrToStr(_bindings.obscureIp, ip);
  String? sanitizeTag(String tag) => _bindings == null ? null : _callStrToStr(_bindings.sanitizeTag, tag);
  String? stripStatusMark(String proxyType) =>
      _bindings == null ? null : _callStrToStr(_bindings.stripStatusMark, proxyType);
  bool? isInvalidProxyType(String typeWithoutStatus) =>
      _bindings == null ? null : _callStrBool(_bindings.isInvalidProxyType, typeWithoutStatus);

  ({String before, String endpoint, String after})? splitScannerEndpoint(String proxyType) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.splitScannerEndpointJson, proxyType);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (before: map['before'] as String, endpoint: map['endpoint'] as String, after: map['after'] as String);
  }

  bool? isLocalNetworkBytes(Uint8List rawIp) {
    final b = _bindings;
    if (b == null) return null;
    if (rawIp.isEmpty) return false;
    return using((arena) {
      final ptr = arena<ffi.Uint8>(rawIp.length);
      ptr.asTypedList(rawIp.length).setAll(0, rawIp);
      return _toBool(b.isLocalNetworkBytes(ptr, rawIp.length));
    });
  }

  ({int statusCode, List<({String name, String value})> headers, Uint8List body, int error, String errorDetail})?
  fetchUrl({required String url, String userAgent = '', int timeoutMs = 30000}) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({'url': url, 'userAgent': userAgent, 'timeoutMs': timeoutMs});
    final raw = _callStrToStr(b.fetchUrlJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    if (map['ok'] != true) {
      throw ArgumentError((map['errorDetail'] as String?) ?? 'invalid fetchUrl request');
    }
    final headersList = <({String name, String value})>[
      for (final item in (map['headers'] as List<dynamic>? ?? const []))
        if (item is Map<String, dynamic>) (name: item['name'] as String, value: item['value'] as String),
    ];
    final bodyB64 = (map['bodyB64'] as String?) ?? '';
    return (
      statusCode: (map['statusCode'] as num).toInt(),
      headers: headersList,
      body: bodyB64.isEmpty ? Uint8List(0) : base64.decode(bodyB64),
      error: (map['error'] as num).toInt(),
      errorDetail: (map['errorDetail'] as String?) ?? '',
    );
  }

  bool? isAdmin() => _bindings == null ? null : _toBool(_bindings.isAdmin());

  ({int decision, List<({String tag, String summary, String detail})> adminNeededProxies})? needAdminBgService({
    required String serviceMode,
    required String hiddifySettingsJson,
    required int adminPreference,
    bool privilegeErrorRemembered = false,
    String? cliPath,
    String? buildId,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'serviceMode': serviceMode,
      'hiddifySettingsJson': hiddifySettingsJson,
      'adminPreference': adminPreference,
      'privilegeErrorRemembered': privilegeErrorRemembered,
      if (cliPath != null) 'cliPath': cliPath,
      if (buildId != null) 'buildId': buildId,
    });
    final raw = _callStrToStr(b.needAdminBgServiceJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final proxies = <({String tag, String summary, String detail})>[
      for (final item in (map['adminNeededProxies'] as List<dynamic>? ?? const []))
        if (item is Map<String, dynamic>)
          (tag: item['tag'] as String, summary: item['summary'] as String, detail: item['detail'] as String),
    ];
    return (decision: (map['decision'] as num).toInt(), adminNeededProxies: proxies);
  }

  List<({int progress, String message, int servicePort})>? ensureAdminBgService({
    String configContent = '',
    String? configPath,
    String? workingDir,
    required String configName,
    required String settingsJson,
    Map<String, List<int>> resources = const {},
    required bool disableMemoryLimit,
    required int ownerPid,
    required String cliPath,
    required String ownerUser,
    required bool proxyOnly,
    String? buildId,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final resourcesB64 = <String, String>{
      for (final MapEntry(:key, :value) in resources.entries) key: base64.encode(value),
    };
    final reqJson = jsonEncode({
      'configContent': configContent,
      if (configPath != null) 'configPath': configPath,
      if (workingDir != null) 'workingDir': workingDir,
      'configName': configName,
      'settingsJson': settingsJson,
      'resourcesB64': resourcesB64,
      'disableMemoryLimit': disableMemoryLimit,
      'ownerPid': ownerPid,
      'cliPath': cliPath,
      'ownerUser': ownerUser,
      'proxyOnly': proxyOnly,
      if (buildId != null) 'buildId': buildId,
    });
    final raw = _callStrToStr(b.ensureAdminBgServiceJson, reqJson);
    if (raw == null) return null;
    return [
      for (final item in (jsonDecode(raw) as List<dynamic>))
        if (item is Map<String, dynamic>)
          (
            progress: (item['progress'] as num).toInt(),
            message: (item['message'] as String?) ?? '',
            servicePort: ((item['service_port'] ?? item['servicePort'] ?? 0) as num).toInt(),
          ),
    ];
  }

  ({bool ok, String message})? setSystemProxyEnabled({
    String? workingDir,
    required bool isEnabled,
    String address = '',
    bool supportSocks = false,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      if (workingDir != null) 'workingDir': workingDir,
      'isEnabled': isEnabled,
      'address': address,
      'supportSocks': supportSocks,
    });
    final raw = _callStrToStr(b.setSystemProxyEnabledJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (ok: (map['ok'] as bool?) ?? false, message: (map['message'] as String?) ?? '');
  }

  int? createTask() {
    final b = _bindings;
    if (b == null) return null;
    final id = b.createTask();
    return id == 0 ? null : id;
  }

  bool? cancelTask(int taskId) {
    final b = _bindings;
    if (b == null) return null;
    return _toBool(b.cancelTask(taskId));
  }

  void removeTask(int taskId) {
    final b = _bindings;
    if (b == null || taskId == 0) return;
    b.removeTask(taskId);
  }

  ({int receivedBytes, int totalBytes, bool cancelled, bool finished})? taskProgress(int taskId) {
    final b = _bindings;
    if (b == null || taskId == 0) return null;
    final raw = _readAndFree(b.taskProgressJson(taskId));
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      receivedBytes: (map['receivedBytes'] as num).toInt(),
      totalBytes: (map['totalBytes'] as num).toInt(),
      cancelled: (map['cancelled'] as bool?) ?? false,
      finished: (map['finished'] as bool?) ?? false,
    );
  }

  ({String status, String path, int bytesWritten, String? error})? downloadUpdateVerified({
    required String url,
    required String destinationPath,
    required int expectedSize,
    required String expectedSha256,
    String userAgent = '',
    int proxyPort = 0,
    String proxySecret = '',
    int cancelTaskId = 0,
    int timeoutMs = 30000,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'url': url,
      'destinationPath': destinationPath,
      'expectedSize': expectedSize,
      'expectedSha256': expectedSha256,
      'userAgent': userAgent,
      'proxyPort': proxyPort,
      'proxySecret': proxySecret,
      'cancelTaskId': cancelTaskId,
      'timeoutMs': timeoutMs,
    });
    final raw = _callStrToStr(b.downloadUpdateVerifiedJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      status: map['status'] as String,
      path: map['path'] as String,
      bytesWritten: (map['bytesWritten'] as num).toInt(),
      error: map['error'] as String?,
    );
  }

  ({int handle, String url, String host, int port, String token})? phoneImportServerStart({
    required String bindIp,
    required Map<String, dynamic> pageText,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final ipPtr = bindIp.toNativeUtf8(allocator: arena);
      final txtPtr = jsonEncode(pageText).toNativeUtf8(allocator: arena);
      return _readAndFree(b.phoneImportServerStartJson(ipPtr, txtPtr));
    });
    if (raw == null) return null;
    final outer = jsonDecode(raw) as Map<String, dynamic>;
    if (outer['ok'] != true) {
      throw SocketException((outer['error'] as String?) ?? 'failed to start PhoneImportServer');
    }
    final info = outer['info'] as Map<String, dynamic>;
    return (
      handle: (info['handle'] as num).toInt(),
      url: info['url'] as String,
      host: info['host'] as String,
      port: (info['port'] as num).toInt(),
      token: info['token'] as String,
    );
  }

  ({bool locked, List<({String text, String fromIp, int timestampMs})> entries})? phoneImportServerPoll(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    final raw = _readAndFree(b.phoneImportServerPollJson(handle));
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final list = <({String text, String fromIp, int timestampMs})>[];
    for (final item in (map['entries'] as List<dynamic>? ?? const [])) {
      if (item is Map<String, dynamic>) {
        list.add((
          text: item['text'] as String,
          fromIp: item['fromIp'] as String,
          timestampMs: (item['timestampMs'] as num).toInt(),
        ));
      }
    }
    return (locked: (map['locked'] as bool?) ?? false, entries: list);
  }

  bool? phoneImportServerIsLocked(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.phoneImportServerIsLocked(handle));
  }

  bool? phoneImportServerHandled(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.phoneImportServerHandled(handle));
  }

  bool? phoneImportServerClose(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.phoneImportServerClose(handle));
  }

  ({int handle, String url, String host, int port, String token})? lanFileServerStart({
    required String bindIp,
    required String filePath,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final ipPtr = bindIp.toNativeUtf8(allocator: arena);
      final pathPtr = filePath.toNativeUtf8(allocator: arena);
      return _readAndFree(b.lanFileServerStartJson(ipPtr, pathPtr));
    });
    if (raw == null) return null;
    final outer = jsonDecode(raw) as Map<String, dynamic>;
    if (outer['ok'] != true) {
      throw SocketException((outer['error'] as String?) ?? 'failed to start LanFileServer');
    }
    final info = outer['info'] as Map<String, dynamic>;
    return (
      handle: (info['handle'] as num).toInt(),
      url: info['url'] as String,
      host: info['host'] as String,
      port: (info['port'] as num).toInt(),
      token: info['token'] as String,
    );
  }

  List<String>? lanFileServerPoll(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    final raw = _readAndFree(b.lanFileServerPollJson(handle));
    if (raw == null) return null;
    return [for (final ip in (jsonDecode(raw) as List<dynamic>)) ip as String];
  }

  bool? lanFileServerClose(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.lanFileServerClose(handle));
  }

  String? parseTvImportCode(String scanned) {
    final b = _bindings;
    if (b == null) return null;
    return _callStrToStr(b.parseTvImportCode, scanned);
  }

  String? sendLinkToTv(String scanned, String link) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final sPtr = scanned.toNativeUtf8(allocator: arena);
      final lPtr = link.toNativeUtf8(allocator: arena);
      return _readAndFree(b.sendLinkToTv(sPtr, lPtr));
    });
  }

  ({String status, int handle, String secret, int port, String? message})? appImageServiceStart({
    required String appImagePath,
    required int ownerPid,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final pPtr = appImagePath.toNativeUtf8(allocator: arena);
      return _readAndFree(b.appImageServiceStartJson(pPtr, ownerPid));
    });
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      status: map['status'] as String,
      handle: (map['handle'] as num).toInt(),
      secret: (map['secret'] as String?) ?? '',
      port: (map['port'] as num).toInt(),
      message: map['message'] as String?,
    );
  }

  bool? appImageServiceIsRunning(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.appImageServiceIsRunning(handle));
  }

  bool? appImageServiceStop(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.appImageServiceStop(handle));
  }

  String? coreProcessExecutablePath(String resolvedExecutable) {
    final b = _bindings;
    if (b == null) return null;
    return _callStrToStr(b.coreProcessExecutablePath, resolvedExecutable);
  }

  ({String status, int handle, int pid, String certificatePem, String? message})? coreProcessStart({
    required String executable,
    required String baseDir,
    required String workingDir,
    required String tempDir,
    required String listen,
    required int mode,
    required String modeName,
    required String secret,
    required bool debug,
    required int ownerPid,
    int readyTimeoutMs = 60000,
    int stopTimeoutMs = 10000,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'executable': executable,
      'baseDir': baseDir,
      'workingDir': workingDir,
      'tempDir': tempDir,
      'listen': listen,
      'mode': mode,
      'modeName': modeName,
      'secret': secret,
      'debug': debug,
      'ownerPid': ownerPid,
      'readyTimeoutMs': readyTimeoutMs,
      'stopTimeoutMs': stopTimeoutMs,
    });
    final raw = _callStrToStr(b.coreProcessStartJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      status: map['status'] as String,
      handle: (map['handle'] as num).toInt(),
      pid: (map['pid'] as num).toInt(),
      certificatePem: (map['certificatePem'] as String?) ?? '',
      message: map['message'] as String?,
    );
  }

  bool? coreProcessOnExit(int handle, int callbackAddress) {
    final b = _bindings;
    if (b == null || handle == 0 || callbackAddress == 0) return null;
    final cb = ffi.Pointer<ffi.NativeFunction<_CoreProcessExitCallbackNative>>.fromAddress(callbackAddress);
    return _toBool(b.coreProcessOnExit(handle, cb));
  }

  bool? coreProcessIsStopping(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.coreProcessIsStopping(handle));
  }

  String? coreProcessCrashReason(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _readAndFree(b.coreProcessCrashReason(handle));
  }

  bool? coreProcessStop(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.coreProcessStop(handle));
  }

  bool? coreProcessForget(int handle) {
    final b = _bindings;
    if (b == null || handle == 0) return null;
    return _toBool(b.coreProcessForget(handle));
  }

  ({bool ok, String status, String eventId, int fileSize, String? error})? sendDiagnosticsToSentry(
    Map<String, dynamic> request,
  ) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.sendSentryEnvelopeJson, jsonEncode(request));
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      ok: (map['ok'] as bool?) ?? false,
      status: (map['status'] as String?) ?? 'send_failed',
      eventId: (map['eventId'] as String?) ?? '',
      fileSize: ((map['fileSize'] ?? 0) as num).toInt(),
      error: map['error'] as String?,
    );
  }

  Map<String, dynamic>? parseIpInfo({required String source, required String payloadJson}) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final sPtr = source.toNativeUtf8(allocator: arena);
      final pPtr = payloadJson.toNativeUtf8(allocator: arena);
      return _readAndFree(b.parseIpInfoJson(sPtr, pPtr));
    });
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? lookupIpInfo(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.lookupIpInfoJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? fetchLatestRelease(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.fetchLatestReleaseJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? fetchAutoSelection(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.fetchAutoSelectionJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  int? processCpuTimeUs() {
    final b = _bindings;
    if (b == null) return null;
    final us = b.processCpuTimeUs();
    return us < 0 ? null : us;
  }

  ({bool ok, bool skipped, String? error})? registerUrlProtocol({
    required String scheme,
    String? executable,
    List<String>? arguments,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(
      b.registerUrlProtocolJson,
      jsonEncode({
        'scheme': scheme,
        if (executable != null) 'executable': executable,
        if (arguments != null) 'arguments': arguments,
      }),
    );
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      ok: (map['ok'] as bool?) ?? false,
      skipped: (map['skipped'] as bool?) ?? false,
      error: map['error'] as String?,
    );
  }

  ({bool ok, bool skipped, String? error})? unregisterUrlProtocol(String scheme) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.unregisterUrlProtocolJson, scheme);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      ok: (map['ok'] as bool?) ?? false,
      skipped: (map['skipped'] as bool?) ?? false,
      error: map['error'] as String?,
    );
  }

  bool? isPortOpen({required String host, required int port, int timeoutMs = 5000}) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final hPtr = host.toNativeUtf8(allocator: arena);
      return _toBool(b.isPortOpen(hPtr, port.clamp(0, 65535), timeoutMs));
    });
  }

  Map<String, dynamic>? httpGet(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.httpGetJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? httpDownload(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.httpDownloadJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  String? getLanIp() {
    final b = _bindings;
    if (b == null) return null;
    return _readAndFree(b.getLanIp());
  }

  // --- 3. Config ---

  List<({String tag, String type})>? profileProxies(String configJson) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.profileProxiesJson, configJson);
    if (raw == null) throw const FormatException('Invalid profile JSON');
    final list = jsonDecode(raw) as List<dynamic>;
    return [
      for (final item in list)
        if (item is Map<String, dynamic>) (tag: item['tag'] as String, type: item['type'] as String),
    ];
  }

  int? countProxies(String configJson) {
    final b = _bindings;
    if (b == null) return null;
    final res = using((arena) => b.countProxies(configJson.toNativeUtf8(allocator: arena)));
    if (res < 0) throw const FormatException('Invalid profile JSON');
    return res;
  }

  String? countryOf(String tag) {
    final b = _bindings;
    if (b == null) return null;
    return _callStrToStr(b.countryOf, tag);
  }

  String? flagOf(String code) => _bindings == null ? null : _callStrToStr(_bindings.flagOf, code);
  String? protocolName(String proxyType) => _bindings == null ? null : _callStrToStr(_bindings.protocolName, proxyType);

  ({String text, bool isJson})? editableConfig(String content) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.editableConfigJson, content);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (text: map['text'] as String, isJson: map['is_json'] as bool);
  }

  String? singleProxyConfig(String tag, {String host = '', int port = 0, String? raw, String? generated}) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final ptr = b.singleProxyConfig(
        tag.toNativeUtf8(allocator: arena),
        host.toNativeUtf8(allocator: arena),
        port,
        raw == null ? ffi.nullptr : raw.toNativeUtf8(allocator: arena),
        generated == null ? ffi.nullptr : generated.toNativeUtf8(allocator: arena),
      );
      return _readAndFree(ptr);
    });
  }

  String? profileOverride(Map<String, dynamic>? populatedHeaders, Map<String, dynamic>? userOverride) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final hPtr = populatedHeaders == null ? ffi.nullptr : jsonEncode(populatedHeaders).toNativeUtf8(allocator: arena);
      final uPtr = userOverride == null ? ffi.nullptr : jsonEncode(userOverride).toNativeUtf8(allocator: arena);
      return _readAndFree(b.profileOverride(hPtr, uPtr));
    });
  }

  Map<String, dynamic>? applyProfileOverride(Map<String, dynamic> main, String? profileOverride) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final mPtr = jsonEncode(main).toNativeUtf8(allocator: arena);
      final oPtr = profileOverride == null ? ffi.nullptr : profileOverride.toNativeUtf8(allocator: arena);
      final raw = _readAndFree(b.applyProfileOverride(mPtr, oPtr));
      if (raw == null) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    });
  }

  ({int? min, int? max})? parseOptionalRange(String input, {required bool allowEmpty}) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using(
      (arena) => _readAndFree(b.parseOptionalRangeJson(input.toNativeUtf8(allocator: arena), allowEmpty)),
    );
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (min: (map['min'] as num?)?.toInt(), max: (map['max'] as num?)?.toInt());
  }

  String? formatOptionalRange(int? min, int? max) {
    final b = _bindings;
    if (b == null) return null;
    return _readAndFree(b.formatOptionalRange(min != null, min ?? 0, max != null, max ?? 0));
  }

  String? extraSecurityMode(String? value) {
    final b = _bindings;
    if (b == null || value == null) return null;
    return _callStrToStr(b.extraSecurityMode, value);
  }

  int? keepTopHeader(String? value) {
    final b = _bindings;
    if (b == null || value == null) return null;
    final res = using((arena) => b.keepTopHeader(value.toNativeUtf8(allocator: arena)));
    return res == -9999 ? null : res;
  }

  Map<String, dynamic>? fragmentTricks(String? value) {
    final b = _bindings;
    if (b == null || value == null) return null;
    final raw = _callStrToStr(b.fragmentTricksJson, value);
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? keepOwnDnsBehindExtraSecurity(Map<String, dynamic> own, Map<String, dynamic> merged) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final raw = _readAndFree(
        b.keepOwnDnsJson(
          jsonEncode(own).toNativeUtf8(allocator: arena),
          jsonEncode(merged).toNativeUtf8(allocator: arena),
        ),
      );
      if (raw == null) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    });
  }

  Map<String, dynamic>? mergeOptionsWithProfileOverride(Map<String, dynamic> own, String? profileOverride) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final oPtr = profileOverride == null ? ffi.nullptr : profileOverride.toNativeUtf8(allocator: arena);
      final raw = _readAndFree(b.mergeOptionsWithOverrideJson(jsonEncode(own).toNativeUtf8(allocator: arena), oPtr));
      if (raw == null) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    });
  }

  String? builtinRulePbJson(String shortName, String platform) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) => _readAndFree(
        b.builtinRulePbJson(shortName.toNativeUtf8(allocator: arena), platform.toNativeUtf8(allocator: arena)),
      ),
    );
  }

  String? builtinOfRuleName(String ruleName) =>
      _bindings == null ? null : _callStrToStr(_bindings.builtinOfRuleName, ruleName);

  String? withBuiltinsPbJson(String savedPbJson, String region, String platform) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) => _readAndFree(
        b.withBuiltinsPbJson(
          savedPbJson.toNativeUtf8(allocator: arena),
          region.toNativeUtf8(allocator: arena),
          platform.toNativeUtf8(allocator: arena),
        ),
      ),
    );
  }

  ({String pbJson, int order})? duplicateRulePbJson(String currentPbJson, int listOrder) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using(
      (arena) => _readAndFree(b.duplicateRulePbJson(currentPbJson.toNativeUtf8(allocator: arena), listOrder)),
    );
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (pbJson: map['pb_json'] as String, order: (map['order'] as num).toInt());
  }

  ({bool ok, String configJson, Map<String, Uint8List> resources, String? kind, String? message})?
  snapshotVpnConfiguration({required String configPath, required String workingDir}) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final cpPtr = configPath.toNativeUtf8(allocator: arena);
      final wdPtr = workingDir.toNativeUtf8(allocator: arena);
      return _readAndFree(b.snapshotVpnJson(cpPtr, wdPtr));
    });
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    if (map['ok'] != true) {
      return (
        ok: false,
        configJson: '',
        resources: const <String, Uint8List>{},
        kind: map['kind'] as String?,
        message: map['message'] as String?,
      );
    }
    final resMap = <String, Uint8List>{};
    final rawRes = map['resourcesB64'] as Map<String, dynamic>? ?? const {};
    for (final entry in rawRes.entries) {
      if (entry.value is String) {
        resMap[entry.key] = base64.decode(entry.value as String);
      }
    }
    return (ok: true, configJson: map['configJson'] as String, resources: resMap, kind: null, message: null);
  }

  Map<String, dynamic>? parseConfigOffline({
    required String content,
    bool fullConfig = false,
    bool useXrayWhenPossible = false,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(
      b.parseConfigOfflineJson,
      jsonEncode({
        'content': content,
        'fullConfig': fullConfig,
        'useXrayWhenPossible': useXrayWhenPossible,
      }),
    );
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? stableProxyTags({required String configJson, String? previousConfigJson}) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      final currPtr = configJson.toNativeUtf8(allocator: arena);
      final prevPtr = previousConfigJson == null ? ffi.nullptr : previousConfigJson.toNativeUtf8(allocator: arena);
      return _readAndFree(b.stableProxyTagsJson(currPtr, prevPtr));
    });
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  // --- 4. Profile ---

  String? safeDecodeBase64(String input) => _bindings == null ? null : _callStrToStr(_bindings.safeDecodeBase64, input);
  String? decodeBase64Title(String value) =>
      _bindings == null ? null : _callStrToStr(_bindings.decodeBase64Title, value);
  String? filenameFromContentDisposition(String header) =>
      _bindings == null ? null : _callStrToStr(_bindings.filenameFromContentDisposition, header);

  Map<String, dynamic>? populateHeaders(String content, Map<String, dynamic>? remoteHeaders) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final cPtr = content.toNativeUtf8(allocator: arena);
      final rPtr = remoteHeaders == null ? ffi.nullptr : jsonEncode(remoteHeaders).toNativeUtf8(allocator: arena);
      final raw = _readAndFree(b.populateHeadersJson(cPtr, rPtr));
      if (raw == null) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    });
  }

  ({int upload, int download, int total, int expireSecs})? parseSubscriptionInfo(String subInfoStr) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.parseSubscriptionInfoJson, subInfoStr);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      upload: (map['upload'] as num).toInt(),
      download: (map['download'] as num).toInt(),
      total: (map['total'] as num).toInt(),
      expireSecs: (map['expire_secs'] as num).toInt(),
    );
  }

  String? detectProtocol(String content) => _bindings == null ? null : _callStrToStr(_bindings.detectProtocol, content);

  ({String url, String name})? _decodeLink(String? raw) {
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (url: map['url'] as String, name: map['name'] as String);
  }

  ({String url, String name})? parseLink(String link) =>
      _bindings == null ? null : _decodeLink(_callStrToStr(_bindings.parseLinkJson, link));
  ({String url, String name})? parseSimpleLink(String link) =>
      _bindings == null ? null : _decodeLink(_callStrToStr(_bindings.parseSimpleLinkJson, link));
  ({String url, String name})? parseDeepLink(String link) =>
      _bindings == null ? null : _decodeLink(_callStrToStr(_bindings.parseDeepLinkJson, link));

  String? generateSubShareLink(String url, String? name) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final uPtr = url.toNativeUtf8(allocator: arena);
      final nPtr = name == null ? ffi.nullptr : name.toNativeUtf8(allocator: arena);
      return _readAndFree(b.generateSubShareLink(uPtr, nPtr));
    });
  }

  String? _callBytesToStr(_BytesToStrDart fn, Uint8List bytes) {
    return using((arena) {
      final ptr = arena<ffi.Uint8>(bytes.isEmpty ? 1 : bytes.length);
      if (bytes.isNotEmpty) {
        ptr.asTypedList(bytes.length).setAll(0, bytes);
      }
      return _readAndFree(fn(bytes.isEmpty ? ffi.nullptr : ptr, bytes.length));
    });
  }

  String? decodeTextBytes(Uint8List bytes) =>
      _bindings == null ? null : _callBytesToStr(_bindings.decodeTextBytes, bytes);
  String? readZipText(Uint8List bytes) => _bindings == null ? null : _callBytesToStr(_bindings.readZipText, bytes);

  int? downloadProblemOfStatus(int code) => _bindings == null ? null : _bindings.downloadProblemOfStatus(code);

  int? downloadProblemOfCore(int fetchError, int statusCode) =>
      _bindings == null ? null : _bindings.downloadProblemOfCore(fetchError, statusCode);

  int? downloadProblemMostTelling(List<int> problemIndices) {
    final b = _bindings;
    if (b == null) return null;
    if (problemIndices.isEmpty) return 13;
    return using((arena) {
      final ptr = arena<ffi.Int32>(problemIndices.length);
      for (var i = 0; i < problemIndices.length; i++) {
        ptr[i] = problemIndices[i];
      }
      return b.downloadProblemMostTelling(ptr, problemIndices.length);
    });
  }

  ({bool mayPass, String code, int? failedStop, int side})? downloadProblemMeta(int problemIndex, int? statusCode) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _readAndFree(b.downloadProblemMetaJson(problemIndex, statusCode ?? -1));
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (
      mayPass: map['may_pass'] as bool,
      code: map['code'] as String,
      failedStop: (map['failed_stop'] as num?)?.toInt(),
      side: (map['side'] as num).toInt(),
    );
  }

  String? resolveProfileName({
    String? overrideName,
    String? profileTitleHeader,
    String? contentDispositionHeader,
    String? remoteUrl,
    String? existingLocalName,
    required String tempFilePath,
  }) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      ffi.Pointer<Utf8> optStr(String? s) => s == null ? ffi.nullptr : s.toNativeUtf8(allocator: arena);
      return _readAndFree(
        b.resolveProfileName(
          optStr(overrideName),
          optStr(profileTitleHeader),
          optStr(contentDispositionHeader),
          optStr(remoteUrl),
          optStr(existingLocalName),
          tempFilePath.toNativeUtf8(allocator: arena),
        ),
      );
    });
  }

  int? parseUpdateIntervalHours({String? headerValue, int? overrideHours, required bool isAutoUpdateDisable}) {
    final b = _bindings;
    if (b == null) return null;
    final res = using((arena) {
      final hPtr = headerValue == null ? ffi.nullptr : headerValue.toNativeUtf8(allocator: arena);
      return b.parseUpdateIntervalHours(hPtr, overrideHours != null, overrideHours ?? 0, isAutoUpdateDisable);
    });
    return res > 0 ? res : null;
  }

  Map<String, dynamic>? fetchAndPrepareRemoteAttempt(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.fetchAndPrepareRemoteAttemptJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? finalizeDownloadedRemote(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.finalizeDownloadedRemoteJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? prepareLocalProfile(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.prepareLocalProfileJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  ({String status, String? text, String? error})? expandLinksNative({
    required String text,
    bool decodeBase64First = false,
    String userAgent = '',
    String? hwidBase,
    bool hwidPerHost = true,
    int proxyPort = 0,
    String proxySecret = '',
    int timeoutMs = 15000,
    int cancelTaskId = 0,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'text': text,
      'decodeBase64First': decodeBase64First,
      'userAgent': userAgent,
      if (hwidBase != null) 'hwidBase': hwidBase,
      'hwidPerHost': hwidPerHost,
      'proxyPort': proxyPort,
      'proxySecret': proxySecret,
      'timeoutMs': timeoutMs,
      'cancelTaskId': cancelTaskId,
    });
    final raw = _callStrToStr(b.expandLinksNativeJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (status: map['status'] as String, text: map['text'] as String?, error: map['error'] as String?);
  }

  // --- 5. Diagnostics ---

  String? telegramPayload({
    required String os,
    required String ov,
    required String v,
    required String t,
    String? pm,
    String? l,
    String? a,
  }) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      ffi.Pointer<Utf8> optStr(String? s) => s == null ? ffi.nullptr : s.toNativeUtf8(allocator: arena);
      return _readAndFree(
        b.telegramPayload(
          os.toNativeUtf8(allocator: arena),
          ov.toNativeUtf8(allocator: arena),
          v.toNativeUtf8(allocator: arena),
          t.toNativeUtf8(allocator: arena),
          optStr(pm),
          optStr(l),
          optStr(a),
        ),
      );
    });
  }

  String? windowsVersion(String osVersion) =>
      _bindings == null ? null : _callStrToStr(_bindings.windowsVersion, osVersion);

  (String, String)? linuxDistro(String osRelease) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.linuxDistroJson, osRelease);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return (map['code'] as String, map['version'] as String);
  }

  ({String headline, String text})? crashExcerpt(String content, {required bool findGoMarker}) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final raw = _readAndFree(b.crashExcerptJson(content.toNativeUtf8(allocator: arena), findGoMarker));
      if (raw == null) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return (headline: map['headline'] as String, text: map['text'] as String);
    });
  }

  bool? openLogFile(String path) => _bindings == null ? null : _callStrBool(_bindings.openLogFile, path);

  bool? isLogFileOpen() => _bindings == null ? null : _toBool(_bindings.isLogFileOpen());

  void writeLogLine(String line) {
    final b = _bindings;
    if (b == null) return;
    using((arena) => b.writeLogLine(line.toNativeUtf8(allocator: arena)));
  }

  void closeLogFile() => _bindings?.closeLogFile();

  bool? writeTextToFile(String path, String content) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) =>
          _toBool(b.writeTextToFile(path.toNativeUtf8(allocator: arena), content.toNativeUtf8(allocator: arena))),
    );
  }

  String? originOfStack(String stack, String ownPrefix, String loggerInternals) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) => _readAndFree(
        b.originOfStack(
          stack.toNativeUtf8(allocator: arena),
          ownPrefix.toNativeUtf8(allocator: arena),
          loggerInternals.toNativeUtf8(allocator: arena),
        ),
      ),
    );
  }

  String? ownStackFrames(String stack, String ownPrefix, String loggerInternals, int maxFrames) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) => _readAndFree(
        b.ownStackFrames(
          stack.toNativeUtf8(allocator: arena),
          ownPrefix.toNativeUtf8(allocator: arena),
          loggerInternals.toNativeUtf8(allocator: arena),
          maxFrames,
        ),
      ),
    );
  }

  bool? openAppCrashStore(String workingDir) =>
      _bindings == null ? null : _callStrBool(_bindings.openAppCrashStore, workingDir);

  void recordAppCrash(String kind, String text) {
    final b = _bindings;
    if (b == null) return;
    using((arena) => b.recordAppCrash(kind.toNativeUtf8(allocator: arena), text.toNativeUtf8(allocator: arena)));
  }

  List<String>? listAppCrashFiles(String workingDir) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.listAppCrashFilesJson, workingDir);
    if (raw == null) return null;
    return (jsonDecode(raw) as List<dynamic>).cast<String>();
  }

  List<({String name, String source, String crashedAt})>? listFatalAppCrashReports(String workingDir) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.listFatalAppCrashReportsJson, workingDir);
    if (raw == null) return null;
    return [
      for (final item in jsonDecode(raw) as List<dynamic>)
        if (item is Map<String, dynamic>)
          (name: item['name'] as String, source: item['source'] as String, crashedAt: item['crashed_at'] as String),
    ];
  }

  Map<String, Object?>? scrubPreferences(Map<String, Object?> prefs) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.scrubPreferencesJson, jsonEncode(prefs));
    if (raw == null) return null;
    return (jsonDecode(raw) as Map<String, dynamic>).cast<String, Object?>();
  }

  ({Map<String, List<int>> extraFiles, Map<String, List<int>> genericFiles, int remainingBgZipBudget})?
  assembleDiagnosticsPayload({
    String? description,
    Map<String, Object?>? appInfo,
    required String ringLogsText,
    String? appLogFilePath,
    required String workingDir,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using((arena) {
      ffi.Pointer<Utf8> optStr(String? s) => s == null ? ffi.nullptr : s.toNativeUtf8(allocator: arena);
      return _readAndFree(
        b.assemblePayloadJson(
          optStr(description),
          optStr(appInfo == null ? null : jsonEncode(appInfo)),
          ringLogsText.toNativeUtf8(allocator: arena),
          optStr(appLogFilePath),
          workingDir.toNativeUtf8(allocator: arena),
        ),
      );
    });
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    Map<String, List<int>> decodeFileMap(Map<String, dynamic> b64Map) => {
      for (final MapEntry(:key, :value) in b64Map.entries) key: base64.decode(value as String),
    };
    return (
      extraFiles: decodeFileMap(map['extra_files_b64'] as Map<String, dynamic>),
      genericFiles: decodeFileMap(map['generic_files_b64'] as Map<String, dynamic>),
      remainingBgZipBudget: (map['remaining_bg_zip_budget'] as num).toInt(),
    );
  }

  String? coreCrashHeadline(String output) =>
      _bindings == null ? null : _callStrToStr(_bindings.coreCrashHeadline, output);

  String? coreCrashReasonOf(String crashFilePath, List<String> stderrTail, int startedAtMs) {
    final b = _bindings;
    if (b == null) return null;
    return using(
      (arena) => _readAndFree(
        b.coreCrashReasonOf(
          crashFilePath.toNativeUtf8(allocator: arena),
          stderrTail.join('\n').toNativeUtf8(allocator: arena),
          startedAtMs,
        ),
      ),
    );
  }

  bool? isCoreGoneGrpcError(int grpcCode, String? message) {
    final b = _bindings;
    if (b == null) return null;
    return using((arena) {
      final mPtr = message == null ? ffi.nullptr : message.toNativeUtf8(allocator: arena);
      return _toBool(b.isCoreGoneGrpcError(grpcCode, mPtr));
    });
  }

  String? classifyCoreStartFailure(String message) =>
      _bindings == null ? null : _callStrToStr(_bindings.classifyCoreStartFailure, message);

  List<({String name, String source, String crashedAt, bool isCrash})>? listCoreCrashReports(String workingDir) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.listCoreCrashReportsJson, workingDir);
    if (raw == null) return null;
    return [
      for (final item in jsonDecode(raw) as List<dynamic>)
        if (item is Map<String, dynamic>)
          (
            name: item['name'] as String,
            source: item['source'] as String,
            crashedAt: (item['crashedAt'] ?? item['crashed_at'] ?? '') as String,
            isCrash: (item['isCrash'] ?? item['is_crash'] ?? false) as bool,
          ),
    ];
  }

  ({String path, bool encrypted})? exportDiagnosticsReport({
    required String workingDir,
    required String tempDir,
    String? destinationPath,
    bool unencrypted = false,
    bool inline = false,
    String? publicKey,
    Map<String, List<int>> extraFiles = const {},
    Map<String, List<int>> genericFiles = const {},
    String? mode,
    String? coreVersion,
    String? coreCommit,
    String? coreState,
  }) {
    final b = _bindings;
    if (b == null) return null;
    Map<String, String> encodeMap(Map<String, List<int>> files) => {
      for (final MapEntry(:key, :value) in files.entries) key: base64.encode(value),
    };
    final reqJson = jsonEncode({
      'workingDir': workingDir,
      'tempDir': tempDir,
      if (destinationPath != null) 'destinationPath': destinationPath,
      'unencrypted': unencrypted,
      'inline': inline,
      if (publicKey != null && publicKey.isNotEmpty) 'publicKey': publicKey,
      'extraFilesB64': encodeMap(extraFiles),
      'genericFilesB64': encodeMap(genericFiles),
      if (mode != null) 'mode': mode,
      if (coreVersion != null) 'coreVersion': coreVersion,
      if (coreCommit != null) 'coreCommit': coreCommit,
      if (coreState != null) 'coreState': coreState,
    });
    final raw = _callStrToStr(b.exportDiagnosticsReportJson, reqJson);
    if (raw == null) return null;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    if (map['ok'] != true) {
      throw StateError((map['error'] as String?) ?? 'exportDiagnosticsReport failed');
    }
    return (path: map['path'] as String, encrypted: map['encrypted'] as bool);
  }

  // --- 6. Firewall / KillSwitch ---

  Map<String, dynamic>? firewallStatus({
    required String workingDir,
    bool useAppleNetworkExtension = false,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'workingDir': workingDir,
      'useAppleNetworkExtension': useAppleNetworkExtension,
    });
    final raw = _callStrToStr(b.firewallStatusJson, reqJson);
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? firewallApplyPolicy(Map<String, dynamic> policy) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.firewallApplyPolicyJson, jsonEncode(policy));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? firewallDisable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'workingDir': workingDir,
      'elevateIfNeeded': elevateIfNeeded,
      if (helperBinaryPath != null) 'helperBinaryPath': helperBinaryPath,
    });
    final raw = _callStrToStr(b.firewallDisableJson, reqJson);
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? firewallEmergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) {
    final b = _bindings;
    if (b == null) return null;
    final reqJson = jsonEncode({
      'workingDir': workingDir,
      'elevateIfNeeded': elevateIfNeeded,
      if (helperBinaryPath != null) 'helperBinaryPath': helperBinaryPath,
    });
    final raw = _callStrToStr(b.firewallEmergencyResetJson, reqJson);
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? firewallReconcileStartup(Map<String, dynamic> request) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.firewallReconcileStartupJson, jsonEncode(request));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic>? firewallPreviewRules(Map<String, dynamic> policy) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.firewallPreviewRulesJson, jsonEncode(policy));
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  List<String>? firewallExtractEndpoints(String configJson) {
    final b = _bindings;
    if (b == null) return null;
    final raw = _callStrToStr(b.firewallExtractEndpointsJson, configJson);
    if (raw == null) return null;
    return [for (final item in (jsonDecode(raw) as List<dynamic>)) item as String];
  }

  List<String>? firewallResolveEndpoints(String configJson, {int timeoutMs = 2500}) {
    final b = _bindings;
    if (b == null) return null;
    final raw = using(
      (arena) => _readAndFree(
        b.firewallResolveEndpointsJson(configJson.toNativeUtf8(allocator: arena), timeoutMs),
      ),
    );
    if (raw == null) return null;
    return [for (final item in (jsonDecode(raw) as List<dynamic>)) item as String];
  }

  bool firewallStopDaemon(String workingDir) {
    final b = _bindings;
    if (b == null) return false;
    final raw = _callStrToStr(b.firewallStopDaemonJson, workingDir);
    if (raw == null) return false;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return map['ok'] == true;
  }
}
