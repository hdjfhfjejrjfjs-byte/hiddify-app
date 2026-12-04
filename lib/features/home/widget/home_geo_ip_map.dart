import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/theme/theme_preferences.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/proxy/keep_top/country_names.dart';
import 'package:hiddify/features/proxy/keep_top/keep_tags_dialog.dart';
import 'package:hiddify/features/proxy/model/proxy_entity.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/features/home/widget/world_vector_map_data.dart'
    show kMapWorldH, kMapWorldW, latLonToWorldMapUV, latLonToWorldPoint;

const double _kConnectedDefaultZoom = 3.15;
const double _kIdleDefaultZoom = 1.04;
const double _kMinZoom = 0.85;
const double _kMaxZoom = 16.0;

/// ISO-2 country/region representative coordinates `(lat, lon)`.
const Map<String, (double, double)> countryRepresentativeCoords = {
  'JP': (35.68, 139.69),
  'SG': (1.35, 103.82),
  'HK': (22.32, 114.17),
  'TW': (25.03, 121.56),
  'KR': (37.57, 126.98),
  'MO': (22.20, 113.54),
  'CN': (31.23, 121.47),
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
/// then regional Indicator / localized city & country name hints, or empty string.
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

String _displayNodeName(OutboundInfo ob) => hiddifyRust.isAvailable
    ? ob.name
    : (ob.tagDisplay.isNotEmpty ? ob.tagDisplay : ob.tag.split('§').first.trim());

String _resolveOutboundCountryCode(OutboundInfo? ob, {String fallbackTag = ''}) {
  final pbIp = ob?.ipinfo;
  final ipCode = pbIp != null && pbIp.countryCode.trim().length == 2
      ? pbIp.countryCode.trim().toUpperCase()
      : '';
  if (ipCode.isNotEmpty) return ipCode == 'UK' ? 'GB' : ipCode;
  return inferRegionCodeFromTag(ob?.tag.isNotEmpty == true ? ob!.tag : fallbackTag);
}

Offset _resolveOutboundWorldPos(
  OutboundInfo? ob, {
  String fallbackTag = '',
  WorldVectorMapData? mapData,
}) {
  final pbIp = ob?.ipinfo;
  if (pbIp != null && (pbIp.latitude.abs() > 0.01 || pbIp.longitude.abs() > 0.01)) {
    return latLonToWorldPoint(pbIp.latitude, pbIp.longitude);
  }
  final code = _resolveOutboundCountryCode(ob, fallbackTag: fallbackTag);
  if (countryRepresentativeCoords[code] case (final lat, final lon)) {
    return latLonToWorldPoint(lat, lon);
  }
  if (mapData != null && code.isNotEmpty) {
    for (final c in mapData.countries) {
      if (c.iso2 == code) return c.worldPos;
    }
  }
  return latLonToWorldPoint(35.68, 139.69);
}

class _CountryNodeCluster {
  const _CountryNodeCluster({
    required this.countryCode,
    required this.countryLabel,
    required this.worldPos,
    required this.nodes,
    required this.bestDelay,
  });

  final String countryCode;
  final String countryLabel;
  final Offset worldPos;
  final List<OutboundInfo> nodes;
  final int? bestDelay;
}

class HomeGeoIpMap extends HookConsumerWidget {
  const HomeGeoIpMap({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    final appLocale = ref.watch(localePreferencesProvider);
    final langCode = appLocale.flutterLocale.languageCode;
    final isDark = theme.brightness == Brightness.dark;
    final trueBlack = ref.watch(themePreferencesProvider).trueBlack && isDark;
    final reduceAnimations = ref.watch(Preferences.reduceAnimations);

    final mapFuture = useMemoized(WorldVectorMapData.load);
    final mapSnapshot = useFuture(mapFuture, initialData: WorldVectorMapData.cached);
    final mapData = mapSnapshot.data;

    final isConnected = ref.watch(
      connectionNotifierProvider.select((s) => s.valueOrNull is Connected),
    );

    final card = ref.watch(activeProxyCardProvider);
    final fallbackActive = ref.watch(activeProxyNotifierProvider).valueOrNull;
    final liveGroup = ref.watch(proxiesOverviewNotifierProvider).valueOrNull;
    final offlineProxies = ref.watch(activeProfileProxiesProvider).valueOrNull;

    final chainStatus = ref.watch(ConfigOptions.chainStatus);
    final extraSecMode = ref.watch(ConfigOptions.extraSecurityMode);
    final unblockerMode = ref.watch(ConfigOptions.unblockerMode);

    final serverOutbound = card?.server ?? fallbackActive;
    final hopOutbound = card?.hop;

    final exitOutbound =
        (chainStatus == ChainStatus.extraSecurity && hopOutbound != null) ? hopOutbound : serverOutbound;
    final relayOutbound = switch (chainStatus) {
      ChainStatus.extraSecurity when hopOutbound != null => serverOutbound,
      ChainStatus.unblocker when hopOutbound != null => hopOutbound,
      _ => null,
    };

    final rawCode = _resolveOutboundCountryCode(exitOutbound, fallbackTag: serverOutbound?.tag ?? '');
    final targetWorld = _resolveOutboundWorldPos(
      exitOutbound,
      fallbackTag: serverOutbound?.tag ?? '',
      mapData: mapData,
    );
    final relayWorld = relayOutbound != null ? _resolveOutboundWorldPos(relayOutbound, mapData: mapData) : null;

    final pbIp = exitOutbound?.ipinfo;
    final hasLiveIp = pbIp != null && pbIp.ip.isNotEmpty && !pbIp.fromCache;
    final exitIp = hasLiveIp
        ? pbIp.ip
        : (pbIp != null && pbIp.ip.isNotEmpty ? pbIp.ip : t.pages.proxies.checkingIp);
    final city = pbIp != null && pbIp.city.isNotEmpty ? pbIp.city : '';
    final region = pbIp != null && pbIp.region.isNotEmpty ? pbIp.region : '';
    final org = pbIp != null && pbIp.org.isNotEmpty ? pbIp.org : '';

    String localizedCountryName(String code) {
      if (code.isEmpty) return '';
      if (mapData != null) {
        for (final c in mapData.countries) {
          if (c.iso2 == code) return c.localizedName(langCode);
        }
      }
      return countryNames[code] ?? code;
    }

    final countryTitle = localizedCountryName(rawCode);
    final locality = city.isNotEmpty ? city : region;
    final placeTitle = locality.isNotEmpty &&
            countryTitle.isNotEmpty &&
            locality.toLowerCase() != countryTitle.toLowerCase()
        ? '$locality · $countryTitle'
        : (locality.isNotEmpty ? locality : countryTitle);

    final rawNodeName = serverOutbound != null && serverOutbound.tag.isNotEmpty
        ? _displayNodeName(serverOutbound)
        : '';
    final groupLabel = card?.group;
    final nodeHeadline = groupLabel != null && groupLabel.isNotEmpty && rawNodeName.isNotEmpty
        ? '$groupLabel · $rawNodeName'
        : (rawNodeName.isNotEmpty ? rawNodeName : placeTitle);

    final delay = (exitOutbound?.urlTestDelay ?? 0) > 0
        ? exitOutbound!.urlTestDelay
        : (serverOutbound?.urlTestDelay ?? 0);
    final validDelay = ConnectionConst.isValidDelay(delay);

    final chainColor = switch (chainStatus) {
      ChainStatus.extraSecurity => extraSecMode == ChainMode.warp ? ChainConst.warpColor : ChainConst.psiphonColor,
      ChainStatus.unblocker => unblockerMode == ChainMode.warp ? ChainConst.warpColor : ChainConst.psiphonColor,
      ChainStatus.off => null,
    };
    final chainLabel = switch (chainStatus) {
      ChainStatus.extraSecurity => '${t.pages.settings.chain.quick.extraSecurity.title} (${extraSecMode.present(t)})',
      ChainStatus.unblocker => '${t.pages.settings.chain.quick.unblocker.title} (${unblockerMode.present(t)})',
      ChainStatus.off => null,
    };

    final subtitleParts = <String>[
      if (placeTitle.isNotEmpty && placeTitle != nodeHeadline) placeTitle,
      exitIp,
      if ((chainLabel ?? org).isNotEmpty) (chainLabel ?? org),
    ];
    final subtitleText = subtitleParts.join('  ·  ');

    // Build subscription country clusters so other available countries appear as clickable map pins!
    final clusters = useMemoized(() {
      final rawNodes = isConnected && liveGroup != null && liveGroup.items.isNotEmpty
          ? [for (final p in liveGroup.items) if (!p.isGroup) p]
          : offlineProxies != null
          ? [for (final p in offlineProxies) offlineProxyToOutboundInfo(p)]
          : const <OutboundInfo>[];
      final byCountry = <String, List<OutboundInfo>>{};
      for (final node in rawNodes) {
        final code = _resolveOutboundCountryCode(node);
        if (code.isEmpty) continue;
        (byCountry[code] ??= <OutboundInfo>[]).add(node);
      }
      final result = <_CountryNodeCluster>[];
      for (final entry in byCountry.entries) {
        final code = entry.key;
        final nodes = entry.value;
        int? best;
        OutboundInfo? withExactCoords;
        for (final n in nodes) {
          if (ConnectionConst.isValidDelay(n.urlTestDelay) && (best == null || n.urlTestDelay < best)) {
            best = n.urlTestDelay;
          }
          if (withExactCoords == null &&
              (n.ipinfo.latitude.abs() > 0.01 || n.ipinfo.longitude.abs() > 0.01)) {
            withExactCoords = n;
          }
        }
        final pos = _resolveOutboundWorldPos(
          withExactCoords ?? nodes.first,
          mapData: mapData,
        );
        result.add(
          _CountryNodeCluster(
            countryCode: code,
            countryLabel: localizedCountryName(code),
            worldPos: pos,
            nodes: nodes,
            bestDelay: best,
          ),
        );
      }
      return result;
    }, [isConnected, liveGroup, offlineProxies, mapData, langCode]);

    // Interactive camera state: centerWorld in [0..2048, 0..1024], zoom in [0.85..16.0]
    const defaultIdleWorld = Offset(kMapWorldW * 0.54, kMapWorldH * 0.45);
    final camWorld = useState<Offset>(isConnected ? targetWorld : defaultIdleWorld);
    final camZoom = useState<double>(isConnected ? _kConnectedDefaultZoom : _kIdleDefaultZoom);
    final userDetached = useState<bool>(false);
    final isDragging = useState<bool>(false);

    final flyCtrl = useAnimationController(
      duration: Duration(milliseconds: reduceAnimations ? 120 : 720),
    );
    final flyStartWorld = useRef<Offset>(camWorld.value);
    final flyEndWorld = useRef<Offset>(camWorld.value);
    final flyStartZoom = useRef<double>(camZoom.value);
    final flyEndZoom = useRef<double>(camZoom.value);

    useEffect(() {
      void tick() {
        final curveT = Curves.easeOutCubic.transform(flyCtrl.value);
        camWorld.value = Offset.lerp(flyStartWorld.value, flyEndWorld.value, curveT)!;
        camZoom.value = lerpDouble(flyStartZoom.value, flyEndZoom.value, curveT)!;
      }

      flyCtrl.addListener(tick);
      return () => flyCtrl.removeListener(tick);
    }, [flyCtrl]);

    void animateCameraTo(Offset destWorld, double destZoom, {int? durationMs, bool detach = false}) {
      userDetached.value = detach;
      flyStartWorld.value = camWorld.value;
      flyEndWorld.value = Offset(
        destWorld.dx.clamp(40.0, kMapWorldW - 40.0),
        destWorld.dy.clamp(40.0, kMapWorldH - 40.0),
      );
      flyStartZoom.value = camZoom.value;
      flyEndZoom.value = destZoom.clamp(_kMinZoom, _kMaxZoom);
      flyCtrl.duration = Duration(
        milliseconds: reduceAnimations ? 100 : (durationMs ?? 680),
      );
      flyCtrl.forward(from: 0);
    }

    // Automatically fly camera when connection status or active exit location changes!
    final targetKey =
        '$isConnected|${serverOutbound?.tag ?? ''}|$rawCode|${targetWorld.dx.toStringAsFixed(2)},${targetWorld.dy.toStringAsFixed(2)}';
    final prevTargetKey = useRef<String?>(null);
    useEffect(() {
      if (prevTargetKey.value == null) {
        prevTargetKey.value = targetKey;
        camWorld.value = isConnected ? targetWorld : defaultIdleWorld;
        camZoom.value = isConnected ? _kConnectedDefaultZoom : _kIdleDefaultZoom;
        return null;
      }
      if (prevTargetKey.value != targetKey) {
        prevTargetKey.value = targetKey;
        animateCameraTo(
          isConnected ? targetWorld : defaultIdleWorld,
          isConnected ? _kConnectedDefaultZoom : _kIdleDefaultZoom,
        );
      }
      return null;
    }, [targetKey]);

    final pulseCtrl = useAnimationController(duration: const Duration(milliseconds: 2200));
    useEffect(() {
      if (isConnected && !reduceAnimations) {
        pulseCtrl.repeat();
      } else {
        pulseCtrl.stop();
      }
      return null;
    }, [isConnected, reduceAnimations]);

    // Gesture scratchpad refs
    final gestureStartZoom = useRef<double>(camZoom.value);
    final gestureLastFocal = useRef<Offset>(Offset.zero);
    final trackpadStartZoom = useRef<double>(camZoom.value);
    final trackpadLastPan = useRef<Offset>(Offset.zero);

    final subscriptionCodes = useMemoized(
      () => {for (final c in clusters) c.countryCode},
      [clusters],
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: trueBlack
            ? Colors.black
            : (isDark ? const Color(0xFF0E131B) : const Color(0xFFEEF3F9)),
        gradient: trueBlack
            ? null
            : RadialGradient(
                center: const Alignment(0, -0.1),
                radius: 1.05,
                colors: isDark
                    ? const [Color(0xFF162030), Color(0xFF0D121A)]
                    : const [Color(0xFFF6F9FE), Color(0xFFE6EEF7)],
              ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewW = constraints.maxWidth;
          final viewH = constraints.maxHeight;
          final baseScale = math.max(viewW / kMapWorldW, viewH / kMapWorldH) * 0.98;

          return TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: isConnected ? 1.0 : 0.0),
            duration: Duration(milliseconds: reduceAnimations ? 120 : 600),
            curve: Curves.easeOutCubic,
            builder: (context, connBlend, _) {
              final s = baseScale * camZoom.value;
              final anchor = Offset(viewW * 0.5, lerpDouble(viewH * 0.5, viewH * 0.45, connBlend)!);
              final tx = anchor.dx - s * camWorld.value.dx;
              final ty = anchor.dy - s * camWorld.value.dy;

              Offset worldToScreen(Offset w) => Offset(tx + s * w.dx, ty + s * w.dy);

              void applyZoomAndPan({
                required Offset focalScreen,
                required double nextZoom,
                Offset screenPanDelta = Offset.zero,
              }) {
                flyCtrl.stop();
                userDetached.value = true;
                final curScale = baseScale * camZoom.value;
                final curTx = anchor.dx - curScale * camWorld.value.dx;
                final curTy = anchor.dy - curScale * camWorld.value.dy;

                // World coordinate currently under (focalScreen - screenPanDelta)
                final preFocal = focalScreen - screenPanDelta;
                final worldAtFocal = Offset(
                  (preFocal.dx - curTx) / curScale,
                  (preFocal.dy - curTy) / curScale,
                );

                final clampedZoom = nextZoom.clamp(_kMinZoom, _kMaxZoom);
                final newScale = baseScale * clampedZoom;
                final newTx = focalScreen.dx - newScale * worldAtFocal.dx;
                final newTy = focalScreen.dy - newScale * worldAtFocal.dy;

                final nextWorldX = ((anchor.dx - newTx) / newScale).clamp(20.0, kMapWorldW - 20.0);
                final nextWorldY = ((anchor.dy - newTy) / newScale).clamp(20.0, kMapWorldH - 20.0);

                camZoom.value = clampedZoom;
                camWorld.value = Offset(nextWorldX, nextWorldY);
              }

              final pinScreen = worldToScreen(targetWorld);
              final matrix = Matrix4.identity()
                ..translateByDouble(tx, ty, 0, 1)
                ..scaleByDouble(s, s, 1, 1);

              final contentOpacity = isConnected
                  ? 1.0
                  : (trueBlack ? 0.42 : (isDark ? 0.52 : 0.62));

              return ClipRect(
                child: SizedBox(
                  width: viewW,
                  height: viewH,
                  child: Stack(
                    children: [
                      // 1. GPU Vector World Stage (exact 2048x1024 aspect ratio, never squashed!)
                      Positioned(
                        left: 0,
                        top: 0,
                        width: kMapWorldW,
                        height: kMapWorldH,
                        child: Transform(
                          key: const ValueKey('home_geo_map_camera_transform'),
                          alignment: Alignment.topLeft,
                          transform: matrix,
                          child: SizedBox(
                            key: const ValueKey('home_geo_map_stage_box'),
                            width: kMapWorldW,
                            height: kMapWorldH,
                            child: Opacity(
                              opacity: contentOpacity,
                              child: AnimatedBuilder(
                                animation: pulseCtrl,
                                builder: (context, _) => CustomPaint(
                                  painter: _VectorWorldStagePainter(
                                    mapData: mapData,
                                    scale: s,
                                    isDark: isDark,
                                    trueBlack: trueBlack,
                                    isConnected: isConnected,
                                    activeCountryCode: isConnected ? rawCode : '',
                                    subscriptionCodes: subscriptionCodes,
                                    originWorld: latLonToWorldPoint(34.2, 114.0),
                                    relayWorld: relayWorld,
                                    targetWorld: targetWorld,
                                    routePhase: pulseCtrl.value,
                                    routeAlpha: connBlend,
                                    primaryColor: theme.colorScheme.primary,
                                    successColor: AppSemanticColors.of(context).success,
                                    chainColor: chainColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 2. Crisp 1:1 Screen-Space Geographic Labels (Countries + Cities)
                      if (mapData != null)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: Opacity(
                              opacity: isConnected ? 0.96 : 0.45,
                              child: CustomPaint(
                                painter: _VectorMapLabelsPainter(
                                  mapData: mapData,
                                  langCode: langCode,
                                  zoom: camZoom.value,
                                  scale: s,
                                  tx: tx,
                                  ty: ty,
                                  isDark: isDark,
                                  activeCountryCode: isConnected ? rawCode : '',
                                  avoidPinCenter: isConnected ? pinScreen : null,
                                ),
                              ),
                            ),
                          ),
                        ),

                      // 3. Interactive Pan / Wheel / Trackpad / Pinch / Double-Tap Surface
                      // Placed BEHIND pins, HUD, and +/- controls so buttons respond with 0ms delay!
                      Positioned.fill(
                        child: MouseRegion(
                          cursor: isDragging.value ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerSignal: (signal) {
                              if (signal is PointerScrollEvent) {
                                if (signal.scrollDelta.dy.abs() < 0.5) return;
                                final factor = math.exp(-signal.scrollDelta.dy * 0.0018);
                                applyZoomAndPan(
                                  focalScreen: signal.localPosition,
                                  nextZoom: camZoom.value * factor,
                                );
                              }
                            },
                            onPointerPanZoomStart: (_) {
                              trackpadStartZoom.value = camZoom.value;
                              trackpadLastPan.value = Offset.zero;
                            },
                            onPointerPanZoomUpdate: (event) {
                              final dPan = event.pan - trackpadLastPan.value;
                              trackpadLastPan.value = event.pan;
                              final nextZoom = (event.scale - 1.0).abs() > 0.002
                                  ? trackpadStartZoom.value * event.scale
                                  : camZoom.value;
                              applyZoomAndPan(
                                focalScreen: event.localPosition,
                                nextZoom: nextZoom,
                                screenPanDelta: dPan,
                              );
                            },
                            child: GestureDetector(
                              key: const ValueKey('map_interactive_surface'),
                              behavior: HitTestBehavior.opaque,
                              onDoubleTapDown: (details) {
                                final focal = details.localPosition;
                                final worldUnderTap = Offset((focal.dx - tx) / s, (focal.dy - ty) / s);
                                final nextZoom = (camZoom.value * 1.85).clamp(_kMinZoom, _kMaxZoom);
                                final nextScale = baseScale * nextZoom;
                                final nextTx = focal.dx - nextScale * worldUnderTap.dx;
                                final nextTy = focal.dy - nextScale * worldUnderTap.dy;
                                final nextCenter = Offset(
                                  ((anchor.dx - nextTx) / nextScale).clamp(20.0, kMapWorldW - 20.0),
                                  ((anchor.dy - nextTy) / nextScale).clamp(20.0, kMapWorldH - 20.0),
                                );
                                animateCameraTo(nextCenter, nextZoom, durationMs: 320, detach: true);
                              },
                              onScaleStart: (details) {
                                isDragging.value = true;
                                gestureStartZoom.value = camZoom.value;
                                gestureLastFocal.value = details.localFocalPoint;
                              },
                              onScaleUpdate: (details) {
                                final panDelta = details.localFocalPoint - gestureLastFocal.value;
                                gestureLastFocal.value = details.localFocalPoint;
                                final nextZoom = (details.scale - 1.0).abs() > 0.002
                                    ? gestureStartZoom.value * details.scale
                                    : camZoom.value;
                                applyZoomAndPan(
                                  focalScreen: details.localFocalPoint,
                                  nextZoom: nextZoom,
                                  screenPanDelta: panDelta,
                                );
                              },
                              onScaleEnd: (_) => isDragging.value = false,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                      ),

                      // 4. Clickable Subscription Country Node Pins (other available countries!)
                      for (final cluster in clusters)
                        if (!isConnected || cluster.countryCode != rawCode)
                          Builder(
                            builder: (context) {
                              final pt = worldToScreen(cluster.worldPos);
                              if (pt.dx < -80 ||
                                  pt.dx > viewW + 80 ||
                                  pt.dy < -60 ||
                                  pt.dy > viewH + 60) {
                                return const SizedBox.shrink();
                              }
                              return Positioned(
                                left: pt.dx,
                                top: pt.dy - 14,
                                child: FractionalTranslation(
                                  translation: const Offset(-0.5, 0),
                                  child: Opacity(
                                    opacity: isConnected ? 0.95 : 0.72,
                                    child: _MapCountryNodePin(
                                      cluster: cluster,
                                      compact: camZoom.value < 1.75,
                                      onTap: () => _handleCountryClusterTap(
                                        context: context,
                                        ref: ref,
                                        cluster: cluster,
                                        selectedTag: serverOutbound?.tag ?? '',
                                        onSwitched: () {
                                          userDetached.value = false;
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),

                      // 5. Active Exit Sonar Beacon (at exact geographic pin) & Viewport-Clamped Glass HUD Card
                      if (connBlend > 0.15) ...[
                        Builder(
                          builder: (context) {
                            final fade = ((connBlend - 0.15) / 0.85).clamp(0.0, 1.0);
                            final maxHudWidth = (viewW - 28.0).clamp(180.0, 344.0);
                            final minCenterX = math.min(viewW * 0.5, maxHudWidth * 0.5 + 14.0);
                            final maxCenterX = math.max(viewW * 0.5, viewW - maxHudWidth * 0.5 - 14.0);
                            final hudCenterX = pinScreen.dx.clamp(minCenterX, maxCenterX);
                            final hudTop = (pinScreen.dy + 28.0).clamp(10.0, math.max(10.0, viewH - 120.0)).toDouble();

                            return Stack(
                              children: [
                                if (pinScreen.dx > -36 &&
                                    pinScreen.dx < viewW + 36 &&
                                    pinScreen.dy > -36 &&
                                    pinScreen.dy < viewH + 36)
                                  Positioned(
                                    left: pinScreen.dx - 24,
                                    top: pinScreen.dy - 24,
                                    width: 48,
                                    height: 48,
                                    child: IgnorePointer(
                                      child: Opacity(
                                        opacity: fade,
                                        child: SizedBox(
                                          key: const ValueKey('home_exit_sonar_ring'),
                                          width: 48,
                                          height: 48,
                                          child: AnimatedBuilder(
                                            animation: pulseCtrl,
                                            builder: (context, _) => CustomPaint(
                                              painter: _SonarRingsPainter(
                                                phase: pulseCtrl.value,
                                                color: AppSemanticColors.of(context).success,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Positioned(
                                  left: hudCenterX,
                                  top: hudTop,
                                  child: FractionalTranslation(
                                    translation: const Offset(-0.5, 0),
                                    child: Opacity(
                                      opacity: fade,
                                      child: _ExitBeaconHud(
                                        maxCardWidth: maxHudWidth,
                                        identityKey:
                                            '${serverOutbound?.tag ?? ''}|$rawCode|$exitIp|$placeTitle',
                                        countryCode: rawCode,
                                        organization: org,
                                        nodeHeadline: nodeHeadline,
                                        subtitleText: subtitleText,
                                        delayMs: validDelay ? delay : null,
                                        onTap: isConnected ? () => context.goNamed('proxies') : null,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ],

                      // 6. Bottom-Right Interactive Map Controls (+ / - / Recenter)
                      PositionedDirectional(
                        end: 16,
                        bottom: 16,
                        child: _MapControlsOverlay(
                          detached: userDetached.value,
                          zoom: camZoom.value,
                          onZoomIn: () => animateCameraTo(
                            camWorld.value,
                            camZoom.value * 1.55,
                            durationMs: 240,
                            detach: true,
                          ),
                          onZoomOut: () => animateCameraTo(
                            camWorld.value,
                            camZoom.value / 1.55,
                            durationMs: 240,
                            detach: true,
                          ),
                          onRecenter: () => animateCameraTo(
                            isConnected ? targetWorld : defaultIdleWorld,
                            isConnected ? _kConnectedDefaultZoom : _kIdleDefaultZoom,
                            durationMs: 520,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _handleCountryClusterTap({
    required BuildContext context,
    required WidgetRef ref,
    required _CountryNodeCluster cluster,
    required String selectedTag,
    required VoidCallback onSwitched,
  }) async {
    if (cluster.nodes.isEmpty) return;
    if (cluster.nodes.length == 1) {
      onSwitched();
      await ref
          .read(proxiesOverviewNotifierProvider.notifier)
          .connectAndSelectProxy(cluster.nodes.single.tag);
      return;
    }

    final sortedNodes = [...cluster.nodes]..sort((a, b) {
      final va = ConnectionConst.isValidDelay(a.urlTestDelay);
      final vb = ConnectionConst.isValidDelay(b.urlTestDelay);
      if (va && !vb) return -1;
      if (!va && vb) return 1;
      if (va && vb) return a.urlTestDelay.compareTo(b.urlTestDelay);
      return a.tag.compareTo(b.tag);
    });

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 460),
      builder: (sheetCtx) {
        final theme = Theme.of(sheetCtx);
        final scheme = theme.colorScheme;
        final semantic = AppSemanticColors.of(sheetCtx);
        final t = ref.read(translationsProvider).requireValue;

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.62),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 16, 10),
                  child: Row(
                    children: [
                      IPCountryFlag(countryCode: cluster.countryCode, size: 28),
                      const Gap(10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cluster.countryLabel,
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            Text(
                              t.pages.profiles.nodeCount(n: sortedNodes.length),
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.bolt_rounded, size: 16),
                        label: Text(
                          cluster.bestDelay != null ? '${cluster.bestDelay} ms' : t.pages.proxies.sortOptions.delay,
                        ),
                        onPressed: () {
                          Navigator.of(sheetCtx).pop();
                          onSwitched();
                          unawaited(
                            ref
                                .read(proxiesOverviewNotifierProvider.notifier)
                                .connectAndSelectProxy(sortedNodes.first.tag),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: sortedNodes.length,
                    itemBuilder: (itemCtx, idx) {
                      final node = sortedNodes[idx];
                      final isSel = node.tag == selectedTag;
                      final valid = ConnectionConst.isValidDelay(node.urlTestDelay);
                      return ListTile(
                        dense: true,
                        selected: isSel,
                        leading: Icon(
                          isSel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                          size: 18,
                          color: isSel ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        title: Text(
                          _displayNodeName(node),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: node.type.isNotEmpty
                            ? Text(node.type.toUpperCase(), style: theme.textTheme.labelSmall)
                            : null,
                        trailing: valid
                            ? Text(
                                '${node.urlTestDelay} ms',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: semantic.delayColor(node.urlTestDelay),
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              )
                            : null,
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          onSwitched();
                          unawaited(
                            ref.read(proxiesOverviewNotifierProvider.notifier).connectAndSelectProxy(node.tag),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _VectorWorldStagePainter extends CustomPainter {
  _VectorWorldStagePainter({
    required this.mapData,
    required this.scale,
    required this.isDark,
    required this.trueBlack,
    required this.isConnected,
    required this.activeCountryCode,
    required this.subscriptionCodes,
    required this.originWorld,
    required this.targetWorld,
    required this.routePhase,
    required this.routeAlpha,
    required this.primaryColor,
    required this.successColor,
    this.relayWorld,
    this.chainColor,
  });

  final WorldVectorMapData? mapData;
  final double scale;
  final bool isDark;
  final bool trueBlack;
  final bool isConnected;
  final String activeCountryCode;
  final Set<String> subscriptionCodes;
  final Offset originWorld;
  final Offset? relayWorld;
  final Offset targetWorld;
  final double routePhase;
  final double routeAlpha;
  final Color primaryColor;
  final Color successColor;
  final Color? chainColor;

  @override
  void paint(Canvas canvas, Size size) {
    final data = mapData;
    final inv = 1.0 / math.max(0.2, scale);

    if (data != null) {
      // 1. Graticule lat/lon grid
      canvas.drawPath(
        data.graticuleMinorPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.65 * inv
          ..color = (isDark ? Colors.white : Colors.blueGrey.shade700).withValues(alpha: isDark ? 0.055 : 0.07),
      );
      canvas.drawPath(
        data.graticuleMajorPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85 * inv
          ..color = primaryColor.withValues(alpha: isDark ? 0.12 : 0.14),
      );

      // 2. All 238 countries & islands landmass fill + crisp hairline borders
      final landFill = trueBlack
          ? const Color(0xFF1A222E)
          : (isDark ? const Color(0xFF1E293B) : const Color(0xFFD5E1EF));
      final borderColor = isDark
          ? const Color(0xFF475569).withValues(alpha: 0.78)
          : const Color(0xFF94A3B8).withValues(alpha: 0.85);

      canvas.drawPath(data.allLandPath, Paint()..color = landFill);
      canvas.drawPath(
        data.allLandPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85 * inv
          ..strokeJoin = StrokeJoin.round
          ..color = borderColor,
      );

      // 3. Subtle tint on all countries available in the user's subscription
      for (final code in subscriptionCodes) {
        if (code == activeCountryCode) continue;
        final cPath = data.countryPaths[code];
        if (cPath == null) continue;
        canvas.drawPath(
          cPath,
          Paint()..color = primaryColor.withValues(alpha: isDark ? 0.15 : 0.13),
        );
        canvas.drawPath(
          cPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.05 * inv
            ..color = primaryColor.withValues(alpha: isDark ? 0.45 : 0.42),
        );
      }

      // 4. Luminous highlight on the currently connected country's territory!
      if (isConnected && activeCountryCode.isNotEmpty) {
        final activePath = data.countryPaths[activeCountryCode];
        if (activePath != null) {
          canvas.drawPath(
            activePath,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 4.5 * inv
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3.0 * inv)
              ..color = successColor.withValues(alpha: 0.36),
          );
          canvas.drawPath(
            activePath,
            Paint()..color = successColor.withValues(alpha: isDark ? 0.28 : 0.24),
          );
          canvas.drawPath(
            activePath,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.45 * inv
              ..strokeJoin = StrokeJoin.round
              ..color = successColor.withValues(alpha: 0.95),
          );
        }
      }
    }

    // 5. Flowing curved route arc(s)
    if (routeAlpha > 0.05) {
      final p1 = originWorld;
      final p2 = targetWorld;
      final dist = (p2 - p1).distance;
      if (dist >= 4) {
        canvas.drawCircle(
          p1,
          3.2 * inv,
          Paint()..color = primaryColor.withValues(alpha: 0.80 * routeAlpha),
        );
        if (chainColor != null) {
          final mid = relayWorld != null && (relayWorld! - p2).distance > 12.0
              ? relayWorld!
              : Offset(
                  (p1.dx + p2.dx) * 0.5 + (p2.dy - p1.dy) * 0.12,
                  math.min(p1.dy, p2.dy) - math.max(22.0, dist * 0.15),
                );
          _drawFlowingQuad(canvas, p1, mid, chainColor!, routePhase, routeAlpha, inv);
          _drawFlowingQuad(canvas, mid, p2, successColor, routePhase, routeAlpha, inv);
          canvas.drawCircle(mid, 3.8 * inv, Paint()..color = chainColor!.withValues(alpha: routeAlpha));
        } else {
          _drawFlowingQuad(
            canvas,
            p1,
            p2,
            successColor,
            routePhase,
            routeAlpha,
            inv,
            baseStartColor: primaryColor,
          );
        }
      }
    }
  }

  void _drawFlowingQuad(
    Canvas canvas,
    Offset a,
    Offset b,
    Color activeColor,
    double t,
    double alpha,
    double inv, {
    Color? baseStartColor,
  }) {
    final segDist = (b - a).distance;
    if (segDist < 2) return;
    final ctrl = Offset(
      (a.dx + b.dx) * 0.5,
      math.min(a.dy, b.dy) - math.max(18.0 * inv, segDist * 0.21),
    );
    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, b.dx, b.dy);

    final basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6 * inv
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        colors: [
          (baseStartColor ?? activeColor).withValues(alpha: 0.22 * alpha),
          activeColor.withValues(alpha: 0.78 * alpha),
        ],
      ).createShader(Rect.fromPoints(a, b));
    canvas.drawPath(path, basePaint);

    final dashPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 * inv
      ..strokeCap = StrokeCap.round
      ..color = activeColor.withValues(alpha: 0.92 * alpha);

    final dashLen = 7.0 * inv;
    final gapLen = 6.0 * inv;
    final step = dashLen + gapLen;
    for (final metric in path.computeMetrics()) {
      var start = -(t * step);
      while (start < metric.length) {
        final s0 = math.max(0.0, start);
        final e0 = math.min(metric.length, start + dashLen);
        if (e0 > s0) {
          canvas.drawPath(metric.extractPath(s0, e0), dashPaint);
        }
        start += step;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VectorWorldStagePainter old) =>
      old.mapData != mapData ||
      old.scale != scale ||
      old.isDark != isDark ||
      old.trueBlack != trueBlack ||
      old.isConnected != isConnected ||
      old.activeCountryCode != activeCountryCode ||
      old.subscriptionCodes != subscriptionCodes ||
      old.targetWorld != targetWorld ||
      old.relayWorld != relayWorld ||
      old.routePhase != routePhase ||
      old.routeAlpha != routeAlpha ||
      old.chainColor != chainColor;
}

class _VectorMapLabelsPainter extends CustomPainter {
  _VectorMapLabelsPainter({
    required this.mapData,
    required this.langCode,
    required this.zoom,
    required this.scale,
    required this.tx,
    required this.ty,
    required this.isDark,
    required this.activeCountryCode,
    this.avoidPinCenter,
  });

  final WorldVectorMapData mapData;
  final String langCode;
  final double zoom;
  final double scale;
  final double tx;
  final double ty;
  final bool isDark;
  final String activeCountryCode;
  final Offset? avoidPinCenter;

  @override
  void paint(Canvas canvas, Size size) {
    final placed = <Rect>[
      if (avoidPinCenter != null)
        Rect.fromCenter(center: avoidPinCenter! + const Offset(0, 26), width: 220, height: 84),
    ];

    final maxCountryRank = zoom < 1.5
        ? 2
        : zoom < 2.4
        ? 3
        : zoom < 3.8
        ? 5
        : 7;

    final countryColor = isDark
        ? const Color(0xFFCBD5E1).withValues(alpha: 0.72)
        : const Color(0xFF334155).withValues(alpha: 0.76);
    final haloColor = isDark
        ? const Color(0xFF0E131B).withValues(alpha: 0.82)
        : const Color(0xFFF1F5F9).withValues(alpha: 0.88);

    // 1. Country names
    for (final c in mapData.countries) {
      if (c.rank > maxCountryRank && c.iso2 != activeCountryCode) continue;
      final sx = tx + scale * c.worldPos.dx;
      final sy = ty + scale * c.worldPos.dy;
      if (sx < 24 || sx > size.width - 24 || sy < 18 || sy > size.height - 18) continue;

      final label = c.localizedName(langCode);
      if (label.isEmpty) continue;
      final isMajor = c.rank <= 2;
      final fontSize = isMajor ? 11.5 : 10.5;

      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: c.iso2 == activeCountryCode ? FontWeight.w700 : FontWeight.w600,
            letterSpacing: 0.4,
            color: countryColor,
            shadows: [Shadow(color: haloColor, blurRadius: 4)],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final rect = Rect.fromCenter(center: Offset(sx, sy), width: tp.width + 14, height: tp.height + 8);
      if (placed.any((r) => r.overlaps(rect))) continue;
      placed.add(rect);
      tp.paint(canvas, Offset(sx - tp.width * 0.5, sy - tp.height * 0.5));
    }

    // 2. City dots & names (progressive LOD as user zooms in!)
    if (zoom >= 1.75) {
      final maxCityTier = zoom < 2.8
          ? 1
          : zoom < 4.8
          ? 2
          : 3;
      final cityColor = isDark
          ? const Color(0xFFE2E8F0).withValues(alpha: 0.88)
          : const Color(0xFF1E293B).withValues(alpha: 0.88);
      final dotPaint = Paint()
        ..color = isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

      for (final city in mapData.cities) {
        final effectiveTier = city.iso2 == activeCountryCode ? city.tier - 1 : city.tier;
        if (effectiveTier > maxCityTier) continue;

        final sx = tx + scale * city.worldPos.dx;
        final sy = ty + scale * city.worldPos.dy;
        if (sx < 20 || sx > size.width - 20 || sy < 16 || sy > size.height - 16) continue;

        final label = city.localizedName(langCode);
        if (label.isEmpty) continue;

        final tp = TextPainter(
          text: TextSpan(
            text: label,
            style: TextStyle(
              fontSize: city.tier == 1 ? 10.5 : 9.8,
              fontWeight: city.tier == 1 ? FontWeight.w600 : FontWeight.w500,
              color: cityColor,
              shadows: [Shadow(color: haloColor, blurRadius: 3.5)],
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final box = Rect.fromLTWH(sx - 4, sy - tp.height * 0.5 - 2, tp.width + 14, tp.height + 4);
        if (placed.any((r) => r.overlaps(box))) continue;
        placed.add(box);

        canvas.drawCircle(Offset(sx, sy), city.tier == 1 ? 2.4 : 1.8, dotPaint);
        tp.paint(canvas, Offset(sx + 5, sy - tp.height * 0.5));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VectorMapLabelsPainter old) =>
      old.mapData != mapData ||
      old.langCode != langCode ||
      old.zoom != zoom ||
      old.scale != scale ||
      old.tx != tx ||
      old.ty != ty ||
      old.isDark != isDark ||
      old.activeCountryCode != activeCountryCode ||
      old.avoidPinCenter != avoidPinCenter;
}

class _MapCountryNodePin extends StatelessWidget {
  const _MapCountryNodePin({
    required this.cluster,
    required this.compact,
    required this.onTap,
  });

  final _CountryNodeCluster cluster;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final badgeText = cluster.bestDelay != null
        ? '${cluster.bestDelay}ms'
        : '${cluster.nodes.length}';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: scheme.primary,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 1.5),
            boxShadow: [BoxShadow(color: scheme.primary.withValues(alpha: 0.55), blurRadius: 6)],
          ),
        ),
        const Gap(3),
        Material(
          color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
          shape: StadiumBorder(
            side: BorderSide(color: scheme.primary.withValues(alpha: 0.45)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('map_country_pin_${cluster.countryCode}'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IPCountryFlag(countryCode: cluster.countryCode, size: 20, radius: 6),
                  const Gap(4),
                  if (!compact && cluster.countryLabel.isNotEmpty) ...[
                    Text(
                      cluster.countryLabel,
                      style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const Gap(4),
                  ],
                  Text(
                    badgeText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cluster.bestDelay != null
                          ? semantic.delayColor(cluster.bestDelay!)
                          : scheme.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MapControlsOverlay extends StatelessWidget {
  const _MapControlsOverlay({
    required this.detached,
    required this.zoom,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onRecenter,
  });

  final bool detached;
  final double zoom;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onRecenter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.86),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.75)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_zoom_in_btn'),
                icon: Icons.add_rounded,
                enabled: zoom < _kMaxZoom - 0.05,
                onTap: onZoomIn,
              ),
              SizedBox(width: 24, child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6))),
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_zoom_out_btn'),
                icon: Icons.remove_rounded,
                enabled: zoom > _kMinZoom + 0.05,
                onTap: onZoomOut,
              ),
              SizedBox(width: 24, child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6))),
              _MapCtrlIconBtn(
                buttonKey: const ValueKey('map_recenter_btn'),
                icon: Icons.my_location_rounded,
                highlighted: detached,
                onTap: onRecenter,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MapCtrlIconBtn extends StatelessWidget {
  const _MapCtrlIconBtn({
    required this.buttonKey,
    required this.icon,
    required this.onTap,
    this.enabled = true,
    this.highlighted = false,
  });

  final Key buttonKey;
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: highlighted ? scheme.primaryContainer.withValues(alpha: 0.7) : Colors.transparent,
      child: InkWell(
        key: buttonKey,
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 36,
          height: 34,
          child: Icon(
            icon,
            size: 18,
            color: !enabled
                ? scheme.onSurfaceVariant.withValues(alpha: 0.35)
                : (highlighted ? scheme.primary : scheme.onSurface),
          ),
        ),
      ),
    );
  }
}

class _ExitBeaconHud extends StatelessWidget {
  const _ExitBeaconHud({
    required this.maxCardWidth,
    required this.identityKey,
    required this.countryCode,
    required this.organization,
    required this.nodeHeadline,
    required this.subtitleText,
    required this.delayMs,
    this.onTap,
  });

  final double maxCardWidth;
  final String identityKey;
  final String countryCode;
  final String organization;
  final String nodeHeadline;
  final String subtitleText;
  final int? delayMs;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final green = AppSemanticColors.of(context).success;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxCardWidth),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Material(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.90),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: Color.lerp(scheme.outlineVariant, green, 0.42)!),
            ),
            child: InkWell(
              key: const ValueKey('home_exit_beacon_hud'),
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  child: Column(
                    key: ValueKey(identityKey),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (countryCode.isNotEmpty) ...[
                            IPCountryFlag(countryCode: countryCode, organization: organization, size: 24),
                            const Gap(7),
                          ],
                          Flexible(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 224),
                              child: Text(
                                nodeHeadline,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                          if (delayMs != null) ...[
                            const Gap(8),
                            Text(
                              '$delayMs ms',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: green,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                          const Gap(4),
                          Icon(Icons.chevron_right_rounded, size: 17, color: scheme.onSurfaceVariant),
                        ],
                      ),
                      const Gap(3),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: math.max(120.0, maxCardWidth - 28.0)),
                        child: Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SonarRingsPainter extends CustomPainter {
  const _SonarRingsPainter({required this.phase, required this.color});

  final double phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    for (final shift in [0.0, 0.5]) {
      final p = (phase + shift) % 1.0;
      final radius = 6.0 + 18.0 * Curves.easeOut.transform(p);
      final alpha = (1.0 - p) * 0.78;
      canvas.drawCircle(
        c,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..color = color.withValues(alpha: alpha),
      );
    }
    canvas.drawCircle(c, 7.5, Paint()..color = Colors.white.withValues(alpha: 0.94));
    canvas.drawCircle(c, 5.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _SonarRingsPainter old) => old.phase != phase || old.color != color;
}
