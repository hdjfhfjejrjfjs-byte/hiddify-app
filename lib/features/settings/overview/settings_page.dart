import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/settings/notifier/reset_tunnel/reset_tunnel_notifier.dart';
import 'package:hiddify/features/settings/overview/sections/auto_select_page.dart';
import 'package:hiddify/features/settings/overview/sections/chain_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/dns_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/general_page.dart';
import 'package:hiddify/features/settings/overview/sections/inbound_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/routing_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/subscription_page.dart';
import 'package:hiddify/features/settings/overview/sections/tls_tricks_page.dart';
import 'package:hiddify/features/settings/widget/settings_options_menu_button.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

enum ConfigOptionSection {
  general,
  warp,
  routing,
  autoSelect,
  dns,
  inbound,
  firewall,
  fragment,
  subscription,
}

enum _SettingsCat { general, chain, routing, autoSelect, dns, inbound, firewall, tls, subscription }

class _SettingsCatItem {
  const _SettingsCatItem({
    required this.cat,
    required this.routeName,
    required this.title,
    required this.icon,
  });

  final _SettingsCat cat;
  final String routeName;
  final String title;
  final IconData icon;
}

class SettingsPage extends HookConsumerWidget {
  SettingsPage({super.key, String? section, this.routeRule})
    : section = section != null ? ConfigOptionSection.values.asNameMap()[section] : null;

  final ConfigOptionSection? section;
  final String? routeRule;

  static _SettingsCat _catFromSection(ConfigOptionSection? sec) => switch (sec) {
    ConfigOptionSection.general || null => _SettingsCat.general,
    ConfigOptionSection.warp => _SettingsCat.chain,
    ConfigOptionSection.routing => _SettingsCat.routing,
    ConfigOptionSection.autoSelect => _SettingsCat.autoSelect,
    ConfigOptionSection.dns => _SettingsCat.dns,
    ConfigOptionSection.inbound => _SettingsCat.inbound,
    ConfigOptionSection.firewall => _SettingsCat.firewall,
    ConfigOptionSection.fragment => _SettingsCat.tls,
    ConfigOptionSection.subscription => _SettingsCat.subscription,
  };

