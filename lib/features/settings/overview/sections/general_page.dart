import 'dart:io';

import 'package:dartx/dartx.dart';
import 'package:flutter/material.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/haptic/haptic_service.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/features/auto_start/notifier/auto_start_notifier.dart';
import 'package:hiddify/features/common/general_pref_tiles.dart';
import 'package:hiddify/features/home/model/live_connection_models.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/notifier/reset_tunnel/reset_tunnel_notifier.dart';
import 'package:hiddify/features/settings/widget/preference_tile.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_mobile.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:humanizer/humanizer.dart';

class GeneralPage extends HookConsumerWidget {
  const GeneralPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;

    final list = ListView(
      children: [
          const LocalePrefTile(),
          const ThemeModePrefTile(),
          const EnableAnalyticsPrefTile(),
          SwitchListTile.adaptive(
            title: Text(t.pages.settings.general.reduceAnimations),
            subtitle: Text(t.pages.settings.general.reduceAnimationsMsg),
            secondary: const Icon(Icons.animation_rounded),
            value: ref.watch(Preferences.reduceAnimations),
            onChanged: ref.read(Preferences.reduceAnimations.notifier).update,
          ),
          SwitchListTile.adaptive(
            title: Text(t.pages.settings.general.autoIpCheck),
            value: ref.watch(Preferences.autoCheckIp),
            secondary: const Icon(Icons.flag_rounded),
            onChanged: ref.read(Preferences.autoCheckIp.notifier).update,
          ),
          SwitchListTile.adaptive(
            key: const ValueKey('settings_live_map_show_switch'),
            title: Text(t.pages.home.map.live.showLiveArcs),
            subtitle: Text(t.pages.home.map.live.showLiveArcsHint),
            secondary: const Icon(Icons.hub_rounded),
            value: ref.watch(Preferences.liveMapShowConnections),
            onChanged: ref.read(Preferences.liveMapShowConnections.notifier).update,
          ),
          if (ref.watch(Preferences.liveMapShowConnections)) ...[
            SwitchListTile.adaptive(
              key: const ValueKey('settings_live_map_refresh_switch'),
              title: Text(t.pages.home.map.live.dynamicRefresh),
              subtitle: Text(
                ref.watch(Preferences.liveMapRefreshEnabled)
                    ? t.pages.home.map.live.dynamicRefreshHintOn(
                        sec: ref.watch(Preferences.liveMapRefreshIntervalSeconds),
                      )
                    : t.pages.home.map.live.dynamicRefreshHintOff,
              ),
              secondary: const Icon(Icons.sync_rounded),
              value: ref.watch(Preferences.liveMapRefreshEnabled),
              onChanged: ref.read(Preferences.liveMapRefreshEnabled.notifier).update,
            ),
            ListTile(
              key: const ValueKey('settings_live_map_interval_tile'),
              enabled: ref.watch(Preferences.liveMapRefreshEnabled),
              leading: const Icon(Icons.schedule_rounded),
              title: Text(t.pages.home.map.live.refreshInterval),
              subtitle: Text(
                t.pages.home.map.live.intervalSeconds(
                  sec: ref.watch(Preferences.liveMapRefreshIntervalSeconds),
                ),
              ),
              onTap: () async {
                final current = ref.read(Preferences.liveMapRefreshIntervalSeconds);
                final picked = await showDialog<int>(
                  context: context,
                  builder: (dialogCtx) => SimpleDialog(
                    title: Text(t.pages.home.map.live.refreshInterval),
                    children: [
                      for (final sec in kLiveMapRefreshIntervalPresets)
                        ListTile(
                          leading: Icon(
                            current == sec ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                            color: current == sec ? Theme.of(dialogCtx).colorScheme.primary : null,
                          ),
                          title: Text(t.pages.home.map.live.intervalSeconds(sec: sec)),
                          onTap: () => Navigator.of(dialogCtx).pop(sec),
                        ),
                    ],
                  ),
                );
                if (picked != null) {
                  await ref.read(Preferences.liveMapRefreshIntervalSeconds.notifier).update(picked);
                }
              },
            ),
          ],
          if (PlatformUtils.isAndroid) ...[
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.dynamicNotification),
              secondary: const Icon(Icons.speed_rounded),
              value: ref.watch(Preferences.dynamicNotification),
              onChanged: ref.read(Preferences.dynamicNotification.notifier).update,
            ),
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.hapticFeedback),
              secondary: const Icon(Icons.vibration_rounded),
              value: ref.watch(hapticServiceProvider),
              onChanged: ref.read(hapticServiceProvider.notifier).updatePreference,
            ),
          ],
          if (PlatformUtils.isIOS)
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.alwaysOnVpn),
              secondary: const Icon(Icons.vpn_lock_rounded),
              value: ref.watch(Preferences.alwaysOnVpn),
              onChanged: (value) async {
                await ref.read(Preferences.alwaysOnVpn.notifier).update(value);
                await CoreInterfaceMobile.methodChannel.invokeMethod("set_always_on", value);
              },
            ),
          if (PlatformUtils.isDesktop) ...[
            const ClosingPrefTile(),
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.autoStart),
              secondary: const Icon(Icons.auto_mode_rounded),
              value: ref.watch(autoStartNotifierProvider).value ?? false,
              onChanged: (value) async => value
                  ? await ref.read(autoStartNotifierProvider.notifier).enable()
                  : await ref.read(autoStartNotifierProvider.notifier).disable(),
            ),
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.silentStart),
              secondary: const Icon(Icons.visibility_off_rounded),
              value: ref.watch(Preferences.silentStart),
              onChanged: ref.read(Preferences.silentStart.notifier).update,
            ),
          ],
          if (PlatformUtils.isAndroid) const BatteryOptimizationWidget(),
          // iOS ends a VPN that outgrows its memory budget: the limit is always on there
          if (!PlatformUtils.isIOS)
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.memoryLimit),
              subtitle: Text(t.pages.settings.general.memoryLimitMsg),
              secondary: const Icon(Icons.memory_rounded),
              value: !ref.watch(Preferences.disableMemoryLimit),
              onChanged: (value) async => await ref.read(Preferences.disableMemoryLimit.notifier).update(!value),
            ),
          // Debug mode and log level moved to the Logs page. Both decide how
          // much is recorded, which is only meaningful next to the logs
          // themselves — and next to the filters that decide what is shown.
          ValuePreferenceWidget(
            value: ref.watch(ConfigOptions.connectionTestUrl),
            preferences: ref.watch(ConfigOptions.connectionTestUrl.notifier),
            title: t.pages.settings.general.connectionTestUrl,
            icon: Icons.link_rounded,
          ),
          ListTile(
            title: Text(t.pages.settings.general.urlTestInterval),
            subtitle: Text(ref.watch(ConfigOptions.urlTestInterval).toApproximateTime(isRelativeToNow: false)),
            leading: const Icon(Icons.timer_rounded),
            onTap: () async => await ref
                .read(dialogNotifierProvider.notifier)
                .showSettingSlider(
                  title: t.pages.settings.general.urlTestInterval,
                  initialValue: ref.watch(ConfigOptions.urlTestInterval).inMinutes.coerceIn(1, 60).toDouble(),
                  onReset: ref.read(ConfigOptions.urlTestInterval.notifier).reset,
                  min: 1,
                  max: 60,
                  divisions: 59,
                  labelGen: (value) => Duration(minutes: value.toInt()).toApproximateTime(isRelativeToNow: false),
                )
                .then((value) async {
                  if (value == null) return;
                  await ref.read(ConfigOptions.urlTestInterval.notifier).update(Duration(minutes: value.toInt()));
                }),
          ),
          // how a speed test of the proxy list runs: download or upload, how much, how many proxies
          ListTile(
            title: Text(t.pages.settings.general.speedTest),
            subtitle: Text(
              [
                switch (ref.watch(ConfigOptions.speedTestDirection)) {
                  SpeedTestDirection.download => t.pages.proxies.speedTest.download,
                  SpeedTestDirection.upload => t.pages.proxies.speedTest.upload,
                  SpeedTestDirection.both => t.pages.proxies.speedTest.both,
                },
                t.pages.settings.general.megabytes(n: ref.watch(ConfigOptions.uploadTestSize)),
                if (ref.watch(ConfigOptions.uploadTestLimit) case final limit when limit > 0)
                  t.pages.proxies.speedTest.fastest(n: limit)
                else
                  t.pages.proxies.speedTest.all,
              ].join(' · '),
            ),
            leading: const Icon(Icons.speed_rounded),
            onTap: () => ref.read(dialogNotifierProvider.notifier).showSpeedTest(start: false),
          ),
          ValuePreferenceWidget(
            value: ref.watch(ConfigOptions.clashApiPort),
            preferences: ref.watch(ConfigOptions.clashApiPort.notifier),
            title: t.pages.settings.general.clashApiPort,
            icon: Icons.api_rounded,
            validateInput: isPort,
            digitsOnly: true,
            inputToValue: int.tryParse,
          ),
          if (Platform.isMacOS || Platform.isIOS || Platform.isWindows)
            SwitchListTile.adaptive(
              title: Text(t.pages.settings.general.useSystemTlsEngine),
              subtitle: Text(t.pages.settings.general.useSystemTlsEngineMsg),
              secondary: const Icon(Icons.verified_user_rounded),
              value: ref.watch(ConfigOptions.useSystemTlsEngine),
              onChanged: ref.read(ConfigOptions.useSystemTlsEngine.notifier).update,
            ),
          if ((!embedded || Breakpoint(context).isMobile()) &&
              (PlatformUtils.isIOS || PlatformUtils.isMacOS) &&
              ref.watch(appDirectoriesProvider).hasValue &&
              ref.watch(hiddifyCoreServiceProvider).core.hasVpnProfile)
            ListTile(
              key: const ValueKey('settings_reset_tunnel_tile'),
              leading: Icon(Icons.autorenew_rounded, color: Theme.of(context).colorScheme.error),
              title: Text(
                t.pages.settings.resetTunnel,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: () async {
                final confirmed = await ref
                    .read(dialogNotifierProvider.notifier)
                    .showConfirmation(
                      title: t.pages.settings.resetTunnel,
                      message: t.pages.settings.resetTunnel,
                      icon: Icons.autorenew_rounded,
                      positiveBtnTxt: t.common.reset,
                      isDestructive: true,
                    );
                if (confirmed) {
                  await ref.read(resetTunnelNotifierProvider.notifier).run();
                }
              },
            ),
        ],
      );
    if (embedded) return list;
    return Scaffold(
      appBar: AppBar(title: Text(t.pages.settings.general.title)),
      body: list,
    );
  }
}
