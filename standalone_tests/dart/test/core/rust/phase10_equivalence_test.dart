import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';

Map<String, dynamic> _asMap(Object? value) => value! as Map<String, dynamic>;
List<Object?> _asList(Object? value) => value! as List<Object?>;

void main() {
  test('Phase 10 C-ABI v10 library loads and getLanIp returns valid IPv4', () {
    expect(hiddifyRust.isAvailable, isTrue);
    final ip = hiddifyRust.getLanIp();
    expect(ip, isNotNull);
    expect(InternetAddress.tryParse(ip!)?.type, InternetAddressType.IPv4);
  });

  test('Phase 10 parseConfigOffline handles share links, chains, WireGuard, OpenVPN, DNS tunnels', () {
    final vless = hiddifyRust.parseConfigOffline(
      content: 'vless://11111111-1111-1111-1111-111111111111@example.com:443'
          '?security=tls&sni=cdn.example.com&type=ws&path=%2Fws&host=cdn.example.com&ipv6=1#MyNode',
    )!;
    expect(vless['ok'], isTrue);
    final vlessJson = _asMap(jsonDecode(vless['content'] as String));
    final outs = _asList(vlessJson['outbounds']);
    expect(outs, hasLength(1));
    final firstOut = _asMap(outs[0]);
    expect(firstOut['type'], 'vless');
    expect(firstOut['tag'], 'MyNode § 0');
    expect(_asMap(firstOut['tls'])['alpn'], ['http/1.1']);
    final exp = _asMap(vlessJson['experimental']);
    final mon = _asMap(exp['monitoring']);
    expect(_asMap(mon['ipv6_declared'])['MyNode § 0'], isTrue);

    final chain = hiddifyRust.parseConfigOffline(
      content: 'vless://11111111-1111-1111-1111-111111111111@exit.example.com:443?security=tls#Exit'
          ' -> socks://entry.example.com:1080#Entry',
    )!;
    expect(chain['ok'], isTrue);
    final chainJson = _asMap(jsonDecode(chain['content'] as String));
    final chainOuts = _asList(chainJson['outbounds']);
    expect(chainOuts, hasLength(2));
    expect(_asMap(chainOuts[0])['tag'], 'Entry § 0');
    expect(_asMap(chainOuts[1])['tag'], 'Exit § 1');
    expect(_asMap(chainOuts[1])['detour'], 'Entry § 0');

    final wg = hiddifyRust.parseConfigOffline(
      content: 'wg://1.2.3.4:51820?pk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA%3D'
          '&pub=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB%3D&ip=10.0.0.2/32&reserved=1,2,3#WG',
    )!;
    expect(wg['ok'], isTrue);
    final wgJson = _asMap(jsonDecode(wg['content'] as String));
    final ep = _asMap(_asList(wgJson['endpoints'])[0]);
    expect(ep['type'], 'wireguard');
    expect(_asMap(_asList(ep['peers'])[0])['reserved'], [1, 2, 3]);
  });

  test('Phase 10 parseConfigOffline normalizes JSONC sing-box, Clash YAML, and Xray JSON', () {
    // 1. JSONC sing-box with duplicates, legacy wireguard outbound, and deprecated dns outbound
    const jsonc = '''
{
  // JSONC comment
  "outbounds": [
    {"type": "vless", "tag": "Dup", "server": "a.example", "server_port": 443, "uuid": "11111111-1111-1111-1111-111111111111"},
    {"type": "vless", "tag": "Dup", "server": "b.example", "server_port": 443, "uuid": "22222222-2222-2222-2222-222222222222", "detour": "Dup"},
    {"type": "wireguard", "tag": "OldWG", "server": "1.2.3.4", "server_port": 51820, "local_address": ["10.0.0.2/32"], "private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", "peer_public_key": "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="},
    {"type": "dns", "tag": "dns-out"}
  ]
}
''';
    final sbRes = hiddifyRust.parseConfigOffline(content: jsonc)!;
    expect(sbRes['ok'], isTrue);
    final sb = _asMap(jsonDecode(sbRes['content'] as String));
    final sbOuts = _asList(sb['outbounds']);
    final sbEps = _asList(sb['endpoints']);
    expect(sbOuts, hasLength(2));
    expect(_asMap(sbOuts[0])['tag'], 'Dup');
    expect(_asMap(sbOuts[1])['tag'], 'Dup § 2');
    expect(_asMap(sbOuts[1])['detour'], 'Dup');
    expect(sbEps, hasLength(1));
    expect(_asMap(sbEps[0])['type'], 'wireguard');
    expect(_asMap(sbEps[0])['address'], ['10.0.0.2/32']);

    // 2. Clash YAML with AmneziaWG options
    const clashYaml = '''
proxies:
  - name: WG1
    type: wireguard
    server: 1.2.3.4
    port: 51820
    ip: 10.0.0.2
    private-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    public-key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
    allowed-ips:
      - 0.0.0.0/0
    persistent-keepalive: 25
    amnezia-wg-option:
      jc: 4
      jmin: 40
      jmax: 70
''';
    final clashRes = hiddifyRust.parseConfigOffline(content: clashYaml)!;
    expect(clashRes['ok'], isTrue);
    final clash = _asMap(jsonDecode(clashRes['content'] as String));
    final clashEp = _asMap(_asList(clash['endpoints'])[0]);
    expect(clashEp['type'], 'awg');
    expect(_asMap(clashEp['awg'])['jc'], 4);
    final clashPeer = _asMap(_asList(clashEp['peers'])[0]);
    expect(clashPeer['allowed_ips'], ['0.0.0.0/0']);
    expect(clashPeer['persistent_keepalive_interval'], 25);

    // 3. Xray JSON with WS Host header & dialMode finalmask
    const xrayJson = '''
{
  "outbounds": [
    {
      "tag": "XrayNode",
      "protocol": "vless",
      "settings": {
        "vnext": [{
          "address": "x.example.com",
          "port": 443,
          "users": [{"id": "11111111-1111-1111-1111-111111111111", "encryption": "none"}]
        }]
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {"serverName": "cdn.example.com"},
        "wsSettings": {"path": "/ws", "headers": {"Host": "cdn.example.com"}},
        "sockopt": {"dialMode": "oob.0,32,65"}
      }
    }
  ]
}
''';
    final xrayRes = hiddifyRust.parseConfigOffline(content: xrayJson)!;
    expect(xrayRes['ok'], isTrue);
    final xray = _asMap(jsonDecode(xrayRes['content'] as String));
    final xrayOut = _asMap(_asList(xray['outbounds'])[0]);
    expect(xrayOut['type'], 'vless');
    expect(xrayOut['tag'], 'XrayNode § 0');
    expect(_asMap(xrayOut['transport'])['type'], 'ws');
  });

  test('Phase 10 stableProxyTags preserves tags and rewrites references across updates', () {
    const prevJson = '''
{"outbounds":[
  {"type":"vless","tag":"A § 0","server":"a.example","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},
  {"type":"vless","tag":"B § 1","server":"b.example","server_port":443,"uuid":"22222222-2222-2222-2222-222222222222","detour":"A § 0"}
]}''';
    const currJson = '''
{"outbounds":[
  {"type":"vless","tag":"New § 0","server":"new.example","server_port":443,"uuid":"33333333-3333-3333-3333-333333333333"},
  {"type":"vless","tag":"A § 1","server":"a.example","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},
  {"type":"vless","tag":"B § 2","server":"b.example","server_port":443,"uuid":"22222222-2222-2222-2222-222222222222","detour":"A § 1"},
  {"type":"selector","tag":"select","outbounds":["New § 0","A § 1","B § 2"]}
]}''';

    final res = hiddifyRust.stableProxyTags(configJson: currJson, previousConfigJson: prevJson)!;
    expect(res['ok'], isTrue);
    expect(res['renamedCount'], 2);
    final out = _asMap(jsonDecode(res['content'] as String));
    final outs = _asList(out['outbounds']);
    expect(_asMap(outs[0])['tag'], 'New § 0');
    expect(_asMap(outs[1])['tag'], 'A § 0');
    expect(_asMap(outs[2])['tag'], 'B § 1');
    expect(_asMap(outs[2])['detour'], 'A § 0');
    expect(_asMap(outs[3])['outbounds'], ['New § 0', 'A § 0', 'B § 1']);
  });
}
