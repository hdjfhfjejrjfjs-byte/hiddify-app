import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/directories.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/blocklist/widget/blocklist_page.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/firewall/data/firewall_repository.dart';
import 'package:hiddify/features/firewall/model/firewall_models.dart';
import 'package:hiddify/features/home/data/clash_connections_client.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/notifier/quick_ip_blocklist_controller.dart';
import 'package:hiddify/features/home/widget/live_map_controls.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Global Blocklist parsing, normalization & guardrails', () {
    test('parses IP, CIDR, exact domain, wildcard suffix, leading-dot suffix, and URLs', () {
      final ipRes = parseBlocklistInput('203.0.113.42');
      expect(ipRes.isValid, isTrue);
      expect(ipRes.parsed!.kind, BlocklistEntryKind.ip);
      expect(ipRes.parsed!.value, '203.0.113.42/32');

      final mappedRes = parseBlocklistInput('::ffff:198.51.100.7');
      expect(mappedRes.isValid, isTrue);
      expect(mappedRes.parsed!.kind, BlocklistEntryKind.ip);
      expect(mappedRes.parsed!.value, '198.51.100.7/32');

      final cidrRes = parseBlocklistInput('198.51.100.55/24');
      expect(cidrRes.isValid, isTrue);
      expect(cidrRes.parsed!.kind, BlocklistEntryKind.cidr);
      expect(cidrRes.parsed!.value, '198.51.100.0/24');

      final domRes = parseBlocklistInput('https://ADS.Example.COM:443/pixel.gif');
      expect(domRes.isValid, isTrue);
      expect(domRes.parsed!.kind, BlocklistEntryKind.domain);
      expect(domRes.parsed!.value, 'ads.example.com');

      final wildRes = parseBlocklistInput('*.Tracker.Org');
      expect(wildRes.isValid, isTrue);
      expect(wildRes.parsed!.kind, BlocklistEntryKind.domainSuffix);
      expect(wildRes.parsed!.value, 'tracker.org');

      final dotRes = parseBlocklistInput('.subonly.example.net');
      expect(dotRes.isValid, isTrue);
      expect(dotRes.parsed!.kind, BlocklistEntryKind.domainSuffix);
      expect(dotRes.parsed!.value, '.subonly.example.net');
    });

    test('rejects FakeIP, loopback, unspecified, and /0 prefixes', () {
      expect(parseBlocklistInput('198.18.0.42').issue, BlocklistValidationIssue.fakeIp);
      expect(parseBlocklistInput('fc00::1234').issue, BlocklistValidationIssue.fakeIp);
      expect(parseBlocklistInput('127.0.0.1').issue, BlocklistValidationIssue.loopbackOrUnspecified);
      expect(parseBlocklistInput('127.0.0.0/8').issue, BlocklistValidationIssue.loopbackOrUnspecified);
      expect(parseBlocklistInput('::1').issue, BlocklistValidationIssue.loopbackOrUnspecified);
      expect(parseBlocklistInput('0.0.0.0').issue, BlocklistValidationIssue.loopbackOrUnspecified);
      expect(parseBlocklistInput('0.0.0.0/0').issue, BlocklistValidationIssue.loopbackOrUnspecified);
      expect(parseBlocklistInput('not-a-domain').issue, BlocklistValidationIssue.invalidFormat);
    });

    test('self-lockout guardrails catch active proxy IPs, DNS IPs, covering CIDRs, and proxy domains', () {
      final proxySubnet = parseBlocklistInput('198.51.100.0/24').parsed!;
      final lockout1 = checkSelfLockout(
        parsed: proxySubnet,
        protectedProxyIps: const {'198.51.100.77'},
      );
      expect(lockout1.issue, BlocklistValidationIssue.protectedProxyServer);
      expect(lockout1.conflictTarget, '198.51.100.77');

      final dnsSubnet = parseBlocklistInput('8.8.8.0/24').parsed!;
      final lockout2 = checkSelfLockout(
        parsed: dnsSubnet,
        protectedDnsIps: const {'8.8.8.8'},
      );
      expect(lockout2.issue, BlocklistValidationIssue.protectedDnsServer);
      expect(lockout2.conflictTarget, '8.8.8.8');

      final proxySuffix = parseBlocklistInput('*.myvpn.example').parsed!;
      final lockout3 = checkSelfLockout(
        parsed: proxySuffix,
        protectedProxyDomains: const {'edge-us.myvpn.example'},
      );
      expect(lockout3.issue, BlocklistValidationIssue.protectedProxyServer);
      expect(lockout3.conflictTarget, 'edge-us.myvpn.example');
    });

    test('extractRegistrableDomain and toSubnetCidr produce clean quick-block targets', () {
      expect(extractRegistrableDomain('api.v2.doubleclick.net'), 'doubleclick.net');
      expect(extractRegistrableDomain('cdn.news.bbc.co.uk'), 'bbc.co.uk');
      expect(extractRegistrableDomain('img.static.example.com.cn'), 'example.com.cn');
      expect(extractRegistrableDomain('example.com'), 'example.com');

      expect(toSubnetCidr('17.57.145.134'), '17.57.145.0/24');
      expect(toSubnetCidr('2001:db8:abcd:1234::5'), '2001:db8:abcd::/48');
    });

    test('batch plain-text import/export round-trips entries and preserves comments', () {
      const entries = [
        BlocklistEntry(id: '1', kind: BlocklistEntryKind.ip, value: '203.0.113.10/32', note: 'scanner'),
        BlocklistEntry(id: '2', kind: BlocklistEntryKind.cidr, value: '198.51.100.0/24'),
        BlocklistEntry(id: '3', kind: BlocklistEntryKind.domain, value: 'ads.example.com'),
        BlocklistEntry(id: '4', kind: BlocklistEntryKind.domainSuffix, value: 'tracker.org'),
      ];
      final text = exportBatchBlocklistLines(entries);
      final parsed = parseBatchBlocklistLines(text);
      expect(parsed.length, 4);
      expect(parsed[0].raw, '203.0.113.10');
      expect(parsed[0].note, 'scanner');
      expect(parsed[3].raw, 'suffix:tracker.org');
    });
  });

  group('Blocked attempts observability in Clash /connections', () {
    test('parses blockedConnections & surfaces LiveRouteKind.block without inflating totalActiveCount', () {
      final raw = RawClashConnectionsResponse.fromJson(const {
        'downloadTotal': 1024,
        'uploadTotal': 512,
        'blockedTotal': 3,
        'connections': [
          {
            'id': 'active-1',
            'upload': 100,
            'download': 200,
            'startTimeUnixMs': 1700000000000,
            'chains': ['select'],
            'rule': 'final',
            'rulePayload': '',
            'metadata': {
              'network': 'tcp',
              'type': 'tun',
              'sourceIP': '172.19.0.1',
              'sourcePort': '51000',
              'destinationIP': '1.1.1.1',
              'destinationPort': '443',
              'host': 'cloudflare.com',
            },
          },
        ],
        'blockedConnections': [
          {
            'id': 'blk-1',
            'upload': 0,
            'download': 0,
            'startTimeUnixMs': 1700000001000,
            'chains': ['block'],
            'rule': 'blocklist',
            'rulePayload': '203.0.113.5/32',
            'metadata': {
              'network': 'tcp',
              'type': 'tun',
              'sourceIP': '172.19.0.1',
              'sourcePort': '51001',
              'destinationIP': '203.0.113.5',
              'destinationPort': '443',
              'host': 'tracker.example',
              'processPath': '/Applications/Safari.app/Contents/MacOS/Safari',
            },
          },
        ],
      });

      expect(raw.blockedTotal, 3);
      expect(raw.blockedConnections.length, 1);

      final resolver = DestinationGeoResolver();
      final agg = aggregateLiveConnections(
        response: raw,
        prevTraffic: <String, TrafficSample>{},
        geoResolver: resolver,
        mapData: null,
        activeExitTag: 'US-01',
        globalChainActive: false,
        clashApiPort: 16756,
        mixedPort: 12334,
      );

      expect(agg.snapshot.totalActiveCount, 1);
      expect(agg.snapshot.proxyCount, 1);
      expect(agg.snapshot.blockCount, 1);
      expect(agg.snapshot.connections.length, 2);
      final blocked = agg.snapshot.connections.firstWhere((c) => c.id == 'blk-1');
      expect(blocked.routeKind, LiveRouteKind.block);
      expect(blocked.rule, 'blocklist(203.0.113.5/32)');
      expect(blocked.processName, 'Safari');
    });
  });

  group('BlocklistPage widget', () {
    testWidgets('adds entries, filters by type, switches reject mode, and enforces guardrails', (tester) async {
      SharedPreferences.setMockInitialValues({'global_blocklist_migrated_v1': true});
      final prefs = await SharedPreferences.getInstance();
      final t = AppLocale.en.buildSync();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
            translationsProvider.overrideWithValue(AsyncData(t)),
            serviceRunningProvider.overrideWithValue(false),
            activeProfileProvider.overrideWith(_StubActiveProfile.new),
          ],
          child: MaterialApp(
            theme: AppTheme(AppThemeMode.light, '').lightTheme(null),
            home: const BlocklistPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Starts empty
      expect(find.text(t.pages.settings.blocklist.emptyTitle), findsOneWidget);

      // Add a valid CIDR entry via FAB dialog
      await tester.tap(find.byKey(const ValueKey('blocklist_add_fab')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('blocklist_add_input')), '203.0.113.42/24');
      await tester.enterText(find.byKey(const ValueKey('blocklist_add_note')), 'test subnet');
      await tester.tap(find.byKey(const ValueKey('blocklist_add_submit_btn')));
      await tester.pumpAndSettle();

      expect(find.text('203.0.113.0/24'), findsOneWidget);
      expect(find.text('test subnet'), findsOneWidget);

      // Guardrail blocks loopback inside dialog
      await tester.tap(find.byKey(const ValueKey('blocklist_add_fab')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('blocklist_add_input')), '127.0.0.1');
      await tester.tap(find.byKey(const ValueKey('blocklist_add_submit_btn')));
      await tester.pumpAndSettle();
      expect(find.text(t.pages.settings.blocklist.errLoopback), findsOneWidget);
      await tester.tap(find.text(t.common.cancel));
      await tester.pumpAndSettle();

      // Switch reject mode to Silent drop
      await tester.tap(find.text(t.pages.settings.blocklist.rejectModeDrop));
      await tester.pumpAndSettle();
      expect(find.text(t.pages.settings.blocklist.rejectModeDropHint), findsOneWidget);
    });
  });

  group('Bidirectional cache, ASN/Company blocking, auto-exemption & post-start refresh', () {
    test('parses ASN and Company entries and preserves ASN in GeoIP payloads', () {
      final asnRes = parseBlocklistInput('as45090');
      expect(asnRes.isValid, isTrue);
      expect(asnRes.parsed!.kind, BlocklistEntryKind.asn);
      expect(asnRes.parsed!.value, 'AS45090');

      final orgRes = parseBlocklistInput('org:Shenzhen Tencent');
      expect(orgRes.isValid, isTrue);
      expect(orgRes.parsed!.kind, BlocklistEntryKind.org);
      expect(orgRes.parsed!.value, 'Shenzhen Tencent');

      expect(
        companyNameMatches(
          ruleOrg: 'Tencent',
          candidateOrg: 'Shenzhen Tencent Computer Systems Company Limited',
        ),
        isTrue,
      );
      expect(
        companyNameMatches(ruleOrg: 'Meta', candidateOrg: 'Metanet Hosting'),
        isFalse,
      );

      final parsedIpsb = parseOriginGeoPayload('ipsb', const {
        'ip': '119.29.29.99',
        'country_code': 'CN',
        'city': 'Shenzhen',
        'asn': 45090,
        'asn_organization': 'Shenzhen Tencent Computer Systems Company Limited',
      });
      expect(parsedIpsb, isNotNull);
      expect(parsedIpsb!.asn, 'AS45090');
      expect(parsedIpsb.org, 'Shenzhen Tencent Computer Systems Company Limited');
    });

    test('BlocklistCacheService persists Domain<->IP, Geo/ASN prefixes, and BGP CIDRs across cold restarts', () async {
      final tempDir = Directory.systemTemp.createTempSync('hiddify_blocklist_cache_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final cacheFile = File('${tempDir.path}/blocklist_cache.json');

      final cache1 = BlocklistCacheService(file: cacheFile);
      expect(cache1.recordDomainIps('ads.example.com', ['203.0.113.55', '203.0.113.56']), isTrue);
      expect(cache1.lookupDomainForIp('203.0.113.55'), 'ads.example.com');

      cache1.recordGeoPrefix(
        'v4:119.29.29',
        const DestinationGeo(
          countryCode: 'CN',
          city: 'Shenzhen',
          asn: 'AS45090',
          org: 'Shenzhen Tencent',
        ),
      );
      cache1.recordAsnPrefixes(
        rawAsn: 'AS45090',
        rawCidrs: const ['119.29.0.0/16', '43.128.0.0/16'],
        org: 'Shenzhen Tencent',
      );
      await cache1.flushToDisk();
      cache1.dispose();

      // Cold restart: reload from disk file at T = 0ms
      final cache2 = BlocklistCacheService(file: cacheFile);
      addTearDown(cache2.dispose);
      expect(cache2.lookupDomainForIp('203.0.113.56'), 'ads.example.com');
      expect(cache2.lookupIpsForDomain('ads.example.com'), containsAll(['203.0.113.55', '203.0.113.56']));

      final compiled = cache2.resolveCompiledCompanyTargets(org: 'Tencent');
      expect(compiled.asns, contains('AS45090'));
      expect(compiled.cidrs, containsAll(['119.29.0.0/16', '119.29.29.0/24', '43.128.0.0/16']));
    });

    test(
      'BlocklistNotifier expands company BGP prefixes, auto-exempts DNS/proxy IPs, and learns secondary ASNs live',
      () async {
        SharedPreferences.setMockInitialValues({
          'global_blocklist_migrated_v1': true,
          'remote-dns-address': 'udp://1.1.1.1',
          'direct-dns-address': 'udp://223.5.5.5',
        });
        final prefs = await SharedPreferences.getInstance();
        final tempDir = Directory.systemTemp.createTempSync('hiddify_company_block_test_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final pushedPayloads = <Map<String, dynamic>>[];
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
            appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
            firewallRepositoryProvider.overrideWithValue(const _StubFirewallRepo(endpoints: ['1.1.1.50'])),
            serviceRunningProvider.overrideWithValue(true),
            mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
            activeProfileProvider.overrideWith(_StubActiveProfile.new),
            asnPrefixesFetcherProvider.overrideWithValue(
              (
                asn, {
                required bool useSystemProxy,
                required int mixedPort,
                required bool localProxyAuth,
                required String proxyPassword,
              }) async {
                if (asn == 'AS13335') {
                  return const ['1.1.1.0/24', '104.16.0.0/12'];
                }
                if (asn == 'AS132203') {
                  return const ['101.32.0.0/16'];
                }
                return null;
              },
            ),
            blockedDomainIpsFetcherProvider.overrideWithValue(
              (
                domain, {
                required bool useSystemProxy,
                required int mixedPort,
                required bool localProxyAuth,
                required String proxyPassword,
              }) async =>
                  domain == 'telemetry.example.com' ? const ['198.51.100.200'] : null,
            ),
            clashBlocklistPusherProvider.overrideWithValue(
              ({required int port, required String secret, required Map<String, dynamic> payload}) async {
                pushedPayloads.add(payload);
                return {
                  'rejectMode': payload['reject_mode'] ?? 'default',
                  'totalHits': 0,
                  'blockedTotal': 0,
                  'entries': const <dynamic>[],
                  'recentBlocked': const <dynamic>[],
                };
              },
            ),
            clashBlocklistFetcherProvider.overrideWithValue(
              ({required int port, required String secret}) async => {
                'rejectMode': 'default',
                'totalHits': 0,
                'blockedTotal': 0,
                'entries': const <dynamic>[],
                'recentBlocked': const <dynamic>[],
                'domainIpCache': {
                  'warm-from-core.example': ['203.0.113.88'],
                },
              },
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(appDirectoriesProvider.future);

        final notifier = container.read(blocklistNotifierProvider.notifier);

        // 1. Block Cloudflare by company (whose BGP prefixes include `1.1.1.0/24`, covering configured DNS `1.1.1.1`)
        final addRes = await notifier.addCompanyEntry(
          asn: 'AS13335',
          org: 'Cloudflare, Inc.',
          sampleIp: '104.16.10.20',
        );
        expect(addRes.added, isTrue);

        // Wait for async background cache refresh to expand AS13335 BGP prefixes
        await notifier.refreshCachesInBackground(force: true);

        final st = container.read(blocklistNotifierProvider);
        expect(st.exemptIps, contains('1.1.1.1'));
        // `104.16.10.20` is blocked under `Cloudflare, Inc.`, while exempted DNS `1.1.1.1` is NOT blocked!
        expect(st.matchEnabledIp('104.16.10.20')?.value, 'Cloudflare, Inc.');
        expect(st.matchEnabledIp('1.1.1.1'), isNull);
        // OS firewall `enabledIpCidrs` excludes `1.1.1.0/24` (covers exempt `1.1.1.1`) while keeping `104.16.0.0/12`!
        expect(st.enabledIpCidrs, contains('104.16.0.0/12'));
        expect(st.enabledIpCidrs, isNot(contains('1.1.1.0/24')));
        // Core JSON carries `exempt_ips` + `seed_domain_ips` harvested from core `domainIpCache`!
        final coreJson = st.toCoreJson();
        expect(coreJson['exempt_ips'], contains('1.1.1.1'));
        expect((coreJson['seed_domain_ips'] as Map)['warm-from-core.example'], ['203.0.113.88']);

        // 2. Multi-ASN live learning: block `Tencent` (AS45090), then encounter a live IP on secondary `AS132203`
        await notifier.addCompanyEntry(asn: 'AS45090', org: 'Tencent', sampleIp: '119.29.29.88');
        final learned = await notifier.learnLiveConnectionCompanyMatch(
          ip: '49.51.12.34',
          asn: 'AS132203',
          org: 'Tencent Cloud Computing',
        );
        expect(learned, isTrue);
        await notifier.refreshCachesInBackground(force: true);
        expect(container.read(blocklistNotifierProvider).matchEnabledIp('101.32.9.9')?.value, 'Tencent');
        expect(pushedPayloads, isNotEmpty);
      },
    );

    testWidgets('post-start timer automatically refreshes domain & ASN caches 2.2s after tunnel starts', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'global_blocklist_migrated_v1': true});
      final prefs = await SharedPreferences.getInstance();
      final tempDir = Directory.systemTemp.createTempSync('hiddify_post_start_refresh_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // Pre-seed blocklist.json on disk (simulating cold app startup before VPN connects)
      File('${tempDir.path}/blocklist.json').writeAsStringSync('''
{
  "version": 1,
  "reject_mode": "default",
  "entries": [
    {"id": "e1", "kind": "asn", "value": "AS64500", "enabled": true, "created_at_ms": 1700000000000},
    {"id": "e2", "kind": "domain", "value": "ads.example.org", "enabled": true, "created_at_ms": 1700000000000}
  ]
}
''');

      var asnRefreshCalls = 0;
      var domainRefreshCalls = 0;
      final runningState = NotifierProvider<_RunningFlagNotifier, bool>(_RunningFlagNotifier.new);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
          firewallRepositoryProvider.overrideWithValue(const _StubFirewallRepo()),
          blocklistAutoPostStartRefreshProvider.overrideWithValue(true),
          serviceRunningProvider.overrideWith((ref) => ref.watch(runningState)),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          activeProfileProvider.overrideWith(_StubActiveProfile.new),
          asnPrefixesFetcherProvider.overrideWithValue(
            (
              asn, {
              required bool useSystemProxy,
              required int mixedPort,
              required bool localProxyAuth,
              required String proxyPassword,
            }) async {
              asnRefreshCalls++;
              return const ['203.0.113.0/24'];
            },
          ),
          blockedDomainIpsFetcherProvider.overrideWithValue(
            (
              domain, {
              required bool useSystemProxy,
              required int mixedPort,
              required bool localProxyAuth,
              required String proxyPassword,
            }) async {
              domainRefreshCalls++;
              return const ['198.51.100.77'];
            },
          ),
          clashBlocklistPusherProvider.overrideWithValue(
            ({required int port, required String secret, required Map<String, dynamic> payload}) async => {
              'rejectMode': payload['reject_mode'] ?? 'default',
              'totalHits': 0,
              'blockedTotal': 0,
              'entries': const <dynamic>[],
              'recentBlocked': const <dynamic>[],
            },
          ),
          clashBlocklistFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => {
              'rejectMode': 'default',
              'totalHits': 0,
              'blockedTotal': 0,
              'entries': const <dynamic>[],
              'recentBlocked': const <dynamic>[],
            },
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(appDirectoriesProvider.future);

      final sub = container.listen(blocklistNotifierProvider, (_, _) {});
      addTearDown(sub.close);
      final initial = container.read(blocklistNotifierProvider);
      expect(initial.entries.length, 2);
      expect(asnRefreshCalls, 0);
      expect(domainRefreshCalls, 0);

      // Tunnel transitions false -> true: schedules automatic background cache refresh after 2.2s
      container.read(runningState.notifier).markRunning();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2400));
      await tester.pump(const Duration(milliseconds: 100));

      expect(asnRefreshCalls, 1);
      expect(domainRefreshCalls, 1);
      final updated = container.read(blocklistNotifierProvider);
      expect(updated.matchEnabledIp('203.0.113.9')?.value, 'AS64500');
      expect((updated.toCoreJson()['seed_domain_ips'] as Map)['ads.example.org'], ['198.51.100.77']);
    });

    testWidgets('LiveConnectionsSheet shows company (ASxxxx) on pure-IP connections and blocks company in 1 tap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(820, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({
        'global_blocklist_migrated_v1': true,
        'live_map_refresh_enabled': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final t = AppLocale.en.buildSync();
      final tempDir = Directory.systemTemp.createTempSync('hiddify_live_company_ui_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final resolver = DestinationGeoResolver()
        ..putCache(
          'v4:119.29.29',
          const DestinationGeo(
            countryCode: 'CN',
            city: 'Shenzhen',
            asn: 'AS45090',
            org: 'Tencent',
          ),
        );

      final closedIds = <String>[];
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
          translationsProvider.overrideWithValue(AsyncData(t)),
          appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
          firewallRepositoryProvider.overrideWithValue(const _StubFirewallRepo()),
          connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
          serviceRunningProvider.overrideWithValue(true),
          mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
          activeProfileProvider.overrideWith(_StubActiveProfile.new),
          destinationGeoResolverProvider.overrideWithValue(resolver),
          asnPrefixesFetcherProvider.overrideWithValue(
            (
              asn, {
              required bool useSystemProxy,
              required int mixedPort,
              required bool localProxyAuth,
              required String proxyPassword,
            }) async => const ['119.29.0.0/16'],
          ),
          blockedDomainIpsFetcherProvider.overrideWithValue(
            (
              domain, {
              required bool useSystemProxy,
              required int mixedPort,
              required bool localProxyAuth,
              required String proxyPassword,
            }) async => null,
          ),
          clashBlocklistPusherProvider.overrideWithValue(
            ({required int port, required String secret, required Map<String, dynamic> payload}) async => {
              'rejectMode': payload['reject_mode'] ?? 'default',
              'totalHits': 0,
              'blockedTotal': 0,
              'entries': const <dynamic>[],
              'recentBlocked': const <dynamic>[],
            },
          ),
          clashBlocklistFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => {
              'rejectMode': 'default',
              'totalHits': 0,
              'blockedTotal': 0,
              'entries': const <dynamic>[],
              'recentBlocked': const <dynamic>[],
            },
          ),
          clashConnectionsFetcherProvider.overrideWithValue(
            ({required int port, required String secret}) async => ClashFetchSuccess(
              RawClashConnectionsResponse.fromJson(const {
                'downloadTotal': 4096,
                'uploadTotal': 1024,
                'connections': [
                  {
                    'id': 'pure-ip-1',
                    'upload': 512,
                    'download': 2048,
                    'startTimeUnixMs': 1700000000000,
                    'chains': ['select'],
                    'rule': 'final',
                    'rulePayload': '',
                    'metadata': {
                      'network': 'tcp',
                      'type': 'tun',
                      'sourceIP': '172.19.0.1',
                      'sourcePort': '55111',
                      'destinationIP': '119.29.29.99',
                      'destinationPort': '443',
                      'host': '',
                    },
                  },
                ],
              }),
            ),
          ),
          clashConnectionCloserProvider.overrideWithValue(
            ({required int port, required String secret, required String connectionId}) async {
              closedIds.add(connectionId);
              return true;
            },
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(appDirectoriesProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme(AppThemeMode.dark, '').darkTheme(null),
            home: const Scaffold(
              body: LiveConnectionsSheet(),
            ),
          ),
        ),
      );
      // Flush Stream.value(Connected()) Timer.run event so LiveConnectionsNotifier enters connected phase
      await tester.pump();
      await tester.pump();
      await container.read(liveConnectionsNotifierProvider.notifier).refreshNow();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Switch to Individual Connections tab
      await tester.tap(find.text(t.pages.home.map.live.connections));
      await tester.pump();

      // Pure-IP row `119.29.29.99:443` is visible; tap to expand details
      expect(find.text('119.29.29.99:443'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('live_conn_row_pure-ip-1')));
      await tester.pump();

      // Displays detected company + ASN (`Tencent (AS45090)`), primary Block IP inline, and Block company in More menu
      expect(find.textContaining('Tencent (AS45090)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('live_conn_block_more_pure-ip-1')));
      await tester.pumpAndSettle();
      final blockCompanyBtn = find.byKey(const ValueKey('live_conn_block_company_pure-ip-1'));
      expect(blockCompanyBtn, findsOneWidget);

      await tester.tap(blockCompanyBtn);
      await tester.pumpAndSettle();

      expect(container.read(blocklistNotifierProvider).enabledCompanyCount, 1);
      expect(container.read(blocklistNotifierProvider).matchEnabledCompany(org: 'Tencent'), isNotNull);
      expect(closedIds, contains('pure-ip-1'));

      // Advance past banner auto-dismiss timer (`4.5s`) so test exits with zero pending timers
      await tester.pump(const Duration(seconds: 5));
    });

    test(
      'QuickBlocklistState.resolveMatches attributes exact blocking method without cachedPrefixes polluting IP rules',
      () {
        const entries = [
          BlocklistEntry(
            id: 'dom-1',
            kind: BlocklistEntryKind.domain,
            value: 'ads.example.com',
            cachedPrefixes: ['203.0.113.5/32'],
          ),
          BlocklistEntry(
            id: 'suf-1',
            kind: BlocklistEntryKind.domainSuffix,
            value: 'tracker.org',
          ),
          BlocklistEntry(
            id: 'cidr-1',
            kind: BlocklistEntryKind.cidr,
            value: '198.51.100.0/24',
          ),
          BlocklistEntry(
            id: 'org-1',
            kind: BlocklistEntryKind.org,
            value: 'Tencent',
            note: 'AS45090',
            cachedPrefixes: ['119.29.0.0/16'],
          ),
        ];

        const state = QuickBlocklistState(
          quickBlockedDomains: {'ads.example.com'},
          quickBlockedSuffixes: {'tracker.org'},
          quickBlockedSubnets: {'198.51.100.0/24'},
          quickBlockedOrgs: {'Tencent'},
          quickBlockedAsns: {'AS45090'},
          expandedBlockedPrefixes: {'203.0.113.5/32', '119.29.0.0/16'},
          enabledEntries: entries,
        );

        // 1. Cached IP `203.0.113.5` of `domain: ads.example.com` is NOT misattributed as an `ip` rule!
        expect(state.isQuickBlocked('203.0.113.5/32'), isFalse);
        final domMatches = state.resolveMatches(
          destinationIp: '203.0.113.5',
          host: 'ads.example.com',
        );
        expect(domMatches.map((m) => (m.kind, m.value)), [(BlocklistEntryKind.domain, 'ads.example.com')]);

        // 2. Subdomain covered by `*.tracker.org` attributes to `domainSuffix`
        final sufMatches = state.resolveMatches(
          destinationIp: '203.0.113.77',
          host: 'pixel.v2.tracker.org',
        );
        expect(sufMatches.map((m) => (m.kind, m.displayTarget)), [(BlocklistEntryKind.domainSuffix, '*.tracker.org')]);

        // 3. IP covered by `/24` subnet attributes to `cidr: 198.51.100.0/24`
        final cidrMatches = state.resolveMatches(destinationIp: '198.51.100.88');
        expect(cidrMatches.map((m) => (m.kind, m.value)), [(BlocklistEntryKind.cidr, '198.51.100.0/24')]);

        // 4. Pure-IP `blk-*` record blocked by `Tencent` before GeoIP populated `org`/`asn` STILL attributes to `org: Tencent`!
        final pureIpOrgMatches = state.resolveMatches(
          destinationIp: '119.29.29.99',
          rule: 'blocklist(Tencent)',
        );
        expect(pureIpOrgMatches.map((m) => (m.kind, m.value)), [(BlocklistEntryKind.org, 'Tencent')]);
      },
    );

    testWidgets(
      'LiveConnectionsSheet unblocks according to current blocking method (Subnet CIDR, Root Suffix, Pure-IP Company, Multi-Rule Unblock All & Undo)',
      (tester) async {
        tester.view.physicalSize = const Size(920, 920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({
          'global_blocklist_migrated_v1': true,
          'live_map_refresh_enabled': false,
        });
        final prefs = await SharedPreferences.getInstance();
        final t = AppLocale.en.buildSync();
        final tempDir = Directory.systemTemp.createTempSync('hiddify_method_unblock_ui_test_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(AsyncData(prefs)),
            translationsProvider.overrideWithValue(AsyncData(t)),
            appDirectoriesProvider.overrideWith(() => _StubDirs(tempDir)),
            firewallRepositoryProvider.overrideWithValue(const _StubFirewallRepo()),
            connectionNotifierProvider.overrideWith(_ConnectedStubNotifier.new),
            serviceRunningProvider.overrideWithValue(true),
            mainOutboundsNotifierProvider.overrideWith(_StubMainOutbounds.new),
            activeProfileProvider.overrideWith(_StubActiveProfile.new),
            asnPrefixesFetcherProvider.overrideWithValue(
              (
                asn, {
                required bool useSystemProxy,
                required int mixedPort,
                required bool localProxyAuth,
                required String proxyPassword,
              }) async => const ['119.29.0.0/16'],
            ),
            blockedDomainIpsFetcherProvider.overrideWithValue(
              (
                domain, {
                required bool useSystemProxy,
                required int mixedPort,
                required bool localProxyAuth,
                required String proxyPassword,
              }) async => null,
            ),
            clashBlocklistPusherProvider.overrideWithValue(
              ({required int port, required String secret, required Map<String, dynamic> payload}) async => {
                'rejectMode': payload['reject_mode'] ?? 'default',
                'totalHits': 0,
                'blockedTotal': 0,
                'entries': const <dynamic>[],
                'recentBlocked': const <dynamic>[],
              },
            ),
            clashBlocklistFetcherProvider.overrideWithValue(
              ({required int port, required String secret}) async => {
                'rejectMode': 'default',
                'totalHits': 0,
                'blockedTotal': 0,
                'entries': const <dynamic>[],
                'recentBlocked': const <dynamic>[],
              },
            ),
            clashConnectionsFetcherProvider.overrideWithValue(
              ({required int port, required String secret}) async => ClashFetchSuccess(
                RawClashConnectionsResponse.fromJson(const {
                  'downloadTotal': 4096,
                  'uploadTotal': 1024,
                  'connections': [
                    {
                      'id': 'conn-web-1',
                      'upload': 512,
                      'download': 2048,
                      'startTimeUnixMs': 1700000000000,
                      'chains': ['select'],
                      'rule': 'final',
                      'rulePayload': '',
                      'metadata': {
                        'network': 'tcp',
                        'type': 'tun',
                        'sourceIP': '172.19.0.1',
                        'sourcePort': '55111',
                        'destinationIP': '198.51.100.55',
                        'destinationPort': '443',
                        'host': 'api.v2.tracker.org',
                      },
                    },
                  ],
                  'blockedConnections': [
                    {
                      'id': 'blk-org-1',
                      'upload': 0,
                      'download': 0,
                      'startTimeUnixMs': 1700000001000,
                      'chains': ['block'],
                      'rule': 'blocklist',
                      'rulePayload': 'Tencent',
                      'metadata': {
                        'network': 'tcp',
                        'type': 'tun',
                        'sourceIP': '172.19.0.1',
                        'sourcePort': '55112',
                        'destinationIP': '119.29.29.99',
                        'destinationPort': '443',
                        'host': '',
                      },
                    },
                  ],
                }),
              ),
            ),
            clashConnectionCloserProvider.overrideWithValue(
              ({required int port, required String secret, required String connectionId}) async => true,
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(appDirectoriesProvider.future);

        final notifier = container.read(blocklistNotifierProvider.notifier);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme(AppThemeMode.dark, '').darkTheme(null),
              home: const Scaffold(
                body: LiveConnectionsSheet(),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await container.read(liveConnectionsNotifierProvider.notifier).refreshNow();
        await tester.pump();

        // Switch to Connections tab
        await tester.tap(find.text(t.pages.home.map.live.connections));
        await tester.pump();

        // --- A. Blocked by Subnet CIDR (`198.51.100.0/24`) -> shows `Unblock subnet (198.51.100.0/24)` ---
        await notifier.addEntry(rawInput: '198.51.100.0/24', forcedKind: BlocklistEntryKind.cidr);
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('live_conn_row_conn-web-1')));
        await tester.pump();
        expect(find.text('Blocked by subnet (198.51.100.0/24)'), findsOneWidget);
        expect(find.text('Unblock subnet (198.51.100.0/24)'), findsOneWidget);

        // Tap `live_conn_block_ip_conn-web-1` -> unblocks the covering `/24` subnet!
        await tester.tap(find.byKey(const ValueKey('live_conn_block_ip_conn-web-1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(blocklistNotifierProvider).matchEnabledIp('198.51.100.55'), isNull);

        // Tap Undo in action banner -> restores the `/24` subnet!
        await tester.tap(find.byKey(const ValueKey('live_sheet_banner_undo_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(blocklistNotifierProvider).matchEnabledIp('198.51.100.55')?.value, '198.51.100.0/24');

        // Unblock subnet cleanly before testing next method
        await tester.tap(find.byKey(const ValueKey('live_conn_block_ip_conn-web-1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(blocklistNotifierProvider).entries, isEmpty);

        // --- B. Blocked by Root Domain Suffix (`*.tracker.org`) -> shows `Unblock root domain (*.tracker.org)` ---
        await notifier.addEntry(rawInput: '*.tracker.org', forcedKind: BlocklistEntryKind.domainSuffix);
        await tester.pump();
        expect(find.text('Blocked by *.tracker.org'), findsOneWidget);
        expect(find.text('Unblock root domain (*.tracker.org)'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('live_conn_block_domain_conn-web-1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(blocklistNotifierProvider).matchEnabledDomain('api.v2.tracker.org'), isNull);

        // --- C. Blocked by Multiple Rules (`IP` + `Domain`) -> primary Unblock Domain inline + `Unblock all (2)` in More ---
        await notifier.addEntry(rawInput: '198.51.100.55', forcedKind: BlocklistEntryKind.ip);
        await notifier.addEntry(rawInput: 'api.v2.tracker.org', forcedKind: BlocklistEntryKind.domain);
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('live_conn_block_more_conn-web-1')));
        await tester.pumpAndSettle();
        final unblockAllBtn = find.byKey(const ValueKey('live_conn_unblock_all_conn-web-1'));
        expect(unblockAllBtn, findsOneWidget);
        expect(find.text('Unblock all (2)'), findsOneWidget);

        await tester.tap(unblockAllBtn);
        await tester.pumpAndSettle();
        expect(container.read(blocklistNotifierProvider).entries, isEmpty);

        // --- D. Pure-IP `blk-*` record blocked by Company (`Tencent`) without GeoIP resolved yet ---
        await notifier.addCompanyEntry(asn: 'AS45090', org: 'Tencent', sampleIp: '119.29.29.99');
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('live_conn_row_blk-org-1')));
        await tester.pump();
        expect(find.text('Blocked by Tencent'), findsOneWidget);
        final unblockPureOrgBtn = find.byKey(const ValueKey('live_conn_block_company_blk-org-1'));
        expect(unblockPureOrgBtn, findsOneWidget);
        expect(find.text('Unblock company (Tencent)'), findsOneWidget);

        await tester.ensureVisible(unblockPureOrgBtn);
        await tester.pump();
        await tester.tap(unblockPureOrgBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(blocklistNotifierProvider).matchEnabledCompany(org: 'Tencent'), isNull);

        // Advance past banner auto-dismiss timer (`4.5s`)
        await tester.pump(const Duration(seconds: 5));
      },
    );

    test('blocklist_codec rejects < /4 supernets and IPv6 FakeIP fc00::/7 supernet', () {
      expect(parseBlocklistInput('0.0.0.0/1').isValid, isFalse);
      expect(parseBlocklistInput('128.0.0.0/2').isValid, isFalse);
      expect(parseBlocklistInput('::/3').isValid, isFalse);
      expect(parseBlocklistInput('fc00::/7').isValid, isFalse);
      expect(parseBlocklistInput('fc00::1/128').isValid, isFalse);
      expect(parseBlocklistInput('198.51.100.0/24').isValid, isTrue);
    });

    test('collectProtectedTargets extracts domain-based DoH/DoT DNS hosts into proxyDomains', () async {
      SharedPreferences.setMockInitialValues({
        'remote-dns-address': 'https://dns.example.org/dns-query',
        'direct-dns-address': 'tls://dot.example.net:853',
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(sharedPreferencesProvider.future);
      final targets = await container.read(blocklistNotifierProvider.notifier).collectProtectedTargets();
      expect(targets.proxyDomains, containsAll(<String>['dns.example.org', 'dot.example.net']));
    });
  });
}

class _RunningFlagNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void markRunning() {
    state = true;
  }
}

class _StubMainOutbounds extends MainOutboundsNotifier {
  @override
  Stream<OutboundGroupList> build() => Stream.value(OutboundGroupList());
}

class _ConnectedStubNotifier extends ConnectionNotifier {
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Connected());
}

class _StubActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => const Stream.empty();
}

class _StubDirs extends AppDirectories {
  _StubDirs(this.dir);
  final Directory dir;

  @override
  Future<Directories> build() async => (baseDir: dir, workingDir: dir, tempDir: dir);
}

class _StubFirewallRepo implements FirewallRepository {
  const _StubFirewallRepo({this.endpoints = const []});
  final List<String> endpoints;

  @override
  Future<FirewallStatus> status({required String workingDir, bool useAppleNetworkExtension = false}) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> applyPolicy(FirewallPolicyInput policy) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> disable({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> emergencyReset({
    required String workingDir,
    bool elevateIfNeeded = false,
    String? helperBinaryPath,
  }) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallStatus> reconcileStartup(Map<String, dynamic> request) async =>
      const FirewallStatus(backend: FirewallBackendKind.macosPf);

  @override
  Future<FirewallRulePreview> previewRules(FirewallPolicyInput policy, {String? overrideBackend}) async =>
      const FirewallRulePreview(
        ok: true,
        backend: FirewallBackendKind.macosPf,
        shouldActivate: false,
        anchors: [],
        renderedScript: '',
        mobilePolicy: MobileTunnelPolicy(),
      );

  @override
  Future<List<String>> extractEndpointsFromConfigFile(String configFilePath) async => endpoints;

  @override
  Future<List<String>> resolveEndpointsFromConfigFile(String configFilePath, {int timeoutMs = 2500}) async => endpoints;

  @override
  Future<bool> stopDaemon(String workingDir) async => true;

  @override
  bool validateIpOrCidr(String input, {bool singleIpOnly = false}) => false;
}
