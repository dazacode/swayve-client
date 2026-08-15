import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';

/// The floating player card above the phone's tab bar.
///
/// A rounded rectangle filled with [MusicTheme.accent], inset from the screen
/// edges with a gap above the tabs. That is a change of idea and not a change
/// of styling, so the idea it replaces is worth stating: what stood here was a
/// full-bleed strip in [MusicTheme.playerSurface] with a hairline above it, and
/// the comment defending it argued that the player should separate itself from
/// the content by surface value, because it is the one piece of chrome that
/// never goes away.
///
/// Half of that argument survives intact and is not being revisited. There is
/// still no backdrop filter on this card and there should not be: a blur pass
/// costs a frame's worth of GPU on every scroll behind it, and it buys nothing
/// a colour cannot buy.
///
/// The surface half does not survive. `playerSurface` is one step off the
/// canvas, which is the quietest way a thing can be present — right for
/// furniture, wrong for the only object on the page that is *doing* something.
/// The card is the one saturated thing in the phone's chrome, and it is allowed
/// to be, because the accent is taken from the artwork of whatever is playing
/// (see `AccentPalette`): the card is quite literally the colour of the record
/// it is playing, and it changes when the song does. A grey strip cannot say
/// that about itself, and a coloured one that was coloured arbitrarily would be
/// decoration.
///
/// Nothing on the card is white and nothing on it reads a ground slot.
/// [MusicTheme.onAccent] is computed per accent for exactly this situation — a
/// pale yellow record produces a pale yellow card, and white type on it cannot
/// be read — so the title, the artist, every glyph and both halves of the
/// progress line are onAccent at different strengths.
///
/// It only exists while something is loaded. Tapping or swiping up opens the
/// full Now Playing screen; swiping sideways changes track without opening
/// anything, which is the gesture people actually use one-handed.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final player = context.read<PlayerController>();

    // Only the identity of the song rebuilds this card. Play state, buffering
    // and position each belong to a leaf below, so a play/pause does not
    // re-decode the artwork.
    final track = context.select<PlayerController, Track?>((p) => p.current);

    return AnimatedSize(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      alignment: Alignment.bottomCenter,
      child: track == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              // The inset that makes it a card, and the gap that holds it off
              // the tabs. Left and right are measured from the edge the shell's
              // own `SafeArea` has already moved in from, so on a notched phone
              // in landscape this is a gap rather than a guess — see the note
              // in `mobile_shell.dart`, which is where that inset lives and why
              // it is not repeated here.
              padding: const EdgeInsets.fromLTRB(
                AppSpace.sm,
                AppSpace.xs,
                AppSpace.sm,
                AppSpace.xs,
              ),
              child: GestureDetector(
                onTap: () => AppNavigator.openNowPlaying(context),
                onVerticalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0) < -120) {
                    AppNavigator.openNowPlaying(context);
                  }
                },
                onHorizontalDragEnd: (details) {
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity.abs() < 200) return;
                  if (velocity < 0) {
                    if (!player.hasNext) return;
                    Haptics.tap();
                    player.next();
                  } else {
                    if (!player.hasPrevious) return;
                    Haptics.tap();
                    player.previous();
                  }
                },
                child: Container(
                  height: AppSizes.miniPlayerHeight,
                  padding: const EdgeInsets.all(AppSpace.xs),
                  decoration: BoxDecoration(
                    color: music.accentField,
                    // [AppRadii.large] and no larger, which is the same radius
                    // the desktop shell's panels take. This is a card on a
                    // page; a pill-shaped player is a different product.
                    borderRadius: AppRadii.allLarge,
                  ),
                  child: Column(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            // Album shape, not the reference's softer rounding.
                            // Shape carries meaning here (see [ArtworkShape]):
                            // a square is a record and a soft square is
                            // something assembled, so rounding this cover to
                            // match the mock would have it claim to be a
                            // playlist. The *size* is the part of the reference
                            // that is load-bearing, and it is a token — see
                            // [AppSizes.miniPlayerArtwork].
                            MusicArtwork(
                              size: AppSizes.miniPlayerArtwork,
                              shape: ArtworkShape.album,
                              path: track.artworkPath,
                              label: track.album,
                              heroTag: 'now-playing-artwork',
                            ),
                            const SizedBox(width: AppSpace.sm),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    track.title,
                                    // Every text style in the product carries
                                    // no colour, which normally means the
                                    // ambient `textPrimary` — near-white, and
                                    // invisible on a pale record. On this card
                                    // the colour is never inherited.
                                    style: AppType.title.copyWith(
                                      color: music.onAccentField,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    track.artist,
                                    style: AppType.metadata.copyWith(
                                      color: music.onAccentField
                                          .withValues(alpha: _secondaryInk),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppSpace.xs),
                            const _PreviousButton(),
                            const _PlayPause(),
                            const _NextButton(),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      _MiniProgress(player: player),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// The card's hierarchy, made out of one ink at three strengths.
///
/// On an accent field there is no second colour to reach for: Signal Blue on an
/// orange record is a clash rather than a highlight, and a ground grey on a
/// saturated fill measures around 2:1. So the title and the play glyph sit at
/// full [MusicTheme.onAccent], the artist and the skip glyphs step back from it,
/// and the progress track is a ghost of it. `TransportButton.ink` already works
/// this way on a poster field and these numbers are deliberately its numbers.
const double _secondaryInk = 0.72;
const double _progressTrackInk = 0.24;

/// Play and pause, drawn as a plain glyph rather than as [PlayButton].
///
/// `transport_controls.dart` states the rule that the filled accent circle is
/// the product's one shape and nothing else is a filled circle. This is a
/// deliberate exception to it, and what forces the exception is the rule's own
/// logic: a filled *accent* circle on an accent-filled card is a circle nobody
/// can see. Drawing it anyway would mean inventing a second fill colour for
/// this one control, and that is what would actually break the rule — the
/// circle exists to be the one thing the eye lands on, and it cannot be that
/// while also being camouflage.
///
/// What says "this is the important one" instead is ink and size: full onAccent
/// at [_playGlyph], against skip glyphs a step smaller and at two-thirds
/// strength. The spinner survives the move, because a control showing a pause
/// glyph before any sound has arrived is claiming something untrue.
class _PlayPause extends StatelessWidget {
  const _PlayPause();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final isPlaying =
        context.select<PlayerController, bool>((p) => p.isPlaying);
    final buffering =
        context.select<PlayerController, bool>((p) => p.isBuffering);
    final ink = context.music.onAccentField;

    void toggle() {
      Haptics.tap();
      player.togglePlayPause();
    }

    return Semantics(
      button: true,
      label: isPlaying ? 'Pause' : 'Play',
      // Excluding the children collapses the glyph and its spinner into one
      // control — and drops the gesture detector's own action along with them,
      // so the tap has to be restated here or a screen reader can read this
      // button and not press it. Same trap, same answer, as `_Tab` in
      // `mobile_shell.dart`.
      onTap: toggle,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: toggle,
        // Without this the gap between the glyph and the edge of the target is
        // dead, and a thumb landing in it would fall through to the card behind
        // — which opens Now Playing instead of pausing.
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: AppSizes.minTouchTarget,
          height: AppSizes.minTouchTarget,
          child: Center(
            child: buffering
                ? SizedBox(
                    width: _playGlyph * 0.7,
                    height: _playGlyph * 0.7,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(ink),
                    ),
                  )
                : AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.fast),
                    child: Icon(
                      isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      // Keyed so the switcher cross-fades rather than treating
                      // the two glyphs as one unchanged icon.
                      key: ValueKey(isPlaying),
                      size: _playGlyph,
                      color: ink,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// The play glyph, and the two either side of it.
const double _playGlyph = 28;
const double _skipGlyph = 22;

/// Back a track.
///
/// New here — the old strip carried play and next only, because 62pt of
/// full-bleed chrome shared with a cover and two lines of type had room for two
/// controls and no more. The card is built around the three the reference
/// shows, and previous is the one people reach for straight after play: it is
/// how you hear again the thing you just half-heard.
class _PreviousButton extends StatelessWidget {
  const _PreviousButton();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final hasPrevious =
        context.select<PlayerController, bool>((p) => p.hasPrevious);

    return TransportButton(
      icon: Icons.skip_previous_rounded,
      semanticLabel: 'Previous',
      size: AppSizes.minTouchTarget,
      iconSize: _skipGlyph,
      // `ink` is the whole reason a shared component can stand on a saturated
      // field at all: without it the glyph draws `textSecondary`, which on a
      // yellow card measures around 2:1 and is a control nobody can see. With
      // it, every state — a third for disabled, two-thirds at rest — is derived
      // from onAccent by opacity rather than by reaching for another hue.
      ink: context.music.onAccentField,
      onPressed: hasPrevious
          ? () {
              Haptics.tap();
              player.previous();
            }
          : null,
    );
  }
}

class _NextButton extends StatelessWidget {
  const _NextButton();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final hasNext = context.select<PlayerController, bool>((p) => p.hasNext);

    return TransportButton(
      icon: Icons.skip_next_rounded,
      semanticLabel: 'Next',
      size: AppSizes.minTouchTarget,
      iconSize: _skipGlyph,
      ink: context.music.onAccentField,
      onPressed: hasNext
          ? () {
              Haptics.tap();
              player.next();
            }
          : null,
    );
  }
}

/// Two pixels of progress along the foot of the card.
///
/// Kept, against the reference, which shows no line at all. It answers "how far
/// into this song am I?" without opening anything, and the alternative is that
/// the only way to know is to raise a full-screen modal over whatever you were
/// reading — a much worse trade than one thin rectangle. Dropping information
/// people use because a mock omitted it is not a design decision, it is a
/// transcription.
///
/// What the reference is right about is that it must not read as a scrubber.
/// This line does not move under a finger and has no thumb, so it is drawn at
/// 2pt and stops at the card's padding rather than running corner to corner,
/// where it would look like the bottom border of something you can drag. The
/// pill ends are what stop the remaining stub reading as a rule.
///
/// Not [ProgressLine], which hard-codes its track to `surfaceRaised`. That is a
/// ground colour, and a grey trough on a saturated card is dirt. Both halves
/// here are onAccent — the fill at full strength, the track at
/// [_progressTrackInk] — which is the only pair guaranteed to be visible
/// whatever colour the record turns out to be.
///
/// The [StreamBuilder] is the whole of what rebuilds ten times a second.
class _MiniProgress extends StatelessWidget {
  const _MiniProgress({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final ink = context.music.onAccentField;

    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final total = player.duration.inMilliseconds;
        final position = snapshot.data?.inMilliseconds ?? 0;
        final fraction = total <= 0
            ? 0.0
            : (position / total).clamp(0.0, 1.0).toDouble();

        return ClipRRect(
          borderRadius: AppRadii.allPill,
          child: Container(
            height: _progressHeight,
            color: ink.withValues(alpha: _progressTrackInk),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: fraction,
              heightFactor: 1,
              child: ColoredBox(color: ink),
            ),
          ),
        );
      },
    );
  }
}

const double _progressHeight = 2;
