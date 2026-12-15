import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';

/// Material 3 harmonized color palette for the home world map layers (ocean, land, borders, labels, and halos).
@immutable
class MapThemePalette {
  const MapThemePalette({
    required this.oceanBase,
    required this.oceanHighlight,
    required this.oceanEdge,
    required this.landFill,
    required this.landBorder,
    required this.graticuleMinor,
    required this.countryLabel,
    required this.cityLabel,
    required this.cityDot,
    required this.labelHalo,
    required this.beaconRing,
    required this.beaconRingStroke,
  });

  factory MapThemePalette.fromColorScheme(ColorScheme scheme, {required bool trueBlack}) {
    final isDark = scheme.brightness == Brightness.dark;
    if (trueBlack) {
      return MapThemePalette(
        oceanBase: Colors.black,
        oceanHighlight: Colors.black,
        oceanEdge: Colors.black,
        landFill: Color.lerp(scheme.surfaceContainerHigh, scheme.primary, 0.08) ?? const Color(0xFF1A222E),
        landBorder: Color.lerp(scheme.outlineVariant, scheme.outline, 0.55)!.withValues(alpha: 0.84),
        graticuleMinor: scheme.onSurfaceVariant.withValues(alpha: 0.06),
        countryLabel: scheme.onSurfaceVariant.withValues(alpha: 0.80),
        cityLabel: scheme.onSurface.withValues(alpha: 0.88),
        cityDot: scheme.onSurfaceVariant.withValues(alpha: 0.78),
        labelHalo: Colors.black.withValues(alpha: 0.90),
        beaconRing: Colors.white.withValues(alpha: 0.94),
        beaconRingStroke: Colors.black.withValues(alpha: 0.45),
      );
    }

    final oceanBase = isDark
        ? Color.lerp(scheme.surface, const Color(0xFF0E1420), 0.55)!
        : Color.lerp(scheme.surface, const Color(0xFFEAF1FA), 0.55)!;
    final oceanHighlight = isDark
        ? Color.lerp(scheme.surfaceContainerHigh, scheme.primary, 0.08)!
        : Color.lerp(scheme.surfaceContainerLowest, scheme.primary, 0.03)!;
    final oceanEdge = isDark
        ? Color.lerp(oceanBase, Colors.black, 0.22)!
        : Color.lerp(oceanBase, scheme.surfaceContainerHigh, 0.45)!;
    final landFill = isDark
        ? Color.lerp(scheme.surfaceContainerHighest, scheme.primary, 0.09)!
        : Color.lerp(scheme.surfaceContainerHigh, scheme.primary, 0.11)!;
    final landBorder = Color.lerp(scheme.outlineVariant, scheme.outline, isDark ? 0.50 : 0.38)!
        .withValues(alpha: isDark ? 0.80 : 0.84);

    return MapThemePalette(
      oceanBase: oceanBase,
      oceanHighlight: oceanHighlight,
      oceanEdge: oceanEdge,
      landFill: landFill,
      landBorder: landBorder,
      graticuleMinor: scheme.onSurfaceVariant.withValues(alpha: isDark ? 0.06 : 0.075),
      countryLabel: scheme.onSurfaceVariant.withValues(alpha: isDark ? 0.82 : 0.86),
      cityLabel: scheme.onSurface.withValues(alpha: 0.88),
      cityDot: scheme.onSurfaceVariant.withValues(alpha: 0.78),
      labelHalo: oceanBase.withValues(alpha: isDark ? 0.84 : 0.92),
      beaconRing: isDark ? Colors.white.withValues(alpha: 0.94) : scheme.surface,
      beaconRingStroke: isDark ? Colors.black.withValues(alpha: 0.28) : scheme.outline.withValues(alpha: 0.32),
    );
  }

  final Color oceanBase;
  final Color oceanHighlight;
  final Color oceanEdge;
  final Color landFill;
  final Color landBorder;
  final Color graticuleMinor;
  final Color countryLabel;
  final Color cityLabel;
  final Color cityDot;
  final Color labelHalo;
  final Color beaconRing;
  final Color beaconRingStroke;

  @override
  bool operator ==(Object other) =>
      other is MapThemePalette &&
      other.oceanBase == oceanBase &&
      other.oceanHighlight == oceanHighlight &&
      other.oceanEdge == oceanEdge &&
      other.landFill == landFill &&
      other.landBorder == landBorder &&
      other.graticuleMinor == graticuleMinor &&
      other.countryLabel == countryLabel &&
      other.cityLabel == cityLabel &&
      other.cityDot == cityDot &&
      other.labelHalo == labelHalo &&
      other.beaconRing == beaconRing &&
      other.beaconRingStroke == beaconRingStroke;

  @override
  int get hashCode => Object.hash(
        oceanBase,
        oceanHighlight,
        oceanEdge,
        landFill,
        landBorder,
        graticuleMinor,
        countryLabel,
        cityLabel,
        cityDot,
        labelHalo,
        beaconRing,
        beaconRingStroke,
      );
}

/// Static vector landmass & territory highlight layer.
///
/// Mounted inside its own `RepaintBoundary` and NEVER driven by `pulseCtrl` so the 238 country
/// polygons, graticule grid, and territory glows are only rasterized when theme, scale, or
/// highlighted countries change (zero 60fps CPU overhead).
class VectorWorldLandmassPainter extends CustomPainter {
  VectorWorldLandmassPainter({
    required this.mapData,
    required this.scale,
    required this.isDark,
    required this.trueBlack,
    required this.isConnected,
    required this.activeCountryCode,
    required this.subscriptionCodes,
    required this.routeHops,
    required this.routeAlpha,
    required this.primaryColor,
    required this.successColor,
    this.destinationCountryColors = const {},
    this.palette,
  });

  final WorldVectorMapData? mapData;
  final double scale;
  final bool isDark;
  final bool trueBlack;
  final bool isConnected;
  final String activeCountryCode;
  final Set<String> subscriptionCodes;
  final List<MapRouteHop> routeHops;
  final double routeAlpha;
  final Color primaryColor;
  final Color successColor;
  final Map<String, Color> destinationCountryColors;
  final MapThemePalette? palette;

