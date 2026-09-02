/// The one-time explanation of how music reaches a phone that is choosing its
/// own songs.
///
/// Someone who has just answered "let me choose what to sync" is handed a
/// Library tab holding nothing, and no next move is obvious. What they are
/// missing is not a gesture but a place: Library is what this person has
/// already saved, so the songs they have just decided to pick from are not in
/// it — they are in Explore, under whichever library holds them. That is worth
/// saying once, and exactly once, which is why the flag behind it is spent
/// rather than merely read.
///
/// The card used to teach a download arrow "beside every song", drawn as though
/// it were on the rows underneath it. Library's rows deliberately do not carry
/// one — everything it lists is already here — so the card was pointing at a
/// control that was not on the screen it was printed on. It now names where the
/// controls are instead of describing ones in view.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../../design/design.dart';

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

/// The explanation itself, shown at the top of the library.
///
/// A run of type on the canvas rather than a panel. It is one thing said once,
/// above a list — giving it a filled card would make the library look like it
/// opens on an advertisement.
class ManualDownloadIntroCard extends StatelessWidget {
  const ManualDownloadIntroCard({required this.onDismiss, super.key});

  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Bringing music over yourself'),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Nothing arrives on this phone unless you ask for it. This tab is '
          'what you have saved already — everything you can reach but have not '
          'brought over yet is in Explore, which is where you pick it out.',
          style: AppType.body.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        // The real glyphs, at the size they are drawn where they live, rather
        // than descriptions of them. Naming a control is the slower way to be
        // found again; recognising it is instant. The first is the tab bar's
        // own Explore icon, so the sentence and the thing to press look the
        // same.
        const _Affordance(
          icon: Icons.explore_rounded,
          text:
              'Explore lists every library you are connected to, and '
              'everything on them.',
        ),
        const SizedBox(height: AppSpace.xs),
        const _Affordance(
          icon: Icons.arrow_circle_down_rounded,
          text: 'Beside a song there. Tap it and that one song downloads.',
        ),
        const SizedBox(height: AppSpace.xs),
        const _Affordance(
          icon: Icons.download_rounded,
          text:
              'On an album, "Download album" brings the whole record at '
              'once.',
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          'What you download lands back here under ${Availability.onDevice}, '
          'and nothing else downloads on its own — so this phone holds only '
          'what you asked for.',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.xs),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(onPressed: onDismiss, child: const Text('Got it')),
        ),
        const Divider(),
      ],
    );
  }
}

class _Affordance extends StatelessWidget {
  const _Affordance({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: context.music.accent),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              text,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
