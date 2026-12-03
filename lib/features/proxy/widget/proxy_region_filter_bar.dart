import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/home/widget/home_geo_ip_map.dart' show inferRegionCodeFromTag;
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/proxy/keep_top/country_names.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Extracts the two-letter ISO country code of [proxy] from its live IP info or tag/name.
String resolveProxyRegionCode(OutboundInfo proxy) {
  if (proxy.isGroup) return '';
  final ipCode = proxy.ipinfo.countryCode.trim().toUpperCase();
  if (ipCode.length == 2) return ipCode == 'UK' ? 'GB' : ipCode;
  return inferRegionCodeFromTag(proxy.tag);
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

    final counts = <String, int>{};
    var realNodeTotal = 0;
    for (final p in proxies) {
      if (!p.isGroup) realNodeTotal++;
      final code = resolveProxyRegionCode(p);
      if (code.isNotEmpty) {
        counts[code] = (counts[code] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return const SizedBox.shrink();

    final sortedEntries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });

    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final totalShown = realNodeTotal > 0 ? realNodeTotal : proxies.length;

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        itemCount: sortedEntries.length + 1,
        separatorBuilder: (_, _) => const Gap(6),
        itemBuilder: (context, index) {
          if (index == 0) {
            final active = selectedRegion == null;
            return _RegionCapsule(
              active: active,
              onTap: () => onRegionSelected(null),
              child: Text(
                '${t.common.all} ($totalShown)',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: active ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            );
          }

          final entry = sortedEntries[index - 1];
          final code = entry.key;
          final count = entry.value;
          final active = selectedRegion == code;
          final label = countryNames[code] ?? code;

          return _RegionCapsule(
            active: active,
            onTap: () => onRegionSelected(active ? null : code),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IPCountryFlag(countryCode: code, size: 22, radius: 7),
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
