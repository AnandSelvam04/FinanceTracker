import 'package:flutter/material.dart';

import '../utils/app_colors.dart';
import '../utils/dimens.dart';

/// A friendly, centered empty state: a soft icon badge, a title, an optional
/// hint line, and an optional call-to-action button.
///
/// Replaces bare `Text('No expenses this month.')` placeholders, which read as
/// dead ends. The icon + CTA invite the next action instead.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// The action button's icon; a plus by default, since most empty states
  /// invite adding the first item. Pass another for actions that add
  /// nothing ("Clear filters", "Search all years").
  final IconData actionIcon;
  final EdgeInsets padding;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.actionIcon = Icons.add,
    this.padding = const EdgeInsets.all(Space.xxl),
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 42, color: scheme.onSecondaryContainer),
            ),
            const SizedBox(height: Space.lg),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
            if (message != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: TextStyle(color: mutedTextColor(context)),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: Space.lg),
              FilledButton.tonalIcon(
                onPressed: onAction,
                icon: Icon(actionIcon),
                label: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
