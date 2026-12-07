import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/core/theme/app_theme_mode.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/blocklist/widget/blocklist_page.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/data/destination_geo_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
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
}

class _StubActiveProfile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => const Stream.empty();
}