  @override
  void paint(Canvas canvas, Size size) {
    final data = mapData;
    if (data == null) return;
    final inv = 1.0 / math.max(0.2, scale);

    // 1. Graticule lat/lon grid
    canvas.drawPath(
      data.graticuleMinorPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65 * inv
        ..color = palette?.graticuleMinor ??
            (isDark ? Colors.white : Colors.blueGrey.shade700).withValues(alpha: isDark ? 0.055 : 0.07),
    );
    canvas.drawPath(
      data.graticuleMajorPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85 * inv
        ..color = primaryColor.withValues(alpha: isDark ? 0.12 : 0.14),
    );

    // 2. All 238 countries & islands landmass fill + crisp hairline borders
    final landFill = palette?.landFill ??
        (trueBlack
            ? const Color(0xFF1A222E)
            : (isDark ? const Color(0xFF1E293B) : const Color(0xFFD5E1EF)));
    final borderColor = palette?.landBorder ??
        (isDark
            ? const Color(0xFF475569).withValues(alpha: 0.78)
            : const Color(0xFF94A3B8).withValues(alpha: 0.85));

    canvas.drawPath(data.allLandPath, Paint()..color = landFill);
    canvas.drawPath(
      data.allLandPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85 * inv
        ..strokeJoin = StrokeJoin.round
        ..color = borderColor,
    );

    final routeCountryCodes = <String>{
      if (isConnected && activeCountryCode.isNotEmpty) activeCountryCode,
      if (routeAlpha > 0.05)
        for (final hop in routeHops)
          if (hop.countryCode.isNotEmpty) hop.countryCode,
    };

    // 3. Subtle tint on all countries available in the user's subscription
    for (final code in subscriptionCodes) {
      if (routeCountryCodes.contains(code)) continue;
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

    // 3b. Subtle tint on live destination hub countries not already highlighted by the primary route
    if (isConnected && destinationCountryColors.isNotEmpty) {
      final tintAlpha = isDark ? 0.11 : 0.08;
      final strokeAlpha = isDark ? 0.36 : 0.28;
      for (final entry in destinationCountryColors.entries) {
        final code = entry.key;
        if (code.isEmpty || routeCountryCodes.contains(code)) continue;
        final cPath = data.countryPaths[code];
        if (cPath == null) continue;
        final color = entry.value;
        canvas.drawPath(cPath, Paint()..color = color.withValues(alpha: tintAlpha));
        canvas.drawPath(
          cPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9 * inv
            ..color = color.withValues(alpha: strokeAlpha),
        );
      }
    }

    // 4. Origin & Intermediate Relay country territory highlights
    if (routeAlpha > 0.05) {
      final paintedCountries = <String>{
        if (activeCountryCode.isNotEmpty) activeCountryCode,
      };
      for (final hop in routeHops) {
        if (hop.role == MapHopRole.exit) continue;
        final code = hop.countryCode;
        if (code.isEmpty || paintedCountries.contains(code)) continue;
        final cPath = data.countryPaths[code];
        if (cPath == null) continue;
        paintedCountries.add(code);
        final color = hop.accentColor;
        final isRelay = hop.role == MapHopRole.relay;
        if (isRelay) {
          canvas.drawPath(
            cPath,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3.5 * inv
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.5 * inv)
              ..color = color.withValues(alpha: 0.28 * routeAlpha),
          );
        }
        canvas.drawPath(
          cPath,
          Paint()
            ..color = color.withValues(alpha: (isRelay ? (isDark ? 0.24 : 0.20) : (isDark ? 0.18 : 0.15)) * routeAlpha),
        );
        canvas.drawPath(
          cPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = (isRelay ? 1.35 : 1.15) * inv
            ..strokeJoin = StrokeJoin.round
            ..color = color.withValues(alpha: (isRelay ? 0.88 : 0.72) * routeAlpha),
        );
      }
    }

    // 5. Luminous highlight on the final exit country's territory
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

  @override
  bool shouldRepaint(covariant VectorWorldLandmassPainter old) =>
      old.mapData != mapData ||
      old.scale != scale ||
      old.isDark != isDark ||
      old.trueBlack != trueBlack ||
      old.isConnected != isConnected ||
      old.activeCountryCode != activeCountryCode ||
      old.routeAlpha != routeAlpha ||
      old.primaryColor != primaryColor ||
      old.successColor != successColor ||
      old.palette != palette ||
      !_sameStringSet(old.subscriptionCodes, subscriptionCodes) ||
      !_sameColorMap(old.destinationCountryColors, destinationCountryColors) ||
      !_sameRouteCountries(old.routeHops, routeHops);

  static bool _sameStringSet(Set<String> a, Set<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    return a.containsAll(b);
  }

  static bool _sameColorMap(Map<String, Color> a, Map<String, Color> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static bool _sameRouteCountries(List<MapRouteHop> a, List<MapRouteHop> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].countryCode != b[i].countryCode ||
          a[i].role != b[i].role ||
          a[i].accentColor != b[i].accentColor) {
        return false;
      }
    }
    return true;
  }
}

/// Precomputed world-space geometry for a single live connection arc & destination dot.
///
/// Shared between [LiveTrafficArcsPainter] and [hitTestLiveArcs] so rendered curves and
/// pointer hit-testing always match 1:1.
@immutable
class LiveArcGeometry {
  const LiveArcGeometry({
    required this.hub,
    required this.sourcePos,
    required this.rawDestPos,
    required this.destPos,
    required this.controlPoint,
    required this.bundleIndex,
    required this.bundleSize,
    required this.clusterCenter,
    required this.clusterSize,
    required this.isShortDistance,
    required this.overlapsPrimaryRoute,
  });

  final LiveDestinationHub hub;
  final Offset sourcePos;
  final Offset rawDestPos;
  final Offset destPos;
  final Offset controlPoint;
  final int bundleIndex;
  final int bundleSize;
  final Offset clusterCenter;
  final int clusterSize;
  final bool isShortDistance;
  final bool overlapsPrimaryRoute;
}

