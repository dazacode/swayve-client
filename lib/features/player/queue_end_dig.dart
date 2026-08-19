import 'package:just_audio/just_audio.dart' show PlayerState, ProcessingState;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/music_library.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../home/dig_module.dart';
import '../home/discovery.dart';

/// One dig pick, offered the moment a queue plays itself all the way out.
///
/// ## Which "completed" this is
///
/// [PlayerController] already tells the difference that matters here, just
/// not through a getter of its own. A song ending mid-queue is reported on
/// [PlayerController.playerStateStream] as an index change, with
/// `processingState` never touching [ProcessingState.completed] at all — the
/// engine has somewhere to go and goes there. The only time that state
/// actually arrives is when the engine has nowhere left to go, which is
/// exactly "the last track of the queue finished playing itself out" and
/// nothing else: not a manual stop (`stop()` idles the engine instead), not a
/// skip past the end (guarded on [PlayerController.hasNext] before it is ever
/// offered), and not a repeating queue — [PlayerRepeat.all] and
/// [PlayerRepeat.one] are handed straight to just_audio's own `LoopMode`,
/// which loops the engine before it ever reports itself finished. The
/// `hasNext`/`repeat` checks below are stated anyway rather than trusted
/// silently to that plumbing, because a mode delegated to another package's
/// enum is exactly the kind of fact a future refactor there could quietly
/// invalidate, and this is the one place that would then start recommending
/// music mid-repeat.
///
/// Nothing here is a one-off event, and nothing needs a flag added to
/// [PlayerController] to catch one. This is a widget re-reading a public
/// stream on every tick of it, so it is true for exactly as long as the
/// queue is genuinely sitting there finished — gone the moment somebody
/// scrubs back into the last song, presses play again, or starts anything
/// new — and correct again if they come back to look a second time, because
/// it was never a message that had to be caught once or missed.
///
/// ## Where this stops being honest
///
/// [digCandidates] is the same ranking Home offers, over the same library,
/// and this widget draws exactly one pick from it with [DigCard] — the same
/// widget Home uses, carrying the same mandatory [DiscoveryPick.provenance]
/// line. Nothing about arriving here through a finished queue rather than
/// through Home's own scroll changes what the pick is allowed to claim about
/// itself.
class QueueEndDig extends StatelessWidget {
  const QueueEndDig({super.key});

  @override
  Widget build(BuildContext context) {
    // Watched, not read: this whole widget exists to answer "is the queue
    // sitting finished right now", and `hasNext`/`repeat` are two of the three
    // facts that answer it.
    final player = context.watch<PlayerController>();
    if (player.current == null) return const SizedBox.shrink();

    // The third fact — whether the engine itself has declared the queue
    // finished — is not on the controller as a plain getter, only as a state
    // on its own stream. See the class doc for why this stream, rather than
    // `isPlaying` or a flag, is the honest source for it.
    return StreamBuilder<PlayerState>(
      stream: player.playerStateStream,
      builder: (context, snapshot) {
        final finished =
            snapshot.data?.processingState == ProcessingState.completed &&
                player.repeat != PlayerRepeat.all &&
                !player.hasNext;
        if (!finished) return const SizedBox.shrink();

        final library = context.read<LibraryStore>();
        // `MobileController` only exists on the mobile shell — see
        // `now_playing_screen.dart`'s own `_sourceLabel`, which guards the
        // same provider the same way. The desktop build has no paired
        // libraries to name, and an empty list here still resolves every pick
        // to "On this device" rather than throwing.
        final libraries = context.read<AppRole>().isMobile
            ? context.read<MobileController>().visibleLibraries
            : const <MusicLibrary>[];

        final picks = digCandidates(
          albums: library.albums,
          libraries: libraries,
          now: DateTime.now(),
          shelfSize: 1,
        );
        // A library too small to have anything worth surfacing is not a bug
        // to route around here — `digCandidates` already decided there is
        // nothing honest to offer, and the right answer to that is silence,
        // the same as Home's own module draws nothing over an empty ranking.
        if (picks.isEmpty) return const SizedBox.shrink();

        return _Offer(pick: picks.first);
      },
    );
  }
}

/// The card itself, held off the left edge and capped to the width a single
/// shelf record reads as — never the width of whatever page it landed on.
class _Offer extends StatelessWidget {
  const _Offer({required this.pick});

  final DiscoveryPick pick;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.clamp(140.0, 220.0);
        return Align(
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Owned here rather than by whoever places this widget, so a
              // host that always reserves the gap doesn't leave a blank strip
              // behind on every screen where the queue never actually ends.
              const SizedBox(height: AppSpace.lg),
              // Reads correctly on the ground the panel stands on and on the
              // record's own field the poster screen stands on alike —
              // `UtilityLabel` already carries the poster/ground fallback that
              // trips up a raw `Text`, so no colour is passed here.
              const UtilityLabel('Dig something up'),
              const SizedBox(height: AppSpace.xs),
              DigCard(pick: pick, width: width),
            ],
          ),
        );
      },
    );
  }
}
