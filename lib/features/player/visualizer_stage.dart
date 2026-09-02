/// The visualiser, given the whole screen — the same full takeover
/// `lyrics_stage.dart` gives the words of a song, for the same reason: this
/// is what somebody asked for by reaching the glyph, and it deserves the
/// screen rather than a corner of the record's own page.
///
/// Stays inside the poster register, same as lyrics: this is an abstraction
/// drawn from the record's own field and ink, not a picture with its own
/// light in it, so there is no reason to drop to black the way watching a
/// video does.
///
/// Owns its own running head, matching [LyricsStage] and [WatchStage]: a
/// close affordance and a way back to the record, drawn here rather than by
/// the parent leaving its own masthead up over a body it swapped out. Eight
/// ways of drawing the music sit behind it, swiped through the same way the
/// record page swipes through the queue — see `visualizer_styles.dart` for
/// what each one actually is.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/audio/level_envelope.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';
import 'visualizer_styles.dart';

/// The full-screen visualiser for [track], driven by [LevelEnvelope].
///
/// The envelope's activation is owned by `_NowPlayingScreenState`, not by
/// this widget — see its `_syncLevelEnvelope`. Mirrors how [LyricsStage]
/// receives its outcome from its parent rather than fetching one itself:
/// the thing that knows which stage is on screen is what should decide
/// whether the native level tap needs to be running at all.
class VisualizerStage extends StatefulWidget {
  const VisualizerStage({
    required this.track,
    required this.onBackToRecord,
    required this.onClose,
    super.key,
  });

  final Track track;

  /// Leaves visualiser mode for the poster, without stopping the queue.
  final VoidCallback onBackToRecord;

  /// Leaves the player entirely.
  final VoidCallback onClose;

  @override
  State<VisualizerStage> createState() => _VisualizerStageState();
}

class _VisualizerStageState extends State<VisualizerStage> {
  late final PageController _pages;

  /// Mirrors the page controller's own position so the running head and the
  /// dot row can redraw without asking the controller mid-build — reading
  /// `_pages.page` outside a frame that's already scrolling throws.
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = context.read<SoundController>().visualizerStyleIndex.clamp(
      0,
      VisualizerStyle.values.length - 1,
    );
    _pages = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _onPageChanged(int index) {
    Haptics.tap();
    setState(() => _index = index);
    context.read<SoundController>().setVisualizerStyleIndex(index);
  }

  @override
  Widget build(BuildContext context) {
    final style = VisualizerStyle.values[_index];

    return PosterScaffold(
      artworkPath: widget.track.artworkPath,
      seed: widget.track.albumKey,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TopBar(
            styleLabel: style.label,
            onClose: widget.onClose,
            onBackToRecord: widget.onBackToRecord,
          ),
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: VisualizerStyle.values.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) => _StylePage(
                style: VisualizerStyle.values[index],
                track: widget.track,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: _StyleDots(
              count: VisualizerStyle.values.length,
              index: _index,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.md,
              AppSpace.xs,
              AppSpace.md,
              AppSpace.sm,
            ),
            child: const _PlaybackStrip(),
          ),
        ],
      ),
    );
  }
}

/// One page of the switcher: reads the live levels once and hands them, with
/// this page's own [VisualizerStyle], to `visualizerViewFor`.
class _StylePage extends StatelessWidget {
  const _StylePage({required this.style, required this.track});

  final VisualizerStyle style;
  final Track track;

