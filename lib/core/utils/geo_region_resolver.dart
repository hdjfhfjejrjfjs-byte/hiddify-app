import 'dart:ui';

import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/keep_top/country_names.dart';
import 'package:hiddify/features/proxy/keep_top/keep_tags_dialog.dart';
import 'package:hiddify/features/proxy/model/proxy_entity.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';

/// ISO-2 country/region representative coordinates `(lat, lon)`.
const Map<String, (double, double)> countryRepresentativeCoords = {
  'JP': (35.68, 139.69),
  'SG': (1.35, 103.82),
  'HK': (22.32, 114.17),
  'TW': (25.03, 121.56),
  'KR': (37.57, 126.98),
  'MO': (22.20, 113.54),
  'CN': (31.23, 121.47),
  'AF': (34.53, 69.17),
  'MY': (3.14, 101.69),
  'TH': (13.76, 100.50),
  'VN': (21.03, 105.85),
  'PH': (14.60, 120.98),
  'ID': (-6.21, 106.85),
  'KH': (11.56, 104.93),
  'LA': (17.97, 102.63),
  'MM': (16.84, 96.17),
  'IN': (19.08, 72.88),
  'PK': (24.86, 67.00),
  'BD': (23.81, 90.41),
  'NP': (27.72, 85.32),
  'LK': (6.93, 79.86),
  'KZ': (43.22, 76.85),
  'UZ': (41.30, 69.24),
  'AE': (25.20, 55.27),
  'SA': (24.71, 46.68),
  'QA': (25.29, 51.53),
  'BH': (26.22, 50.59),
  'KW': (29.38, 47.98),
  'OM': (23.59, 58.38),
  'IL': (32.09, 34.78),
  'TR': (41.01, 28.98),
  'IR': (35.69, 51.39),
  'RU': (55.76, 37.62),
  'UA': (50.45, 30.52),
  'BY': (53.90, 27.57),
  'MD': (47.01, 28.86),
  'GE': (41.72, 44.83),
  'AM': (40.18, 44.51),
  'AZ': (40.41, 49.87),
  'PL': (52.23, 21.01),
  'FI': (60.17, 24.94),
  'SE': (59.33, 18.07),
  'NO': (59.91, 10.75),
  'DK': (55.68, 12.57),
  'IS': (64.15, -21.94),
  'EE': (59.44, 24.75),
  'LV': (56.95, 24.11),
  'LT': (54.69, 25.28),
  'DE': (50.11, 8.68),
  'NL': (52.37, 4.90),
  'BE': (50.85, 4.35),
  'LU': (49.61, 6.13),
  'FR': (48.86, 2.35),
  'CH': (47.38, 8.54),
  'AT': (48.21, 16.37),
  'CZ': (50.08, 14.44),
  'SK': (48.15, 17.11),
  'IT': (45.46, 9.19),
  'ES': (40.42, -3.70),
  'PT': (38.72, -9.14),
  'GB': (51.51, -0.13),
  'UK': (51.51, -0.13),
  'IE': (53.35, -6.26),
  'RO': (44.43, 26.10),
  'BG': (42.70, 23.32),
  'HU': (47.50, 19.04),
  'RS': (44.79, 20.45),
  'HR': (45.81, 15.98),
  'SI': (46.06, 14.51),
  'GR': (37.98, 23.73),
  'CY': (35.19, 33.38),
  'AL': (41.33, 19.82),
  'MK': (42.00, 21.43),
  'US': (36.17, -115.14),
  'CA': (43.65, -79.38),
  'MX': (19.43, -99.13),
  'PA': (8.98, -79.52),
  'CR': (9.93, -84.09),
  'BR': (-23.55, -46.63),
  'AR': (-34.60, -58.38),
  'CL': (-33.45, -70.67),
  'CO': (4.71, -74.07),
  'PE': (-12.05, -77.04),
  'AU': (-33.87, 151.21),
  'NZ': (-36.85, 174.76),
  'ZA': (-26.20, 28.05),
  'EG': (30.04, 31.24),
  'NG': (6.52, 3.38),
  'KE': (-1.29, 36.82),
  'MA': (33.57, -7.59),
};

