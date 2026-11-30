import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/widget/spaced_list_widget.dart';

typedef PresentableStat = ({Widget label, Widget data, String? semanticLabel});

class StatsCard extends StatelessWidget {
  const StatsCard({
    super.key,
    this.title,
    this.titleStyle,
    this.padding = const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
    this.labelStyle,
    this.dataStyle,
    required this.stats,
  });

  final String? title;
  final TextStyle? titleStyle;
  final EdgeInsets padding;
  final TextStyle? labelStyle;
  final TextStyle? dataStyle;
  final List<PresentableStat> stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveTitleStyle =
        titleStyle ?? theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final effectiveLabelStyle = labelStyle ?? theme.textTheme.labelMedium;
    final effectiveDataStyle =
        dataStyle ?? theme.textTheme.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

    return Card(
      margin: EdgeInsets.zero,
      shadowColor: Colors.transparent,
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(title!, maxLines: 1, overflow: TextOverflow.ellipsis, style: effectiveTitleStyle),
              const Gap(4),
            ],
            ...stats
                .map((stat) {
                  Widget label = IconTheme.merge(
                    data: const IconThemeData(size: 14),
                    child: DefaultTextStyle(
                      style: effectiveLabelStyle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      child: stat.label,
                    ),
                  );
                  if (stat.semanticLabel != null) {
                    label = Tooltip(message: stat.semanticLabel, verticalOffset: 8, child: label);
                  }
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(child: label),
                      const Gap(6),
                      Flexible(
                        child: DefaultTextStyle(
                          style: effectiveDataStyle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          child: stat.data,
                        ),
                      ),
                    ],
                  );
                })
                .toList()
                .spaceBy(height: 2),
          ],
        ),
      ),
    );
  }
}
