import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcommon/common.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/hiddifycore/init_signal.dart';
import 'package:hiddify/singbox/model/core_status.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Server server;
  late _FakeCoreService fakeRpc;
  late ClientChannel channel;
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('hiddify-core-service-test-');
    fakeRpc = _FakeCoreService();
    server = Server.create(services: [fakeRpc]);
    await server.serve(address: '127.0.0.1', port: 0);
    channel = ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
  });

  tearDown(() async {
    fakeRpc.closeStreams();
    await channel.shutdown();
    await server.shutdown();
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  Future<(ProviderContainer, _FakeManagedCoreInterface, HiddifyCoreService)> makeService() async {
    final fakeCore = _FakeManagedCoreInterface(CoreClient(channel));
    final container = ProviderContainer(
      overrides: [
        appDirectoriesProvider.overrideWith(() => _FakeAppDirectories(tempDir)),
        hiddifyCoreServiceProvider.overrideWith((ref) => HiddifyCoreService(ref, coreOverride: fakeCore)),
      ],
    );
    await container.read(sharedPreferencesProvider.future);
    await container.read(appDirectoriesProvider.future);
    final service = container.read(hiddifyCoreServiceProvider);
    return (container, fakeCore, service);
  }

  test('watchStatus deduplicates identical consecutive CoreStatus events', () async {
    final (container, fakeCore, service) = await makeService();
    addTearDown(() async {
      await service.closeFront();
      await fakeCore.dispose();
      container.dispose();
    });

    final received = <CoreStatus>[];
    final sub = service.watchStatus().listen(received.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    service.statusController.add(const CoreStatus.stopped());
    service.statusController.add(const CoreStatus.stopped());
    service.statusController.add(const CoreStatus.starting());
    service.statusController.add(const CoreStatus.starting());
    service.statusController.add(const CoreStatus.waiting());
    service.statusController.add(const CoreStatus.waiting());
    service.statusController.add(const CoreStatus.started());
    service.statusController.add(const CoreStatus.started());
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(received, [
      const CoreStatus.stopped(),
      const CoreStatus.starting(),
      const CoreStatus.waiting(),
      const CoreStatus.started(),
    ]);
  });

  test('managed start triggers coreRestartSignal once even when startManaged fires clientChanges', () async {
    final (container, fakeCore, service) = await makeService();
    addTearDown(() async {
      await service.closeFront();
      await fakeCore.dispose();
      container.dispose();
    });

    final restartEvents = <int>[];
    container.listen<int>(coreRestartSignalProvider, (_, next) => restartEvents.add(next));

    await service.init();
    restartEvents.clear();

    final result = await service.start('profile.json', 'Test', false).run();
    expect(result.isRight(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // start() fires restart once; the clientChanges event emitted inside startManaged() is suppressed.
    expect(restartEvents.length, 1);

    // Later clientChanges outside startManaged() still propagate normally.
    fakeCore.emitClientChange();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(restartEvents.length, 2);
  });
}

class _FakeManagedCoreInterface extends CoreInterface {
  _FakeManagedCoreInterface(CoreClient client) {
    fgClient = client;
    bgClient = client;
  }

  final _status = StreamController<CoreStatus>.broadcast();
  final _clientChanges = StreamController<void>.broadcast();

  @override
  bool get managesLifecycle => true;

  @override
  Stream<CoreStatus> get managedStatus => _status.stream;

  @override
  Stream<void> get clientChanges => _clientChanges.stream;

  void emitClientChange() => _clientChanges.add(null);

  @override
  Future<void> startManaged(String path, String name, bool disableMemoryLimit) async {
    _status.add(const CoreStatus.starting());
    _status.add(const CoreStatus.started());
    _clientChanges.add(null);
  }

  @override
  Future<void> dispose() async {
    await _status.close();
    await _clientChanges.close();
  }
}

class _FakeAppDirectories extends AppDirectories {
  _FakeAppDirectories(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _FakeCoreService extends Service {
  _FakeCoreService() {
    $addMethod(
      ServiceMethod<LogRequest, LogMessage>(
        'LogListener',
        _logListener,
        false,
        true,
        LogRequest.fromBuffer,
        (response) => response.writeToBuffer(),
      ),
    );
    $addMethod(
      ServiceMethod<Empty, CoreInfoResponse>(
        'CoreInfoListener',
        _coreInfoListener,
        false,
        true,
        Empty.fromBuffer,
        (response) => response.writeToBuffer(),
      ),
    );
  }

  final _closed = Completer<void>();

  void closeStreams() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  String get $name => 'hcore.Core';

  Stream<LogMessage> _logListener(ServiceCall call, Future<LogRequest> request) async* {
    await request;
    await _closed.future;
  }

  Stream<CoreInfoResponse> _coreInfoListener(ServiceCall call, Future<Empty> request) async* {
    await request;
    yield CoreInfoResponse(coreState: CoreStates.WAITING);
    await _closed.future;
  }
}
