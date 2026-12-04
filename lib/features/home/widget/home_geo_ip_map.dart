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
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/core/theme/theme_preferences.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/chain/model/chain_enum.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/home/widget/home_map_overlays.dart';
import 'package:hiddify/features/home/widget/world_map_painters.dart';
import 'package:hiddify/features/home/widget/world_vector_map_data.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/proxy/overview/offline_proxies_provider.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

export 'package:hiddify/core/utils/geo_region_resolver.dart'
    show countryRepresentativeCoords, inferRegionCodeFromTag;
export 'package:hiddify/features/home/widget/world_vector_map_data.dart'
    show kMapWorldH, kMapWorldW, latLonToWorldMapUV, latLonToWorldPoint;

const double _kConnectedDefaultZoom = 3.15;
const double _kIdleDefaultZoom = 1.04;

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
    final autoCheckIp = ref.watch(Preferences.autoCheckIp);
    final userRegion = ref.watch(ConfigOptions.region);

    final mapFuture = useMemoized(WorldVectorMapData.load);
    final mapSnapshot = useFuture(mapFuture, initialData: WorldVectorMapData.cached);
    final mapData = mapSnapshot.data;

    final isConnected = ref.watch(
      connectionNotifierProvider.select(
        (s) => switch (s.valueOrNull) {
          Connected() || HotReloading() => true,
          _ => false,
        },
      ),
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

    const defaultIdleWorld = Offset(kMapWorldW * 0.54, kMapWorldH * 0.45);
    final rawCode = resolveOutboundCountryCode(
      exitOutbound,
      fallbackTag: serverOutbound?.tag ?? '',
      allowIpInfo: autoCheckIp,
    );
    final originWorld = resolveOriginWorldPos(
      region: userRegion,
      localeCountryCode: WidgetsBinding.instance.platformDispatcher.locale.countryCode,
      activeExitCountryCode: rawCode,
    );
    final targetWorld =
        resolveOutboundWorldPosOrNull(
          exitOutbound,
          fallbackTag: serverOutbound?.tag ?? '',
          mapData: mapData,
          allowIpInfo: autoCheckIp,
        ) ??
        originWorld ??
        defaultIdleWorld;
    final relayWorld = relayOutbound != null
        ? resolveOutboundWorldPosOrNull(
            relayOutbound,
            mapData: mapData,
            allowIpInfo: autoCheckIp,
          )
        : null;

    final pbIp = autoCheckIp ? exitOutbound?.ipinfo : null;
    final hasLiveIp = pbIp != null && pbIp.ip.isNotEmpty && !pbIp.fromCache;
    final exitIp = !autoCheckIp
        ? ''
        : (hasLiveIp ? pbIp.ip : (pbIp != null && pbIp.ip.isNotEmpty ? pbIp.ip : t.pages.proxies.checkingIp));
    final city = pbIp != null && pbIp.city.isNotEmpty ? pbIp.city : '';
    final region = pbIp != null && pbIp.region.isNotEmpty ? pbIp.region : '';
    final org = pbIp != null && pbIp.org.isNotEmpty ? pbIp.org : '';

    final countryTitle = localizedCountryLabel(rawCode, langCode: langCode, mapData: mapData);
    final locality = city.isNotEmpty ? city : region;
    final placeTitle = locality.isNotEmpty &&
            countryTitle.isNotEmpty &&
            locality.toLowerCase() != countryTitle.toLowerCase()
        ? '$locality · $countryTitle'
        : (locality.isNotEmpty ? locality : countryTitle);

    final rawNodeName = serverOutbound != null && serverOutbound.tag.isNotEmpty
        ? displayOutboundNodeName(serverOutbound)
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
      ChainStatus.extraSecurity => ChainType.extraSecurity.colors(extraSecMode).$1,
      ChainStatus.unblocker => ChainType.unblocker.colors(unblockerMode).$1,
      ChainStatus.off => null,
    };
    final chainLabel = switch (chainStatus) {
      ChainStatus.extraSecurity => '${t.pages.settings.chain.quick.extraSecurity.title} (${extraSecMode.present(t)})',
      ChainStatus.unblocker => '${t.pages.settings.chain.quick.unblocker.title} (${unblockerMode.present(t)})',
      ChainStatus.off => null,
    };

    final subtitleParts = <String>[
      if (placeTitle.isNotEmpty && placeTitle != nodeHeadline) placeTitle,
      if (exitIp.isNotEmpty) exitIp,
      if ((chainLabel ?? org).isNotEmpty) (chainLabel ?? org),
    ];
    final subtitleText = subtitleParts.join('  ·  ');

    // Build subscription country clusters so other available countries appear as clickable map pins.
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

    // Automatically fly camera when connection status or active exit location changes.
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
                      // 1. GPU Vector World Stage (exact 2048x1024 aspect ratio, never squashed)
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
                                  painter: VectorWorldStagePainter(
                                    mapData: mapData,
                                    scale: s,
                                    isDark: isDark,
                                    trueBlack: trueBlack,
                                    isConnected: isConnected,
                                    activeCountryCode: isConnected ? rawCode : '',
                                    subscriptionCodes: subscriptionCodes,
                                    originWorld: originWorld,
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
                                painter: VectorMapLabelsPainter(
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

                      // 5. Active Exit Sonar Beacon (at exact geographic pin) & Viewport-Clamped Glass HUD Card
                      if (connBlend > 0.15)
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
                                              painter: SonarRingsPainter(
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
                                      child: ExitBeaconHud(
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

                      // 6. Bottom-Right Interactive Map Controls (+ / - / Recenter)
                      PositionedDirectional(
                        end: 16,
                        bottom: 16,
                        child: MapControlsOverlay(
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
