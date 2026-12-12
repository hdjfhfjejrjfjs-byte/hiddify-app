import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/directories/directories_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/model/failures.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/router/dialog/dialog_notifier.dart';
import 'package:hiddify/core/widget/adaptive_icon.dart';
import 'package:hiddify/features/app_update/notifier/app_update_notifier.dart';
import 'package:hiddify/features/app_update/notifier/app_update_state.dart';
import 'package:hiddify/gen/assets.gen.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class AboutPage extends HookConsumerWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final appInfo = ref.watch(appInfoProvider).requireValue;
    final appUpdate = ref.watch(appUpdateNotifierProvider);
    final isChecking = appUpdate is AppUpdateStateChecking;

    ref.listen(appUpdateNotifierProvider, (_, next) async {
      if (!context.mounted) return;
      switch (next) {
        case AppUpdateStateAvailable(:final versionInfo) || AppUpdateStateIgnored(:final versionInfo):
          return await ref
              .read(dialogNotifierProvider.notifier)
              .showNewVersion(currentVersion: appInfo.presentVersion, newVersion: versionInfo, canIgnore: false);
        case AppUpdateStateError(:final error):
          return ref.read(inAppNotificationControllerProvider).showErrorToast(t.presentShortError(error));
        case AppUpdateStateNotAvailable():
          return ref.read(inAppNotificationControllerProvider).showSuccessToast(t.pages.about.notAvailableMsg);
        default:
          break;
      }
    });

    final conditionalTiles = [
      if (appInfo.release.allowCustomUpdateChecker)
        ListTile(
          leading: isChecking
              ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
              : const Icon(Icons.sync_rounded),
          title: Text(t.pages.about.checkForUpdate),
          enabled: !isChecking,
          onTap: isChecking
              ? null
              : () async {
                  await ref.read(appUpdateNotifierProvider.notifier).check();
                },
        ),
      if (appInfo.release.allowCustomUpdateChecker)
        SwitchListTile.adaptive(
          secondary: const Icon(Icons.science_rounded),
          title: Text(t.pages.about.betaUpdates),
          subtitle: Text(t.pages.about.betaUpdatesMsg),
          value: ref.watch(Preferences.betaUpdates),
          onChanged: ref.read(Preferences.betaUpdates.notifier).update,
        ),
      if (PlatformUtils.isDesktop)
        ListTile(
          leading: const Icon(Icons.folder_open_rounded),
          title: Text(t.pages.about.openWorkingDir),
          trailing: const Icon(Icons.open_in_new_rounded, size: 18),
          onTap: () async {
            final path = ref.read(appDirectoriesProvider).requireValue.workingDir.uri;
            await UriUtils.tryLaunch(path);
          },
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(t.pages.about.title),
        actions: [
          PopupMenuButton(
            icon: Icon(AdaptiveIcon(context).more),
            tooltip: MaterialLocalizations.of(context).showMenuTooltip,
            itemBuilder: (context) {
              return [
                PopupMenuItem(
                  child: Text(t.common.addToClipboard),
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: appInfo.format()));
                    ref
                        .read(inAppNotificationControllerProvider)
                        .showSuccessToast(t.common.msg.export.clipboard.success);
                  },
                ),
              ];
            },
          ),
          const Gap(8),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Assets.images.logo.svg(width: 64, height: 64),
                  const Gap(16),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.common.appTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const Gap(4),
                        Text(
                          "${t.common.version} ${appInfo.presentVersion}",
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildListDelegate([
              ...conditionalTiles,
              if (conditionalTiles.isNotEmpty) const Divider(),
              ListTile(
                leading: const Icon(Icons.bug_report_rounded),
                title: Text(t.pages.about.reportProblem),
                subtitle: Text(t.pages.about.reportProblemMsg),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () async {
                  await ref.read(dialogNotifierProvider.notifier).showReportProblem();
                },
              ),
              ListTile(
                leading: const Icon(Icons.code_rounded),
                title: Text(t.pages.about.sourceCode),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () async {
                  await UriUtils.tryLaunch(Uri.parse(Constants.githubUrl));
                },
              ),
              ListTile(
                leading: const Icon(Icons.send_rounded),
                title: Text(t.pages.about.telegramChannel),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () async {
                  await UriUtils.tryLaunchAppOrWeb(
                    Uri.parse(Constants.telegramChannelAppUrl),
                    Uri.parse(Constants.telegramChannelUrl),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.description_rounded),
                title: Text(t.pages.about.termsAndConditions),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () async {
                  await UriUtils.tryLaunch(Uri.parse(Constants.termsAndConditionsUrl));
                },
              ),
              ListTile(
                leading: const Icon(Icons.privacy_tip_rounded),
                title: Text(t.pages.about.privacyPolicy),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () async {
                  await UriUtils.tryLaunch(Uri.parse(Constants.privacyPolicyUrl));
                },
              ),
            ]),
          ),
        ],
      ),
        ),
      ),
    );
  }
}