  @override
  Widget build(BuildContext context) {
    // Watched rather than selected: every field on this changes together,
    // roughly thirty times a second while the stage is open, and this is
    // the one place in the app meant to redraw at that rate. Each style
    // widget wraps its own drawing in a `RepaintBoundary`, so that redraw
    // never reaches the running head, the dots or the playback strip
    // around it — nor the seven pages currently off screen either side.
    final envelope = context.watch<LevelEnvelope>();
    final palette = PosterSurface.maybeOf(context);
    final ink = palette?.ink ?? context.music.textPrimary;

    return LayoutBuilder(
      builder: (context, constraints) {
        // The square canvas is bounded by whichever side is shorter, and on
        // a phone in landscape that's the height — a fixed [AppSpace.xl] of
        // padding on both edges of a ~250pt-tall strip is a much bigger bite
        // than the same number is out of a portrait phone's own generous
        // height. Scaled to the box rather than dropped: the padding is
        // still real air around the drawing, just proportionate to how much
        // there is to spare.
        final shortSide = math.min(constraints.maxWidth, constraints.maxHeight);
        final pad = (shortSide * 0.09).clamp(AppSpace.sm, AppSpace.xl);

        return Center(
          child: AspectRatio(
            aspectRatio: 1,
            child: Padding(
              padding: EdgeInsets.all(pad),
              child: visualizerViewFor(
                style,
                ink: ink,
                overall: envelope.overall,
                bands: envelope.bands,
                trackTitle: track.title,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A quiet row of dots — the one piece of chrome this switcher needed that
/// nothing else in the app already drew: [_RecordCarousel] gets away with no
/// indicator at all because the disc it's paging through is already half
/// off screen either side, which is its own hint that there's more. A square
/// canvas filling its own page has no such peek to offer, so the dots are
/// what says "eight of these, swipe" — filled circles in the poster's own
/// ink, nothing borrowed from a component library.
class _StyleDots extends StatelessWidget {
  const _StyleDots({required this.count, required this.index});

  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final inkFaint = PosterSurface.inkFaintOf(context);

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.fast),
            curve: AppMotion.curve,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == index ? 12 : 5,
            height: 5,
            decoration: BoxDecoration(
              borderRadius: AppRadii.allPill,
              color: i == index ? ink : inkFaint,
            ),
          ),
      ],
    );
  }
}

/// The same transport idiom [LyricsStage]'s own `_PlaybackStrip` uses: a
/// quiet, tap-to-seek relationship to the song underneath, so a full-screen
/// mode never loses the one thing every other stage in Now Playing keeps in
/// view.
class _PlaybackStrip extends StatelessWidget {
  const _PlaybackStrip();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final ink = PosterSurface.inkOf(context);
    final inkFaint = PosterSurface.inkFaintOf(context);
    final playing = context.watch<PlayerController>().isPlaying;

    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final duration = player.duration;
        final totalMs = duration.inMilliseconds;
        final position = snapshot.data ?? Duration.zero;
        final fraction = totalMs <= 0
            ? 0.0
            : (position.inMilliseconds / totalMs).clamp(0.0, 1.0);

        return Row(
          children: [
            _StageGlyph(
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              semanticLabel: playing ? 'Pause' : 'Play',
              onPressed: () {
                Haptics.tap();
                unawaited(player.togglePlayPause());
              },
            ),
            const SizedBox(width: AppSpace.xxs),
            Text(
              formatDuration(position),
              style: AppType.monoSmall.copyWith(color: ink),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: totalMs <= 0
                      ? null
                      : (details) {
                          final fraction =
                              (details.localPosition.dx / constraints.maxWidth)
                                  .clamp(0.0, 1.0);
                          // The same confirmation the poster's own scrubber
                          // gives. A two-pixel line has no press state to
                          // show, so the impact is the whole of the feedback
                          // between the tap and the song arriving.
                          Haptics.tap();
                          unawaited(
                            player.seek(
                              Duration(
                                milliseconds: (totalMs * fraction).round(),
                              ),
                            ),
                          );
                        },
                  child: SizedBox(
                    height: AppSizes.minTouchTarget,
                    child: Center(
                      child: SizedBox(
                        height: 2,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: inkFaint),
                            FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: fraction,
                              child: ColoredBox(color: ink),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Text(
              formatDuration(duration),
              style: AppType.monoSmall.copyWith(color: ink),
            ),
          ],
        );
      },
    );
  }
}

/// Close, a quiet running-head label naming the current style, and the way
/// back to the record — the same three slots [LyricsStage]'s own top bar
/// carries, with the fixed label there replaced by one that changes as the
/// page underneath it is swiped, the same "PLAYING FROM / …" two-part
/// convention `now_playing_screen.dart`'s own masthead already uses.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.styleLabel,
    required this.onClose,
    required this.onBackToRecord,
  });

  final String styleLabel;
  final VoidCallback onClose;
  final VoidCallback onBackToRecord;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
      child: Row(
        children: [
          _StageGlyph(
            icon: Icons.keyboard_arrow_down_rounded,
            semanticLabel: 'Close',
            onPressed: onClose,
          ),
          Expanded(
            child: Text(
              'VISUALIZER / $styleLabel',
              textAlign: TextAlign.center,
              style: AppType.utility.copyWith(
                color: PosterSurface.inkSoftOf(context),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _StageGlyph(
            icon: Icons.album_rounded,
            semanticLabel: 'Back to the record',
            onPressed: onBackToRecord,
          ),
        ],
      ),
    );
  }
}

/// A flat glyph in the poster's own ink — kept private to this file rather
/// than shared, the same choice [LyricsStage] and [WatchStage] each make for
/// their own running heads.
class _StageGlyph extends StatelessWidget {
  const _StageGlyph({
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
  });

  final IconData icon;
  final String semanticLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onPressed,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: AppSizes.minTouchTarget,
          height: AppSizes.minTouchTarget,
          child: Icon(icon, size: 22, color: PosterSurface.inkOf(context)),
        ),
      ),
    );
  }
}
