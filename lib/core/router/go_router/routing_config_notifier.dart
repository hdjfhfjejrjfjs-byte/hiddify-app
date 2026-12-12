import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/router/adaptive_layout/my_adaptive_layout.dart';
import 'package:hiddify/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:hiddify/core/router/go_router/helper/custom_transition.dart';
import 'package:hiddify/core/router/go_router/refresh_listenable.dart';
import 'package:hiddify/features/about/widget/about_page.dart';
import 'package:hiddify/features/app_based_routing/overview/app_list_page.dart';
import 'package:hiddify/features/blocklist/widget/blocklist_page.dart';
import 'package:hiddify/features/firewall/widget/firewall_options_page.dart';
import 'package:hiddify/features/home/widget/home_page.dart';
import 'package:hiddify/features/home_widget/home_widget_links.dart';
import 'package:hiddify/features/intro/widget/intro_page.dart';
import 'package:hiddify/features/leak_test/widget/leak_test_page.dart';
import 'package:hiddify/features/log/overview/logs_page.dart';
import 'package:hiddify/features/profile/details/profile_details_page.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/overview/profiles_page.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_page.dart';
import 'package:hiddify/features/route_rules/notifier/rule_notifier.dart';
import 'package:hiddify/features/route_rules/overview/generic_list_page.dart';
import 'package:hiddify/features/route_rules/overview/package_names_page.dart';
import 'package:hiddify/features/route_rules/overview/rule_page.dart';
import 'package:hiddify/features/settings/overview/sections/auto_select_page.dart';
import 'package:hiddify/features/settings/overview/sections/chain_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/dns_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/general_page.dart';
import 'package:hiddify/features/settings/overview/sections/inbound_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/routing_options_page.dart';
import 'package:hiddify/features/settings/overview/sections/subscription_page.dart';
import 'package:hiddify/features/settings/overview/sections/tls_tricks_page.dart';
import 'package:hiddify/features/settings/overview/settings_page.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'routing_config_notifier.g.dart';

// each branch in go router has its own focus scope
final branchesScope = <String, FocusScopeNode>{
  'home': FocusScopeNode(),
  'proxies': FocusScopeNode(),
  'profiles': FocusScopeNode(),
  'settings': FocusScopeNode(),
  'logs': FocusScopeNode(),
  'about': FocusScopeNode(),
};

// when the routing config is not yet initialized, this config is used
final loadingConfig = RoutingConfig(
  routes: <RouteBase>[GoRoute(path: '/home', builder: (context, state) => const Material())],
);

List<String> _branchNames(
  bool isMobileBreakpoint,
  bool showProfilesAction, {
  bool showProxiesAction = false,
}) => isMobileBreakpoint
    ? ['home', if (showProxiesAction) 'proxies', 'settings']
    : ['home', if (showProxiesAction) 'proxies', if (showProfilesAction) 'profiles', 'settings', 'logs', 'about'];

String getNameOfBranch(
  bool isMobileBreakpoint,
  bool showProfilesAction,
  int index, {
  bool showProxiesAction = false,
}) => _branchNames(isMobileBreakpoint, showProfilesAction, showProxiesAction: showProxiesAction)[index];

int getIndexOfBranch(
  bool isMobileBreakpoint,
  bool showProfilesAction,
  String name, {
  bool showProxiesAction = false,
}) => _branchNames(isMobileBreakpoint, showProfilesAction, showProxiesAction: showProxiesAction).indexOf(name);

