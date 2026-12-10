import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/utils/ip_network_utils.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_backup.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubAppDirectories extends AppDirectories {
  _StubAppDirectories(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

void main() {
  group('Unified 3-state Firewall & KillSwitch safeguards', () {
    test('FirewallPreferences.isEnabled and holdToStopActive track mode and holdToStop cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('firewall_reg_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          appDirectoriesProvider.overrideWith(() => _StubAppDirectories(tempDir)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(appDirectoriesProvider, (_, _) {});
      await container.read(appDirectoriesProvider.future);

      expect(container.read(FirewallPreferences.mode), KillSwitchMode.off);
      expect(container.read(FirewallPreferences.isEnabled), isFalse);
      expect(container.read(FirewallPreferences.holdToStop), isTrue);
      expect(container.read(FirewallPreferences.holdToStopActive), isFalse);

      await container.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.soft);
      await container.read(ConfigOptions.region.notifier).update(Region.cn);
      expect(container.read(FirewallPreferences.isEnabled), isTrue);
      expect(container.read(FirewallPreferences.holdToStopActive), isTrue);

      final coreOpts = container.read(ConfigOptions.singboxConfigOptions);
      expect(coreOpts.killSwitch, isTrue);
      expect(coreOpts.strictRoute, isTrue);
      expect(coreOpts.region, Region.other.name);

      await container.read(FirewallPreferences.holdToStop.notifier).update(false);
      expect(container.read(FirewallPreferences.isEnabled), isTrue);
      expect(container.read(FirewallPreferences.holdToStopActive), isFalse);

      await container.read(FirewallPreferences.mode.notifier).update(KillSwitchMode.off);
      expect(container.read(FirewallPreferences.isEnabled), isFalse);
      final offOpts = container.read(ConfigOptions.singboxConfigOptions);
      expect(offOpts.killSwitch, isFalse);
      expect(offOpts.region, Region.cn.name);
    });
  });

  group('BlocklistCacheService reverse index & LRU hygiene', () {
    test('recordDomainIps evicts stale _ipToDomain mappings on IP rotation and domain LRU trim', () {
      final cache = BlocklistCacheService(maxDomains: 2, maxOrgs: 2);
      addTearDown(cache.dispose);

      expect(cache.recordDomainIps('cdn.example.com', ['198.51.100.10', '198.51.100.11']), isTrue);
      expect(cache.lookupDomainForIp('198.51.100.10'), 'cdn.example.com');
      expect(cache.lookupDomainForIp('198.51.100.11'), 'cdn.example.com');

      // Rotate IPs for cdn.example.com -> old IP 198.51.100.10 must be evicted from reverse index.
      expect(cache.recordDomainIps('cdn.example.com', ['198.51.100.11', '198.51.100.12']), isTrue);
      expect(cache.lookupDomainForIp('198.51.100.10'), isNull);
      expect(cache.lookupDomainForIp('198.51.100.11'), 'cdn.example.com');
      expect(cache.lookupDomainForIp('198.51.100.12'), 'cdn.example.com');

      // Exceed maxDomains = 2 -> oldest domain ('cdn.example.com') and its reverse IPs are evicted.
      cache.recordDomainIps('second.example.com', ['203.0.113.1']);
      cache.recordDomainIps('third.example.com', ['203.0.113.2']);
      expect(cache.cachedDomainCount, 2);
      expect(cache.lookupDomainForIp('198.51.100.11'), isNull);
      expect(cache.lookupDomainForIp('203.0.113.2'), 'third.example.com');
    });

    test('serialized disk persistence writes valid JSON without race corruption', () async {
      final dir = await Directory.systemTemp.createTemp('blocklist_cache_test_');
      addTearDown(() => dir.delete(recursive: true));
      final cacheFile = File('${dir.path}/blocklist_cache.json');
      final cache = BlocklistCacheService(file: cacheFile);
      addTearDown(cache.dispose);

      cache.recordDomainIps('a.example.com', ['203.0.113.10']);
      cache.recordAsnPrefixes(rawAsn: 'AS13335', rawCidrs: ['104.16.0.0/13'], org: 'Cloudflare');
      await Future.wait([cache.flushToDisk(), cache.flushToDisk(), cache.flushToDisk()]);

      expect(cacheFile.existsSync(), isTrue);
      final reloaded = BlocklistCacheService(file: cacheFile);
      addTearDown(reloaded.dispose);
      expect(reloaded.lookupDomainForIp('203.0.113.10'), 'a.example.com');
      expect(reloaded.getAsnPrefixes('AS13335')?.cidrs, ['104.16.0.0/13']);
    });
  });

  group('IPv6 FakeIP & AppList backup JSON encoding', () {
    test('isFakeIp detects IPv4 198.18.0.0/15 and IPv6 fc00::/18 accurately', () {
      expect(isFakeIp('198.18.0.1'), isTrue);
      expect(isFakeIp('198.19.255.254'), isTrue);
      expect(isFakeIp('198.20.0.1'), isFalse);
      expect(isFakeIp('fc00::1'), isTrue);
      expect(isFakeIp('fc00:3fff:ffff:ffff::1'), isTrue);
      expect(isFakeIp('fc00:4000::1'), isFalse);
      expect(isFakeIp('fd00::1'), isFalse);
    });

    test('PerAppProxyBackup JSON export produces single-encoded JSON object parseable by fromJson', () {
      const backup = PerAppProxyBackup(
        include: PerAppProxyBackupMode(selected: ['org.example.alpha']),
        exclude: PerAppProxyBackupMode(selected: ['org.example.beta'], deselected: ['org.example.gamma']),
      );
      final encoded = const JsonEncoder.withIndent('  ').convert(backup.toJson());
      final rawDecoded = jsonDecode(encoded);
      expect(rawDecoded, isA<Map<String, dynamic>>());
      final roundTripped = PerAppProxyBackup.fromJson((rawDecoded as Map).cast());
      expect(roundTripped.include.selected, ['org.example.alpha']);
      expect(roundTripped.exclude.selected, ['org.example.beta']);
      expect(roundTripped.exclude.deselected, ['org.example.gamma']);
    });
  });
}