const List<(Pattern, String)> _tagRegionHints = [
  ('香港', 'HK'),
  ('hong kong', 'HK'),
  ('hongkong', 'HK'),
  ('台湾', 'TW'),
  ('台灣', 'TW'),
  ('台北', 'TW'),
  ('新北', 'TW'),
  ('彰化', 'TW'),
  ('高雄', 'TW'),
  ('taiwan', 'TW'),
  ('taipei', 'TW'),
  ('澳门', 'MO'),
  ('澳門', 'MO'),
  ('macau', 'MO'),
  ('macao', 'MO'),
  ('日本', 'JP'),
  ('东京', 'JP'),
  ('東京', 'JP'),
  ('大阪', 'JP'),
  ('名古屋', 'JP'),
  ('福冈', 'JP'),
  ('japan', 'JP'),
  ('tokyo', 'JP'),
  ('osaka', 'JP'),
  ('新加坡', 'SG'),
  ('狮城', 'SG'),
  ('獅城', 'SG'),
  ('singapore', 'SG'),
  ('韩国', 'KR'),
  ('韓國', 'KR'),
  ('首尔', 'KR'),
  ('首爾', 'KR'),
  ('釜山', 'KR'),
  ('korea', 'KR'),
  ('seoul', 'KR'),
  ('美国', 'US'),
  ('美國', 'US'),
  ('洛杉矶', 'US'),
  ('圣何塞', 'US'),
  ('西雅图', 'US'),
  ('硅谷', 'US'),
  ('纽约', 'US'),
  ('达拉斯', 'US'),
  ('芝加哥', 'US'),
  ('凤凰城', 'US'),
  ('亚特兰大', 'US'),
  ('波特兰', 'US'),
  ('united states', 'US'),
  ('los angeles', 'US'),
  ('san jose', 'US'),
  ('seattle', 'US'),
  ('new york', 'US'),
  ('dallas', 'US'),
  ('chicago', 'US'),
  ('英国', 'GB'),
  ('英國', 'GB'),
  ('伦敦', 'GB'),
  ('曼彻斯特', 'GB'),
  ('united kingdom', 'GB'),
  ('london', 'GB'),
  ('德国', 'DE'),
  ('德國', 'DE'),
  ('法兰克福', 'DE'),
  ('慕尼黑', 'DE'),
  ('柏林', 'DE'),
  ('germany', 'DE'),
  ('frankfurt', 'DE'),
  ('法国', 'FR'),
  ('法國', 'FR'),
  ('巴黎', 'FR'),
  ('马赛', 'FR'),
  ('france', 'FR'),
  ('paris', 'FR'),
  ('荷兰', 'NL'),
  ('荷蘭', 'NL'),
  ('阿姆斯特丹', 'NL'),
  ('netherlands', 'NL'),
  ('amsterdam', 'NL'),
  ('俄罗斯', 'RU'),
  ('俄羅斯', 'RU'),
  ('莫斯科', 'RU'),
  ('伯力', 'RU'),
  ('圣彼得堡', 'RU'),
  ('russia', 'RU'),
  ('moscow', 'RU'),
  ('加拿大', 'CA'),
  ('多伦多', 'CA'),
  ('温哥华', 'CA'),
  ('蒙特利尔', 'CA'),
  ('canada', 'CA'),
  ('toronto', 'CA'),
  ('vancouver', 'CA'),
  ('澳大利亚', 'AU'),
  ('澳洲', 'AU'),
  ('悉尼', 'AU'),
  ('墨尔本', 'AU'),
  ('australia', 'AU'),
  ('sydney', 'AU'),
  ('新西兰', 'NZ'),
  ('奥克兰', 'NZ'),
  ('new zealand', 'NZ'),
  ('印度', 'IN'),
  ('孟买', 'IN'),
  ('新德里', 'IN'),
  ('india', 'IN'),
  ('mumbai', 'IN'),
  ('土耳其', 'TR'),
  ('伊斯坦布尔', 'TR'),
  ('turkey', 'TR'),
  ('istanbul', 'TR'),
  ('马来西亚', 'MY'),
  ('吉隆坡', 'MY'),
  ('malaysia', 'MY'),
  ('泰国', 'TH'),
  ('曼谷', 'TH'),
  ('thailand', 'TH'),
  ('bangkok', 'TH'),
  ('越南', 'VN'),
  ('胡志明', 'VN'),
  ('河内', 'VN'),
  ('vietnam', 'VN'),
  ('菲律宾', 'PH'),
  ('马尼拉', 'PH'),
  ('philippines', 'PH'),
  ('印尼', 'ID'),
  ('印度尼西亚', 'ID'),
  ('雅加达', 'ID'),
  ('indonesia', 'ID'),
  ('阿联酋', 'AE'),
  ('迪拜', 'AE'),
  ('dubai', 'AE'),
  ('巴西', 'BR'),
  ('圣保罗', 'BR'),
  ('brazil', 'BR'),
  ('阿根廷', 'AR'),
  ('布宜诺斯艾利斯', 'AR'),
  ('argentina', 'AR'),
  ('瑞士', 'CH'),
  ('苏黎世', 'CH'),
  ('switzerland', 'CH'),
  ('意大利', 'IT'),
  ('米兰', 'IT'),
  ('罗马', 'IT'),
  ('italy', 'IT'),
  ('西班牙', 'ES'),
  ('马德里', 'ES'),
  ('spain', 'ES'),
  ('瑞典', 'SE'),
  ('斯德哥尔摩', 'SE'),
  ('sweden', 'SE'),
  ('芬兰', 'FI'),
  ('赫尔辛基', 'FI'),
  ('finland', 'FI'),
  ('波兰', 'PL'),
  ('华沙', 'PL'),
  ('poland', 'PL'),
  ('乌克兰', 'UA'),
  ('基辅', 'UA'),
  ('ukraine', 'UA'),
  ('南非', 'ZA'),
  ('约翰内斯堡', 'ZA'),
  ('以色列', 'IL'),
  ('爱尔兰', 'IE'),
  ('奥地利', 'AT'),
  ('维也纳', 'AT'),
  ('比利时', 'BE'),
  ('捷克', 'CZ'),
  ('布拉格', 'CZ'),
  ('匈牙利', 'HU'),
  ('罗马尼亚', 'RO'),
  ('葡萄牙', 'PT'),
];

