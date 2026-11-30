import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/window/notifier/window_notifier.dart';
import 'package:hiddify/features/window/widget/window_wrapper.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const windowChannel = MethodChannel('window_manager');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late bool isMaximized;
  late Rect bounds;
  late List<String> channelCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    isMaximized = false;
    bounds = const Rect.fromLTWH(100, 120, 900, 650);
    channelCalls = [];

    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      channelCalls.add(call.method);
      switch (call.method) {
        case 'isMaximized':
          return isMaximized;
        case 'getBounds':
          return {'x': bounds.left, 'y': bounds.top, 'width': bounds.width, 'height': bounds.height};
        default:
          return null;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(windowChannel, null);
  });

  test('saveWindowState skips writing unchanged window preferences', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);

    var maximizedWrites = 0;
    var sizeWrites = 0;
    var positionWrites = 0;
    container.listen(Preferences.windowMaximized, (_, _) => maximizedWrites++);
    container.listen(Preferences.windowSize, (_, _) => sizeWrites++);
    container.listen(Preferences.windowPosition, (_, _) => positionWrites++);

    // First save writes size and position (windowMaximized is already false).
    await container.read(windowNotifierProvider.notifier).saveWindowState();
    expect(maximizedWrites, 0);
    expect(sizeWrites, 1);
    expect(positionWrites, 1);

    // Moving without resizing only updates position.
    bounds = const Rect.fromLTWH(240, 180, 900, 650);
    await container.read(windowNotifierProvider.notifier).saveWindowState();
    expect(maximizedWrites, 0);
    expect(sizeWrites, 1);
    expect(positionWrites, 2);

    // Saving again with identical bounds writes nothing.
    await container.read(windowNotifierProvider.notifier).saveWindowState();
    expect(maximizedWrites, 0);
    expect(sizeWrites, 1);
    expect(positionWrites, 2);
  });

  testWidgets('WindowWrapper debounces rapid move/resize events into a single save', (tester) async {
    final fakeNotifier = _RecordingWindowNotifier();
    final container = ProviderContainer(overrides: [windowNotifierProvider.overrideWith(() => fakeNotifier)]);
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: WindowWrapper(SizedBox.shrink())),
      ),
    );
    await tester.pump();

    Future<void> emitWindowEvent(String eventName) async {
      await messenger.handlePlatformMessage(
        windowChannel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall('onEvent', {'eventName': eventName})),
        (_) {},
      );
    }

    for (var i = 0; i < 6; i++) {
      await emitWindowEvent('moved');
      await tester.pump(const Duration(milliseconds: 50));
    }
    await emitWindowEvent('resized');
    // Not enough time elapsed since the last event.
    await tester.pump(const Duration(milliseconds: 150));
    expect(fakeNotifier.saveCalls, 0);

    // Once the debounce window expires, exactly one save runs.
    await tester.pump(windowStateSaveDebounce);
    expect(fakeNotifier.saveCalls, 1);

    // Maximize cancels pending debounce and saves immediately.
    await emitWindowEvent('moved');
    await emitWindowEvent('maximize');
    await tester.pump();
    expect(fakeNotifier.saveCalls, 2);

    // No extra delayed save after debounce window passes.
    await tester.pump(windowStateSaveDebounce);
    expect(fakeNotifier.saveCalls, 2);
  });
}

class _RecordingWindowNotifier extends WindowNotifier {
  int saveCalls = 0;

  @override
  Future<void> build() async {}

  @override
  Future<void> saveWindowState() async {
    saveCalls++;
  }

  @override
  Future<void> hide() async {}
}
