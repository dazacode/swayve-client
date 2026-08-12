import 'package:flutter/material.dart';

import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';

/// Standard page frame: a large title, optional actions, and a body that gets
/// responsive horizontal padding.
///
/// Every top-level screen uses it so headings, gutters and scroll behaviour are
/// identical throughout the app.
class AppPage extends StatelessWidget {
  const AppPage({
    required this.title,
    required this.body,
    this.subtitle,
    this.actions = const [],
    this.leading,
    this.padBody = true,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;
  final Widget? leading;

  /// Set false when the body manages its own horizontal padding (grids that
  /// bleed to the edge, for example).
  final bool padBody;

  @override
  Widget build(BuildContext context) {
    final size = Responsive.of(context);
    final gutter = Responsive.pagePadding(size);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              size.isAtLeastExpanded ? AppSpacing.xxl : AppSpacing.xl,
              gutter,
              AppSpacing.lg,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: size.isAtLeastExpanded
                            ? AppText.display
                            : AppText.headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          subtitle!,
                          style: AppText.bodySm,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.lg),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final action in actions) ...[
                        action,
                        const SizedBox(width: AppSpacing.sm),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: padBody
                ? Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: body,
                  )
                : body,
          ),
        ],
      ),
    );
  }
}

/// Bottom padding that keeps the last list row clear of the mini player and the
/// home indicator.
EdgeInsets listBottomPadding(BuildContext context, {double extra = 0}) =>
    EdgeInsets.only(
      bottom: AppSpacing.xxl + extra + MediaQuery.paddingOf(context).bottom,
    );
