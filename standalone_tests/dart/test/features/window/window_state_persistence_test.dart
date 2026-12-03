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
  const screenChannel = MethodChannel('dev.leanflutter.plugins/screen_retriever');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late bool isMaximized;
  late Rect bounds;
  late List<String> channelCalls;
  late List<MethodCall> recordedWindowCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    isMaximized = false;
    bounds = const Rect.fromLTWH(100, 120, 900, 650);
    channelCalls = [];
    recordedWindowCalls = [];

    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      channelCalls.add(call.method);
      recordedWindowCalls.add(call);
      switch (call.method) {
        case 'isMaximized':
          return isMaximized;
        case 'getBounds':
          return {'x': bounds.left, 'y': bounds.top, 'width': bounds.width, 'height': bounds.height};
        default:
          return true;
      }
    });

    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      const mockDisplay = {
        'id': '1',
        'name': 'Built-in Retina Display',
        'size': {'width': 1440.0, 'height': 900.0},
        'visiblePosition': {'dx': 0.0, 'dy': 25.0},
        'visibleSize': {'width': 1440.0, 'height': 875.0},
        'scaleFactor': 2.0,
      };
      if (call.method == 'getAllDisplays') {
        return {'displays': [mockDisplay]};
      }
      if (call.method == 'getPrimaryDisplay') {
        return mockDisplay;
      }
      if (call.method == 'getCursorScreenPoint') {
        return {'dx': 720.0, 'dy': 450.0};
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(windowChannel, null);
    messenger.setMockMethodCallHandler(screenChannel, null);
  });

  test('default window size is compact 780x560 and legacy oversized cache is reset', () async {
    expect(defaultWindowSize, const Size(780, 560));
    expect(minimumWindowSize, const Size(368, 500));

    // Simulate legacy oversized cache from older versions.
    SharedPreferences.setMockInitialValues({
      'window_size': '1400.0,880.0',
      'window_position': '0.0,0.0',
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);

    expect(container.read(Preferences.windowSize), const Size(780, 560));
    expect(container.read(Preferences.windowPosition), isNull);
  });

  test('clampStartupWindowSize remembers user size within 75% and clamps oversized windows', () {
    const visibleDisplay = Size(1440, 880);

    // Default 780x560 passes through unchanged.
    expect(clampStartupWindowSize(const Size(780, 560), visibleDisplay), const Size(780, 560));

    // User-resized 960x620 (< 75% = 1080x660) is preserved.
    expect(clampStartupWindowSize(const Size(960, 620), visibleDisplay), const Size(960, 620));

    // Oversized 1360x850 is clamped to 75% of visible display (1080x660).
    expect(clampStartupWindowSize(const Size(1360, 850), visibleDisplay), const Size(1080, 660));

    // Undersized values never drop below minimumWindowSize (368x500).
    expect(clampStartupWindowSize(const Size(280, 400), visibleDisplay), const Size(368, 500));
  });

  test('initWindowState clamps oversized saved size to <=75% and does not auto-maximize', () async {
    SharedPreferences.setMockInitialValues({
      'window_size_v2': '1400.0,860.0',
      'window_maximized': true,
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);

    // Wait for WindowNotifier.build() -> initWindowState() to finish on desktop.
    await container.read(windowNotifierProvider.future);

    expect(container.read(Preferences.windowMaximized), isFalse);
    // 75% of 1440 x 875 = 1080 x 656.
    expect(container.read(Preferences.windowSize), const Size(1080, 656));
    expect(channelCalls, isNot(contains('maximize')));
    final setSizeCall = recordedWindowCalls
        .where((c) => c.method == 'setBounds' && (c.arguments as Map)['width'] != null)
        .firstOrNull;
    expect(setSizeCall, isNotNull);
    final args = setSizeCall!.arguments as Map<dynamic, dynamic>;
    expect(args['width'], 1080.0);
    expect(args['height'], 656.0);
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