/// Result of pointer hit-testing against live arcs & destination dots in screen coordinates.
@immutable
class LiveArcHitResult {
  const LiveArcHitResult({
    required this.matches,
    required this.anchorScreenPos,
    required this.isCurveHit,
  });

  /// Matched geometries ordered by proximity (1 item for unambiguous arc/dot hit;
  /// `>= 2` items when tapping a co-located destination cluster).
  final List<LiveArcGeometry> matches;
  final Offset anchorScreenPos;
  final bool isCurveHit;

  LiveArcGeometry get primary => matches.first;
  bool get isAmbiguous => matches.length >= 2;
}

/// Evaluates a quadratic Bézier curve `B(t) = (1-t)^2 P0 + 2(1-t)t P1 + t^2 P2`.
Offset evaluateQuadBezier(Offset p0, Offset p1, Offset p2, double t) {
  final u = 1.0 - t;
  final uu = u * u;
  final tt = t * t;
  final twoUt = 2.0 * u * t;
  return Offset(
    uu * p0.dx + twoUt * p1.dx + tt * p2.dx,
    uu * p0.dy + twoUt * p1.dy + tt * p2.dy,
  );
}

double _distancePointToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final lenSq = ab.dx * ab.dx + ab.dy * ab.dy;
  if (lenSq < 1e-6) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / lenSq).clamp(0.0, 1.0);
  final proj = Offset(a.dx + ab.dx * t, a.dy + ab.dy * t);
  return (p - proj).distance;
}

/// Minimum Euclidean distance from [point] to the quadratic Bézier curve `[p0, p1, p2]`
/// sampled across `[tStart, tEnd]` (default `tStart = 0.10` avoids false positives right
/// on top of the shared exit/origin anchor).
double distancePointToQuadBezier(
  Offset point,
  Offset p0,
  Offset p1,
  Offset p2, {
  int segments = 12,
  double tStart = 0.10,
  double tEnd = 1.0,
}) {
  var minDist = double.infinity;
  var prev = evaluateQuadBezier(p0, p1, p2, tStart);
  final span = tEnd - tStart;
  for (var i = 1; i <= segments; i++) {
    final t = tStart + span * (i / segments);
    final curr = evaluateQuadBezier(p0, p1, p2, t);
    final d = _distancePointToSegment(point, prev, curr);
    if (d < minDist) minDist = d;
    prev = curr;
  }
  return minDist;
}

