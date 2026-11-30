import 'package:flutter/material.dart';
import 'package:gap/gap.dart';

/// Centered empty or error state placeholder with consistent spacing, optional
/// icon, and optional retry action.
class EmptyStateView extends StatelessWidget {
  const EmptyStateView({
    super.key,
    required this.message,
    this.icon,
    this.isError = false,
    this.actionLabel,
    this.onAction,
    this.padding = const EdgeInsets.all(24),
  });

  final String message;
  final IconData? icon;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = isError ? colors.error : colors.onSurfaceVariant;

    return Center(
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 40, color: foreground),
              const Gap(12),
            ],
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
            ),
            if (actionLabel != null && onAction != null) ...[
              const Gap(16),
              FilledButton.tonal(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
