import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../design/theme/music_theme.dart';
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
                Text(title,
                    style: AppText.titleLg
                        .copyWith(color: context.music.textPrimary)),
                if (subtitle != null) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(subtitle!,
                      style: AppText.bodySm
                          .copyWith(color: context.music.textSecondary)),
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
        margin: const EdgeInsets.only(
          top: AppSpacing.md,
          bottom: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: context.music.dividerStrong,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}

/// Friendly empty / error state with an optional call to action.
class EmptyState extends StatelessWidget {
  const EmptyState({
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.tone = EmptyStateTone.neutral,
    super.key,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EmptyStateTone tone;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final accent = switch (tone) {
      EmptyStateTone.neutral => music.textDisabled,
      EmptyStateTone.warning => music.caution,
      EmptyStateTone.error => music.negative,
    };

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: music.surface,
                  shape: BoxShape.circle,
                  border: Border.all(color: music.divider),
                ),
                child: Icon(icon, size: 30, color: accent),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(title,
                  style: AppText.titleMd
                      .copyWith(color: context.music.textPrimary),
                  textAlign: TextAlign.center),
              if (message != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(message!,
                    style: AppText.bodySm
                        .copyWith(color: context.music.textSecondary),
                    textAlign: TextAlign.center),
              ],
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: AppSpacing.xl),
                AppButton(label: actionLabel!, onPressed: onAction),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum EmptyStateTone { neutral, warning, error }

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
        horizontal: AppSpacing.sm + 2,
        vertical: AppSpacing.xs + 1,
      ),
      decoration: BoxDecoration(
        color: background ?? color.withValues(alpha: 0.13),
        borderRadius: AppRadius.allPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: AppSpacing.xs + 1),
          ],
          Text(
            label,
            style: AppText.caption.copyWith(color: color, fontWeight: FontWeight.w600),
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
      borderRadius: AppRadius.allPill,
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
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(
              child: Text(label,
                  style: AppText.bodySm
                      .copyWith(color: context.music.textSecondary))),
          const SizedBox(width: AppSpacing.lg),
          Flexible(
            child: Text(
              value,
              style:
                  AppText.label.copyWith(color: context.music.textPrimary),
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.md),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Copies [url] to the clipboard and confirms it happened.
///
/// The one place this app writes to the clipboard, so a track, an album and
/// an artist all say "Copied." the same way rather than each inventing its
/// own confirmation.
Future<void> copyLinkToClipboard(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return;
  showAppMessage(context, 'Copied.');
}

/// Shows a transient message using the app's snack bar styling.
void showAppMessage(BuildContext context, String message, {bool isError = false}) {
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
              isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
              size: 18,
              color: isError
                  ? context.music.negative
                  : context.music.positive,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(child: Text(message)),
          ],
        ),
        duration: const Duration(seconds: 4),
      ),
    );
}