/// Computes deterministic, non-overlapping world-space geometry for all plottable live hubs:
/// - World-space parallel chord bundling (`<= 8.0` world units, direction-agnostic `(A->B)/(B->A)`),
///   sorted deterministically by `hub.id` so live throughput changes never swap arc lanes.
/// - Canonical perpendicular normal fan-out (handles vertical chords like Tokyo->Sydney cleanly,
///   and automatically bows away from overlapping primary tunnel segments).
/// - Screen-space micro-ring spread (`6.5 * inv`) for co-located destination endpoints.
List<LiveArcGeometry> computeLiveArcGeometries({
  required List<LiveDestinationHub> hubs,
  required Offset? originPos,
  required Offset exitPos,
  required double scale,
  List<MapRouteHop> primaryRouteHops = const [],
}) {
  final plottable = hubs.where((h) => h.worldPos != null).toList(growable: false);
  if (plottable.isEmpty) return const [];

  final inv = 1.0 / math.max(0.2, scale);
  final n = plottable.length;

  final sources = List<Offset>.generate(
    n,
    (i) => switch (plottable[i].routeKind) {
      LiveRouteKind.proxy => exitPos,
      LiveRouteKind.direct || LiveRouteKind.block => originPos ?? exitPos,
    },
    growable: false,
  );
  final rawDests = List<Offset>.generate(n, (i) => plottable[i].worldPos!, growable: false);

  // 1. Co-located destination endpoint clustering (screen-space ~10px tolerance) for micro-ring spread.
  final destClusterTol = 10.0 * inv;
  final destAssigned = List<bool>.filled(n, false);
  final destOffsets = List<Offset>.from(rawDests, growable: false);
  final clusterCenters = List<Offset>.from(rawDests, growable: false);
  final clusterSizes = List<int>.filled(n, 1);

  for (var i = 0; i < n; i++) {
    if (destAssigned[i]) continue;
    final members = <int>[i];
    destAssigned[i] = true;
    for (var j = i + 1; j < n; j++) {
      if (destAssigned[j]) continue;
      if ((rawDests[j] - rawDests[i]).distance <= destClusterTol) {
        destAssigned[j] = true;
        members.add(j);
      }
    }
    if (members.length > 1) {
      // Deterministic ordering by hub.id so micro-ring slots never swap between polls.
      members.sort((a, b) => plottable[a].id.compareTo(plottable[b].id));
      var sumX = 0.0;
      var sumY = 0.0;
      for (final idx in members) {
        sumX += rawDests[idx].dx;
        sumY += rawDests[idx].dy;
      }
      final center = Offset(sumX / members.length, sumY / members.length);
      final ringR = (6.5 * inv).clamp(0.0, 26.0);
      for (var k = 0; k < members.length; k++) {
        final idx = members[k];
        final angle = (-math.pi * 0.5) + (2.0 * math.pi * k / members.length);
        final spread = Offset(
          (center.dx + math.cos(angle) * ringR).clamp(6.0, kMapWorldW - 6.0),
          (center.dy + math.sin(angle) * ringR).clamp(6.0, kMapWorldH - 6.0),
        );
        destOffsets[idx] = spread;
        clusterCenters[idx] = center;
        clusterSizes[idx] = members.length;
      }
    }
  }

  // 2. Fixed world-space parallel chord bundling (<= 8.0 world units, direction-agnostic)
  //    so zooming never re-buckets arcs or causes lanes to jump.
  const bundleWorldTol = 8.0;
  final bundleAssigned = List<bool>.filled(n, false);
  final bundleIndex = List<int>.filled(n, 0);
  final bundleSize = List<int>.filled(n, 1);
  final bundleOverlapsPrimary = List<bool>.filled(n, false);

  bool sameChord(Offset s1, Offset d1, Offset s2, Offset d2) {
    final forward = (s1 - s2).distance <= bundleWorldTol && (d1 - d2).distance <= bundleWorldTol;
    if (forward) return true;
    return (s1 - d2).distance <= bundleWorldTol && (d1 - s2).distance <= bundleWorldTol;
  }

  bool overlapsPrimaryTunnel(Offset s, Offset d) {
    for (var k = 0; k + 1 < primaryRouteHops.length; k++) {
      final a = primaryRouteHops[k].worldPos;
      final b = primaryRouteHops[k + 1].worldPos;
      if ((b - a).distance < 4.0) continue;
      if (sameChord(s, d, a, b)) return true;
    }
    return false;
  }

  for (var i = 0; i < n; i++) {
    if (bundleAssigned[i]) continue;
    final members = <int>[i];
    bundleAssigned[i] = true;
    for (var j = i + 1; j < n; j++) {
      if (bundleAssigned[j]) continue;
      if (sameChord(sources[i], rawDests[i], sources[j], rawDests[j])) {
        bundleAssigned[j] = true;
        members.add(j);
      }
    }
    members.sort((a, b) => plottable[a].id.compareTo(plottable[b].id));
    final overlaps = overlapsPrimaryTunnel(sources[i], rawDests[i]);
    for (var k = 0; k < members.length; k++) {
      final idx = members[k];
      bundleIndex[idx] = k;
      bundleSize[idx] = members.length;
      bundleOverlapsPrimary[idx] = overlaps;
    }
  }

  // 3. Compute canonical perpendicular normal fan-out control points.
  final out = <LiveArcGeometry>[];
  for (var i = 0; i < n; i++) {
    final src = sources[i];
    final dst = destOffsets[i];
    final delta = dst - src;
    final dist = delta.distance;
    final isShort = dist < 8.0;

    Offset ctrl;
    if (isShort || dist < 1e-6) {
      ctrl = Offset((src.dx + dst.dx) * 0.5, (src.dy + dst.dy) * 0.5);
    } else {
      // Canonical normal: points upward (ny <= 0), or rightward (+1, 0) for pure vertical chords.
      var nx = -delta.dy / dist;
      var ny = delta.dx / dist;
      if (ny > 1e-6 || (ny.abs() <= 1e-6 && nx < 0)) {
        nx = -nx;
        ny = -ny;
      }

      final baseAlt = math.max(16.0 * inv, dist * 0.18);
      final step = math.max(24.0 * inv, dist * 0.13);
      final m = bundleSize[i];
      final k = bundleIndex[i];
      final overlapsPrimary = bundleOverlapsPrimary[i];

      double signedBow;
      if (overlapsPrimary) {
        // Primary tunnel arches on +normal side: alternate -normal first, then higher +normal.
        if (k == 0) {
          signedBow = -baseAlt;
        } else if (k.isOdd) {
          final tier = (k + 1) ~/ 2;
          signedBow = baseAlt + step * tier;
        } else {
          final tier = k ~/ 2;
          signedBow = -(baseAlt + step * tier);
        }
      } else if (m == 1) {
        signedBow = baseAlt;
      } else if (m == 2) {
        // Clean symmetric upper / lower bow separation for 2 parallel routes.
        final mag = baseAlt + step * 0.35;
        signedBow = k == 0 ? mag : -mag;
      } else {
        // 3+ parallel routes: center upper bow + alternating symmetric lower/upper lanes.
        if (k == 0) {
          signedBow = baseAlt;
        } else if (k.isOdd) {
          final tier = (k + 1) ~/ 2;
          signedBow = -(baseAlt + step * (tier - 0.35));
        } else {
          final tier = k ~/ 2;
          signedBow = baseAlt + step * tier;
        }
      }

      final maxBow = 240.0 * inv;
      signedBow = signedBow.clamp(-maxBow, maxBow);

      final mid = Offset((src.dx + dst.dx) * 0.5, (src.dy + dst.dy) * 0.5);
      ctrl = Offset(
        (mid.dx + nx * signedBow).clamp(4.0, kMapWorldW - 4.0),
        (mid.dy + ny * signedBow).clamp(8.0, kMapWorldH - 8.0),
      );
    }

    out.add(
      LiveArcGeometry(
        hub: plottable[i],
        sourcePos: src,
        rawDestPos: rawDests[i],
        destPos: dst,
        controlPoint: ctrl,
        bundleIndex: bundleIndex[i],
        bundleSize: bundleSize[i],
        clusterCenter: clusterCenters[i],
        clusterSize: clusterSizes[i],
        isShortDistance: isShort,
        overlapsPrimaryRoute: bundleOverlapsPrimary[i],
      ),
    );
  }

  return out;
}

/// Screen-space hit-testing against both destination dots and whole separated Bézier curves.
///
/// Priority:
/// 1. Destination endpoint dots within [endpointRadius] px (if multiple co-located dots fall
///    within [endpointRadius], all are returned ordered by distance so a tap opens the overlap picker).
/// 2. Whole quadratic Bézier curves over `t ∈ [0.10, 1.0]` within [curveRadius] px (returns the
///    single closest arc so separated parallel lines are independently hoverable & clickable).
LiveArcHitResult? hitTestLiveArcs({
  required Offset localPos,
  required List<LiveArcGeometry> geometries,
  required Offset Function(Offset world) worldToScreen,
  double endpointRadius = 20.0,
  double curveRadius = 15.0,
}) {
  if (geometries.isEmpty) return null;

  // 1. Check destination endpoint dots first (collect all co-located dots inside threshold).
  final dotHits = <(LiveArcGeometry geom, double dist, Offset screenPos)>[];
  for (final g in geometries) {
    final screenDest = worldToScreen(g.destPos);
    final d = (screenDest - localPos).distance;
    if (d <= endpointRadius) {
      dotHits.add((g, d, screenDest));
    }
  }
  if (dotHits.isNotEmpty) {
    dotHits.sort((a, b) {
      final cmp = a.$2.compareTo(b.$2);
      return cmp != 0 ? cmp : a.$1.hub.id.compareTo(b.$1.hub.id);
    });
    return LiveArcHitResult(
      matches: [for (final h in dotHits) h.$1],
      anchorScreenPos: dotHits.first.$3,
      isCurveHit: false,
    );
  }

  // 2. Check separated Bézier curves in screen space over t ∈ [0.10, 1.0].
  LiveArcGeometry? bestCurve;
  var bestDist = curveRadius;
  for (final g in geometries) {
    if (g.isShortDistance) continue;
    final p0 = worldToScreen(g.sourcePos);
    final p1 = worldToScreen(g.controlPoint);
    final p2 = worldToScreen(g.destPos);
    final d = distancePointToQuadBezier(localPos, p0, p1, p2);
    if (d <= bestDist) {
      bestDist = d;
      bestCurve = g;
    }
  }
  if (bestCurve != null) {
    return LiveArcHitResult(
      matches: [bestCurve],
      anchorScreenPos: localPos,
      isCurveHit: true,
    );
  }

  return null;
}

