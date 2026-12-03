import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/services.dart' show rootBundle;

const double kMapWorldW = 2048.0;
const double kMapWorldH = 1024.0;

final double _mTop = 1.25 * math.log(math.tan(math.pi / 4.0 + 0.4 * (83.0 * math.pi / 180.0)));
final double _mBot = 1.25 * math.log(math.tan(math.pi / 4.0 + 0.4 * (-62.0 * math.pi / 180.0)));
final double _mSpan = _mTop - _mBot;

/// Converts `(lat, lon)` in degrees into normalized `(u, v)` `[0..1, 0..1]` in Miller Cylindrical projection.
Offset latLonToWorldMapUV(double lat, double lon) {
  final cLon = lon.clamp(-180.0, 180.0);
  final cLat = lat.clamp(-62.0, 83.0);
  final u = (cLon + 180.0) / 360.0;
  final my = 1.25 * math.log(math.tan(math.pi / 4.0 + 0.4 * (cLat * math.pi / 180.0)));
  final v = (_mTop - my) / _mSpan;
  return Offset(u.clamp(0.0, 1.0), v.clamp(0.0, 1.0));
}

/// Converts `(lat, lon)` in degrees into world coordinates `[0..2048, 0..1024]`.
Offset latLonToWorldPoint(double lat, double lon) {
  final uv = latLonToWorldMapUV(lat, lon);
  return Offset(uv.dx * kMapWorldW, uv.dy * kMapWorldH);
}

class CountryLabelEntry {
  const CountryLabelEntry({
    required this.iso2,
    required this.nameEn,
    required this.nameZh,
    required this.nameFa,
    required this.rank,
    required this.worldPos,
  });

  final String iso2;
  final String nameEn;
  final String nameZh;
  final String nameFa;
  final int rank;
  final Offset worldPos;

  String localizedName(String languageCode) {
    if (languageCode.startsWith('zh')) return nameZh.isNotEmpty ? nameZh : nameEn;
    if (languageCode.startsWith('fa')) return nameFa.isNotEmpty ? nameFa : nameEn;
    return nameEn;
  }
}

class CityLabelEntry {
  const CityLabelEntry({
    required this.iso2,
    required this.nameEn,
    required this.nameZh,
    required this.nameFa,
    required this.tier,
    required this.worldPos,
  });

  final String iso2;
  final String nameEn;
  final String nameZh;
  final String nameFa;
  final int tier;
  final Offset worldPos;

  String localizedName(String languageCode) {
    if (languageCode.startsWith('zh')) return nameZh.isNotEmpty ? nameZh : nameEn;
    if (languageCode.startsWith('fa')) return nameFa.isNotEmpty ? nameFa : nameEn;
    return nameEn;
  }
}

class WorldVectorMapData {
  WorldVectorMapData._({
    required this.allLandPath,
    required this.graticuleMajorPath,
    required this.graticuleMinorPath,
    required this.countryPaths,
    required this.countries,
    required this.cities,
  });

  final Path allLandPath;
  final Path graticuleMajorPath;
  final Path graticuleMinorPath;
  final Map<String, Path> countryPaths;
  final List<CountryLabelEntry> countries;
  final List<CityLabelEntry> cities;

  static WorldVectorMapData? _cached;
  static Future<WorldVectorMapData>? _loading;

  static WorldVectorMapData? get cached => _cached;

  static Future<WorldVectorMapData> load() {
    if (_cached != null) return Future.value(_cached!);
    return _loading ??= _loadInternal();
  }

