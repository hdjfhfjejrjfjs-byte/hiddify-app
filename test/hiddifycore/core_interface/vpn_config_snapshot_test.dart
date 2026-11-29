import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/hiddifycore/core_interface/vpn_config_snapshot.dart';
import 'package:path/path.dart' as p;

void main() {
  group('snapshotVpnConfiguration (Rust C-ABI v8)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('vpn_snapshot_test_');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('rewrites relative/absolute TLS certs, local rule_set, and geoip paths', () async {
      await File(p.join(tempDir.path, 'ca cert.pem')).writeAsBytes([1, 2, 3, 4]);
      final absKey = File(p.join(tempDir.path, 'priv.key'));
      await absKey.writeAsBytes([5, 6, 7]);
      await File(p.join(tempDir.path, 'local.srs')).writeAsBytes([8, 9]);

      final configFile = File(p.join(tempDir.path, 'config.json'));
      await configFile.writeAsString(
        jsonEncode({
          'outbounds': [
            {
              'type': 'vless',
              'tls': {
                'certificate_path': 'ca cert.pem',
                'private_key_path': absKey.path,
              },
            },
          ],
          'route': {
            'rule_set': [
              {'type': 'local', 'path': 'local.srs'},
              {'type': 'remote', 'path': 'untouched.srs'},
            ],
          },
        }),
      );

      final (rewrittenJson, resources) = await snapshotVpnConfiguration(configFile.path, tempDir);
      expect(resources.keys, ['0-ca_cert.pem', '1-priv.key', '2-local.srs']);
      expect(resources['0-ca_cert.pem'], [1, 2, 3, 4]);
      expect(resources['1-priv.key'], [5, 6, 7]);
      expect(resources['2-local.srs'], [8, 9]);

      final decoded = jsonDecode(rewrittenJson) as Map<String, dynamic>;
      final outbounds = decoded['outbounds'] as List<dynamic>;
      final tls = (outbounds.first as Map<String, dynamic>)['tls'] as Map<String, dynamic>;
      expect(tls['certificate_path'], 'resources/0-ca_cert.pem');
      expect(tls['private_key_path'], 'resources/1-priv.key');

      final ruleSets = (decoded['route'] as Map<String, dynamic>)['rule_set'] as List<dynamic>;
      expect((ruleSets[0] as Map<String, dynamic>)['path'], 'resources/2-local.srs');
      expect((ruleSets[1] as Map<String, dynamic>)['path'], 'untouched.srs');
    });

    test('throws StateError when total resource bytes exceed 32 MB', () async {
      final huge = await File(p.join(tempDir.path, 'huge.bin')).open(mode: FileMode.write);
      await huge.truncate(32 * 1024 * 1024 + 1);
      await huge.close();

      final configFile = File(p.join(tempDir.path, 'config.json'));
      await configFile.writeAsString(
        jsonEncode({
          'route': {
            'geoip': {'path': 'huge.bin'},
          },
        }),
      );

      await expectLater(
        snapshotVpnConfiguration(configFile.path, tempDir),
        throwsA(isA<StateError>()),
      );
    });
  });
}
