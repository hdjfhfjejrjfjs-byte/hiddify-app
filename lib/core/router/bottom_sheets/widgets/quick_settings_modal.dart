import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/features/chain/overview/chain_quick_toggles.dart';
import 'package:hiddify/features/firewall/widget/firewall_quick_widgets.dart';
import 'package:hiddify/features/kill_switch/widget/kill_switch_controls.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/features/settings/widget/lan_sharing_tile.dart';
import 'package:hiddify/singbox/model/singbox_config_enum.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class QuickSettingsModal extends HookConsumerWidget {
  const QuickSettingsModal({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    final killSwitch = ref.watch(ConfigOptions.killSwitch);

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: SegmentedButton(
                showSelectedIcon: false,
                segments: ServiceMode.choices
                    .map(
                      (e) => ButtonSegment(
                        value: e,
                        enabled: !killSwitch || e == ServiceMode.tun || e == ServiceMode.router,
                        tooltip: killSwitch && e != ServiceMode.tun && e != ServiceMode.router
                            ? t.pages.killSwitch.modeLocked
                            : null,
                        label: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(e.presentShort(t), textAlign: TextAlign.center),
                        ),
                      ),
                    )
                    .toList(),
                selected: {ref.watch(ConfigOptions.serviceMode)},
                onSelectionChanged: (newSet) => ref.read(ConfigOptions.serviceMode.notifier).update(newSet.first),
              ),
            ),
            const Divider(),
            const LanSharingPreferenceWidget(showLeading: false),
            const Divider(),
            SwitchListTile.adaptive(
              key: const ValueKey('quick_settings_live_map_switch'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              title: Text(t.pages.home.map.live.showLiveArcs),
              subtitle: Text(t.pages.home.map.live.showLiveArcsHint),
              value: ref.watch(Preferences.liveMapShowConnections),
              onChanged: (value) => ref.read(Preferences.liveMapShowConnections.notifier).update(value),
            ),
            const Divider(),
            const FirewallQuickSection(),
            const Divider(),
            const ChainQuickToggles(),
            const KillSwitchQuickRow(),
            if (hasAnyProfile)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 12, 6),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const ValueKey('quick_settings_open_chain_btn'),
                    onPressed: () {
                      final isMobile = Breakpoint(context).isMobile();
                      Navigator.of(context).pop();
                      if (isMobile) {
                        context.goNamed('chainOptions');
                      } else {
                        context.goNamed('settings', queryParameters: const {'section': 'warp'});
                      }
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(t.pages.settings.chain.title),
                        const SizedBox(width: 2),
                        const Icon(Icons.chevron_right_rounded, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
