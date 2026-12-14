import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/route_rules/widget/setting_detail_chips.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class SettingGenericList<T extends Object> extends ConsumerWidget {
  const SettingGenericList({
    super.key,
    required this.title,
    required this.values,
    required this.onTap,
    this.onLockedTap,
    this.useEllipsis = false,
    this.isPackageName = false,
    this.showPlatformWarning = false,
    this.expandable = false,
    this.chipSurfaceColor,
  });

  final String title;
  final List<T> values;
  final GestureTapCallback? onTap;
  final VoidCallback? onLockedTap;
  final bool useEllipsis;

  /// Offer a dialog with every value in full, opened from the count or, when there is no [onTap], from the row.
  final bool expandable;
  final bool isPackageName;
  final bool showPlatformWarning;
  final Color? chipSurfaceColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canExpand = expandable && values.isNotEmpty;
    final isEditable = onTap != null;

    void showAll() => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: AlertDialogConst.boxConstraints,
          child: SizedBox(
            width: double.maxFinite,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: values.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: isPackageName
                    ? AndroidAppInfo(packageName: '${values[index]}')
                    : SelectableText(
                        '${values[index]}',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.bodyMedium,
                      ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: values.join('\n')));
              ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.clipboard.success);
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: Text(t.pages.settings.routing.routeRule.copyAll),
          ),
          FilledButton.tonal(onPressed: () => Navigator.of(context).pop(), child: Text(t.common.close)),
        ],
      ),
    );

    final countBadge = values.isNotEmpty
        ? Material(
            color: scheme.primary.withValues(alpha: 0.12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
              side: BorderSide(color: scheme.primary.withValues(alpha: 0.28)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: canExpand ? showAll : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${values.length}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (canExpand) ...[
                      const Gap(4),
                      Icon(Icons.open_in_full_rounded, size: 13, color: scheme.primary),
                    ],
                  ],
                ),
              ),
            ),
          )
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Text(
              '0',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );

    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        countBadge,
        if (isEditable) ...[
          const Gap(4),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ],
      ],
    );

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap ?? (canExpand ? showAll : onLockedTap),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              title: Text(
                title,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: values.isEmpty && !isEditable ? scheme.onSurfaceVariant : scheme.onSurface,
                ),
              ),
              subtitle: showPlatformWarning
                  ? Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline_rounded, size: 14, color: AppSemanticColors.of(context).warning),
                          const Gap(4),
                          Expanded(
                            child: Text(
                              t.pages.settings.routing.routeRule.rule.notAvailableInThisPlatform,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ),
                    )
                  : null,
              trailing: trailing,
            ),
            if (values.isNotEmpty)
              SettingDetailChips<T>(
                values: values,
                useEllipsis: useEllipsis,
                isPackageName: isPackageName,
                surfaceColor: chipSurfaceColor ?? scheme.surfaceContainer,
              ),
          ],
        ),
      ),
    );
  }
}
