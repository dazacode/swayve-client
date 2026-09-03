import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../design/design.dart';
import 'app_button.dart';

/// Section title with an optional trailing action, e.g. "Recently Added → See all".
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppType.section.copyWith(
                    color: context.music.textPrimary,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    subtitle!,
                    style: AppType.metadata.copyWith(
                      color: context.music.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            AppButton(
              label: actionLabel!,
              onPressed: onAction,
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.small,
            ),
        ],
      ),
    );
  }
}

/// The short bar at the top of a bottom sheet that says "this can be dragged".
class SheetGrabber extends StatelessWidget {
  const SheetGrabber({super.key});

  @override
  Widget build(BuildContext context) {
    // heightFactor keeps it from claiming the sheet's spare vertical space
    // when the surrounding column stretches its children.
    return Center(
      heightFactor: 1,
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(top: AppSpace.sm, bottom: AppSpace.xxs),
        decoration: BoxDecoration(
          color: context.music.dividerStrong,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

// An `EmptyState` used to live here: an icon in a circle, a centred title, an
// optional line under it. It had no call sites left — every one of the
// twenty-two files importing this one wrote `hide EmptyState` to get it out of
// the way of `lib/design/components/empty_state.dart`, which is the one the
// product actually draws. A widget that every importer has to actively refuse
// is not dormant, it is a trap: the next person to type `EmptyState` and accept
// the first import offered would have shipped a centred icon into a product
// whose empty states are hero-scale type on bare canvas, and nothing would have
// failed to tell them. It is deleted rather than deprecated for the same
// reason — a deprecation is still importable.
//
// `EmptyStateTone` went with it, since it existed only to colour that icon. The
// design system's own `EmptyTone` is the live one.

/// Small status chip: "Downloaded", "3 new", "Offline".
class StatusPill extends StatelessWidget {
  const StatusPill({
    required this.label,
    this.icon,
    this.color,
    this.background,
    super.key,
  });

  final String label;
  final IconData? icon;

  /// The ink, and the hue the fill is derived from. Null means "the ordinary
  /// one", which is [MusicTheme.textSecondary].
  ///
  /// Nullable rather than defaulted to that slot, because a default has to be a
  /// compile-time constant and the secondary text colour is no longer one — it
  /// is whichever value the live ground holds. A pill that stated the dark
  /// ground's grey in its own signature would be a pill that stayed grey-on-
  /// white when the lights came on, and it would do it in the one place nobody
  /// looks for a colour: the parameter list.
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? context.music.textSecondary;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.xs + 2,
        vertical: AppSpace.xxs + 1,
      ),
      decoration: BoxDecoration(
        color: background ?? color.withValues(alpha: 0.13),
        borderRadius: AppRadii.allPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: AppSpace.xxs + 1),
          ],
          Text(
            label,
            style: AppType.caption.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Thin rounded progress bar used by sync and the player seek bar.
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    required this.value,
    this.height = 4,
    this.color,
    this.trackColor,
    super.key,
  });

  /// 0..1, or null for indeterminate.
  final double? value;
  final double height;

  /// The fill. Null means the accent — which is the record's own colour and
  /// therefore not something that could be written as a default here.
  final Color? color;

  /// The empty part of the track. Null means [MusicTheme.surfaceRaised].
  ///
  /// Nullable for the same reason [StatusPill.color] is: a default has to be a
  /// compile-time constant, and the raised surface is now whichever value the
  /// live ground holds. It is also the slot that would fail most visibly if it
  /// were frozen — an unfilled track is a large flat rectangle, and the dark
  /// ground's `#1B1B1B` sitting across a white page is not a subtle mistake.
  final Color? trackColor;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return ClipRRect(
      borderRadius: AppRadii.allPill,
      child: SizedBox(
        height: height,
        child: LinearProgressIndicator(
          value: value,
          minHeight: height,
          backgroundColor: trackColor ?? music.surfaceRaised,
          valueColor: AlwaysStoppedAnimation(color ?? music.accent),
        ),
      ),
    );
  }
}

/// A single row in a settings or detail list.
class InfoRow extends StatelessWidget {
  const InfoRow({
    required this.label,
    required this.value,
    this.trailing,
    super.key,
  });

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Flexible(
            child: Text(
              value,
              style: AppType.control.copyWith(color: context.music.textPrimary),
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpace.sm),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Shows a transient message using the app's snack bar styling.
///
/// [actionLabel] and [onAction] travel together and are for the case where the
/// message is about something the person can act on now and will not be able
/// to find again once it fades — "a new version is out" being the one that
/// added them. A message with no action is still the normal case; a message
/// whose action is the only route to the thing it mentions is not a message,
/// it is a screen, and belongs on one.
void showAppMessage(
  BuildContext context,
  String message, {
  bool isError = false,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final hasAction = actionLabel != null && onAction != null;
  // Windows has no snackbar. WinUI says this out loud with an InfoBar, which
  // arrives at the top, states its severity and can be dismissed — a toast
  // sliding up from the bottom of a desktop window is a phone habit.
  if (AppPlatform.isFluent) {
    unawaited(
      fluent.displayInfoBar(
        context,
        duration: const Duration(seconds: 4),
        builder: (infoBarContext, close) => fluent.InfoBar(
          title: Text(message),
          severity: isError
              ? fluent.InfoBarSeverity.error
              : fluent.InfoBarSeverity.success,
          // Closed as well as acted on: leaving the bar sitting there after
          // its one button has been pressed asks somebody to press it twice.
          action: hasAction
              ? fluent.Button(
                  onPressed: () {
                    close();
                    onAction();
                  },
                  child: Text(actionLabel),
                )
              : null,
          onClose: close,
        ),
      ),
    );
    return;
  }

  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_outline_rounded,
              size: 18,
              color: isError ? context.music.negative : context.music.positive,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: Text(message)),
          ],
        ),
        // Longer when there is something to press: four seconds is enough to
        // read a message and not enough to decide to act on one.
        duration: Duration(seconds: hasAction ? 8 : 4),
        action: hasAction
            ? SnackBarAction(label: actionLabel, onPressed: onAction)
            : null,
      ),
    );
}
