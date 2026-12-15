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
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/theme/theme_preferences.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/core/widget/ambient_motion.dart';
import 'package:hiddify/features/chain/model/chain_enum.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/home/notifier/live_connections_notifier.dart';
import 'package:hiddify/features/home/notifier/origin_geo_notifier.dart';
import 'package:hiddify/features/home/widget/home_compact_controls.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/home/widget/live_map_controls.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/platform_utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/core/utils/geo_region_resolver.dart'
    show MapHopRole, MapRouteHop, buildMapRouteHops, countryRepresentativeCoords, inferRegionCodeFromTag;
export 'package:hiddify/features/home/widget/world_vector_map_data.dart'
    show kMapWorldH, kMapWorldW, latLonToWorldMapUV, latLonToWorldPoint;

const double _kConnectedDefaultZoom = 3.15;
const double _kIdleDefaultZoom = 1.04;

/// Computes a camera center & zoom that comfortably frames all [points] inside `(viewW, viewH)`.
(Offset center, double zoom) _computeRouteFitCamera({
  required List<Offset> points,
  required double viewW,
  required double viewH,
  required double baseScale,
  double maxZoom = 2.85,
}) {
  if (points.isEmpty) return (const Offset(kMapWorldW * 0.54, kMapWorldH * 0.45), _kIdleDefaultZoom);
  if (points.length == 1) return (points.first, _kConnectedDefaultZoom);

  var minX = points.first.dx;
  var maxX = points.first.dx;
  var minY = points.first.dy;
  var maxY = points.first.dy;
  for (final p in points.skip(1)) {
    if (p.dx < minX) minX = p.dx;
    if (p.dx > maxX) maxX = p.dx;
    if (p.dy < minY) minY = p.dy;
    if (p.dy > maxY) maxY = p.dy;
  }

  final center = Offset((minX + maxX) * 0.5, (minY + maxY) * 0.5);
  final spanW = math.max(96.0, maxX - minX);
  final spanH = math.max(64.0, maxY - minY);
  // Leave room for the top route breadcrumb bar, hop pills above dots, and exit HUD below.
  final usableW = math.max(120.0, viewW * 0.66);
  final usableH = math.max(100.0, viewH * 0.52);
  final fitScale = math.min(usableW / spanW, usableH / spanH);
  final zoom = (fitScale / math.max(0.05, baseScale)).clamp(1.05, maxZoom);
  return (center, zoom);
}

