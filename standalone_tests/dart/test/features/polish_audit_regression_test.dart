import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/firewall/model/timed_domain_bypass.dart';
import 'package:hiddify/features/firewall/notifier/timed_domain_bypass_notifier.dart';
import 'package:hiddify/features/profile/model/profile_protection.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/route_rules/notifier/rules_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubAppDirectories extends AppDirectories {
  _StubAppDirectories(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _FixedConnectionNotifier extends ConnectionNotifier {
  _FixedConnectionNotifier(this._status);
  ConnectionStatus _status;

  void setStatus(ConnectionStatus next) {
    _status = next;
    state = AsyncData(next);
  }

  @override
  Stream<ConnectionStatus> build() => Stream.value(_status);
}

class _FixedMainOutbounds extends MainOutboundsNotifier {
  _FixedMainOutbounds(this._list);
  final OutboundGroupList _list;

  @override
  Stream<OutboundGroupList> build() {
    final running = ref.watch(serviceRunningProvider);
    return Stream.value(running ? _list : OutboundGroupList());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? clipboardBuffer;
  setUp(() {
    clipboardBuffer = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<dynamic, dynamic>;
          clipboardBuffer = args['text'] as String?;
          return null;
        }
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': clipboardBuffer};
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });

  test('BlocklistCacheService.observeLiveDomainIp preserves multi-IP CDN entries without clobbering', () async {
    final tempDir = await Directory.systemTemp.createTemp('blocklist_live_ip_test_');
    addTearDown(() => tempDir.delete(recursive: true));

    final cache = BlocklistCacheService(file: File('${tempDir.path}/cache.json'));
    addTearDown(cache.dispose);

    expect(cache.recordDomainIps('cdn.example.com', const ['203.0.113.1', '203.0.113.2']), isTrue);

    // Observing an already-known IP returns false (no redundant dirty write) and keeps set intact.
    expect(cache.observeLiveDomainIp('cdn.example.com', '203.0.113.1'), isFalse);
    expect(cache.lookupIpsForDomain('cdn.example.com'), ['203.0.113.1', '203.0.113.2']);

    // Observing a new edge IP prepends/merges rather than overwriting prior DoH IPs.
    expect(cache.observeLiveDomainIp('cdn.example.com', '203.0.113.3'), isTrue);
    expect(
      cache.lookupIpsForDomain('cdn.example.com'),
      unorderedEquals(['203.0.113.1', '203.0.113.2', '203.0.113.3']),
    );
    expect(cache.lookupDomainForIp('203.0.113.2'), 'cdn.example.com');
    expect(cache.lookupDomainForIp('203.0.113.3'), 'cdn.example.com');
  });

  test('protectionOfContent recognizes both _hiddify_enc_header and legacy _enc field encryption headers', () {
    expect(
      protectionOfContent('{"_hiddify_enc_header":"v1","outbounds":[{"tag":"n1","server":"enc:abc"}]}'),
      ProfileProtection.fields,
    );
    expect(
      protectionOfContent('{"_enc":"v1","outbounds":[{"tag":"n1","server":"enc:abc"}]}'),
      ProfileProtection.fields,
    );
    expect(
      protectionOfContent('henc://ciphertext'),
      ProfileProtection.full,
    );
    expect(
      protectionOfContent('{"outbounds":[{"tag":"n1","server":"1.2.3.4"}]}'),
      ProfileProtection.none,
    );
  });

  test('ConfigOptionNotifier exports raw user preferences under active Firewall and imports bool block-quic & port 0', () async {
    final tempDir = await Directory.systemTemp.createTemp('config_export_import_test_');
    addTearDown(() => tempDir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
        connectionNotifierProvider.overrideWith(() => _FixedConnectionNotifier(const Disconnected())),
      ],
    );
    addTearDown(container.dispose);
    container.listen(appDirectoriesProvider, (_, _) {});
    container.listen(translationsProvider, (_, _) {});
    container.listen(rulesNotifierProvider, (_, _) {});
    await container.read(appDirectoriesProvider.future);
    await container.read(translationsProvider.future);

    // User sets region = cn, strictRoute = false, serviceMode = systemProxy, then turns Firewall ON.
    await container.read(ConfigOptions.region.notifier).update(Region.cn);
    await container.read(ConfigOptions.strictRoute.notifier).update(false);
    await container.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.systemProxy);
    await container.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.strict);

    // Core options apply withKillSwitch, while rawSingboxConfigOptions preserves user's real preferences.
    final coreOpts = container.read(ConfigOptions.singboxConfigOptions);
    expect(coreOpts.region, Region.other.name);
    expect(coreOpts.strictRoute, isTrue);

    final exportedOk = await container.read(configOptionNotifierProvider.notifier).exportJsonClipboard();
    expect(exportedOk, isTrue);
    expect(clipboardBuffer, isNotNull);
    final exported = jsonDecode(clipboardBuffer!) as Map<String, dynamic>;
    expect(exported['region'], 'cn');
    expect(exported['strict-route'], isFalse);
    expect(exported['service-mode'], ServiceMode.systemProxy.key);
    expect(exported.containsKey('url-test-interval'), isFalse);
    expect(exported.containsKey('upload-test-size'), isTrue);
    expect(exported.containsKey('upload-test-limit'), isTrue);
    expect(exported.containsKey('speed-test-direction'), isTrue);

    // Import JSON with boolean block-quic, unblocker.warp.clean-port: 0, and null scanner reset.
    await container.read(ConfigOptions.unblockerWarpPort.notifier).update(2408);
    await container.read(ConfigOptions.unblockerWarpScanner.notifier).updateRaw('{"max-rtt":150}');
    clipboardBuffer = jsonEncode({
      'block-quic': true,
      'unblocker': {
        'warp': {
          'clean-port': 0,
          'scanner': null,
        },
      },
    });
    final ok = await container.read(configOptionNotifierProvider.notifier).importFromClipboard();
    expect(ok, isTrue);
    expect(container.read(ConfigOptions.blockQuic), BlockQuicMode.on);
    expect(container.read(ConfigOptions.unblockerWarpPort), 0);
    expect(container.read(ConfigOptions.unblockerWarpScanner).maxRtt, 0);

    // Export and re-import remembered timed bypass domains via options.json payload.
    await container.read(timedDomainHistoryProvider.notifier).record(
      domain: 'github.com',
      includeSubdomains: true,
      duration: TimedBypassDuration.hour1.duration,
    );
    expect(await container.read(configOptionNotifierProvider.notifier).exportJsonClipboard(), isTrue);
    final exportedWithDomains = jsonDecode(clipboardBuffer!) as Map<String, dynamic>;
    final exportedDomains = (exportedWithDomains['firewall-timed-domains'] as List).cast<Map<String, dynamic>>();
    expect(exportedDomains.single['domain'], 'github.com');
    expect(exportedDomains.single['includeSubdomains'], isTrue);
    expect(exportedDomains.single['lastDurationSeconds'], TimedBypassDuration.hour1.duration.inSeconds);

    await container.read(timedDomainHistoryProvider.notifier).remove('github.com');
    expect(container.read(timedDomainHistoryProvider), isEmpty);
    expect(await container.read(configOptionNotifierProvider.notifier).importFromClipboard(), isTrue);
    final restored = container.read(timedDomainHistoryProvider);
    expect(restored.single.domain, 'github.com');
    expect(restored.single.includeSubdomains, isTrue);
    expect(restored.single.lastDurationPreset, TimedBypassDuration.hour1);
    expect(container.read(timedDomainBypassProvider), isEmpty);
  });

  test('RulesNotifier deep-link Base64 roundtrip preserves payloads containing + characters', () async {
    final tempDir = await Directory.systemTemp.createTemp('rules_b64_test_');
    addTearDown(() => tempDir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        translationsProvider.overrideWith((_) => AppLocale.en.build()),
      ],
    );
    addTearDown(container.dispose);
    container.listen(appDirectoriesProvider, (_, _) {});
    container.listen(translationsProvider, (_, _) {});
    container.listen(rulesNotifierProvider, (_, _) {});
    await container.read(appDirectoriesProvider.future);
    await container.read(translationsProvider.future);

    final customRule = Rule(
      listOrder: 0,
      enabled: true,
      name: 'Plus>Test?Rule~12345',
      outbound: Outbound.block,
      domains: ['example.org', 'sub.example.org'],
    );
    await container.read(rulesNotifierProvider.notifier).addRule(customRule);
    final exportedOk = await container.read(rulesNotifierProvider.notifier).exportJsonToClipboard();
    expect(exportedOk, isTrue);
    expect(clipboardBuffer, isNotNull);
    final exportedUri = Uri.parse(clipboardBuffer!);
    final queryParam = exportedUri.queryParameters['routeRule']!;

    await container.read(rulesNotifierProvider.notifier).resetRules();
    expect(container.read(rulesNotifierProvider).any((r) => r.name == 'Plus>Test?Rule~12345'), isFalse);

    // 1. Verify full exportJsonToClipboard -> importRulesFromClipboard roundtrip
    expect(await container.read(rulesNotifierProvider.notifier).importRulesFromClipboard(), isTrue);
    expect(container.read(rulesNotifierProvider).any((r) => r.name == 'Plus>Test?Rule~12345'), isTrue);

    // 2. Also verify legacy unencoded '+' turned into space ' ' by URI query parser still decodes cleanly!
    await container.read(rulesNotifierProvider.notifier).resetRules();
    final corruptedWithSpaces = queryParam.replaceAll('+', ' ');
    await container.read(rulesNotifierProvider.notifier).importRules(corruptedWithSpaces);
    final imported = container.read(rulesNotifierProvider);
    expect(imported.any((r) => r.name == 'Plus>Test?Rule~12345'), isTrue);
  });

  test('effectiveChainStatusProvider reflects profile-overridden chainStatus while connected and resets on stop', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final connNotifier = _FixedConnectionNotifier(const Connected());
    final outbounds = OutboundGroupList(
      items: [
        OutboundGroup(
          tag: 'select',
          selected: 'DE-1',
          items: [OutboundInfo(tag: 'DE-1', urlTestDelay: 42)],
        ),
      ],
      chainHop: OutboundInfo(tag: 'warp-hop', urlTestDelay: 65),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
        connectionNotifierProvider.overrideWith(() => connNotifier),
        mainOutboundsNotifierProvider.overrideWith(() => _FixedMainOutbounds(outbounds)),
      ],
    );
    addTearDown(container.dispose);

    container.listen(connectionNotifierProvider, (_, _) {});
    container.listen(mainOutboundsNotifierProvider, (_, _) {});
    await pumpEventQueue();

    // Active chainHop while connected resolves to extraSecurity even before runtimeChainStatusProvider is set.
    expect(container.read(ConfigOptions.chainStatus), ChainStatus.off);
    expect(container.read(effectiveChainStatusProvider), ChainStatus.extraSecurity);

    container.read(runtimeChainStatusProvider.notifier).apply(ChainStatus.unblocker);
    expect(container.read(effectiveChainStatusProvider), ChainStatus.unblocker);

    // Clearing runtimeChainStatusProvider and disconnecting reverts to user's ConfigOptions.chainStatus (off).
    container.read(runtimeChainStatusProvider.notifier).apply(null);
    expect(container.read(effectiveChainStatusProvider), ChainStatus.extraSecurity);
    connNotifier.setStatus(const Disconnected());
    await pumpEventQueue();
    expect(container.read(effectiveChainStatusProvider), ChainStatus.off);
  });
}