  static ConfigOptionSection _sectionFromCat(_SettingsCat cat) => switch (cat) {
    _SettingsCat.general => ConfigOptionSection.general,
    _SettingsCat.chain => ConfigOptionSection.warp,
    _SettingsCat.routing => ConfigOptionSection.routing,
    _SettingsCat.autoSelect => ConfigOptionSection.autoSelect,
    _SettingsCat.dns => ConfigOptionSection.dns,
    _SettingsCat.inbound => ConfigOptionSection.inbound,
    _SettingsCat.firewall => ConfigOptionSection.firewall,
    _SettingsCat.tls => ConfigOptionSection.fragment,
    _SettingsCat.subscription => ConfigOptionSection.subscription,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    final isMobile = Breakpoint(context).isMobile();

    final selectedCat = useState<_SettingsCat>(_catFromSection(section));
    useEffect(() {
      if (section != null) {
        selectedCat.value = _catFromSection(section);
      }
      return null;
    }, [section]);

    void selectCategory(_SettingsCat cat) {
      selectedCat.value = cat;
      final router = GoRouter.maybeOf(context);
      if (router != null && (section != null || routeRule != null)) {
        final nextSec = _sectionFromCat(cat);
        router.goNamed(
          'settings',
          queryParameters: {
            if (nextSec != ConfigOptionSection.general) 'section': nextSec.name,
          },
        );
      }
    }

    final categories = <_SettingsCatItem>[
      _SettingsCatItem(
        cat: _SettingsCat.general,
        routeName: 'general',
        title: t.pages.settings.general.title,
        icon: Icons.layers_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.chain,
        routeName: 'chainOptions',
        title: t.pages.settings.chain.title,
        icon: Icons.webhook_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.routing,
        routeName: 'routingOptions',
        title: t.pages.settings.routing.title,
        icon: Icons.route_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.autoSelect,
        routeName: 'autoSelect',
        title: t.pages.settings.autoSelect.title,
        icon: Icons.auto_mode_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.dns,
        routeName: 'dnsOptions',
        title: t.pages.settings.dns.title,
        icon: Icons.dns_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.inbound,
        routeName: 'inboundOptions',
        title: t.pages.settings.inbound.title,
        icon: Icons.input_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.firewall,
        routeName: 'firewallOptions',
        title: t.pages.settings.firewall.title,
        icon: Icons.shield_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.tls,
        routeName: 'tlsTricks',
        title: t.pages.settings.tlsTricks.title,
        icon: Icons.content_cut_rounded,
      ),
      _SettingsCatItem(
        cat: _SettingsCat.subscription,
        routeName: 'subscription',
        title: t.pages.settings.subscription.title,
        icon: Icons.rss_feed_rounded,
      ),
    ];

    final effectiveCat = categories.any((c) => c.cat == selectedCat.value)
        ? selectedCat.value
        : _SettingsCat.general;

    final showResetTunnel =
        (PlatformUtils.isIOS || PlatformUtils.isMacOS) && ref.watch(hiddifyCoreServiceProvider).core.hasVpnProfile;

    Future<void> confirmAndResetTunnel() async {
      final confirmed = await ref
          .read(dialogNotifierProvider.notifier)
          .showConfirmation(
            title: t.pages.settings.resetTunnel,
            message: t.pages.settings.resetTunnelMsg,
            icon: Icons.autorenew_rounded,
            positiveBtnTxt: t.common.reset,
            isDestructive: true,
          );
      if (confirmed) {
        await ref.read(resetTunnelNotifierProvider.notifier).run();
      }
    }

    Widget buildChainEmptyState() => Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.webhook_rounded, size: 40, color: scheme.onSurfaceVariant),
            const Gap(12),
            Text(
              t.pages.settings.chain.needProfile,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const Gap(16),
            FilledButton.tonalIcon(
              onPressed: () => ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile(),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(t.pages.profiles.add),
            ),
          ],
        ),
      ),
    );

    Widget buildCategoryDetail(_SettingsCat cat) => switch (cat) {
      _SettingsCat.general => const GeneralPage(key: ValueKey('cat_general'), embedded: true),
      _SettingsCat.chain => hasAnyProfile
          ? const ChainOptionsPage(key: ValueKey('cat_chain'), embedded: true)
          : buildChainEmptyState(),
      _SettingsCat.routing => RoutingOptionsPage(
        key: const ValueKey('cat_routing'),
        embedded: true,
        routeRule: routeRule,
      ),
      _SettingsCat.autoSelect => const AutoSelectPage(key: ValueKey('cat_auto_select'), embedded: true),
      _SettingsCat.dns => const DnsOptionsPage(key: ValueKey('cat_dns'), embedded: true),
      _SettingsCat.inbound => const InboundOptionsPage(key: ValueKey('cat_inbound'), embedded: true),
      _SettingsCat.firewall => const FirewallOptionsPage(key: ValueKey('cat_firewall'), embedded: true),
      _SettingsCat.tls => const TlsTricksPage(key: ValueKey('cat_tls'), embedded: true),
      _SettingsCat.subscription => const SubscriptionPage(key: ValueKey('cat_subscription'), embedded: true),
    };

    Widget buildGroupedCard(List<Widget> tiles) => Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 52, color: scheme.outlineVariant.withValues(alpha: 0.45)),
            tiles[i],
          ],
        ],
      ),
    );

    Widget buildMobileDrillDownList() => ListView(
      key: const ValueKey('settings_mobile_grouped_list'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        buildGroupedCard([
          for (final item in categories)
            ListTile(
              key: ValueKey('settings_mobile_tile_${item.cat.name}'),
              leading: Icon(item.icon, color: scheme.primary),
              title: Text(item.title, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500)),
              subtitle: item.cat == _SettingsCat.chain && !hasAnyProfile
                  ? Text(t.pages.settings.chain.needProfile)
                  : null,
              trailing: Icon(
                item.cat == _SettingsCat.chain && !hasAnyProfile
                    ? Icons.add_rounded
                    : Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant,
              ),
              onTap: item.cat == _SettingsCat.chain && !hasAnyProfile
                  ? () => ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile()
                  : () => context.goNamed(item.routeName),
            ),
          if (showResetTunnel)
            ListTile(
              key: const ValueKey('settings_reset_tunnel_tile'),
              leading: Icon(Icons.autorenew_rounded, color: scheme.error),
              title: Text(
                t.pages.settings.resetTunnel,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: scheme.error,
                  fontWeight: FontWeight.w500,
                ),
              ),
              onTap: confirmAndResetTunnel,
            ),
        ]),
        const Gap(16),
        buildGroupedCard([
          if (hasAnyProfile)
            ListTile(
              key: const ValueKey('settings_mobile_tile_profiles'),
              leading: Icon(Icons.view_list_rounded, color: scheme.onSurfaceVariant),
              title: Text(t.pages.profiles.title),
              trailing: Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
              onTap: () => context.goNamed('profiles'),
            ),
          ListTile(
            key: const ValueKey('settings_mobile_tile_logs'),
            leading: Icon(Icons.description_rounded, color: scheme.onSurfaceVariant),
            title: Text(t.pages.logs.title),
            trailing: Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            onTap: () => context.goNamed('logs'),
          ),
          ListTile(
            key: const ValueKey('settings_mobile_tile_about'),
            leading: Icon(Icons.info_rounded, color: scheme.onSurfaceVariant),
            title: Text(t.pages.about.title),
            trailing: Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            onTap: () => context.goNamed('about'),
          ),
        ]),
      ],
    );

    Widget buildDesktopPane() => LayoutBuilder(
      builder: (context, constraints) {
        // Guard against narrow content panes (e.g. ~600px window with expanded sidebar).
        if (constraints.maxWidth < 540) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: categories.length + (showResetTunnel ? 1 : 0),
                    separatorBuilder: (_, _) => const Gap(6),
                    itemBuilder: (context, index) {
                      if (index == categories.length) {
                        return ActionChip(
                          key: const ValueKey('settings_reset_tunnel_chip'),
                          avatar: Icon(Icons.autorenew_rounded, size: 16, color: scheme.error),
                          label: Text(
                            t.pages.settings.resetTunnel,
                            style: TextStyle(color: scheme.error),
                          ),
                          onPressed: confirmAndResetTunnel,
                        );
                      }
                      final item = categories[index];
                      final active = item.cat == effectiveCat;
                      return ChoiceChip(
                        selected: active,
                        showCheckmark: false,
                        avatar: Icon(
                          item.icon,
                          size: 16,
                          color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                        ),
                        label: Text(item.title),
                        onSelected: (_) => selectCategory(item.cat),
                      );
                    },
                  ),
                ),
                const Gap(8),
                Expanded(
                  child: Material(
                    color: scheme.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: buildCategoryDetail(effectiveCat),
                  ),
                ),
              ],
            ),
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 224,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ...categories.map((item) {
                      final active = item.cat == effectiveCat;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Material(
                          color: active ? scheme.secondaryContainer : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => selectCategory(item.cat),
                            child: SizedBox(
                              height: 44,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: Row(
                                  children: [
                                    Icon(
                                      item.icon,
                                      size: 20,
                                      color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                                    ),
                                    const Gap(10),
                                    Expanded(
                                      child: Text(
                                        item.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelLarge?.copyWith(
                                          color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                    if (showResetTunnel) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Divider(height: 1),
                      ),
                      Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: const ValueKey('settings_reset_tunnel_tile'),
                          onTap: confirmAndResetTunnel,
                          child: SizedBox(
                            height: 44,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(
                                children: [
                                  Icon(Icons.autorenew_rounded, size: 20, color: scheme.error),
                                  const Gap(10),
                                  Expanded(
                                    child: Text(
                                      t.pages.settings.resetTunnel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelLarge?.copyWith(color: scheme.error),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            VerticalDivider(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.45)),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            categories.firstWhere((c) => c.cat == effectiveCat).title,
                            key: const ValueKey('settings_desktop_detail_title'),
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Expanded(
                          child: Material(
                            key: const ValueKey('settings_desktop_detail_card'),
                            color: scheme.surfaceContainerLow,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: buildCategoryDetail(effectiveCat),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(t.pages.settings.title),
        bottom: isMobile
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
        actions: [
          SettingsOptionsMenuButton(isMobile: isMobile),
          const Gap(8),
        ],
      ),
      body: isMobile
          ? (section != null ? buildCategoryDetail(effectiveCat) : buildMobileDrillDownList())
          : buildDesktopPane(),
    );
  }
}

/// The Chain entry. Chain wraps the main profile, so its page stays closed until there is one.
class ChainSection extends ConsumerWidget {
  const ChainSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    if (ref.watch(hasAnyProfileProvider).value == false) {
      return SettingsSection(
        title: t.pages.settings.chain.title,
        icon: Icons.webhook_rounded,
        subtitle: Text(t.pages.settings.chain.needProfile),
        trailing: const Icon(Icons.add_rounded),
        onTap: () => ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile(),
      );
    }
    return SettingsSection(
      title: t.pages.settings.chain.title,
      icon: Icons.webhook_rounded,
      subtitle: Text(t.pages.settings.chain.subtitle),
      namedLocation: context.namedLocation('chainOptions'),
    );
  }
}

class SettingsSection extends HookConsumerWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    this.namedLocation,
    this.onTap,
    this.trailing,
  }) : assert((namedLocation == null) != (onTap == null), 'give namedLocation or onTap');

  final String title;
  final Widget? subtitle;
  final IconData icon;
  final String? namedLocation;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle,
      trailing: trailing ?? const Icon(Icons.chevron_right_rounded),
      onTap: onTap ?? () => context.go(namedLocation!),
    );
  }
}