/// Live connection fan-out arcs & destination hubs layer (`Exit -> Destination` for Proxy,
/// `Origin -> Destination` for Direct/Blocked).
///
/// Consumes precomputed [LiveArcGeometry] so parallel arcs fan out cleanly and match pointer
/// hit-testing 1:1. Uses closed-form O(1) quadratic Bézier math (`B(t)`) — zero `computeMetrics()`.
class LiveTrafficArcsPainter extends CustomPainter {
  LiveTrafficArcsPainter({
    required this.geometries,
    required this.scale,
    required this.phase,
    required this.animateFlow,
    required this.isDark,
    required this.trueBlack,
    required this.successColor,
    required this.infoColor,
    required this.dangerColor,
    this.hoveredHubId,
    this.selectedHubId,
    this.palette,
  });

  final List<LiveArcGeometry> geometries;
  final double scale;
  final double phase;
  final bool animateFlow;
  final bool isDark;
  final bool trueBlack;
  final Color successColor;
  final Color infoColor;
  final Color dangerColor;
  final String? hoveredHubId;
  final String? selectedHubId;
  final MapThemePalette? palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (geometries.isEmpty) return;
    final inv = 1.0 / math.max(0.2, scale);
    final focusId = hoveredHubId ?? selectedHubId;
    final darkBoost = (isDark || trueBlack) ? 0.07 : 0.0;

    // Precompute logarithmic traffic scores so stroke widths & opacities scale smoothly.
    var maxScore = 1.0;
    final scores = List<double>.filled(geometries.length, 0.0);
    for (var i = 0; i < geometries.length; i++) {
      final h = geometries[i].hub;
      final raw = math.log(1.0 + h.totalBps / 1024.0 + h.connectionCount * 4.0) / math.ln10;
      scores[i] = raw;
      if (raw > maxScore) maxScore = raw;
    }

    // Subtle shared ring around co-located multi-route destination clusters so micro-spread reads intentionally.
    final drawnClusters = <Offset>{};
    for (final g in geometries) {
      if (g.clusterSize < 2) continue;
      if (!drawnClusters.add(g.clusterCenter)) continue;
      canvas.drawCircle(
        g.clusterCenter,
        10.5 * inv,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0 * inv
          ..color = (palette?.countryLabel ?? (isDark ? Colors.white : Colors.blueGrey.shade700))
              .withValues(alpha: palette != null ? 0.22 : 0.16),
      );
    }

    final proxyEndColor = Color.lerp(successColor, infoColor, 0.45) ?? successColor;

    // Paint non-focused arcs first and focused arc LAST so highlight renders cleanly on top.
    final paintOrder = <int>[];
    int? focusedIdx;
    for (var i = 0; i < geometries.length; i++) {
      if (focusId != null && geometries[i].hub.id == focusId) {
        focusedIdx = i;
      } else {
        paintOrder.add(i);
      }
    }
    if (focusedIdx != null) paintOrder.add(focusedIdx);

