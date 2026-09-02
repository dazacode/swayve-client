import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/common.dart' show showAppMessage;
import '../../design/design.dart';
import 'play_actions.dart' show playRequestInFlight;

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
/// still no backdrop filter on this card and there should not be — and now
/// there is a second reason as well as the first. The first: a blur pass costs
/// a frame's worth of GPU on every scroll behind it, and it buys nothing a
/// colour cannot buy. The second: the tab bar below it *is* translucent on
/// Apple now, and if both halves of the block were glass the phone would have
/// no solid object in it at all. The card is the thing that is playing; it
/// should be the one part of the chrome you can see is *there*.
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
/// ## Why it is smaller than it was, and carries one button
///
/// It was 74pt of card inside 16pt of margin: 90pt of permanent furniture, on
/// top of a 56pt tab bar and a home indicator. That is a desktop transport bar
/// that happened to be rendered on a phone — the desktop strip is 96 and has a
/// scrubber, two time figures and a volume slider to justify it.
///
/// What the phone actually needs standing on screen at all times is: what is
/// playing, how far in, and a way to stop it. That fits in 56 with a 40pt
/// cover, and 56 is not an arbitrary shrink — it is the same height as the tab
/// bar under it, so the two halves of the block read as one object.
///
/// Previous and next are gone from the card, not from the product. The card has
/// always supported a horizontal swipe to skip, and that is the better gesture
/// by some distance: it is one motion anywhere on a 350pt-wide target, made
/// with the thumb already resting at the bottom of the phone, versus aiming at
/// a 44pt box eight pixels from two other 44pt boxes. Three transport buttons
/// on a card this size is also what forced the cover down to a thumbnail and
/// the title into an ellipsis on any song with a real name. Play/pause stays as
/// a button because it is the one action with no gesture — a tap on the card
/// opens Now Playing, and stealing that for pause would break the way in.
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

    // Held in a local so the announcer can be wrapped around it without
    // re-indenting the card, and so the two read as what they are: one visible
    // object and one listener that draws nothing.
    final card = AnimatedSize(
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
              //
              // The gap below the card used to be half the gap above it — 4pt,
              // read as a seam rather than a second gap. Beta feedback on a
              // phone screenshot called this whole block "too compact", and
              // the seam was the specific thing making the card and the tab
              // bar read as fused rather than as two pieces of chrome that
              // happen to share an edge. Matching the top gap gives the card
              // room to read as a floating object on both sides, which is the
              // gap this padding was already drawing everywhere else.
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
                // The whole card is the prev/next control now that the two
                // buttons have gone. Same thresholds, same haptic, same
                // guards — deliberately untouched, because this gesture went
                // from a convenience to the only way to skip without opening
                // Now Playing and is the last thing that should be retuned in
                // the same pass that made it load-bearing.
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
                  height: _cardHeight,
                  decoration: BoxDecoration(
                    // A lit top edge rather than a blur — see the class doc
                    // for why this card stays opaque. A few percent of
                    // lightness folded into the top of the fill is what a
                    // "glass" surface actually contributes over a flat one
                    // once you take the blur away: a sense that light is
                    // catching the top of an object, not a colour change
                    // anyone would name. Cheap, and it costs no scroll-time
                    // GPU pass because it is baked into the one decoration
                    // this card already paints.
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.lerp(
                          music.accentField,
                          music.onAccentField,
                          0.06,
                        )!,
                        music.accentField,
                      ],
                      stops: const [0, 0.6],
                    ),
                    // [AppRadii.large] and no larger, which is the same radius
                    // the desktop shell's panels take. This is a card on a
                    // page; a pill-shaped player is a different product.
                    borderRadius: AppRadii.allLarge,
                  ),
                  // A stack rather than a column, so the progress line can sit
                  // at the foot of the card without taking height from the row
                  // above it. In a column it did: the line and its gap came out
                  // of the same box as the cover, which is affordable at 74 and
                  // is not at 56 — it would have cost the artwork 6pt or the
                  // play button its hit target. Stacked, the row gets the
                  // card's full inner height and the line runs through the
                  // bottom padding, which is empty anyway.
                  child: Stack(
                    // Expand, not the default loose fit. Loose lets the row
                    // shrink to its tallest child, and that child is the play
                    // button — 48 on Android and 44 on Apple — so the content
                    // would sit flush to the top of the card on an iPhone and
                    // be centred on a Pixel. Tight constraints make the card's
                    // inner box the same 48 on both, and the row centres inside
                    // it.
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpace.xs,
                          vertical: AppSpace.xxs,
                        ),
                        child: Row(
                          children: [
                            // Album shape, not the reference's softer rounding.
                            // Shape carries meaning here (see [ArtworkShape]):
                            // a square is a record and a soft square is
                            // something assembled, so rounding this cover to
                            // match the mock would have it claim to be a
                            // playlist.
                            //
                            // 40 rather than [AppSizes.miniPlayerArtwork]'s 52.
                            // The token's own note argues for 52 on the grounds
                            // that a 44pt cover on a card sitting under a list
                            // of 44pt rows reads as one more row that happened
                            // to be coloured in. That argument was about a
                            // full-height card butting against the list. It no
                            // longer is: with `extendBody` the list passes
                            // *behind* the card, which separates them by depth
                            // and by 12pt of inset on every side, and the card
                            // is a floating object rather than the last row.
                            // What decides the size now is the card, and 40 is
                            // what leaves 4pt of accent above and below inside
                            // a 48pt inner box.
                            MusicArtwork(
                              size: _cardArtwork,
                              shape: ArtworkShape.album,
                              path: track.artworkPath,
                              label: track.album,
                              heroTag: 'now-playing-artwork',
                            ),
                            const SizedBox(width: AppSpace.sm),
                            Expanded(
                              // Cross-fades the whole title/artist block
                              // whenever the track identity changes, instead
                              // of the title cutting from one song's name to
                              // the next mid-frame. Keyed on the track rather
                              // than on the title string alone, so replaying
                              // the same song still reads as a fresh arrival
                              // rather than nothing happening.
                              child: AnimatedSwitcher(
                                duration: AppMotion.of(context, AppMotion.fast),
                                child: Column(
                                  key: ValueKey(track.id),
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      // Every text style in the product
                                      // carries no colour, which normally
                                      // means the ambient `textPrimary` —
                                      // near-white, and invisible on a pale
                                      // record. On this card the colour is
                                      // never inherited.
                                      style: AppType.title.copyWith(
                                        color: music.onAccentField,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    // Only when there is one. An untagged
                                    // file — which is most of what a
                                    // person's own music turns out to be —
                                    // has an empty artist, and an empty
                                    // string still occupies a full line of
                                    // type: the column centres a two-line
                                    // block, and the title it is centring
                                    // sits visibly above the middle of the
                                    // card with a band of nothing under it.
                                    // Dropping the line lets the one piece
                                    // of information there is centre itself.
                                    if (track.artist.isNotEmpty)
                                      Text(
                                        track.artist,
                                        style: AppType.metadata.copyWith(
                                          color: music.onAccentField.withValues(
                                            alpha: _secondaryInk,
                                          ),
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpace.xs),
                            const _PlayPause(),
                          ],
                        ),
                      ),
                      // Inset horizontally to the same gutter as the row, so
                      // the line starts under the cover and ends under the play
                      // button rather than running corner to corner. Held off
                      // the bottom edge by [AppSpace.xxs] for the same reason
                      // and one more: at 4pt up, the card's 14pt corner curve
                      // has come inboard by well under the 8pt gutter, so the
                      // line's pill ends clear the rounding instead of being
                      // sliced by it.
                      //
                      // Ignoring pointers because it overlaps the foot of the
                      // play button's hit box, and a 2pt strip that swallows a
                      // pause is worse than no strip at all.
                      const Positioned(
                        left: AppSpace.xs,
                        right: AppSpace.xs,
                        bottom: AppSpace.xxs,
                        child: IgnorePointer(child: _MiniProgress()),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );

    return _FailureAnnouncer(child: card);
  }
}

/// Says out loud what the player quietly gave up on.
///
/// ## Why a listener has to live here of all places
///
/// [PlayerController.lastError] is written from three or four places and read
/// from one: the Now Playing screen, which prints it under the transport. That
/// is the right home for it while somebody is looking at the player, and it is
/// no home at all for the case that matters most — a source that expires or an
/// engine that gives up while the person is two tabs away reading a list. The
/// audio stops, and the only explanation for it is on a screen nobody is on.
///
/// So the announcement needs a listener that is mounted whenever the app is,
/// and on a phone that is this card: the shell keeps it in the tree at all
/// times, empty and zero-height when nothing is playing. It draws nothing
/// itself and adds no box to the layout — it returns its child untouched — so
/// the only thing it costs is the subscription.
///
/// ## What it deliberately does not say
///
/// Nothing while the player is open, because the poster is already printing
/// the same sentence under the transport and a snack bar over the top of it is
/// the same news twice. Nothing while a press of play is in flight either: see
/// [playRequestInFlight], where the press reports its own outcome because it
/// is the one that knows somebody is waiting on it.
///
/// The desktop has no equivalent of this yet and its transport strip does not
/// read `lastError` — a gap worth closing there, in that shell's own terms.
class _FailureAnnouncer extends StatefulWidget {
  const _FailureAnnouncer({required this.child});

  final Widget child;

  @override
  State<_FailureAnnouncer> createState() => _FailureAnnouncerState();
}

class _FailureAnnouncerState extends State<_FailureAnnouncer> {
  PlayerController? _player;

  /// The message this listener has already dealt with — whether by saying it
  /// or by deciding somebody else was saying it. Held so that the several
  /// notifications one failure produces are announced once, and so that the
  /// first build does not announce a failure that happened before the card
  /// existed.
  String? _handled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final player = context.read<PlayerController>();
    if (identical(player, _player)) return;
    _player?.removeListener(_onPlayerChanged);
    _player = player..addListener(_onPlayerChanged);
    _handled = player.lastError;
  }

  @override
  void dispose() {
    _player?.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    final message = _player?.lastError;
    if (message == _handled) return;
    _handled = message;
    if (message == null) return;
    if (playRequestInFlight) return;

    // After the frame rather than inside it. A controller notifies from
    // wherever the failure happened — a stream callback, a `catch` in a load —
    // and one of those places is inside a build, where asking a
    // `ScaffoldMessenger` to show something raises rather than shows it. A
    // frame's delay is nothing next to a message that never appears.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (AppNavigator.isNowPlayingOpen) return;
      showAppMessage(context, message, isError: true);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The card, and the cover inside it.
///
/// These were local constants while the change was in flight, because
/// [AppSizes.miniPlayerHeight] was still quoted by the list screens as the
/// clearance they leave at the foot of a scroll, and moving the token ahead of
/// those callers would have had every list on the phone padding by a figure
/// that matched nothing on screen. Those callers are gone — the Scaffold
/// publishes the measured chrome height now, so no screen has to be told it —
/// and the numbers are back where they belong.
const double _cardHeight = AppSizes.miniPlayerHeight;

/// 40 leaves 8pt of accent above and below it inside the 56pt card, which is
/// what stops the cover looking pasted onto the edge.
const double _cardArtwork = AppSizes.miniPlayerArtwork;

/// The card's hierarchy, made out of one ink at three strengths.
///
/// On an accent field there is no second colour to reach for: Signal Blue on an
/// orange record is a clash rather than a highlight, and a ground grey on a
/// saturated fill measures around 2:1. So the title and the play glyph sit at
/// full [MusicTheme.onAccent], the artist steps back from it, and the progress
/// track is a ghost of it. `TransportButton.ink` already works this way on a
/// poster field and these numbers are deliberately its numbers.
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
/// It is now the only control on the card, so there is nothing left for it to
/// out-rank; what [_playGlyph] is sized against is the title beside it, which
/// it has to stay louder than.
///
/// The box is [AppTouch.minTarget] rather than [AppSizes.minTouchTarget]. The
/// token is a flat 44 — Apple's floor — and Android's is 48, which is the
/// difference between a control that passes the platform's own accessibility
/// scanner and one that does not. It is also why the card's inner box is 48 and
/// not 44: the button is the tallest thing in the row, so it sets the height.
///
/// The spinner survives the move, because a control showing a pause glyph
/// before any sound has arrived is claiming something untrue.
class _PlayPause extends StatelessWidget {
  const _PlayPause();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final isPlaying = context.select<PlayerController, bool>(
      (p) => p.isPlaying,
    );
    final buffering = context.select<PlayerController, bool>(
      (p) => p.isBuffering,
    );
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
          width: AppTouch.minTarget,
          height: AppTouch.minTarget,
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

/// The play glyph.
const double _playGlyph = 28;

/// Two pixels of progress along the foot of the card.
///
/// Kept, against the reference, which shows no line at all. It answers "how far
/// into this song am I?" without opening anything, and the alternative is that
/// the only way to know is to raise a full-screen modal over whatever you were
/// reading — a much worse trade than one thin rectangle. Dropping information
/// people use because a mock omitted it is not a design decision, it is a
/// transcription. It survives the shrink for the same reason: 2pt is the
/// cheapest thing on the card and the only one that answers a question.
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
/// Reads the controller itself rather than being handed it, so the whole widget
/// can be `const` and sit inside a `const Positioned` — the card above it is
/// rebuilt whenever the song changes, and there is no reason for that rebuild
/// to reach a `StreamBuilder` that ticks ten times a second on its own.
///
/// That [StreamBuilder] is the whole of what rebuilds at that rate.
class _MiniProgress extends StatelessWidget {
  const _MiniProgress();

  @override
  Widget build(BuildContext context) {
    final ink = context.music.onAccentField;
    final player = context.read<PlayerController>();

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
