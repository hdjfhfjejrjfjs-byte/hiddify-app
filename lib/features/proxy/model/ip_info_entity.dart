import 'dart:convert';

import 'package:dart_mappable/dart_mappable.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';

part 'ip_info_entity.mapper.dart';

@MappableClass()
class IpInfo with IpInfoMappable {
  const IpInfo({
    required this.ip,
    required this.countryCode,
    this.region,
    this.city,
    this.timezone,
    this.asn,
    this.org,
    this.latitude,
    this.longitude,
  });

  final String ip;
  final String countryCode;
  final String? region;
  final String? city;
  final String? timezone;
  final String? asn;
  final String? org;
  final double? latitude;
  final double? longitude;

  /// Builds an [IpInfo] from a normalized Rust `IpInfoData` JSON map.
  factory IpInfo.fromRustMap(Map<String, dynamic> info) => IpInfo(
    ip: info['ip'] as String,
    countryCode: info['countryCode'] as String,
    region: info['region'] as String?,
    city: info['city'] as String?,
    timezone: info['timezone'] as String?,
    asn: info['asn'] as String?,
    org: info['org'] as String?,
    latitude: (info['latitude'] as num?)?.toDouble(),
    longitude: (info['longitude'] as num?)?.toDouble(),
  );

  factory IpInfo._fromRustParse(String source, Map<String, dynamic> json) {
    final result = hiddifyRust.require(
      hiddifyRust.parseIpInfo(source: source, payloadJson: jsonEncode(json)),
      'parseIpInfo',
    );
    if (result['ok'] != true || result['info'] is! Map<String, dynamic>) {
      throw FormatException((result['error'] as String?) ?? 'invalid ip info json');
    }
    return IpInfo.fromRustMap(result['info'] as Map<String, dynamic>);
  }

  /// Tries known response shapes until one parses. Used for custom `ipinfo-url`
  /// endpoints (and as a last-resort fallback for built-in sources).
  // ignore: prefer_constructors_over_static_methods
  static IpInfo parseFlexible(Map<String, dynamic> json) => IpInfo._fromRustParse('flexible', json);

  /// ipapi.co / custom panel schema.
  factory IpInfo.fromIpApiJson(Map<String, dynamic> json) => IpInfo._fromRustParse('ipapi', json);

  /// @Deprecated Use [fromIpApiJson].
  factory IpInfo.fromIpApiCoJson(Map<String, dynamic> json) => IpInfo.fromIpApiJson(json);

  factory IpInfo.fromIpInfoIoJson(Map<String, dynamic> json) => IpInfo._fromRustParse('ipinfo', json);

  factory IpInfo.fromIpSbJson(Map<String, dynamic> json) => IpInfo._fromRustParse('ipsb', json);

  factory IpInfo.fromIpwhoIsJson(Map<String, dynamic> json) => IpInfo._fromRustParse('ipwhois', json);

  factory IpInfo.fromIfconfigCoJson(Map<String, dynamic> json) => IpInfo._fromRustParse('ifconfig', json);
}