    for (final i in paintOrder) {
      final g = geometries[i];
      final hub = g.hub;
      final sourcePos = g.sourcePos;
      final destPos = g.destPos;
      final ctrl = g.controlPoint;

      final w = (scores[i] / maxScore).clamp(0.0, 1.0);
      final isFocused = focusId != null && hub.id == focusId;
      final isDimmed = focusId != null && !isFocused;

      final baseColor = switch (hub.routeKind) {
        LiveRouteKind.proxy => successColor,
        LiveRouteKind.direct => infoColor,
        LiveRouteKind.block => dangerColor,
      };
      final endColor = switch (hub.routeKind) {
        LiveRouteKind.proxy => proxyEndColor,
        LiveRouteKind.direct => infoColor,
        LiveRouteKind.block => dangerColor,
      };

      final baseAlpha = hub.routeKind == LiveRouteKind.block
          ? 0.38
          : ((lerpDouble(0.30, 0.78, w) ?? 0.5) + darkBoost).clamp(0.0, 0.94);
      final effectiveAlpha = isFocused ? 0.96 : (isDimmed ? 0.16 : baseAlpha);
      final strokeW = hub.routeKind == LiveRouteKind.block
          ? 1.0 * inv
          : ((lerpDouble(1.0, 2.35, w) ?? 1.4) + (isFocused ? 0.8 : 0.0)) * inv;

      if (!g.isShortDistance) {
        final dist = (destPos - sourcePos).distance;
        if (hub.routeKind == LiveRouteKind.direct) {
          // Distinct short-dashed arc for Direct traffic (color-blind safe, O(1) parametric segments).
          _drawDashedQuadBezier(
            canvas,
            sourcePos,
            ctrl,
            destPos,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = strokeW
              ..strokeCap = StrokeCap.round
              ..color = baseColor.withValues(alpha: effectiveAlpha),
            dashCount: (dist / math.max(10.0, 12.0 * inv)).round().clamp(4, 28),
          );
        } else {
          final path = Path()
            ..moveTo(sourcePos.dx, sourcePos.dy)
            ..quadraticBezierTo(ctrl.dx, ctrl.dy, destPos.dx, destPos.dy);
          final paint = Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeW
            ..strokeCap = StrokeCap.round
            ..shader = LinearGradient(
              colors: [
                baseColor.withValues(alpha: effectiveAlpha * 0.55),
                endColor.withValues(alpha: effectiveAlpha),
              ],
            ).createShader(Rect.fromPoints(sourcePos, destPos).inflate(1.0));
          canvas.drawPath(path, paint);
        }

        // Subtle traveling directional comet (O(1) closed-form quadratic Bezier evaluation).
        if (animateFlow && !isDimmed && hub.routeKind != LiveRouteKind.block) {
          final offset = ((hub.id.hashCode & 0x7fffffff) % 997) / 997.0;
          final t = (phase + offset) % 1.0;
          final pt = evaluateQuadBezier(sourcePos, ctrl, destPos, t);
          final cometColor = Color.lerp(baseColor, endColor, t) ?? endColor;
          canvas.drawCircle(
            pt,
            (isFocused ? 4.4 : 3.4) * inv,
            Paint()..color = cometColor.withValues(alpha: 0.34 * effectiveAlpha),
          );
          canvas.drawCircle(
            pt,
            (isFocused ? 2.2 : 1.7) * inv,
            Paint()..color = (palette?.beaconRing ?? Colors.white).withValues(alpha: 0.92 * effectiveAlpha),
          );
        }
      }

      // Destination hub dot & soft halo
      final baseRadius = hub.routeKind == LiveRouteKind.block
          ? 2.8 * inv
          : ((lerpDouble(3.0, 5.8, w) ?? 3.8) + (isFocused ? 1.4 : 0.0)) * inv;
      final pulseScale = (animateFlow && hub.totalBps > 0 && hub.routeKind != LiveRouteKind.block)
          ? 1.0 + 0.12 * math.sin((phase * math.pi * 2.0) + (hub.id.hashCode & 0xff))
          : 1.0;
      final radius = baseRadius * pulseScale;

      canvas.drawCircle(
        destPos,
        radius + 3.0 * inv,
        Paint()..color = endColor.withValues(alpha: (isFocused ? 0.34 : 0.22) * (isDimmed ? 0.3 : 1.0)),
      );

      if (hub.routeKind == LiveRouteKind.proxy) {
        canvas.drawCircle(
          destPos,
          radius + 0.9 * inv,
          Paint()..color = (palette?.beaconRing ?? Colors.white).withValues(alpha: isDimmed ? 0.25 : 0.92),
        );
        canvas.drawCircle(
          destPos,
          radius,
          Paint()..color = endColor.withValues(alpha: isDimmed ? 0.30 : 0.96),
        );
      } else {
        // Hollow-ringed dot for Direct and Blocked hubs.
        final hollowFill =
            palette?.oceanBase ?? (trueBlack ? Colors.black : (isDark ? const Color(0xFF0E131B) : Colors.white));
        canvas.drawCircle(
          destPos,
          radius,
          Paint()..color = hollowFill.withValues(alpha: isDimmed ? 0.3 : 0.92),
        );
        canvas.drawCircle(
          destPos,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 * inv
            ..color = baseColor.withValues(alpha: isDimmed ? 0.28 : 0.95),
        );
      }
    }
  }

  static void _drawDashedQuadBezier(
    Canvas canvas,
    Offset p0,
    Offset p1,
    Offset p2,
    Paint paint, {
    required int dashCount,
  }) {
    final step = 1.0 / dashCount;
    for (var i = 0; i < dashCount; i++) {
      final t0 = i * step;
      final t1 = math.min(1.0, t0 + step * 0.56);
      final a = evaluateQuadBezier(p0, p1, p2, t0);
      final b = evaluateQuadBezier(p0, p1, p2, t1);
      canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(covariant LiveTrafficArcsPainter old) =>
      (animateFlow && old.phase != phase) ||
      old.animateFlow != animateFlow ||
      old.scale != scale ||
      old.isDark != isDark ||
      old.trueBlack != trueBlack ||
      old.hoveredHubId != hoveredHubId ||
      old.selectedHubId != selectedHubId ||
      old.successColor != successColor ||
      old.infoColor != infoColor ||
      old.dangerColor != dangerColor ||
      old.palette != palette ||
      !_sameGeometries(old.geometries, geometries);

  static bool _sameGeometries(List<LiveArcGeometry> a, List<LiveArcGeometry> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final ga = a[i];
      final gb = b[i];
      if (ga.hub.id != gb.hub.id ||
          ga.sourcePos != gb.sourcePos ||
          ga.destPos != gb.destPos ||
          ga.controlPoint != gb.controlPoint ||
          ga.isShortDistance != gb.isShortDistance ||
          ga.clusterSize != gb.clusterSize ||
          ga.hub.connectionCount != gb.hub.connectionCount ||
          ga.hub.totalBps != gb.hub.totalBps ||
          ga.hub.routeKind != gb.hub.routeKind) {
        return false;
      }
    }
    return true;
  }
}

/// Primary multi-hop proxy tunnel layer (`Origin -> [Relays...] -> Exit`) + anchor dots.
///
/// Mounted in its own `RepaintBoundary` above [LiveTrafficArcsPainter] so the primary tunnel
/// backbone stays visually authoritative while repainting only 1–3 curve segments per frame.
class VectorWorldRoutePainter extends CustomPainter {
  VectorWorldRoutePainter({
    required this.scale,
    required this.routeHops,
    required this.routePhase,
    required this.routeAlpha,
    this.palette,
  });

  final double scale;
  final List<MapRouteHop> routeHops;
  final double routePhase;
  final double routeAlpha;
  final MapThemePalette? palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (routeAlpha <= 0.05 || routeHops.isEmpty) return;
    final inv = 1.0 / math.max(0.2, scale);

    // Flowing multi-hop route arcs (Origin -> Hop 1 -> Hop 2 -> ... -> Exit)
    for (var i = 0; i + 1 < routeHops.length; i++) {
      final from = routeHops[i];
      final to = routeHops[i + 1];
      if ((to.worldPos - from.worldPos).distance < 4.0) continue;
      _drawFlowingQuad(
        canvas,
        from.worldPos,
        to.worldPos,
        to.accentColor,
        routePhase,
        routeAlpha,
        inv,
        baseStartColor: from.accentColor,
        segmentIndex: i,
      );
    }

