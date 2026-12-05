import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';

class VectorWorldStagePainter extends CustomPainter {
  VectorWorldStagePainter({
    required this.mapData,
    required this.scale,
    required this.isDark,
    required this.trueBlack,
    required this.isConnected,
    required this.activeCountryCode,
    required this.subscriptionCodes,
    required this.routeHops,
    required this.routePhase,
    required this.routeAlpha,
    required this.primaryColor,
    required this.successColor,
  });

  final WorldVectorMapData? mapData;
  final double scale;
  final bool isDark;
  final bool trueBlack;
  final bool isConnected;
  final String activeCountryCode;
  final Set<String> subscriptionCodes;
  final List<MapRouteHop> routeHops;
  final double routePhase;
  final double routeAlpha;
  final Color primaryColor;
  final Color successColor;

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
            Paint()..color = color.withValues(alpha: (isRelay ? (isDark ? 0.24 : 0.20) : (isDark ? 0.18 : 0.15)) * routeAlpha),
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

    // 6. Flowing multi-hop route arcs (Origin -> Hop 1 -> Hop 2 -> ... -> Exit)
    if (routeAlpha > 0.05 && routeHops.isNotEmpty) {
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
          Paint()..color = Colors.white.withValues(alpha: 0.92 * routeAlpha),
        );
        canvas.drawCircle(
          pos,
          coreR,
          Paint()..color = color.withValues(alpha: 0.98 * routeAlpha),
        );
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
          Paint()..color = Colors.white.withValues(alpha: 0.95 * alpha),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant VectorWorldStagePainter old) =>
      old.mapData != mapData ||
      old.scale != scale ||
      old.isDark != isDark ||
      old.trueBlack != trueBlack ||
      old.isConnected != isConnected ||
      old.activeCountryCode != activeCountryCode ||
      old.subscriptionCodes != subscriptionCodes ||
      old.routePhase != routePhase ||
      old.routeAlpha != routeAlpha ||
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

  static const Set<String> _rtlLangs = {'ar', 'fa', 'he', 'ur'};

  @override
  void paint(Canvas canvas, Size size) {
    final textDir = _rtlLangs.contains(langCode) ? TextDirection.rtl : TextDirection.ltr;
    final placed = <Rect>[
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

    final countryColor = isDark
        ? const Color(0xFFCBD5E1).withValues(alpha: 0.72)
        : const Color(0xFF334155).withValues(alpha: 0.76);
    final haloColor = isDark
        ? const Color(0xFF0E131B).withValues(alpha: 0.82)
        : const Color(0xFFF1F5F9).withValues(alpha: 0.88);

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

      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: isHighlighted ? FontWeight.w700 : FontWeight.w600,
            letterSpacing: 0.4,
            color: countryColor,
            shadows: [Shadow(color: haloColor, blurRadius: 4)],
          ),
        ),
        textDirection: textDir,
      )..layout();

      final rect = Rect.fromCenter(center: Offset(sx, sy), width: tp.width + 14, height: tp.height + 8);
      if (placed.any((r) => r.overlaps(rect))) {
        tp.dispose();
        continue;
      }
      placed.add(rect);
      tp.paint(canvas, Offset(sx - tp.width * 0.5, sy - tp.height * 0.5));
      tp.dispose();
    }

    // 2. City dots & names (progressive LOD as user zooms in)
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
        final isHighlighted = city.iso2 == activeCountryCode || highlightedCountryCodes.contains(city.iso2);
        final effectiveTier = isHighlighted ? city.tier - 1 : city.tier;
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
          textDirection: textDir,
        )..layout();

        final box = Rect.fromLTWH(sx - 4, sy - tp.height * 0.5 - 2, tp.width + 14, tp.height + 4);
        if (placed.any((r) => r.overlaps(box))) {
          tp.dispose();
          continue;
        }
        placed.add(box);

        canvas.drawCircle(Offset(sx, sy), city.tier == 1 ? 2.4 : 1.8, dotPaint);
        tp.paint(canvas, Offset(sx + 5, sy - tp.height * 0.5));
        tp.dispose();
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
      old.highlightedCountryCodes != highlightedCountryCodes ||
      old.avoidPinCenters.length != avoidPinCenters.length ||
      !_sameOffsets(old.avoidPinCenters, avoidPinCenters);

  static bool _sameOffsets(List<Offset> a, List<Offset> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class SonarRingsPainter extends CustomPainter {
  const SonarRingsPainter({required this.phase, required this.color});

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
  bool shouldRepaint(covariant SonarRingsPainter old) => old.phase != phase || old.color != color;
}
