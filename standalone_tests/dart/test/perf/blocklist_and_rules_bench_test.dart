import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';

import 'bench_utils.dart';

GlobalBlocklistState _buildBlocklistState(int totalEntries) {
  final entries = <BlocklistEntry>[];
  for (var i = 0; i < totalEntries; i++) {
    final bucket = i % 4;
    if (bucket == 0) {
      final a = 20 + (i ~/ 65000) % 100;
      final b = (i ~/ 250) % 250;
      final c = (i % 250) + 1;
      entries.add(
        BlocklistEntry(
          id: 'ip:$a.$b.$c.1/32',
          kind: BlocklistEntryKind.ip,
          value: '$a.$b.$c.1/32',
          note: 'bench',
          createdAtMs: 1733451591000 + i,
        ),
      );
    } else if (bucket == 1) {
      final a = 45 + (i ~/ 250) % 100;
      final b = (i % 250) + 1;
      entries.add(
        BlocklistEntry(
          id: 'cidr:$a.$b.0.0/24',
          kind: BlocklistEntryKind.cidr,
          value: '$a.$b.0.0/24',
          note: 'bench-cidr',
          createdAtMs: 1733451591000 + i,
        ),
      );
    } else if (bucket == 2) {
      entries.add(
        BlocklistEntry(
          id: 'domain:tracker-$i.example.com',
          kind: BlocklistEntryKind.domain,
          value: 'tracker-$i.example.com',
          note: 'bench-dom',
          createdAtMs: 1733451591000 + i,
        ),
      );
    } else {
      entries.add(
        BlocklistEntry(
          id: 'domain_suffix:ads-$i.net',
          kind: BlocklistEntryKind.domainSuffix,
          value: 'ads-$i.net',
          note: 'bench-suffix',
          createdAtMs: 1733451591000 + i,
        ),
      );
    }
  }
  return GlobalBlocklistState(
    entries: List.unmodifiable(entries),
  );
}

void main() {
  group('Module C — Global Blocklist scaling benchmarks', () {
    test('storage load/save JSON serialization across 100 / 1000 / 5000 entries', () {
      printBenchHeader('Module C1: GlobalBlocklist JSON Load & Push Serialization');
      for (final count in const [100, 1000, 5000]) {
        final state = _buildBlocklistState(count);
        late String encodedStorage;

        final saveRes = measureSync(
          'blocklist_toStorageJson+encode(n=$count)',
          (_) {
            encodedStorage = jsonEncode(state.toStorageJson());
            expect(encodedStorage, isNotEmpty);
          },
          warmup: 3,
          iterations: count >= 5000 ? 10 : 25,
        );
        printBenchResult(saveRes);

        final loadRes = measureSync(
          'blocklist_decode+fromStorageJson(n=$count)',
          (_) {
            final map = jsonDecode(encodedStorage) as Map<String, dynamic>;
            final loaded = GlobalBlocklistState.fromStorageJson(map);
            expect(loaded.entries.length, count);
          },
          warmup: 3,
          iterations: count >= 5000 ? 8 : 20,
        );
        printBenchResult(loadRes);

        final pushRes = measureSync(
          'blocklist_toCoreJson+encode(n=$count)',
          (_) {
            final payload = jsonEncode(state.toCoreJson());
            expect(payload, isNotEmpty);
          },
          warmup: 3,
          iterations: count >= 5000 ? 10 : 25,
        );
        printBenchResult(pushRes);
      }
    });

    test('matchEnabledIp & matchEnabledDomain for 80 visible connection rows (UI rebuild pressure)', () {
      printBenchHeader('Module C2: Blocklist Lookup × 80 Visible Connection Rows');
      final probeIps = List<String>.generate(80, (i) => '203.0.113.${(i % 250) + 1}');
      final probeDomains = List<String>.generate(80, (i) => 'sub$i.api.github.com');

      for (final count in const [100, 1000, 5000]) {
        final state = _buildBlocklistState(count);

        final ipRes = measureSync(
          'matchEnabledIp_x80_rows(entries=$count)',
          (_) {
            var hits = 0;
            for (final ip in probeIps) {
              if (state.matchEnabledIp(ip) != null) hits++;
            }
            expect(hits, 0);
          },
          warmup: 2,
          iterations: count >= 5000 ? 6 : 15,
        );
        printBenchResult(ipRes);

        final domRes = measureSync(
          'matchEnabledDomain_x80_rows(entries=$count)',
          (_) {
            var hits = 0;
            for (final dom in probeDomains) {
              if (state.matchEnabledDomain(dom) != null) hits++;
            }
            expect(hits, 0);
          },
          warmup: 2,
          iterations: count >= 5000 ? 8 : 20,
        );
        printBenchResult(domRes);
      }
    });

    test('batch import parsing (1000 mixed IP/CIDR/domain/comment lines)', () {
      printBenchHeader('Module C3: Batch Import Parsing');
      final lines = List<String>.generate(1000, (i) {
        return switch (i % 4) {
          0 => '198.51.${(i % 200) + 1}.${(i % 250) + 1} # ip note',
          1 => '203.${(i % 200) + 1}.0.0/24',
          2 => '*.tracker-$i.example.org',
          _ => 'https://telemetry-$i.example.com:443/path',
        };
      }).join('\n');

      final res = measureSync(
        'parseBatch+validate(lines=1000)',
        (_) {
          final parsedLines = parseBatchBlocklistLines(lines);
          var valid = 0;
          for (final item in parsedLines) {
            if (parseBlocklistInput(item.raw).isValid) valid++;
          }
          expect(valid, 1000);
        },
        warmup: 3,
        iterations: 15,
      );
      printBenchResult(res);
    });
  });
}
