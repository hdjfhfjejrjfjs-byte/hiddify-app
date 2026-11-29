import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:hiddify/core/http_client/native_http_client.dart';
import 'package:hiddify/features/profile/data/profile_parser.dart';
import 'package:hiddify/features/proxy/data/proxy_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcommon/common.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final _coreServiceProvider = Provider<HiddifyCoreService>((ref) => HiddifyCoreService(ref));

class _ParseStubService extends Service {
  _ParseStubService() {
    $addMethod(
      ServiceMethod<ParseRequest, ParseResponse>(
        'Parse',
        _parse,
        false,
        false,
        ParseRequest.fromBuffer,
        (response) => response.writeToBuffer(),
      ),
    );
  }

  ParseRequest? lastRequest;

  @override
  String get $name => 'hcore.Core';

  Future<ParseResponse> _parse(ServiceCall call, Future<ParseRequest> request) async {
    final req = await request;
    lastRequest = req;
    final body = req.content.isNotEmpty
        ? req.content
        : (req.tempPath.isNotEmpty && File(req.tempPath).existsSync())
        ? await File(req.tempPath).readAsString()
        : '{}';
    if (req.configPath.isNotEmpty && req.tempPath.isNotEmpty) {
      await File(req.configPath).writeAsString(body);
    }
    return ParseResponse(responseCode: ResponseCode.OK, content: body);
  }
}

void main() {
  late Directory tempDir;
  late Server server;
  late ClientChannel channel;
  late _ParseStubService parseStub;
  late ProviderContainer container;
  late HiddifyCoreService coreService;
  late NativeHttpClient httpClient;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('isolate_sendable_regression_');
    parseStub = _ParseStubService();
    server = Server.create(services: [parseStub]);
    await server.serve(address: '127.0.0.1', port: 0);
    channel = ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    container = ProviderContainer();
    coreService = container.read(_coreServiceProvider);
    coreService.core.fgClient = CoreClient(channel);
    coreService.core.bgClient = CoreClient(channel);
    httpClient = NativeHttpClient(
      timeout: const Duration(seconds: 3),
      userAgent: 'HiddifyTest/1.0',
      debug: false,
    );
  });

  tearDown(() async {
    container.dispose();
    await channel.shutdown();
    await server.shutdown();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'adding and validating a trojan:// profile on real HiddifyCoreService does not capture BehaviorSubject',
    () async {
      const trojanUri = 'trojan://s3cr3tPass@example.com:443?security=tls&sni=example.com&type=tcp#TrojanEdge';
      final tempPath = '${tempDir.path}/temp_trojan.json';
      final configPath = '${tempDir.path}/trojan.json';
      await File(tempPath).writeAsString(trojanUri);

      final parser = ProfileParser.native(httpClient: httpClient);
      final addRes = await parser
          .addLocal(
            id: 'trojan-1',
            content: trojanUri,
            tempFilePath: tempPath,
            userOverride: null,
          )
          .run();
      expect(addRes.isRight(), isTrue, reason: 'addLocal failed: $addRes');

      final validateRes = await coreService.validateConfigByPath(configPath, tempPath, false).run();
      expect(validateRes.isRight(), isTrue, reason: 'validateConfigByPath failed: $validateRes');

      final savedJson = jsonDecode(await File(configPath).readAsString()) as Map<String, dynamic>;
      final outbounds = savedJson['outbounds'] as List<dynamic>;
      expect(
        outbounds.any((o) => o is Map<String, dynamic> && o['type'] == 'trojan' && o['server'] == 'example.com'),
        isTrue,
      );

      // Re-validating with an existing destination config also exercises stableProxyTags inside the isolate.
      await File(tempPath).writeAsString(trojanUri);
      final revalidateRes = await coreService.validateConfigByPath(configPath, tempPath, false).run();
      expect(revalidateRes.isRight(), isTrue, reason: 'revalidate failed: $revalidateRes');

      final fullRes = await coreService.generateFullConfigByPath(configPath).run();
      expect(fullRes.isRight(), isTrue, reason: 'generateFullConfigByPath failed: $fullRes');
    },
  );

  test(
    'ProxyRepositoryImpl.getCurrentIpInfo on real HiddifyCoreService + NativeCancelToken does not capture unsendables',
    () async {
      final ipServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => ipServer.close(force: true));
      ipServer.listen((req) async {
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ip":"198.51.100.7","country_code":"US"}');
        await req.response.close();
      });

      final repo = ProxyRepositoryImpl(singbox: coreService, client: httpClient);
      final token = NativeCancelToken();
      final res = await repo
          .getCurrentIpInfo(token, customIpInfoUrl: 'http://127.0.0.1:${ipServer.port}/ip')
          .run();
      expect(res.isRight(), isTrue, reason: 'getCurrentIpInfo failed: $res');
      final info = res.getOrElse((f) => throw StateError('unexpected left: $f'));
      expect(info.ip, '198.51.100.7');
      expect(info.countryCode, 'US');
    },
  );
}