final RegExp _isoTokenRegex = RegExp(
  r'(?:^|[\s\[\(\-_\|/·•])(HK|TW|MO|JP|SG|KR|US|GB|UK|DE|FR|NL|RU|CA|AU|NZ|IN|TR|MY|TH|VN|PH|ID|AE|BR|AR|CH|IT|ES|SE|NO|FI|DK|PL|UA|ZA|IL|IE|AT|BE|CZ|HU|RO|PT)(?:$|[\s\]\)\-_\|/·•0-9])',
  caseSensitive: false,
);

/// Extracts a 2-letter ISO country code from [tag] via Unicode flag emoji first,
/// then Rust parser / localized city & country name hints, or empty string.
String inferRegionCodeFromTag(String tag) {
  if (tag.isEmpty) return '';
  final runes = tag.runes.toList(growable: false);
  for (var i = 0; i + 1 < runes.length; i++) {
    final a = runes[i];
    final b = runes[i + 1];
    if (a >= 0x1F1E6 && a <= 0x1F1FF && b >= 0x1F1E6 && b <= 0x1F1FF) {
      final code = String.fromCharCodes([0x41 + (a - 0x1F1E6), 0x41 + (b - 0x1F1E6)]);
      return code == 'UK' ? 'GB' : code;
    }
  }
  if (hiddifyRust.isAvailable) {
    final rustCode = countryOf(tag)?.trim().toUpperCase();
    if (rustCode != null && rustCode.length == 2) {
      return rustCode == 'UK' ? 'GB' : rustCode;
    }
  }
  final lower = tag.split('§').first.toLowerCase();
  for (final (pattern, code) in _tagRegionHints) {
    if (lower.contains(pattern)) return code;
  }
  final tokenMatch = _isoTokenRegex.firstMatch(tag.split('§').first);
  if (tokenMatch != null) {
    final code = tokenMatch.group(1)!.toUpperCase();
    return code == 'UK' ? 'GB' : code;
  }
  return '';
}

String displayOutboundNodeName(OutboundInfo ob) => hiddifyRust.isAvailable
    ? ob.name
    : (ob.tagDisplay.isNotEmpty ? ob.tagDisplay : ob.tag.split('§').first.trim());