@Riverpod(keepAlive: true)
class RoutingConfigNotifier extends _$RoutingConfigNotifier {
  @override
  RoutingConfig build() {
    final isMobileBreakpoint = ref.watch(isMobileBreakpointProvider);
    if (isMobileBreakpoint == null) return loadingConfig;
    final hasAnyProfile = ref.watch(hasAnyProfileProvider).value ?? false;
    final showProxiesAction = hasAnyProfile;
    final showProfilesAction = !isMobileBreakpoint && hasAnyProfile;
    return RoutingConfig(
      redirect: (context, state) {
        // fix path-parameters for deep link
        String? url;
        if (LinkParser.protocols.contains(state.uri.scheme)) {
          // Android & iOS deep link
          url = state.uri.toString();
        } else if (PlatformUtils.isDesktop && newUrlFromAppLink.isNotEmpty) {
          // Desktops deep link
          url = newUrlFromAppLink;
          newUrlFromAppLink = '';
        } else if (state.uri.queryParameters['url'] != null) {
          // Get the configured URL for intro
          url = state.uri.queryParameters['url'];
        }

        if (!ref.read(Preferences.introCompleted)) {
          // Intro is not completed
          return url != null ? '/intro?url=$url' : '/intro';
        } else if (state.matchedLocation == '/intro') {
          // Intro is completed
          // Current page in '/intro'
          if (url != null && Uri.parse(url).host == 'import') {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) =>
                  ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile(url: url, triggeredByDeepLink: true),
            );
          }
          return '/home';
        } else if (url != null && isHomeWidgetLink(Uri.parse(url))) {
          // A tap on a home screen widget
          return homeWidgetLinkLocation(ref, Uri.parse(url));
        } else if (url != null && Uri.parse(url).host == 'import') {
          // Auto import profile from url
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => ref.read(bottomSheetsNotifierProvider.notifier).showAddProfile(url: url, triggeredByDeepLink: true),
          );
          return '/home';
        } else if (url != null) {
          final uri = Uri.parse(url);
          final path = uri.path + (uri.hasQuery ? "?${uri.query}" : "");
          return path;
        } else if (showProxiesAction && state.matchedLocation == '/home/proxies') {
          return '/proxies';
        } else if (!showProxiesAction && state.matchedLocation == '/proxies') {
          return '/home/proxies';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/general') {
          return '/settings?section=general';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/chain-options') {
          return '/settings?section=warp';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/routing-options') {
          final rr = state.uri.queryParameters['routeRule'];
          return rr != null
              ? Uri(path: '/settings', queryParameters: {'section': 'routing', 'routeRule': rr}).toString()
              : '/settings?section=routing';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/dns-options') {
          return '/settings?section=dns';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/inbound-options') {
          return '/settings?section=inbound';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/firewall-options') {
          return '/settings?section=firewall';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/tls-tricks') {
          return '/settings?section=tls';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/subscription') {
          return '/settings?section=subscription';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/profiles') {
          return showProfilesAction ? '/profiles' : '/settings';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/logs') {
          return '/logs';
        } else if (!isMobileBreakpoint && state.matchedLocation == '/settings/about') {
          return '/about';
        } else if (state.matchedLocation.contains('chain-options') &&
            (ref.watch(hasAnyProfileProvider).value == false)) {
          // Prevent showing chainOptions while hasAnyProfile == false
          return '/settings';
        }
        return null;
      },
      routes: <RouteBase>[
        StatefulShellRoute.indexedStack(
          builder: (_, _, navigationShell) => MyAdaptiveLayout(
            navigationShell: navigationShell,
            isMobileBreakpoint: isMobileBreakpoint,
            showProfilesAction: showProfilesAction,
            showProxiesAction: showProxiesAction,
          ),
          branches: <StatefulShellBranch>[
            StatefulShellBranch(
              routes: <GoRoute>[
                GoRoute(
                  name: 'home',
                  path: '/home',
                  builder: (_, _) => FocusScope(node: branchesScope['home'], child: const HomePage()),
                  routes: <GoRoute>[
                    if (!showProxiesAction)
                      GoRoute(
                        name: 'proxies',
                        path: 'proxies',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.fade, state.pageKey, const ProxiesOverviewPage()),
                      ),
                    GoRoute(
                      name: 'leakTest',
                      path: 'leak-test',
                      pageBuilder: (_, state) =>
                          customTransition(TransitionType.slide, state.pageKey, const LeakTestPage()),
                    ),
                    if (isMobileBreakpoint)
                      GoRoute(
                        name: 'profileDetails',
                        path: 'profile-details/:id',
                        pageBuilder: (_, state) => customTransition(
                          TransitionType.fade,
                          state.pageKey,
                          ProfileDetailsPage(id: state.pathParameters['id']!),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            if (showProxiesAction)
              StatefulShellBranch(
                routes: <GoRoute>[
                  GoRoute(
                    name: 'proxies',
                    path: '/proxies',
                    builder: (_, _) =>
                        FocusScope(node: branchesScope['proxies'], child: const ProxiesOverviewPage()),
                  ),
                ],
              ),
            if (showProfilesAction)
              StatefulShellBranch(
                routes: <GoRoute>[
                  GoRoute(
                    name: 'profiles',
                    path: '/profiles',
                    builder: (_, _) => FocusScope(node: branchesScope['profiles'], child: const ProfilesPage()),
                    routes: <GoRoute>[
                      GoRoute(
                        name: 'profileDetails',
                        path: 'profile-details/:id',
                        pageBuilder: (_, state) => customTransition(
                          TransitionType.fade,
                          state.pageKey,
                          ProfileDetailsPage(id: state.pathParameters['id']!),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            StatefulShellBranch(
              routes: <GoRoute>[
                GoRoute(
                  name: 'settings',
                  path: '/settings',
                  builder: (_, state) => FocusScope(
                    node: branchesScope['settings'],
                    child: SettingsPage(
                      section: state.uri.queryParameters['section'],
                      routeRule: state.uri.queryParameters['routeRule'],
                    ),
                  ),
                  routes: <GoRoute>[
                    _buildAutoSelectRoute(),
                    if (!isMobileBreakpoint) ...[
                      _buildRuleRoute(),
                      _buildAppListRoute(),
                      _buildBlocklistRoute(),
                    ],
                    if (isMobileBreakpoint) ...[
                      GoRoute(
                        name: 'general',
                        path: 'general',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const GeneralPage()),
                      ),
                      GoRoute(
                        name: 'routingOptions',
                        path: 'routing-options',
                        pageBuilder: (_, state) => customTransition(
                          TransitionType.slide,
                          state.pageKey,
                          RoutingOptionsPage(routeRule: state.uri.queryParameters['routeRule']),
                        ),
                        routes: <GoRoute>[
                          _buildRuleRoute(),
                          _buildAppListRoute(),
                        ],
                      ),
                      GoRoute(
                        name: 'dnsOptions',
                        path: 'dns-options',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const DnsOptionsPage()),
                      ),
                      GoRoute(
                        name: 'inboundOptions',
                        path: 'inbound-options',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const InboundOptionsPage()),
                      ),
                      GoRoute(
                        name: 'firewallOptions',
                        path: 'firewall-options',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const FirewallOptionsPage()),
                      ),
                      _buildBlocklistRoute(),
                      GoRoute(
                        name: 'tlsTricks',
                        path: 'tls-tricks',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const TlsTricksPage()),
                      ),
                      GoRoute(
                        name: 'subscription',
                        path: 'subscription',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const SubscriptionPage()),
                      ),
                      GoRoute(
                        name: 'chainOptions',
                        path: 'chain-options',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const ChainOptionsPage()),
                      ),
                      GoRoute(
                        name: 'profiles',
                        path: 'profiles',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const ProfilesPage()),
                      ),
                      GoRoute(
                        name: 'logs',
                        path: 'logs',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const LogsPage()),
                      ),
                      GoRoute(
                        name: 'about',
                        path: 'about',
                        pageBuilder: (_, state) =>
                            customTransition(TransitionType.slide, state.pageKey, const AboutPage()),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            if (!isMobileBreakpoint) ...[
              StatefulShellBranch(
                routes: <GoRoute>[
                  GoRoute(
                    name: 'logs',
                    path: '/logs',
                    builder: (_, _) => FocusScope(node: branchesScope['logs'], child: const LogsPage()),
                  ),
                ],
              ),
              StatefulShellBranch(
                routes: <GoRoute>[
                  GoRoute(
                    name: 'about',
                    path: '/about',
                    builder: (_, _) => FocusScope(node: branchesScope['about'], child: const AboutPage()),
                  ),
                ],
              ),
            ],
          ],
        ),
        GoRoute(name: 'intro', path: '/intro', builder: (_, _) => const IntroPage()),
      ],
    );
  }

  GoRoute _buildRuleRoute() => GoRoute(
    name: 'rule',
    path: 'rule/:orderId',
    pageBuilder: (_, state) {
      final orderIdString = state.pathParameters['orderId']!;
      return customTransition(
        TransitionType.slide,
        state.pageKey,
        RulePage(ruleListOrder: orderIdString != 'new' ? int.tryParse(orderIdString) : null),
      );
    },
    onExit: (context, state) async {
      final t = ref.read(translationsProvider).requireValue;
      final orderId = int.tryParse(state.pathParameters['orderId']!);
      final isRuleEdited = ref.read(isRuleEditedProvider(orderId));
      if (orderId != null && isRuleEdited) {
        await ref.read(ruleNotifierProvider(orderId).notifier).save();
        ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.autoSave.success);
      }
      return true;
    },
    routes: <GoRoute>[
      GoRoute(
        name: 'genericList',
        path: 'generic-list/:ruleEnum',
        pageBuilder: (_, state) {
          final orderId = int.tryParse(state.pathParameters['orderId']!);
          final ruleEnum = RuleEnum.values.byName(state.pathParameters['ruleEnum']!);
          return customTransition(
            TransitionType.slide,
            state.pageKey,
            GenericListPage(ruleListOrder: orderId, ruleEnum: ruleEnum),
          );
        },
      ),
      GoRoute(
        name: 'packageNames',
        path: 'package-names',
        pageBuilder: (_, state) => customTransition(
          TransitionType.slide,
          state.pageKey,
          PackageNamesPage(ruleListOrder: int.tryParse(state.pathParameters['orderId']!)),
        ),
      ),
    ],
  );

  GoRoute _buildAppListRoute() => GoRoute(
    name: 'appList',
    path: 'app-list',
    pageBuilder: (_, state) => customTransition(TransitionType.slide, state.pageKey, const AppListPage()),
  );

  GoRoute _buildBlocklistRoute() => GoRoute(
    name: 'blocklist',
    path: 'blocklist',
    pageBuilder: (_, state) => customTransition(TransitionType.slide, state.pageKey, const BlocklistPage()),
  );

  GoRoute _buildAutoSelectRoute() => GoRoute(
    name: 'autoSelect',
    path: 'auto-select',
    redirect: (context, _) => Breakpoint(context).isMobile() ? null : '/settings?section=autoSelect',
    pageBuilder: (_, state) => customTransition(TransitionType.slide, state.pageKey, const AutoSelectPage()),
  );
}
