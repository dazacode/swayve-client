import 'package:material_ui/material_ui.dart';

import '../theme/music_theme.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';

/// An empty screen.
///
/// Typography, not illustration. A large stacked headline, one plain sentence
/// explaining what would put something here, and at most one action:
///
/// ```text
/// NOTHING
/// HERE YET.
///
/// Add music on your PC and it will appear here.
/// ```
///
/// The headline is deliberately set at hero scale. An empty state is one of the
/// few places with room for the product's voice, and a small grey line of
/// apology in the middle of a blank page is the alternative.
class EmptyState extends StatelessWidget {
  const EmptyState({
    required this.headline,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.tone = EmptyTone.neutral,
    super.key,
  });

  /// Stacked onto its own lines by splitting on newlines. Written in the copy
  /// rather than computed, so the break lands where it reads best:
  ///
  /// ```dart
  /// headline: 'NOTHING\nHERE YET.'
  /// ```
  final String headline;

  /// One sentence. Sentence case, ordinary punctuation — the shouting is the
  /// headline's job.
  final String message;

  final String? actionLabel;
  final VoidCallback? onAction;

  final EmptyTone tone;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final accent = switch (tone) {
      EmptyTone.neutral => music.textPrimary,
      EmptyTone.warning => music.caution,
      EmptyTone.error => music.negative,
    };

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headline.toUpperCase(),
                style: AppType.heroFor(width).copyWith(color: accent),
                // Bounded, because [headline] is not always a literal. Most
                // callers write their own two stacked words; a few interpolate
                // a library's name into it, and a library's default name is the
                // machine's own hostname — so an unbounded hero can be handed
                // `DESKTOP-9J4KQ2M` and set it at 44px weight 900 for as many
                // lines as it takes, pushing the sentence and the action that
                // explain the screen off the bottom of it.
                //
                // Three lines rather than two: every literal headline in the
                // app is written as two, so three is slack for a large text
                // scale rather than a limit any of them will meet.
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                message,
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: AppSpace.lg),
                FilledButton(
                  onPressed: onAction,
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// What an empty state means.
enum EmptyTone {
  /// There is simply nothing here yet.
  neutral,

  /// Something is preventing content from appearing, and it is recoverable.
  warning,

  /// Something failed.
  error,
}