String resolveOutboundCountryCode(
  OutboundInfo? ob, {
  String fallbackTag = '',
  bool allowIpInfo = true,
}) {
  if (allowIpInfo) {
    final pbIp = ob?.ipinfo;
    final ipCode = pbIp != null && pbIp.countryCode.trim().length == 2
        ? pbIp.countryCode.trim().toUpperCase()
        : '';
    if (ipCode.isNotEmpty) return ipCode == 'UK' ? 'GB' : ipCode;
  }
  return inferRegionCodeFromTag(ob?.tag.isNotEmpty == true ? ob!.tag : fallbackTag);
}

/// Resolves world-space map coordinates `[0..2048, 0..1024]` for [ob].
///
/// When [defaultPos] is null and neither live GeoIP nor country centroid matches, returns null
/// instead of inventing a false coordinate (such as Tokyo for unknown chain hops).
Offset? resolveOutboundWorldPosOrNull(
  OutboundInfo? ob, {
  String fallbackTag = '',
  WorldVectorMapData? mapData,
  bool allowIpInfo = true,
}) {
  if (allowIpInfo) {
    final pbIp = ob?.ipinfo;
    if (pbIp != null && (pbIp.latitude.abs() > 0.01 || pbIp.longitude.abs() > 0.01)) {
      return latLonToWorldPoint(pbIp.latitude, pbIp.longitude);
    }
  }
  final code = resolveOutboundCountryCode(
    ob,
    fallbackTag: fallbackTag,
    allowIpInfo: allowIpInfo,
  );
  if (countryRepresentativeCoords[code] case (final lat, final lon)) {
    return latLonToWorldPoint(lat, lon);
  }
  if (mapData != null && code.isNotEmpty) {
    for (final c in mapData.countries) {
      if (c.iso2 == code) return c.worldPos;
    }
  }
  return null;
}

/// Resolves the user's origin world coordinate from routing [region] (or device locale region
/// when `Region.other`), returning `null` if unknown rather than hardcoding central China.
Offset? resolveOriginWorldPos({
  required Region region,
  String? localeCountryCode,
  String activeExitCountryCode = '',
}) {
  final latLon = switch (region) {
    Region.cn => (34.20, 114.00),
    Region.ir => (35.69, 51.39),
    Region.ru => (55.76, 37.62),
    Region.af => (34.53, 69.17),
    Region.id => (-6.21, 106.85),
    Region.tr => (41.01, 28.98),
    Region.br => (-23.55, -46.63),
    Region.other => null,
  };
  if (latLon != null) {
    return latLonToWorldPoint(latLon.$1, latLon.$2);
  }
  final normLocale = localeCountryCode?.trim().toUpperCase();
  if (normLocale != null &&
      normLocale.length == 2 &&
      normLocale != activeExitCountryCode &&
      countryRepresentativeCoords.containsKey(normLocale)) {
    final c = countryRepresentativeCoords[normLocale]!;
    return latLonToWorldPoint(c.$1, c.$2);
  }
  return null;
}

/// Role of a geographic point along the proxy route on the home map.
enum MapHopRole {
  /// The user's real (or estimated) origin location before entering the proxy tunnel.
  origin,

  /// An intermediate proxy/relay hop (Unblocker WARP/Psiphon, Extra Security entry server, or detour hop).
  relay,

  /// The final egress exit where traffic reaches the destination internet.
  exit,
}

/// One resolved hop along the active connection path (`Origin -> Hop 1 -> ... -> Exit`).
class MapRouteHop {
  const MapRouteHop({
    required this.role,
    required this.stepIndex,
    required this.id,
    required this.title,
    required this.placeLabel,
    required this.countryCode,
    required this.worldPos,
    required this.accentColor,
    this.ip = '',
    this.org = '',
    this.delayMs,
    this.isEstimated = false,
    this.isConnecting = false,
    this.outbound,
    this.chainMode,
  });

  final MapHopRole role;
  final int stepIndex;
  final String id;
  final String title;
  final String placeLabel;
  final String countryCode;
  final Offset worldPos;
  final Color accentColor;
  final String ip;
  final String org;
  final int? delayMs;
  final bool isEstimated;
  final bool isConnecting;
  final OutboundInfo? outbound;
  final ChainMode? chainMode;
}