    // Anchor node dots at origin & relay coordinates (exit has its screen-space SonarRingsPainter).
    for (final hop in routeHops) {
      if (hop.role == MapHopRole.exit) continue;
      final pos = hop.worldPos;
      final color = hop.accentColor;
      final outerR = (hop.role == MapHopRole.origin ? 5.6 : 6.0) * inv;
      final coreR = (hop.role == MapHopRole.origin ? 3.4 : 3.8) * inv;
      canvas.drawCircle(
        pos,
        outerR + 2.5 * inv,
        Paint()..color = color.withValues(alpha: 0.22 * routeAlpha),
      );
      canvas.drawCircle(
        pos,
        outerR,
        Paint()..color = (palette?.beaconRing ?? Colors.white).withValues(alpha: 0.92 * routeAlpha),
      );
      canvas.drawCircle(
        pos,
        coreR,
        Paint()..color = color.withValues(alpha: 0.98 * routeAlpha),
      );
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
    int segmentIndex = 0,
  }) {
    final segDist = (b - a).distance;
    if (segDist < 2) return;
    final startColor = baseStartColor ?? activeColor;
    final ctrl = Offset(
      (a.dx + b.dx) * 0.5,
      math.min(a.dy, b.dy) - math.max(18.0 * inv, segDist * 0.21),
    );
    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, b.dx, b.dy);

    final basePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7 * inv
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        colors: [
          startColor.withValues(alpha: 0.30 * alpha),
          activeColor.withValues(alpha: 0.82 * alpha),
        ],
      ).createShader(Rect.fromPoints(a, b));
    canvas.drawPath(path, basePaint);

    final dashPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.1 * inv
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

      // Traveling directional beacon pulse along the arc to show traffic flow direction.
      final pulseT = (t + segmentIndex * 0.33) % 1.0;
      final tangent = metric.getTangentForOffset(metric.length * pulseT);
      if (tangent != null) {
        final pulseColor = Color.lerp(startColor, activeColor, pulseT) ?? activeColor;
        canvas.drawCircle(
          tangent.position,
          4.2 * inv,
          Paint()..color = pulseColor.withValues(alpha: 0.34 * alpha),
        );
        canvas.drawCircle(
          tangent.position,
          2.2 * inv,
          Paint()..color = (palette?.beaconRing ?? Colors.white).withValues(alpha: 0.95 * alpha),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant VectorWorldRoutePainter old) =>
      old.scale != scale ||
      old.routePhase != routePhase ||
      old.routeAlpha != routeAlpha ||
      old.palette != palette ||
      !_sameRouteGeometry(old.routeHops, routeHops);

  static bool _sameRouteGeometry(List<MapRouteHop> a, List<MapRouteHop> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].worldPos != b[i].worldPos ||
          a[i].countryCode != b[i].countryCode ||
          a[i].role != b[i].role ||
          a[i].accentColor != b[i].accentColor) {
        return false;
      }
    }
    return true;
  }
}

class _MapLabelStyleKey {
  const _MapLabelStyleKey({
    required this.label,
    required this.textDir,
    required this.fontSize,
    required this.fontWeightIndex,
    required this.letterSpacing,
    required this.colorValue,
    required this.haloValue,
    required this.blurRadius,
  });

  final String label;
  final TextDirection textDir;
  final double fontSize;
  final int fontWeightIndex;
  final double letterSpacing;
  final int colorValue;
  final int haloValue;
  final double blurRadius;

  @override
  bool operator ==(Object other) =>
      other is _MapLabelStyleKey &&
      other.label == label &&
      other.textDir == textDir &&
      other.fontSize == fontSize &&
      other.fontWeightIndex == fontWeightIndex &&
      other.letterSpacing == letterSpacing &&
      other.colorValue == colorValue &&
      other.haloValue == haloValue &&
      other.blurRadius == blurRadius;

  @override
  int get hashCode => Object.hash(
        label,
        textDir,
        fontSize,
        fontWeightIndex,
        letterSpacing,
        colorValue,
        haloValue,
        blurRadius,
      );
}

class _MapLabelPainterCache {
  static const int _maxEntries = 768;
  static final LinkedHashMap<_MapLabelStyleKey, TextPainter> _entries =
      LinkedHashMap<_MapLabelStyleKey, TextPainter>();

  static TextPainter getOrLayout({
    required String label,
    required TextDirection textDir,
    required double fontSize,
    required FontWeight fontWeight,
    required Color color,
    required Color haloColor,
    required double blurRadius,
    double letterSpacing = 0.0,
  }) {
    final key = _MapLabelStyleKey(
      label: label,
      textDir: textDir,
      fontSize: fontSize,
      fontWeightIndex: fontWeight.value,
      letterSpacing: letterSpacing,
      colorValue: color.toARGB32(),
      haloValue: haloColor.toARGB32(),
      blurRadius: blurRadius,
    );
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return existing;
    }

    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing == 0.0 ? null : letterSpacing,
          color: color,
          shadows: [Shadow(color: haloColor, blurRadius: blurRadius)],
        ),
      ),
      textDirection: textDir,
    )..layout();

    _entries[key] = tp;
    while (_entries.length > _maxEntries) {
      final oldestKey = _entries.keys.first;
      final oldest = _entries.remove(oldestKey);
      oldest?.dispose();
    }
    return tp;
  }
}

class VectorMapLabelsPainter extends CustomPainter {
  VectorMapLabelsPainter({
    required this.mapData,
    required this.langCode,
    required this.zoom,
    required this.scale,
    required this.tx,
    required this.ty,
    required this.isDark,
    required this.activeCountryCode,
    this.highlightedCountryCodes = const {},
    this.avoidPinCenters = const [],
    this.avoidRects = const [],
    this.palette,
  });