  static Future<WorldVectorMapData> _loadInternal() async {
    Uint8List? bytes;
    try {
      final bd = await rootBundle.load('assets/map/world_50m.bin');
      bytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    } catch (_) {
      for (final rel in ['assets/map/world_50m.bin', '../../assets/map/world_50m.bin']) {
        final f = File(rel);
        if (f.existsSync()) {
          bytes = await f.readAsBytes();
          break;
        }
      }
    }

    final graticuleMajor = Path();
    final graticuleMinor = Path();
    for (var lon = -150; lon <= 150; lon += 30) {
      final x = ((lon + 180.0) / 360.0) * kMapWorldW;
      final target = lon == 0 ? graticuleMajor : graticuleMinor;
      target
        ..moveTo(x, 0)
        ..lineTo(x, kMapWorldH);
    }
    for (final lat in [-45.0, -30.0, -23.44, -15.0, 0.0, 15.0, 23.44, 30.0, 45.0, 60.0, 75.0]) {
      final y = latLonToWorldPoint(lat, 0).dy;
      final target = (lat == 0.0 || lat.abs() == 23.44) ? graticuleMajor : graticuleMinor;
      target
        ..moveTo(0, y)
        ..lineTo(kMapWorldW, y);
    }

    if (bytes == null || bytes.length < 10) {
      return _cached = WorldVectorMapData._(
        allLandPath: Path(),
        graticuleMajorPath: graticuleMajor,
        graticuleMinorPath: graticuleMinor,
        countryPaths: const {},
        countries: const [],
        cities: const [],
      );
    }

    final view = ByteData.sublistView(bytes);
    var pos = 5; // skip b"HMAP\x01"

    String readStr() {
      final len = view.getUint8(pos);
      pos += 1;
      if (len == 0) return '';
      final s = utf8.decode(Uint8List.sublistView(bytes!, pos, pos + len), allowMalformed: true);
      pos += len;
      return s;
    }

    const inv65535W = kMapWorldW / 65535.0;
    const inv65535H = kMapWorldH / 65535.0;

    final allLand = Path();
    final countryPaths = <String, Path>{};
    final countries = <CountryLabelEntry>[];

    final countryCount = view.getUint16(pos, Endian.little);
    pos += 2;

    for (var i = 0; i < countryCount; i++) {
      final iso2 = readStr();
      final en = readStr();
      final zh = readStr();
      final fa = readStr();
      final rank = view.getUint8(pos);
      final lx = view.getUint16(pos + 1, Endian.little) * inv65535W;
      final ly = view.getUint16(pos + 3, Endian.little) * inv65535H;
      final ringCount = view.getUint16(pos + 5, Endian.little);
      pos += 7;

      final cPath = countryPaths[iso2] ?? Path();
      for (var r = 0; r < ringCount; r++) {
        final ptCount = view.getUint16(pos, Endian.little);
        pos += 2;
        if (ptCount > 0) {
          final x0 = view.getUint16(pos, Endian.little) * inv65535W;
          final y0 = view.getUint16(pos + 2, Endian.little) * inv65535H;
          pos += 4;
          cPath.moveTo(x0, y0);
          for (var k = 1; k < ptCount; k++) {
            final xk = view.getUint16(pos, Endian.little) * inv65535W;
            final yk = view.getUint16(pos + 2, Endian.little) * inv65535H;
            pos += 4;
            cPath.lineTo(xk, yk);
          }
          cPath.close();
        }
      }
      if (iso2.isNotEmpty) {
        countryPaths[iso2] = cPath;
      }
      allLand.addPath(cPath, Offset.zero);

      if (en.isNotEmpty) {
        countries.add(
          CountryLabelEntry(
            iso2: iso2,
            nameEn: en,
            nameZh: zh,
            nameFa: fa,
            rank: rank,
            worldPos: Offset(lx, ly),
          ),
        );
      }
    }

    countries.sort((a, b) => a.rank.compareTo(b.rank));

    final cities = <CityLabelEntry>[];
    if (pos + 2 <= bytes.length) {
      final cityCount = view.getUint16(pos, Endian.little);
      pos += 2;
      for (var i = 0; i < cityCount; i++) {
        final iso2 = readStr();
        final en = readStr();
        final zh = readStr();
        final fa = readStr();
        final tier = view.getUint8(pos);
        final cx = view.getUint16(pos + 1, Endian.little) * inv65535W;
        final cy = view.getUint16(pos + 3, Endian.little) * inv65535H;
        pos += 5;
        cities.add(
          CityLabelEntry(
            iso2: iso2,
            nameEn: en,
            nameZh: zh,
            nameFa: fa,
            tier: tier,
            worldPos: Offset(cx, cy),
          ),
        );
      }
      cities.sort((a, b) => a.tier.compareTo(b.tier));
    }

    return _cached = WorldVectorMapData._(
      allLandPath: allLand,
      graticuleMajorPath: graticuleMajor,
      graticuleMinorPath: graticuleMinor,
      countryPaths: countryPaths,
      countries: countries,
      cities: cities,
    );
  }
}