/// Resolves representative world coordinates `[0..2048, 0..1024]` for an ISO-2 [code].
Offset? resolveCountryWorldPos(String code, {WorldVectorMapData? mapData}) {
  final norm = code.trim().toUpperCase() == 'UK' ? 'GB' : code.trim().toUpperCase();
  if (norm.isEmpty) return null;
  if (countryRepresentativeCoords[norm] case (final lat, final lon)) {
    return latLonToWorldPoint(lat, lon);
  }
  final data = mapData ?? WorldVectorMapData.cached;
  if (data != null) {
    for (final c in data.countries) {
      if (c.iso2 == norm) return c.worldPos;
    }
  }
  return null;
}

/// Resolves the ISO-2 country code of the user's static routing [region] or device [localeCountryCode].
String resolveFallbackOriginCountryCode({
  required Region region,
  String? localeCountryCode,
}) {
  final byRegion = switch (region) {
    Region.cn => 'CN',
    Region.ir => 'IR',
    Region.ru => 'RU',
    Region.af => 'AF',
    Region.id => 'ID',
    Region.tr => 'TR',
    Region.br => 'BR',
    Region.other => '',
  };
  if (byRegion.isNotEmpty) return byRegion;
  final normLocale = localeCountryCode?.trim().toUpperCase() ?? '';
  if (normLocale.length == 2) {
    final code = normLocale == 'UK' ? 'GB' : normLocale;
    if (countryRepresentativeCoords.containsKey(code)) return code;
  }
  return '';
}

/// Builds a human-readable `"City · Country"` (or `"Country"`) place label.
String formatPlaceLabel({
  required String countryCode,
  required String langCode,
  String city = '',
  String region = '',
  WorldVectorMapData? mapData,
}) {
  final data = mapData ?? WorldVectorMapData.cached;
  final countryTitle = localizedCountryLabel(countryCode, langCode: langCode, mapData: data);
  var englishCountry = countryNames[countryCode] ?? '';
  if (data != null && countryCode.isNotEmpty) {
    for (final c in data.countries) {
      if (c.iso2 == countryCode && c.nameEn.isNotEmpty) {
        englishCountry = c.nameEn;
        break;
      }
    }
  }

  var locality = city.trim().isNotEmpty ? city.trim() : region.trim();
  if (locality.isNotEmpty) {
    final lowerLoc = locality.toLowerCase();
    if ((countryTitle.isNotEmpty && lowerLoc == countryTitle.toLowerCase()) ||
        (englishCountry.isNotEmpty && lowerLoc == englishCountry.toLowerCase())) {
      return countryTitle.isNotEmpty ? countryTitle : locality;
    }
    if (data != null && countryCode.isNotEmpty) {
      for (final c in data.cities) {
        if (c.iso2 == countryCode && c.nameEn.toLowerCase() == lowerLoc) {
          final localizedCity = c.localizedName(langCode);
          if (localizedCity.isNotEmpty) locality = localizedCity;
          break;
        }
      }
    }
  }

  if (locality.isNotEmpty &&
      countryTitle.isNotEmpty &&
      locality.toLowerCase() != countryTitle.toLowerCase()) {
    return '$locality · $countryTitle';
  }
  return locality.isNotEmpty ? locality : countryTitle;
}

/// Walks visible `detour` references backwards from [leaf] using [allOutbounds], returning
/// `[earliestDetour, ..., leaf]` in traffic traversal order (guarding against cycles & hidden tags).
List<OutboundInfo> resolveDetourChain(OutboundInfo? leaf, List<OutboundInfo> allOutbounds) {
  if (leaf == null) return const [];
  final byTag = <String, OutboundInfo>{for (final ob in allOutbounds) ob.tag: ob};
  final chain = <OutboundInfo>[leaf];
  final seen = <String>{leaf.tag};
  var current = leaf;
  for (var depth = 0; depth < 6; depth++) {
    final nextTag = current.detour.trim();
    if (nextTag.isEmpty || nextTag.contains('§hide§') || seen.contains(nextTag)) break;
    final next = byTag[nextTag];
    if (next == null) break;
    seen.add(nextTag);
    chain.add(next);
    current = next;
  }
  return chain.reversed.toList(growable: false);
}