  final WorldVectorMapData mapData;
  final String langCode;
  final double zoom;
  final double scale;
  final double tx;
  final double ty;
  final bool isDark;
  final String activeCountryCode;
  final Set<String> highlightedCountryCodes;
  final List<Offset> avoidPinCenters;
  final List<Rect> avoidRects;
  final MapThemePalette? palette;

  static const Set<String> _rtlLangs = {'ar', 'fa', 'he', 'ur'};

  @override
  void paint(Canvas canvas, Size size) {
    final textDir = _rtlLangs.contains(langCode) ? TextDirection.rtl : TextDirection.ltr;
    final placed = <Rect>[
      ...avoidRects,
      for (final center in avoidPinCenters)
        Rect.fromCenter(center: center + const Offset(0, 22), width: 200, height: 76),
    ];

    final maxCountryRank = zoom < 1.5
        ? 2
        : zoom < 2.4
        ? 3
        : zoom < 3.8
        ? 5
        : 7;

    final countryColor = palette?.countryLabel ??
        (isDark
            ? const Color(0xFFCBD5E1).withValues(alpha: 0.72)
            : const Color(0xFF334155).withValues(alpha: 0.76));
    final haloColor = palette?.labelHalo ??
        (isDark
            ? const Color(0xFF0E131B).withValues(alpha: 0.82)
            : const Color(0xFFF1F5F9).withValues(alpha: 0.88));

    // 1. Country names
    for (final c in mapData.countries) {
      final isHighlighted = c.iso2 == activeCountryCode || highlightedCountryCodes.contains(c.iso2);
      if (c.rank > maxCountryRank && !isHighlighted) continue;
      final sx = tx + scale * c.worldPos.dx;
      final sy = ty + scale * c.worldPos.dy;
      if (sx < 24 || sx > size.width - 24 || sy < 18 || sy > size.height - 18) continue;

      final label = c.localizedName(langCode);
      if (label.isEmpty) continue;
      final isMajor = c.rank <= 2;
      final fontSize = isMajor ? 11.5 : 10.5;

      final tp = _MapLabelPainterCache.getOrLayout(
        label: label,
        textDir: textDir,
        fontSize: fontSize,
        fontWeight: isHighlighted ? FontWeight.w700 : FontWeight.w600,
        letterSpacing: 0.4,
        color: countryColor,
        haloColor: haloColor,
        blurRadius: 4.0,
      );

      final rect = Rect.fromCenter(center: Offset(sx, sy), width: tp.width + 14, height: tp.height + 8);
      if (placed.any((r) => r.overlaps(rect))) {
        continue;
      }
      placed.add(rect);
      tp.paint(canvas, Offset(sx - tp.width * 0.5, sy - tp.height * 0.5));
    }

    // 2. City dots & names (progressive LOD as user zooms in)
    if (zoom >= 1.75) {
      final maxCityTier = zoom < 2.8
          ? 1
          : zoom < 4.8
          ? 2
          : 3;
      final cityColor = palette?.cityLabel ??
          (isDark
              ? const Color(0xFFE2E8F0).withValues(alpha: 0.88)
              : const Color(0xFF1E293B).withValues(alpha: 0.88));
      final dotPaint = Paint()
        ..color = palette?.cityDot ?? (isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569));

      for (final city in mapData.cities) {
        final isHighlighted = city.iso2 == activeCountryCode || highlightedCountryCodes.contains(city.iso2);
        final effectiveTier = isHighlighted ? city.tier - 1 : city.tier;
        if (effectiveTier > maxCityTier) continue;

        final sx = tx + scale * city.worldPos.dx;
        final sy = ty + scale * city.worldPos.dy;
        if (sx < 20 || sx > size.width - 20 || sy < 16 || sy > size.height - 16) continue;

        final label = city.localizedName(langCode);
        if (label.isEmpty) continue;

        final tp = _MapLabelPainterCache.getOrLayout(
          label: label,
          textDir: textDir,
          fontSize: city.tier == 1 ? 10.5 : 9.8,
          fontWeight: city.tier == 1 ? FontWeight.w600 : FontWeight.w500,
          color: cityColor,
          haloColor: haloColor,
          blurRadius: 3.5,
        );

        final box = Rect.fromLTWH(sx - 4, sy - tp.height * 0.5 - 2, tp.width + 14, tp.height + 4);
        if (placed.any((r) => r.overlaps(box))) {
          continue;
        }
        placed.add(box);

        canvas.drawCircle(Offset(sx, sy), city.tier == 1 ? 2.4 : 1.8, dotPaint);
        tp.paint(canvas, Offset(sx + 5, sy - tp.height * 0.5));
      }
    }
  }

  @override
  bool shouldRepaint(covariant VectorMapLabelsPainter old) =>
      old.mapData != mapData ||
      old.langCode != langCode ||
      old.zoom != zoom ||
      old.scale != scale ||
      old.tx != tx ||
      old.ty != ty ||
      old.isDark != isDark ||
      old.activeCountryCode != activeCountryCode ||
      old.palette != palette ||
      old.highlightedCountryCodes != highlightedCountryCodes ||
      old.avoidPinCenters.length != avoidPinCenters.length ||
      !_sameOffsets(old.avoidPinCenters, avoidPinCenters) ||
      old.avoidRects.length != avoidRects.length ||
      !_sameRects(old.avoidRects, avoidRects);

  static bool _sameOffsets(List<Offset> a, List<Offset> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameRects(List<Rect> a, List<Rect> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class SonarRingsPainter extends CustomPainter {
  const SonarRingsPainter({
    required this.phase,
    required this.color,
    this.ringColor,
    this.ringStrokeColor,
  });

  final double phase;
  final Color color;
  final Color? ringColor;
  final Color? ringStrokeColor;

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
    canvas.drawCircle(c, 7.5, Paint()..color = ringColor ?? Colors.white.withValues(alpha: 0.94));
    if (ringStrokeColor != null) {
      canvas.drawCircle(
        c,
        7.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..color = ringStrokeColor!,
      );
    }
    canvas.drawCircle(c, 5.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant SonarRingsPainter old) =>
      old.phase != phase ||
      old.color != color ||
      old.ringColor != ringColor ||
      old.ringStrokeColor != ringStrokeColor;
}