class HomeGeoIpMap extends HookConsumerWidget {
  const HomeGeoIpMap({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final semantic = AppSemanticColors.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    final mapStrings = t.pages.home.map;
    final appLocale = ref.watch(localePreferencesProvider);
    final langCode = appLocale.flutterLocale.languageCode;
    final isDark = theme.brightness == Brightness.dark;
    final trueBlack = ref.watch(themePreferencesProvider).trueBlack && isDark;
    final reduceAnimations = ref.watch(Preferences.reduceAnimations);
    final autoCheckIp = ref.watch(Preferences.autoCheckIp);
    final showLiveConnections = ref.watch(Preferences.liveMapShowConnections);
    final liveRefreshEnabled = ref.watch(Preferences.liveMapRefreshEnabled);
    final userRegion = ref.watch(ConfigOptions.region);
    final originGeo = ref.watch(originGeoNotifierProvider);

    final mapFuture = useMemoized(WorldVectorMapData.load);
    final mapSnapshot = useFuture(mapFuture, initialData: WorldVectorMapData.cached);
    final mapData = mapSnapshot.data;

    final isConnected = ref.watch(
      connectionNotifierProvider.select(
        (s) => switch (s.value) {
          Connected() || HotReloading() => true,
          _ => false,
        },
      ),
    );

    // Lazy UI visibility gating:
    // - `TickerMode.of(context)` flips false immediately when go_router's IndexedStack switches
    //   to Proxies/Settings/Logs/Profiles, when a full-screen route covers Home, or when appSeen=false.
    // - On desktop, unfocused windows pause 60fps animations (0fps static) while throttling polling.
    final isMapVisible = TickerMode.valuesOf(context).enabled;
    final isWindowFocused = !PlatformUtils.isDesktop || useValueListenable(windowFocused);

    // Zero-polling rule: only watch liveConnectionsNotifierProvider while connected, enabled,
    // AND HomeGeoIpMap is actually visible on screen.
    final liveSnapshot = (isConnected && showLiveConnections && isMapVisible)
        ? ref.watch(liveConnectionsNotifierProvider)
        : LiveConnectionsSnapshot.empty;
    final hasSpeedPill = isAutoFallbackSpeedPillVisible(context, ref);

    final card = ref.watch(activeProxyCardProvider);
    final fallbackActive = ref.watch(activeProxyNotifierProvider).value;
    final liveGroup = ref.watch(proxiesOverviewNotifierProvider).value;
    final offlineProxies = ref.watch(activeProfileProxiesProvider).value;

    final chainStatus = ref.watch(effectiveChainStatusProvider);
    final extraSecMode = ref.watch(ConfigOptions.extraSecurityMode);
    final unblockerMode = ref.watch(ConfigOptions.unblockerMode);
    final extraSecPsiphonRegion = ref.watch(ConfigOptions.extraSecurityPsiphonRegion);
    final unblockerPsiphonRegion = ref.watch(ConfigOptions.unblockerPsiphonRegion);

    final serverOutbound = card?.server ?? fallbackActive;
    final hopOutbound = card?.hop;

    final chainColor = switch (chainStatus) {
      ChainStatus.extraSecurity => ChainType.extraSecurity.colors(extraSecMode, brightness: theme.brightness).$1,
      ChainStatus.unblocker => ChainType.unblocker.colors(unblockerMode, brightness: theme.brightness).$1,
      ChainStatus.off => null,
    };
    final chainLabel = switch (chainStatus) {
      ChainStatus.extraSecurity => '${t.pages.settings.chain.quick.extraSecurity.title} (${extraSecMode.present(t)})',
      ChainStatus.unblocker => '${t.pages.settings.chain.quick.unblocker.title} (${unblockerMode.present(t)})',
      ChainStatus.off => null,
    };

    const defaultIdleWorld = Offset(kMapWorldW * 0.54, kMapWorldH * 0.45);
    final exitOutbound =
        (chainStatus == ChainStatus.extraSecurity && hopOutbound != null) ? hopOutbound : serverOutbound;
    final fallbackOriginWorld = resolveOriginWorldPos(
      region: userRegion,
      localeCountryCode: WidgetsBinding.instance.platformDispatcher.locale.countryCode,
      activeExitCountryCode: resolveOutboundCountryCode(
        exitOutbound,
        fallbackTag: serverOutbound?.tag ?? '',
        allowIpInfo: autoCheckIp,
      ),
    );
    final fallbackExitWorld =
        resolveOutboundWorldPosOrNull(
          exitOutbound,
          fallbackTag: serverOutbound?.tag ?? '',
          mapData: mapData,
          allowIpInfo: autoCheckIp,
        ) ??
        fallbackOriginWorld ??
        defaultIdleWorld;

    final routeHops = buildMapRouteHops(
      originGeo: originGeo,
      userRegion: userRegion,
      localeCountryCode: WidgetsBinding.instance.platformDispatcher.locale.countryCode,
      serverOutbound: serverOutbound,
      hopOutbound: hopOutbound,
      allOutbounds: liveGroup?.items ?? const [],
      chainStatus: chainStatus,
      extraSecMode: extraSecMode,
      unblockerMode: unblockerMode,
      extraSecPsiphonRegion: extraSecPsiphonRegion,
      unblockerPsiphonRegion: unblockerPsiphonRegion,
      mapData: mapData,
      langCode: langCode,
      allowIpInfo: autoCheckIp,
      primaryColor: theme.colorScheme.primary,
      relayColor: theme.colorScheme.tertiary,
      successColor: semantic.success,
      chainColor: chainColor,
      fallbackExitWorld: fallbackExitWorld,
      chainProfileFallbackLabel: t.common.profile,
      groupLabel: card?.group,
    );

    final originHop = routeHops.where((h) => h.role == MapHopRole.origin).firstOrNull;
    final relayHops = [for (final h in routeHops) if (h.role == MapHopRole.relay) h];
    final exitHop = routeHops.where((h) => h.role == MapHopRole.exit).lastOrNull;
    final isMultiHop = relayHops.isNotEmpty;

    final targetWorld = exitHop?.worldPos ?? fallbackExitWorld;
    final rawCode = exitHop?.countryCode.isNotEmpty == true
        ? exitHop!.countryCode
        : resolveOutboundCountryCode(
            exitOutbound,
            fallbackTag: serverOutbound?.tag ?? '',
            allowIpInfo: autoCheckIp,
          );

    final pbIp = autoCheckIp ? exitOutbound?.ipinfo : null;
    final hasLiveIp = pbIp != null && pbIp.ip.isNotEmpty && !pbIp.fromCache;
    final exitIp = !autoCheckIp
        ? ''
        : (hasLiveIp
              ? pbIp.ip
              : (pbIp != null && pbIp.ip.isNotEmpty
                    ? pbIp.ip
                    : (exitHop?.ip.isNotEmpty == true ? exitHop!.ip : t.pages.proxies.checkingIp)));
    final city = pbIp != null && pbIp.city.isNotEmpty ? pbIp.city : '';
    final region = pbIp != null && pbIp.region.isNotEmpty ? pbIp.region : '';
    final org = (exitHop?.org.isNotEmpty == true)
        ? exitHop!.org
        : (pbIp != null && pbIp.org.isNotEmpty ? pbIp.org : '');

    final placeTitle = exitHop?.placeLabel.isNotEmpty == true
        ? exitHop!.placeLabel
        : formatPlaceLabel(
            countryCode: rawCode,
            langCode: langCode,
            city: city,
            region: region,
            mapData: mapData,
          );

    final rawNodeName = serverOutbound != null && serverOutbound.tag.isNotEmpty
        ? displayOutboundNodeName(serverOutbound)
        : '';
    final groupLabel = card?.group;
    final nodeHeadline = (chainStatus == ChainStatus.extraSecurity && exitHop != null)
        ? exitHop.title
        : (groupLabel != null && groupLabel.isNotEmpty && rawNodeName.isNotEmpty
              ? '$groupLabel · $rawNodeName'
              : (rawNodeName.isNotEmpty ? rawNodeName : placeTitle));

    final delay = (exitOutbound?.urlTestDelay ?? 0) > 0
        ? exitOutbound!.urlTestDelay
        : (serverOutbound?.urlTestDelay ?? 0);
    final validDelay = ConnectionConst.isValidDelay(delay);

    final subtitleParts = <String>[
      if (placeTitle.isNotEmpty && placeTitle != nodeHeadline) placeTitle,
      if (exitIp.isNotEmpty) exitIp,
      if ((chainLabel ?? org).isNotEmpty) (chainLabel ?? org),
    ];
    final subtitleText = subtitleParts.join('  ·  ');

    // Build subscription country clusters so other available countries appear as clickable map pins.
    final activeRouteCodes = <String>{
      if (isConnected && rawCode.isNotEmpty) rawCode,
      if (isConnected)
        for (final h in relayHops)
          if (h.countryCode.isNotEmpty) h.countryCode,
    };
    final clusters = useMemoized(() {
      final rawNodes = isConnected && liveGroup != null && liveGroup.items.isNotEmpty
          ? [for (final p in liveGroup.items) if (!p.isGroup) p]
          : offlineProxies != null
          ? [for (final p in offlineProxies) offlineProxyToOutboundInfo(p)]
          : const <OutboundInfo>[];
      final byCountry = <String, List<OutboundInfo>>{};
      for (final node in rawNodes) {
        final code = resolveOutboundCountryCode(node, allowIpInfo: autoCheckIp);
        if (code.isEmpty) continue;
        (byCountry[code] ??= <OutboundInfo>[]).add(node);
      }
      final result = <CountryNodeCluster>[];
      for (final entry in byCountry.entries) {
        final code = entry.key;
        final nodes = entry.value;
        int? best;
        OutboundInfo? withExactCoords;
        for (final n in nodes) {
          if (ConnectionConst.isValidDelay(n.urlTestDelay) && (best == null || n.urlTestDelay < best)) {
            best = n.urlTestDelay;
          }
          if (autoCheckIp &&
              withExactCoords == null &&
              (n.ipinfo.latitude.abs() > 0.01 || n.ipinfo.longitude.abs() > 0.01)) {
            withExactCoords = n;
          }
        }
        final pos = resolveOutboundWorldPosOrNull(
          withExactCoords ?? nodes.first,
          mapData: mapData,
          allowIpInfo: autoCheckIp,
        );
        if (pos == null) continue;
        result.add(
          CountryNodeCluster(
            countryCode: code,
            countryLabel: localizedCountryLabel(code, langCode: langCode, mapData: mapData),
            worldPos: pos,
            nodes: nodes,
            bestDelay: best,
          ),
        );
      }
      return result;
    }, [isConnected, liveGroup, offlineProxies, mapData, langCode, autoCheckIp]);

    // Interactive camera state: centerWorld in [0..2048, 0..1024], zoom in [0.85..16.0]
    final camWorld = useState<Offset>(isConnected ? targetWorld : defaultIdleWorld);
    final camZoom = useState<double>(isConnected ? _kConnectedDefaultZoom : _kIdleDefaultZoom);
    final userDetached = useState<bool>(false);
    final isDragging = useState<bool>(false);
    final hoveredHubId = useState<String?>(null);
    final hoveredAnchorPos = useState<Offset?>(null);
    final selectedHubId = useState<String?>(null);
    final lastViewportSize = useRef<Size>(const Size(1000, 650));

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
      flyEndZoom.value = destZoom.clamp(kMapMinZoom, kMapMaxZoom);
      flyCtrl.duration = Duration(
        milliseconds: reduceAnimations ? 100 : (durationMs ?? 680),
      );
      flyCtrl.forward(from: 0);
    }

    (Offset, double) computeDefaultConnectedCamera(Size viewSize) {
      if (isMultiHop && routeHops.length >= 2) {
        final baseScale = math.max(viewSize.width / kMapWorldW, viewSize.height / kMapWorldH) * 0.98;
        return _computeRouteFitCamera(
          points: [for (final h in routeHops) h.worldPos],
          viewW: viewSize.width,
          viewH: viewSize.height,
          baseScale: baseScale,
        );
      }
      return (targetWorld, _kConnectedDefaultZoom);
    }

    // Automatically fly camera when connection status, active exit, or multi-hop chain changes.
    final routeSignature = [
      for (final h in routeHops) '${h.id}:${h.countryCode}:${h.worldPos.dx.toStringAsFixed(1)},${h.worldPos.dy.toStringAsFixed(1)}',
    ].join('|');
    final targetKey =
        '$isConnected|${serverOutbound?.tag ?? ''}|$chainStatus|$rawCode|${isMultiHop ? routeSignature : '${targetWorld.dx.toStringAsFixed(2)},${targetWorld.dy.toStringAsFixed(2)}'}';
    final prevTargetKey = useRef<String?>(null);
    useEffect(() {
      if (prevTargetKey.value == null) {
        prevTargetKey.value = targetKey;
        if (isConnected) {
          final (dest, zoom) = computeDefaultConnectedCamera(lastViewportSize.value);
          camWorld.value = dest;
          camZoom.value = zoom;
        } else {
          camWorld.value = defaultIdleWorld;
          camZoom.value = _kIdleDefaultZoom;
        }
        return null;
      }
      if (prevTargetKey.value != targetKey) {
        prevTargetKey.value = targetKey;
        if (isConnected) {
          final (dest, zoom) = computeDefaultConnectedCamera(lastViewportSize.value);
          animateCameraTo(dest, zoom);
        } else {
          animateCameraTo(defaultIdleWorld, _kIdleDefaultZoom);
        }
      }
      return null;
    }, [targetKey]);

    final pulseCtrl = useAnimationController(duration: const Duration(milliseconds: 2200));
    final shouldTickAnimations = isConnected && !reduceAnimations && isMapVisible && isWindowFocused;
    useEffect(() {
      if (shouldTickAnimations) {
        pulseCtrl.repeat();
      } else {
        pulseCtrl.stop();
      }
      return null;
    }, [shouldTickAnimations]);

    // Gesture scratchpad refs
    final gestureStartZoom = useRef<double>(camZoom.value);
    final gestureLastFocal = useRef<Offset>(Offset.zero);
    final trackpadStartZoom = useRef<double>(camZoom.value);
    final trackpadLastPan = useRef<Offset>(Offset.zero);

    final subscriptionCodes = useMemoized(
      () => {for (final c in clusters) c.countryCode},
      [clusters],
    );

    final highlightedLabelCodes = useMemoized(
      () => {
        if (isConnected)
          for (final h in routeHops)
            if (h.countryCode.isNotEmpty) h.countryCode,
      },
      [isConnected, routeHops],
    );

    final mapPalette = MapThemePalette.fromColorScheme(theme.colorScheme, trueBlack: trueBlack);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: mapPalette.oceanBase,
        gradient: trueBlack
            ? null
            : RadialGradient(
                center: const Alignment(0, -0.1),
                radius: 1.05,
                colors: [mapPalette.oceanHighlight, mapPalette.oceanEdge],
              ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewW = constraints.maxWidth;
          final viewH = constraints.maxHeight;
          lastViewportSize.value = Size(viewW, viewH);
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

                final preFocal = focalScreen - screenPanDelta;
                final worldAtFocal = Offset(
                  (preFocal.dx - curTx) / curScale,
                  (preFocal.dy - curTy) / curScale,
                );

                final clampedZoom = nextZoom.clamp(kMapMinZoom, kMapMaxZoom);
                final newScale = baseScale * clampedZoom;
                final newTx = focalScreen.dx - newScale * worldAtFocal.dx;
                final newTy = focalScreen.dy - newScale * worldAtFocal.dy;

                final nextWorldX = ((anchor.dx - newTx) / newScale).clamp(20.0, kMapWorldW - 20.0);
                final nextWorldY = ((anchor.dy - newTy) / newScale).clamp(20.0, kMapWorldH - 20.0);

                camZoom.value = clampedZoom;
                camWorld.value = Offset(nextWorldX, nextWorldY);
              }

              void fitEntireRoute() {
                if (routeHops.isEmpty) return;
                final (dest, zoom) = _computeRouteFitCamera(
                  points: [for (final h in routeHops) h.worldPos],
                  viewW: viewW,
                  viewH: viewH,
                  baseScale: baseScale,
                );
                animateCameraTo(dest, zoom, durationMs: 520, detach: !isMultiHop);
              }

              final pinScreen = worldToScreen(targetWorld);
              final matrix = Matrix4.identity()
                ..translateByDouble(tx, ty, 0, 1)
                ..scaleByDouble(s, s, 1, 1);

              final contentOpacity = isConnected
                  ? 1.0
                  : (trueBlack ? 0.42 : (isDark ? 0.52 : 0.62));

              // Screen-space positions of origin + relay pins, nudging vertically if two pins overlap.
              final markerHops = <MapRouteHop>[
                if (originHop != null && (connBlend > 0.15 || !originHop.isEstimated)) originHop,
                if (connBlend > 0.15) ...relayHops,
              ];
              final placedPinAnchors = <Offset>[];
              final resolvedPinScreens = <(MapRouteHop hop, Offset anchorPt, double opacity)>[];
              for (final hop in markerHops) {
                final rawPt = worldToScreen(hop.worldPos);
                if (rawPt.dx < -120 || rawPt.dx > viewW + 120 || rawPt.dy < -60 || rawPt.dy > viewH + 80) {
                  continue;
                }
                // When disconnected, hide origin pill if it would sit behind the center connect button.
                if (connBlend <= 0.15 && hop.role == MapHopRole.origin) {
                  final centerDist = (rawPt - Offset(viewW * 0.5, viewH * 0.5)).distance;
                  if (centerDist < 120) continue;
                }
                var displayPt = Offset(rawPt.dx, rawPt.dy - 14.0);
                for (final prev in placedPinAnchors) {
                  if ((displayPt.dx - prev.dx).abs() < 150 && (displayPt.dy - prev.dy).abs() < 46) {
                    displayPt = Offset(displayPt.dx, prev.dy - 48.0);
                  }
                }
                placedPinAnchors.add(displayPt);
                final pinOpacity = connBlend > 0.15
                    ? ((connBlend - 0.15) / 0.85).clamp(0.0, 1.0)
                    : 0.78;
                resolvedPinScreens.add((hop, displayPt, pinOpacity));
              }

              final isPinCompact = viewW < 560 || (camZoom.value < 1.45 && viewW < 760);
              final halfPinW = isPinCompact ? 110.0 : 148.0;
              final minPinX = math.min(halfPinW, viewW * 0.5);
              final maxPinX = math.max(minPinX, viewW - halfPinW);

              final placedPinLayouts = <({MapRouteHop hop, double x, double y, bool flipBelow, double opacity})>[];
              for (final (hop, displayPt, pinOpacity) in resolvedPinScreens) {
                final flipBelow = displayPt.dy < 106.0;
                final minY = flipBelow ? 58.0 : 106.0;
                final maxY = math.max(minY, viewH - (flipBelow ? 64.0 : 20.0));
                final targetY = (flipBelow ? displayPt.dy + 12.0 : displayPt.dy).clamp(minY, maxY);
                final targetX = displayPt.dx.clamp(minPinX, maxPinX);
                placedPinLayouts.add((
                  hop: hop,
                  x: targetX,
                  y: targetY,
                  flipBelow: flipBelow,
                  opacity: pinOpacity,
                ));
              }

              final avoidLabelCenters = <Offset>[
                if (isConnected) pinScreen,
              ];
              final avoidLabelRects = <Rect>[
                if (connBlend < 0.85)
                  Rect.fromCenter(
                    center: Offset(viewW * 0.5, viewH * 0.5 + 14.0),
                    width: math.min(viewW * 0.8, 272.0),
                    height: 272.0,
                  ),
                for (final pin in placedPinLayouts)
                  if (pin.flipBelow)
                    Rect.fromLTRB(pin.x - halfPinW - 6, pin.y - 10, pin.x + halfPinW + 6, pin.y + 68)
                  else
                    Rect.fromLTRB(pin.x - halfPinW - 6, pin.y - 68, pin.x + halfPinW + 6, pin.y + 18),
              ];

              // Plottable live destination hubs (capped to top 12 Desktop / top 8 Mobile to avoid clutter).
              final maxVisibleHubs = viewW >= 600 ? 12 : 8;
              final visibleLiveHubs = (isConnected && showLiveConnections)
                  ? liveSnapshot.hubs.where((h) => h.hasWorldPos).take(maxVisibleHubs).toList(growable: false)
                  : const <LiveDestinationHub>[];

              final destinationCountryColors = <String, Color>{};
              for (final hub in visibleLiveHubs) {
                if (hub.countryCode.isEmpty || destinationCountryColors.containsKey(hub.countryCode)) continue;
                destinationCountryColors[hub.countryCode] = switch (hub.routeKind) {
                  LiveRouteKind.proxy => semantic.success,
                  LiveRouteKind.direct => semantic.info,
                  LiveRouteKind.block => semantic.danger,
                };
              }

              final effectiveRouteHops = isConnected
                  ? routeHops
                  : [if (originHop != null && !originHop.isEstimated) originHop];
              final effectiveRouteAlpha = isConnected
                  ? connBlend
                  : (originHop != null && !originHop.isEstimated ? 0.85 : 0.0);
              final animateLiveFlow =
                  shouldTickAnimations && showLiveConnections && liveRefreshEnabled;
              final animatePrimaryRoute = shouldTickAnimations;

              // Shared deterministic arc geometries for BOTH LiveTrafficArcsPainter AND pointer hit-testing.
              final liveArcGeometries = computeLiveArcGeometries(
                hubs: visibleLiveHubs,
                originPos: originHop?.worldPos,
                exitPos: targetWorld,
                scale: s,
                primaryRouteHops: effectiveRouteHops,
              );

              LiveArcGeometry? hoveredGeom;
              if (hoveredHubId.value != null) {
                for (final g in liveArcGeometries) {
                  if (g.hub.id == hoveredHubId.value) {
                    hoveredGeom = g;
                    break;
                  }
                }
              }

              String hubPlaceLabel(LiveDestinationHub hub) {
                final countryName = hub.countryCode.length == 2
                    ? localizedCountryLabel(hub.countryCode, langCode: langCode, mapData: mapData)
                    : '';
                final place = [
                  if (hub.city.isNotEmpty) hub.city,
                  if (countryName.isNotEmpty) countryName,
                ].join(' · ');
                return place.isNotEmpty ? place : mapStrings.live.unknownRegion;
              }

              void openInspector({LiveDestinationHub? initialHub}) {
                selectedHubId.value = initialHub?.id;
                unawaited(
                  showLiveConnectionsSheet(
                    context,
                    initialHub: initialHub,
                    onFocusHub: (hub) {
                      selectedHubId.value = hub.id;
                      final pos = hub.worldPos;
                      if (pos != null) {
                        animateCameraTo(pos, math.max(camZoom.value, 2.2), durationMs: 460, detach: true);
                      }
                    },
                  ).whenComplete(() {
                    if (context.mounted) {
                      selectedHubId.value = null;
                    }
                  }),
                );
              }

              Future<void> handleLiveArcHit(LiveArcHitResult hit) async {
                if (!hit.isAmbiguous) {
                  openInspector(initialHub: hit.primary.hub);
                  return;
                }
                final matchedHubs = [for (final g in hit.matches) g.hub];
                final picked = await showOverlappingHubsPickerSheet(
                  context,
                  hubs: matchedHubs,
                  placeLabel: hubPlaceLabel(matchedHubs.first),
                );
                if (picked != null && context.mounted) {
                  openInspector(initialHub: picked);
                }
              }

              return ClipRect(
                child: SizedBox(
                  width: viewW,
                  height: viewH,
                  child: Stack(
                    children: [
                      // 1. 3-Layer GPU Vector World Stage (exact 2048x1024 aspect ratio, never squashed)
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
                              child: Stack(
                                children: [
                                  // Layer 1a: Static landmass + graticule + territory highlights (0fps idle!)
                                  Positioned.fill(
                                    child: RepaintBoundary(
                                      child: CustomPaint(
                                        painter: VectorWorldLandmassPainter(
                                          mapData: mapData,
                                          scale: s,
                                          isDark: isDark,
                                          trueBlack: trueBlack,
                                          isConnected: isConnected,
                                          activeCountryCode: isConnected ? rawCode : '',
                                          subscriptionCodes: subscriptionCodes,
                                          destinationCountryColors: destinationCountryColors,
                                          routeHops: effectiveRouteHops,
                                          routeAlpha: effectiveRouteAlpha,
                                          primaryColor: theme.colorScheme.primary,
                                          successColor: semantic.success,
                                          palette: mapPalette,
                                        ),
                                      ),
                                    ),
                                  ),

                                  // Layer 1b: Live connection fan-out arcs (animated ONLY when refresh ON & !reduceAnimations)
                                  if (liveArcGeometries.isNotEmpty)
                                    Positioned.fill(
                                      child: RepaintBoundary(
                                        key: const ValueKey('home_live_traffic_arcs_layer'),
                                        child: animateLiveFlow
                                            ? AnimatedBuilder(
                                                animation: pulseCtrl,
                                                builder: (context, _) => CustomPaint(
                                                  painter: LiveTrafficArcsPainter(
                                                    geometries: liveArcGeometries,
                                                    scale: s,
                                                    phase: pulseCtrl.value,
                                                    animateFlow: true,
                                                    isDark: isDark,
                                                    trueBlack: trueBlack,
                                                    successColor: semantic.success,
                                                    infoColor: semantic.info,
                                                    dangerColor: semantic.danger,
                                                    hoveredHubId: hoveredHubId.value,
                                                    selectedHubId: selectedHubId.value,
                                                    palette: mapPalette,
                                                  ),
                                                ),
                                              )
                                            : CustomPaint(
                                                painter: LiveTrafficArcsPainter(
                                                  geometries: liveArcGeometries,
                                                  scale: s,
                                                  phase: 0.0,
                                                  animateFlow: false,
                                                  isDark: isDark,
                                                  trueBlack: trueBlack,
                                                  successColor: semantic.success,
                                                  infoColor: semantic.info,
                                                  dangerColor: semantic.danger,
                                                  hoveredHubId: hoveredHubId.value,
                                                  selectedHubId: selectedHubId.value,
                                                  palette: mapPalette,
                                                ),
                                              ),
                                      ),
                                    ),

                                  // Layer 1c: Primary multi-hop tunnel backbone (always visually authoritative on top)
                                  Positioned.fill(
                                    child: RepaintBoundary(
                                      child: animatePrimaryRoute
                                          ? AnimatedBuilder(
                                              animation: pulseCtrl,
                                              builder: (context, _) => CustomPaint(
                                                painter: VectorWorldRoutePainter(
                                                  scale: s,
                                                  routeHops: effectiveRouteHops,
                                                  routePhase: pulseCtrl.value,
                                                  routeAlpha: effectiveRouteAlpha,
                                                  palette: mapPalette,
                                                ),
                                              ),
                                            )
                                          : CustomPaint(
                                              painter: VectorWorldRoutePainter(
                                                scale: s,
                                                routeHops: effectiveRouteHops,
                                                routePhase: 0.0,
                                                routeAlpha: effectiveRouteAlpha,
                                                palette: mapPalette,
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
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
                                painter: VectorMapLabelsPainter(
                                  mapData: mapData,
                                  langCode: langCode,
                                  zoom: camZoom.value,
                                  scale: s,
                                  tx: tx,
                                  ty: ty,
                                  isDark: isDark,
                                  activeCountryCode: isConnected ? rawCode : '',
                                  highlightedCountryCodes: highlightedLabelCodes,
                                  avoidPinCenters: avoidLabelCenters,
                                  avoidRects: avoidLabelRects,
                                  palette: mapPalette,
                                ),
                              ),
                            ),
                          ),
                        ),

                      // 3. Interactive Pan / Wheel / Trackpad / Pinch / Double-Tap / Live Arc & Hub Hit-Test Surface
                      Positioned.fill(
                        child: MouseRegion(
                          cursor: isDragging.value
                              ? SystemMouseCursors.grabbing
                              : (hoveredGeom != null ? SystemMouseCursors.click : SystemMouseCursors.grab),
                          onHover: (event) {
                            if (isDragging.value) return;
                            final hit = hitTestLiveArcs(
                              localPos: event.localPosition,
                              geometries: liveArcGeometries,
                              worldToScreen: worldToScreen,
                            );
                            final nextId = hit?.primary.hub.id;
                            if (hoveredHubId.value != nextId) {
                              hoveredHubId.value = nextId;
                            }
                            if (hit != null) {
                              hoveredAnchorPos.value = hit.anchorScreenPos;
                            } else if (hoveredAnchorPos.value != null) {
                              hoveredAnchorPos.value = null;
                            }
                          },
                          onExit: (_) {
                            if (hoveredHubId.value != null) hoveredHubId.value = null;
                            if (hoveredAnchorPos.value != null) hoveredAnchorPos.value = null;
                          },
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
                              onTapUp: (details) {
                                final hit = hitTestLiveArcs(
                                  localPos: details.localPosition,
                                  geometries: liveArcGeometries,
                                  worldToScreen: worldToScreen,
                                );
                                if (hit != null) {
                                  unawaited(handleLiveArcHit(hit));
                                }
                              },
                              onDoubleTapDown: (details) {
                                final focal = details.localPosition;
                                final worldUnderTap = Offset((focal.dx - tx) / s, (focal.dy - ty) / s);
                                final nextZoom = (camZoom.value * 1.85).clamp(kMapMinZoom, kMapMaxZoom);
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

                      // 4. Clickable Subscription Country Node Pins
                      for (final cluster in clusters)
                        if (!activeRouteCodes.contains(cluster.countryCode))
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
                                    child: MapCountryNodePin(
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

                      // 5. Origin & Multi-Hop Relay Markers (anchored directly above each hop's dot, flipping below near top bar)
                      for (final pin in placedPinLayouts)
                        Positioned(
                          left: pin.x,
                          top: pin.y,
                          child: FractionalTranslation(
                            translation: Offset(-0.5, pin.flipBelow ? 0.0 : -1.0),
                            child: Opacity(
                              opacity: pin.opacity,
                              child: MapRouteHopPin(
                                hop: pin.hop,
                                roleLabel: pin.hop.role == MapHopRole.origin
                                    ? mapStrings.origin
                                    : mapStrings.hop(n: pin.hop.stepIndex),
                                estimatedLabel: mapStrings.estimated,
                                compact: isPinCompact,
                                onTap: () {
                                  if (pin.hop.role == MapHopRole.origin) {
                                    animateCameraTo(
                                      pin.hop.worldPos,
                                      math.max(camZoom.value, 2.4),
                                      durationMs: 420,
                                      detach: true,
                                    );
                                    unawaited(ref.read(originGeoNotifierProvider.notifier).refresh(force: true));
                                  } else if (pin.hop.outbound != null) {
                                    unawaited(
                                      ref.read(dialogNotifierProvider.notifier).showProxyInfo(outboundInfo: pin.hop.outbound!),
                                    );
                                  } else {
                                    animateCameraTo(
                                      pin.hop.worldPos,
                                      math.max(camZoom.value, 2.6),
                                      durationMs: 420,
                                      detach: true,
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                        ),

                      // 6. Active Exit Sonar Beacon (at exact geographic pin) & Viewport-Clamped Glass HUD Card
                      if (connBlend > 0.15)
                        Builder(
                          builder: (context) {
                            final fade = ((connBlend - 0.15) / 0.85).clamp(0.0, 1.0);
                            final maxHudWidth = (viewW - 28.0).clamp(180.0, 344.0);
                            final minCenterX = math.min(viewW * 0.5, maxHudWidth * 0.5 + 14.0);
                            final maxCenterX = math.max(viewW * 0.5, viewW - maxHudWidth * 0.5 - 14.0);
                            final hudCenterX = pinScreen.dx.clamp(minCenterX, maxCenterX);
                            final bottomClearance = hasSpeedPill ? 168.0 : 128.0;
                            final hudTop = (pinScreen.dy + 28.0)
                                .clamp(58.0, math.max(58.0, viewH - bottomClearance))
                                .toDouble();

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
                                              painter: SonarRingsPainter(
                                                phase: pulseCtrl.value,
                                                color: semantic.success,
                                                ringColor: mapPalette.beaconRing,
                                                ringStrokeColor: mapPalette.beaconRingStroke,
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
                                      child: ExitBeaconHud(
                                        maxCardWidth: maxHudWidth,
                                        identityKey:
                                            '${serverOutbound?.tag ?? ''}|$chainStatus|$rawCode|$exitIp|$placeTitle',
                                        countryCode: rawCode,
                                        organization: org,
                                        nodeHeadline: nodeHeadline,
                                        subtitleText: subtitleText,
                                        delayMs: validDelay ? delay : null,
                                        roleBadge: isMultiHop ? mapStrings.exit : null,
                                        onTap: isConnected ? () => context.goNamed('proxies') : null,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                      // 7. Top Interactive Route Path Breadcrumb (shown when multi-hop or real origin GeoIP is active)
                      if (connBlend > 0.15 &&
                          routeHops.length >= 2 &&
                          (isMultiHop || (originHop != null && !originHop.isEstimated)))
                        Positioned(
                          top: 10,
                          left: 12,
                          right: 12,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: Opacity(
                              opacity: ((connBlend - 0.15) / 0.85).clamp(0.0, 1.0),
                              child: MapRoutePathBar(
                                hops: routeHops,
                                originLabel: mapStrings.origin,
                                exitLabel: mapStrings.exit,
                                hopLabelBuilder: (step) => mapStrings.hop(n: step),
                                fitRouteTooltip: mapStrings.fitRoute,
                                onFitRoute: fitEntireRoute,
                                onHopTap: (hop) => animateCameraTo(
                                  hop.worldPos,
                                  hop.role == MapHopRole.exit ? _kConnectedDefaultZoom : 2.65,
                                  durationMs: 480,
                                  detach: true,
                                ),
                              ),
                            ),
                          ),
                        ),

                      // 8. Bottom-Start Unified Live Traffic, Dynamic Refresh & Fallback Speed HUD
                      if (isConnected)
                        PositionedDirectional(
                          start: 16,
                          bottom: 16,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: math.max(160.0, viewW - 88.0)),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.bottomStart,
                              child: MapLiveTrafficChip(
                                showLiveConnections: showLiveConnections,
                                snapshot: liveSnapshot,
                                compact: viewW < 480,
                                showSpeed: hasSpeedPill,
                                onOpenInspector: () => openInspector(),
                                onOpenRefreshControls: () => unawaited(showMapRefreshControlsSheet(context)),
                                onManualRefresh: showLiveConnections
                                    ? () => unawaited(ref.read(liveConnectionsNotifierProvider.notifier).refreshNow())
                                    : null,
                              ),
                            ),
                          ),
                        ),

                      // 8b. Single Floating Desktop Hover Tooltip for Hovered Live Arc / Destination Hub
                      if (hoveredGeom != null)
                        Builder(
                          builder: (context) {
                            final hub = hoveredGeom!.hub;
                            final pt = hoveredAnchorPos.value ?? worldToScreen(hoveredGeom.destPos);
                            final flipBelow = pt.dy < 120.0;
                            final clampedX = pt.dx.clamp(136.0, math.max(136.0, viewW - 136.0)).toDouble();
                            final clampedY = (flipBelow
                                    ? (pt.dy + 16.0).clamp(64.0, math.max(64.0, viewH - 96.0))
                                    : (pt.dy - 14.0).clamp(64.0, math.max(64.0, viewH - 96.0)))
                                .toDouble();
                            final routeLabel = switch (hub.routeKind) {
                              LiveRouteKind.proxy => mapStrings.live.routeProxy,
                              LiveRouteKind.direct => mapStrings.live.routeDirect,
                              LiveRouteKind.block => mapStrings.live.routeBlock,
                            };
                            return Positioned(
                              left: clampedX,
                              top: clampedY,
                              child: IgnorePointer(
                                child: FractionalTranslation(
                                  translation: Offset(-0.5, flipBelow ? 0.0 : -1.0),
                                  child: LiveHubHoverTooltip(
                                    hub: hub,
                                    placeLabel: hubPlaceLabel(hub),
                                    routeLabel: routeLabel,
                                    connectionCountLabel: mapStrings.live.connectionCount(n: hub.connectionCount),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),

                      // 9. Bottom-Right Interactive Map Controls (+ / - / Fit Route / Recenter)
                      PositionedDirectional(
                        end: 16,
                        bottom: 16,
                        child: MapControlsOverlay(
                          detached: userDetached.value,
                          zoom: camZoom.value,
                          fitRouteTooltip: mapStrings.fitRoute,
                          zoomInTooltip: mapStrings.zoomIn,
                          zoomOutTooltip: mapStrings.zoomOut,
                          recenterTooltip: mapStrings.recenter,
                          onFitRoute: isConnected && routeHops.length >= 2 ? fitEntireRoute : null,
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
                          onRecenter: () {
                            if (isConnected) {
                              final (dest, zoom) = computeDefaultConnectedCamera(Size(viewW, viewH));
                              animateCameraTo(dest, zoom, durationMs: 520);
                            } else {
                              animateCameraTo(defaultIdleWorld, _kIdleDefaultZoom, durationMs: 520);
                            }
                          },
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
    required CountryNodeCluster cluster,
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
      constraints: BottomSheetConst.boxConstraints,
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
                  padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 16, 10),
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
                          displayOutboundNodeName(node),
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
