import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';

IconData outboundIcon(Outbound outbound) => switch (outbound) {
  Outbound.block => Icons.block_rounded,
  Outbound.proxy => Icons.vpn_lock_rounded,
  _ => Icons.arrow_outward_rounded,
};

Color outboundColor(BuildContext context, Outbound outbound, ThemeData theme) => switch (outbound) {
  Outbound.block => theme.colorScheme.error,
  Outbound.proxy => theme.colorScheme.primary,
  _ => AppSemanticColors.of(context).success,
};

class OutboundStatusBadge extends StatelessWidget {
  const OutboundStatusBadge({
    super.key,
    required this.outbound,
    required this.label,
  });

  final Outbound outbound;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = outboundColor(context, outbound, theme);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(outboundIcon(outbound), size: 14, color: color),
          const Gap(5),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
