/// The one-time explanation of how music reaches a phone that is choosing its
/// own songs.
///
/// Someone who has just answered "let me choose what to sync" is handed a
/// library in which nothing is downloaded and no next move is obvious. Every
/// song is listed, so the app looks finished; the two controls that actually
/// bring a song over are a small arrow inside a row and a button on an album's
/// own screen, and neither announces itself. That is worth saying once, in the
/// place where the controls are — and worth saying exactly once, which is why
/// the flag behind it is spent rather than merely read.
library;

import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../../core/database/app_database.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_surface.dart';

/// Whether this phone still owes someone the explanation, and the two moments
/// that answer changes.
abstract final class ManualDownloadIntro {
  /// Records that the explanation is owed. Called when someone chooses to pick
  /// their own music instead of taking the whole library — never otherwise, so
  /// a phone that asked for everything is never taught a gesture it has no use
  /// for.
  static void owe(AppDatabase database) =>
      database.setBoolSetting(SettingKeys.manualDownloadIntro, true);

  /// Whether the explanation is still owed. Reading it changes nothing.
  ///
  /// Spending the flag on the way past would be simpler and would be wrong.
  /// The library is one of three tabs inside an [IndexedStack], and every tab
  /// in one of those is built whether or not anybody looks at it — so a flag
  /// claimed at build time is claimed on the first launch after the choice,
  /// by a screen nobody has yet opened, and the explanation is spent on an
  /// empty room.
  static bool isOwed(AppDatabase database) =>
      database.getBoolSetting(SettingKeys.manualDownloadIntro);

  /// Settles it, when somebody has actually read the thing and said so.
  ///
  /// Which means the card can outlive a launch — it is there until dismissed
  /// rather than for one appearance. That is the right way round: an
  /// explanation nobody has acknowledged has not been given, and the cost of
  /// being wrong is one card at the top of a list with a button on it.
  static void settle(AppDatabase database) =>
      database.setBoolSetting(SettingKeys.manualDownloadIntro, false);

  const ManualDownloadIntro._();
}

/// The card itself, shown at the top of the library.
class ManualDownloadIntroCard extends StatelessWidget {
  const ManualDownloadIntroCard({required this.onDismiss, super.key});

  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      color: AppColors.surfaceHigh,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Bringing music over yourself', style: AppText.titleLg),
          const SizedBox(height: AppSpacing.sm),
          Text(
            "Everything in your computer's library is listed here, including "
            'the songs that are not on this phone yet. Two controls bring them '
            'over.',
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.lg),
          // The real glyph, at the size it is drawn in a row, rather than a
          // description of it. Naming a control is the slower way to be found
          // again; recognising it is instant.
          const _Affordance(
            icon: Icons.arrow_circle_down_rounded,
            text: 'Beside every song. Tap it and that one song downloads.',
          ),
          const SizedBox(height: AppSpacing.md),
          const _Affordance(
            icon: Icons.download_rounded,
            text: 'On an album, "Download album" brings the whole record at '
                'once.',
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Nothing else downloads on its own, so this phone holds only what '
            'you asked for.',
            style: AppText.caption,
          ),
          const SizedBox(height: AppSpacing.lg),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton(
              label: 'Got it',
              size: AppButtonSize.small,
              variant: AppButtonVariant.secondary,
              onPressed: onDismiss,
            ),
          ),
        ],
      ),
    );
  }
}

class _Affordance extends StatelessWidget {
  const _Affordance({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: AppColors.accent),
        const SizedBox(width: AppSpacing.md),
        Expanded(child: Text(text, style: AppText.bodySm)),
      ],
    );
  }
}