String _chainModeDisplayName(
  ChainMode mode,
  OutboundInfo? hopOutbound, {
  String profileFallbackLabel = 'Profile',
}) {
  if (hopOutbound != null) {
    final clean = displayOutboundNodeName(hopOutbound).trim();
    if (mode == ChainMode.profile && clean.isNotEmpty) return clean;
  }
  return switch (mode) {
    ChainMode.warp => 'Cloudflare WARP',
    ChainMode.psiphon => 'Psiphon',
    ChainMode.profile => profileFallbackLabel,
  };
}

String _chainModeDefaultOrg(ChainMode mode) => switch (mode) {
  ChainMode.warp => 'Cloudflare',
  ChainMode.psiphon => 'Psiphon',
  ChainMode.profile => '',
};

/// Resolves the ordered route hops (`[Origin?, Hop 1, ..., Exit]`) for the home map.
///
/// Supports:
/// - Real direct [originGeo] (exact lat/lon, city, country, IP) with fallback to routing [userRegion] / locale.
/// - Single-hop proxy connections (`Origin -> Exit`).
/// - Multi-hop chains:
///   - `ChainStatus.extraSecurity`: `Origin -> [...detours, Server] -> WARP/Psiphon/Profile (Exit)`.
///   - `ChainStatus.unblocker`: `Origin -> WARP/Psiphon/Profile (Hop 1) -> [...detours] -> Server (Exit)`.
///   - Custom profile `detour` chains (`Origin -> Detour 1 -> ... -> Server`).
List<MapRouteHop> buildMapRouteHops({
  required OriginGeoInfo? originGeo,
  required Region userRegion,
  required String? localeCountryCode,
  required OutboundInfo? serverOutbound,
  required OutboundInfo? hopOutbound,
  required List<OutboundInfo> allOutbounds,
  required ChainStatus chainStatus,
  required ChainMode extraSecMode,
  required ChainMode unblockerMode,
  required PsiphonRegion extraSecPsiphonRegion,
  required PsiphonRegion unblockerPsiphonRegion,
  required WorldVectorMapData? mapData,
  required String langCode,
  required bool allowIpInfo,
  required Color primaryColor,
  required Color relayColor,
  required Color successColor,
  required Color? chainColor,
  required Offset fallbackExitWorld,
  String chainProfileFallbackLabel = 'Profile',
  String? groupLabel,
}) {
  final hops = <MapRouteHop>[];

  // 1. Determine proxy detour sequence for the selected server.
  final serverChain = resolveDetourChain(serverOutbound, allOutbounds);

  // Helper to resolve a chain hop (WARP / Psiphon / Profile).
  MapRouteHop buildChainHop({
    required MapHopRole role,
    required int stepIndex,
    required ChainMode mode,
    required PsiphonRegion psiphonRegion,
    required Offset fallbackPos,
    required Color color,
  }) {
    final pbIp = allowIpInfo ? hopOutbound?.ipinfo : null;
    final ipCode = pbIp != null && pbIp.countryCode.trim().length == 2
        ? (pbIp.countryCode.trim().toUpperCase() == 'UK' ? 'GB' : pbIp.countryCode.trim().toUpperCase())
        : '';
    final psiphonFallbackCode =
        mode == ChainMode.psiphon && psiphonRegion != PsiphonRegion.auto ? psiphonRegion.key : '';
    final tagCode = hopOutbound != null ? inferRegionCodeFromTag(hopOutbound.tag) : '';
    final countryCode = ipCode.isNotEmpty
        ? ipCode
        : (psiphonFallbackCode.isNotEmpty ? psiphonFallbackCode : tagCode);

    final exactWorld = hopOutbound != null
        ? resolveOutboundWorldPosOrNull(hopOutbound, mapData: mapData, allowIpInfo: allowIpInfo)
        : null;
    final countryWorld = exactWorld ?? resolveCountryWorldPos(countryCode, mapData: mapData);
    final worldPos = countryWorld ?? fallbackPos;
    final isEstimated = exactWorld == null || (pbIp == null || pbIp.ip.isEmpty);
    final isConnecting =
        hopOutbound == null ||
        (hopOutbound.status != Status.READY && hopOutbound.status != Status.FAILED);
    final ip = allowIpInfo && pbIp != null ? pbIp.ip : '';
    final org = allowIpInfo && pbIp != null && pbIp.org.isNotEmpty
        ? pbIp.org
        : _chainModeDefaultOrg(mode);
    final placeLabel = formatPlaceLabel(
      countryCode: countryCode,
      langCode: langCode,
      city: allowIpInfo && pbIp != null ? pbIp.city : '',
      region: allowIpInfo && pbIp != null ? pbIp.region : '',
      mapData: mapData,
    );
    final delay = hopOutbound?.urlTestDelay ?? 0;

    return MapRouteHop(
      role: role,
      stepIndex: stepIndex,
      id: role == MapHopRole.exit ? 'exit_chain_${mode.name}' : 'relay_chain_${mode.name}_$stepIndex',
      title: _chainModeDisplayName(
        mode,
        hopOutbound,
        profileFallbackLabel: chainProfileFallbackLabel,
      ),
      placeLabel: placeLabel,
      countryCode: countryCode,
      worldPos: worldPos,
      accentColor: color,
      ip: ip,
      org: org,
      delayMs: ConnectionConst.isValidDelay(delay) ? delay : null,
      isEstimated: isEstimated,
      isConnecting: isConnecting,
      outbound: hopOutbound,
      chainMode: mode,
    );
  }

  MapRouteHop buildServerHop({
    required OutboundInfo ob,
    required MapHopRole role,
    required int stepIndex,
    required Offset fallbackPos,
    required Color color,
    String? prefixGroup,
  }) {
    final pbIp = allowIpInfo ? ob.ipinfo : null;
    final code = resolveOutboundCountryCode(ob, allowIpInfo: allowIpInfo);
    final pos = resolveOutboundWorldPosOrNull(ob, mapData: mapData, allowIpInfo: allowIpInfo) ?? fallbackPos;
    final placeLabel = formatPlaceLabel(
      countryCode: code,
      langCode: langCode,
      city: allowIpInfo && pbIp != null ? pbIp.city : '',
      region: allowIpInfo && pbIp != null ? pbIp.region : '',
      mapData: mapData,
    );
    final rawName = ob.tag.isNotEmpty ? displayOutboundNodeName(ob) : '';
    final title = prefixGroup != null && prefixGroup.isNotEmpty && rawName.isNotEmpty
        ? '$prefixGroup · $rawName'
        : (rawName.isNotEmpty ? rawName : placeLabel);
    final delay = ob.urlTestDelay;
    return MapRouteHop(
      role: role,
      stepIndex: stepIndex,
      id: role == MapHopRole.exit ? 'exit_server' : 'relay_server_${stepIndex}_${ob.tag}',
      title: title,
      placeLabel: placeLabel,
      countryCode: code,
      worldPos: pos,
      accentColor: color,
      ip: allowIpInfo && pbIp != null ? pbIp.ip : '',
      org: allowIpInfo && pbIp != null ? pbIp.org : '',
      delayMs: ConnectionConst.isValidDelay(delay) ? delay : null,
      isEstimated: !(allowIpInfo && pbIp != null && (pbIp.latitude.abs() > 0.01 || pbIp.longitude.abs() > 0.01)),
      isConnecting: ob.status != Status.READY && ob.status != Status.FAILED && delay == 0,
      outbound: ob,
    );
  }

  // 2. Build the ordered proxy hops (steps 1..N) first so we know active exit country for origin fallback.
  final proxyHops = <MapRouteHop>[];
  var nextStep = 1;

  if (chainStatus == ChainStatus.unblocker) {
    // Origin -> Unblocker (WARP/Psiphon/Profile) -> [...detours] -> Server (Exit)
    proxyHops.add(
      buildChainHop(
        role: MapHopRole.relay,
        stepIndex: nextStep++,
        mode: unblockerMode,
        psiphonRegion: unblockerPsiphonRegion,
        fallbackPos: fallbackExitWorld,
        color: chainColor ?? relayColor,
      ),
    );
    for (var i = 0; i < serverChain.length; i++) {
      final ob = serverChain[i];
      final isExit = i == serverChain.length - 1;
      proxyHops.add(
        buildServerHop(
          ob: ob,
          role: isExit ? MapHopRole.exit : MapHopRole.relay,
          stepIndex: nextStep++,
          fallbackPos: fallbackExitWorld,
          color: isExit ? successColor : relayColor,
          prefixGroup: isExit ? groupLabel : null,
        ),
      );
    }
  } else if (chainStatus == ChainStatus.extraSecurity) {
    // Origin -> [...detours, Server] -> Extra Security (WARP/Psiphon/Profile, Exit)
    for (var i = 0; i < serverChain.length; i++) {
      final ob = serverChain[i];
      final isPrimaryServer = i == serverChain.length - 1;
      proxyHops.add(
        buildServerHop(
          ob: ob,
          role: MapHopRole.relay,
          stepIndex: nextStep++,
          fallbackPos: fallbackExitWorld,
          color: isPrimaryServer ? (chainColor ?? relayColor) : relayColor,
          prefixGroup: isPrimaryServer ? groupLabel : null,
        ),
      );
    }
    final lastRelayPos = proxyHops.isNotEmpty ? proxyHops.last.worldPos : fallbackExitWorld;
    proxyHops.add(
      buildChainHop(
        role: MapHopRole.exit,
        stepIndex: nextStep++,
        mode: extraSecMode,
        psiphonRegion: extraSecPsiphonRegion,
        fallbackPos: lastRelayPos,
        color: successColor,
      ),
    );
  } else {
    // ChainStatus.off: Origin -> [...detours] -> Server (Exit)
    for (var i = 0; i < serverChain.length; i++) {
      final ob = serverChain[i];
      final isExit = i == serverChain.length - 1;
      proxyHops.add(
        buildServerHop(
          ob: ob,
          role: isExit ? MapHopRole.exit : MapHopRole.relay,
          stepIndex: nextStep++,
          fallbackPos: fallbackExitWorld,
          color: isExit ? successColor : relayColor,
          prefixGroup: isExit ? groupLabel : null,
        ),
      );
    }
  }

  final exitCode = proxyHops.isNotEmpty ? proxyHops.last.countryCode : '';

  // 3. Resolve Origin (step 0): prefer real direct GeoIP when allowIpInfo is true, else region/locale fallback.
  MapRouteHop? originHop;
  if (allowIpInfo && originGeo != null) {
    final pos = originGeo.hasCoordinates
        ? latLonToWorldPoint(originGeo.latitude!, originGeo.longitude!)
        : resolveCountryWorldPos(originGeo.countryCode, mapData: mapData);
    if (pos != null) {
      final place = formatPlaceLabel(
        countryCode: originGeo.countryCode,
        langCode: langCode,
        city: originGeo.city,
        region: originGeo.region,
        mapData: mapData,
      );
      originHop = MapRouteHop(
        role: MapHopRole.origin,
        stepIndex: 0,
        id: 'origin',
        title: place.isNotEmpty ? place : originGeo.countryCode,
        placeLabel: place,
        countryCode: originGeo.countryCode,
        worldPos: pos,
        accentColor: primaryColor,
        ip: originGeo.ip,
        org: originGeo.org,
      );
    }
  }
  if (originHop == null) {
    final fallbackCode = resolveFallbackOriginCountryCode(
      region: userRegion,
      localeCountryCode: localeCountryCode,
    );
    final fallbackPos = resolveOriginWorldPos(
          region: userRegion,
          localeCountryCode: localeCountryCode,
          activeExitCountryCode: exitCode,
        ) ??
        resolveCountryWorldPos(fallbackCode, mapData: mapData);
    if (fallbackPos != null && fallbackCode.isNotEmpty) {
      final place = formatPlaceLabel(
        countryCode: fallbackCode,
        langCode: langCode,
        mapData: mapData,
      );
      originHop = MapRouteHop(
        role: MapHopRole.origin,
        stepIndex: 0,
        id: 'origin',
        title: place.isNotEmpty ? place : fallbackCode,
        placeLabel: place,
        countryCode: fallbackCode,
        worldPos: fallbackPos,
        accentColor: primaryColor,
        isEstimated: true,
      );
    }
  }

  if (originHop != null) {
    hops.add(originHop);
  }
  hops.addAll(proxyHops);
  return hops;
}

/// Localized country name for [code] using cached Natural Earth vector labels when available,
/// falling back to `countryNames[code]`.
String localizedCountryLabel(
  String code, {
  required String langCode,
  WorldVectorMapData? mapData,
}) {
  if (code.isEmpty) return '';
  final data = mapData ?? WorldVectorMapData.cached;
  if (data != null) {
    for (final c in data.countries) {
      if (c.iso2 == code) return c.localizedName(langCode);
    }
  }
  return countryNames[code] ?? code;
}
