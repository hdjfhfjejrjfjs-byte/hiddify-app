import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/utils/geo_region_resolver.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Extracts the two-letter ISO country code of [proxy] from its live IP info or tag/name.
String resolveProxyRegionCode(OutboundInfo proxy, {bool allowIpInfo = true}) {
  if (proxy.isGroup) return '';
  return resolveOutboundCountryCode(proxy, allowIpInfo: allowIpInfo);
}

class ProxyRegionFilterBar extends ConsumerWidget {
  const ProxyRegionFilterBar({
    super.key,
    required this.proxies,
    required this.selectedRegion,
    required this.onRegionSelected,
  });

  final List<OutboundInfo> proxies;
  final String? selectedRegion;
  final ValueChanged<String?> onRegionSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (proxies.isEmpty) return const SizedBox.shrink();

    final autoCheckIp = ref.watch(Preferences.autoCheckIp);
    final counts = <String, int>{};
    var realNodeTotal = 0;
    for (final p in proxies) {
      if (!p.isGroup) realNodeTotal++;
      final code = resolveProxyRegionCode(p, allowIpInfo: autoCheckIp);
      if (code.isNotEmpty) {
        counts[code] = (counts[code] ?? 0) + 1;
      }
    }
    if (counts.length <= 1 && selectedRegion == null) return const SizedBox.shrink();

    final sortedEntries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });

    final t = ref.watch(translationsProvider).requireValue;
    final langCode = ref.watch(localePreferencesProvider).flutterLocale.languageCode;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final totalShown = realNodeTotal > 0 ? realNodeTotal : proxies.length;

    return SizedBox(
      key: const ValueKey('proxy_region_filter_bar'),
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 8),
        itemCount: sortedEntries.length + 1,
        separatorBuilder: (_, _) => const Gap(8),
        itemBuilder: (context, index) {
          if (index == 0) {
            final active = selectedRegion == null;
            return _RegionCapsule(
              key: const ValueKey('proxy_region_filter_all'),
              active: active,
              onTap: () => onRegionSelected(null),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    t.common.all,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: active ? scheme.onSecondaryContainer : scheme.onSurface,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  const Gap(5),
                  Text(
                    '$totalShown',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: active
                          ? scheme.onSecondaryContainer.withValues(alpha: 0.78)
                          : scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            );
          }

          final entry = sortedEntries[index - 1];
          final code = entry.key;
          final count = entry.value;
          final active = selectedRegion == code;
          final label = localizedCountryLabel(code, langCode: langCode);

          return _RegionCapsule(
            key: ValueKey('proxy_region_filter_$code'),
            active: active,
            onTap: () => onRegionSelected(active ? null : code),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IPCountryFlag(countryCode: code, size: 20, radius: 6),
                const Gap(6),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: active ? scheme.onSecondaryContainer : scheme.onSurface,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                const Gap(5),
                Text(
                  '$count',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: active
                        ? scheme.onSecondaryContainer.withValues(alpha: 0.78)
                        : scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _RegionCapsule extends StatelessWidget {
  const _RegionCapsule({
    super.key,
    required this.active,
    required this.onTap,
    required this.child,
  });

  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: active ? scheme.secondaryContainer : scheme.surfaceContainerLow,
      shape: StadiumBorder(
        side: BorderSide(
          color: active ? scheme.secondaryContainer : scheme.outlineVariant.withValues(alpha: 0.8),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          child: Center(child: child),
        ),
      ),
    );
  }
}
