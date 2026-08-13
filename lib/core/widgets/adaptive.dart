/// The handful of places where Apple and Material genuinely disagree.
///
/// Everything here keeps the app's own palette and type — this is not a
/// Cupertino reskin. It swaps the *interaction*: where a menu comes from, what
/// a spinner looks like, how a confirmation is phrased on screen.
library;

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../utils/haptics.dart';
import 'common.dart';

/// One choice in an adaptive menu.
class AdaptiveAction {
  const AdaptiveAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.subtitle,
    this.isDestructive = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final String? subtitle;
  final bool isDestructive;
}

/// Shows a menu of [actions]: an action sheet on iOS, a bottom sheet elsewhere.
///
/// iOS action sheets rise from the bottom with a separate, full-width Cancel —
/// the shape a thumb expects. Material's bottom sheet is a panel of rows and is
/// dismissed by tapping away. Presenting the Material one on iOS is one of the
/// clearest tells that an app was built somewhere else.
Future<void> showAdaptiveMenu(
  BuildContext context, {
  required List<AdaptiveAction> actions,
  String? title,
  String? message,
}) {
  if (actions.isEmpty) return Future<void>.value();

  if (AppPlatform.isCupertino) {
    return showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        title: title == null ? null : Text(title),
        message: message == null ? null : Text(message),
        actions: [
          for (final action in actions)
            CupertinoActionSheetAction(
              isDestructiveAction: action.isDestructive,
              onPressed: () {
                Navigator.of(sheetContext).pop();
                action.onPressed();
              },
              child: Text(action.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: const Text('Cancel'),
        ),
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
    ),
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SheetGrabber(),
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.xs,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(title, style: AppText.titleSm),
              ),
            ),
          for (final action in actions)
            ListTile(
              leading: action.icon == null
                  ? null
                  : Icon(
                      action.icon,
                      color: action.isDestructive ? AppColors.danger : null,
                    ),
              title: Text(
                action.label,
                style: action.isDestructive
                    ? AppText.body.copyWith(color: AppColors.danger)
                    : AppText.body,
              ),
              subtitle: action.subtitle == null
                  ? null
                  : Text(action.subtitle!, style: AppText.caption),
              onTap: () {
                Navigator.of(sheetContext).pop();
                action.onPressed();
              },
            ),
          const SizedBox(height: AppSpacing.md),
        ],
      ),
    ),
  );
}

/// A yes/no question. `CupertinoAlertDialog` on iOS, Material's elsewhere.
Future<bool> showAdaptiveConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'OK',
  String cancelLabel = 'Cancel',
  bool isDestructive = false,
}) async {
  if (AppPlatform.isCupertino) {
    final result = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: Text(title),
        content: Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: Text(message),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          CupertinoDialogAction(
            isDestructiveAction: isDestructive,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  if (AppPlatform.isFluent) {
    final result = await fluent.showDialog<bool>(
      context: context,
      builder: (dialogContext) => fluent.ContentDialog(
        title: Text(title, style: AppText.titleMd),
        content: Text(message, style: AppText.bodySm),
        actions: [
          fluent.Button(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          // WinUI puts the committing action last and fills it. A destructive
          // one is left unfilled, so the safe choice is the one the eye lands
          // on — the same reasoning as Apple's red text, in Fluent's grammar.
          if (isDestructive)
            fluent.Button(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                confirmLabel,
                style: const TextStyle(color: AppColors.danger),
              ),
            )
          else
            fluent.FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
        ],
      ),
    );
    return result ?? false;
  }

  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(
            confirmLabel,
            style: isDestructive
                ? const TextStyle(color: AppColors.danger)
                : null,
          ),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// The platform's own busy indicator: Apple's spokes, or Material's arc.
class AdaptiveSpinner extends StatelessWidget {
  const AdaptiveSpinner({this.size = 20, this.color, super.key});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (AppPlatform.isCupertino) {
      return SizedBox(
        width: size,
        height: size,
        child: CupertinoActivityIndicator(
          radius: size / 2,
          color: color ?? AppColors.textSecondary,
        ),
      );
    }
    if (AppPlatform.isFluent) {
      return SizedBox(
        width: size,
        height: size,
        child: fluent.ProgressRing(
          strokeWidth: size <= 20 ? 2.5 : 3,
          activeColor: color ?? AppColors.accent,
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
        strokeWidth: size <= 20 ? 2 : 2.5,
        valueColor: AlwaysStoppedAnimation(color ?? AppColors.accent),
      ),
    );
  }
}

/// A switch that is Apple's capsule on iOS and Material's track elsewhere.
class AdaptiveSwitch extends StatelessWidget {
  const AdaptiveSwitch({required this.value, required this.onChanged, super.key});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    void handle(bool next) {
      Haptics.toggle();
      onChanged(next);
    }

    if (AppPlatform.isCupertino) {
      return CupertinoSwitch(
        value: value,
        activeTrackColor: AppColors.accent,
        onChanged: handle,
      );
    }
    if (AppPlatform.isFluent) {
      return fluent.ToggleSwitch(checked: value, onChanged: handle);
    }
    return Switch(
      value: value,
      activeThumbColor: AppColors.accent,
      onChanged: handle,
    );
  }
}

/// A settings row with a trailing switch, laid out the same on both platforms
/// so the surrounding cards don't shift.
class AdaptiveSwitchRow extends StatelessWidget {
  const AdaptiveSwitchRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: AppText.titleSm),
              if (subtitle != null) ...[
                const SizedBox(height: AppSpacing.xxs),
                Text(subtitle!, style: AppText.caption),
              ],
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.lg),
        AdaptiveSwitch(value: value, onChanged: onChanged),
      ],
    );
  }
}


/// Icons that differ enough between the platforms to be worth swapping.
///
/// The rest of the app keeps Material's *rounded* set, which sits close enough
/// to SF Symbols to pass; a half-converted mix of two icon families would look
/// worse than either one. These are the ones where the idiom, not just the
/// drawing, is different.
abstract final class AppIcons {
  /// iOS never uses a left-pointing arrow to go back — it is always a chevron.
  static IconData get back => AppPlatform.isCupertino
      ? CupertinoIcons.back
      : Icons.arrow_back_rounded;

  static IconData get forward => AppPlatform.isCupertino
      ? CupertinoIcons.forward
      : Icons.chevron_right_rounded;

  static IconData get more => AppPlatform.isCupertino
      ? CupertinoIcons.ellipsis
      : Icons.more_horiz_rounded;

  static IconData get share => AppPlatform.isCupertino
      ? CupertinoIcons.share
      : Icons.share_rounded;

  const AppIcons._();
}

