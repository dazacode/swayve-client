/// The lyrics, given the whole screen — the same full takeover
/// `watch_stage.dart` gives the video, and for the same reason: reading the
/// words of the song playing is the thing somebody asked for, and it is not
/// competing with the record any more than a video is.
///
/// It stays inside the poster register rather than dropping to black the way
/// watching does. A video has its own light in it and a page under it is a
/// colour cast; text has none, and this is still the record's own screen —
/// the field it stands on all through Now Playing is the field lyrics stand
/// on too.
///
/// Owns its own running head, matching [WatchStage]: a close affordance and a
/// way back to the record, drawn here rather than by the parent leaving its
/// own masthead up over a body it swapped out. One convention for "how do I
/// leave the alternate view" is worth more than reusing a widget.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/lyrics/annotation_mapper.dart';
import '../../core/lyrics/genius_models.dart';
import '../../core/lyrics/lyrics_document.dart';
import '../../core/lyrics/lyrics_service.dart';
import '../../core/metadata/resolver/confidence_scorer.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart' show AdaptiveSpinner;
import '../../design/design.dart';
import 'annotation_rail.dart';
import 'annotation_sheet.dart';
import 'lyrics_line_list.dart';
import 'lyrics_subtitles.dart';
import 'now_playing_panel.dart';

/// The full-screen lyrics view for [track], driven by whatever
/// [LyricsService.lyricsFor] answered.
///
/// The fetch itself is owned by `_NowPlayingScreenState`, exactly the way
/// [WatchStage]'s embed is resolved by its parent rather than by the stage —
/// [outcome] and [loading] are handed in rather than fetched here, so a skip
/// to the next song while this is on screen is the same "the parent noticed
/// and asked again" flow the video already has.
class LyricsStage extends StatefulWidget {
  const LyricsStage({
    required this.track,
    required this.outcome,
    required this.loading,
    required this.player,
    required this.onBackToRecord,
    required this.onClose,
    super.key,
  });

  final Track track;

  /// What the last completed lookup for [track] answered. Null while nothing
  /// has come back for this song yet, which [loading] already covers — this
  /// stays null rather than holding a stale outcome for a different song.
  final LyricsOutcome? outcome;

  final bool loading;
  final PlayerController player;

  /// Leaves lyrics mode for the poster, without stopping the queue.
  final VoidCallback onBackToRecord;

  /// Leaves the player entirely.
  final VoidCallback onClose;

  @override
  State<LyricsStage> createState() => _LyricsStageState();
}

class _LyricsStageState extends State<LyricsStage> {
  /// The annotations for whichever line is currently hovered, or null when
  /// nothing is. Held here rather than in [LyricsLineList] because the rail
  /// this drives sits beside the lyrics, not inside them.
  List<GeniusAnnotation>? _hoveredAnnotations;

  /// Keeps the rail open for the gap between a lyric line and the rail
  /// itself — real screen space a cursor has to cross without either side
  /// thinking the hover ended.
  Timer? _hoverGraceTimer;

  /// How tall the window has to be, on top of being wide enough, before the
  /// rail gets its own column rather than stealing width from the lyrics.
  ///
  /// Duplicated from `now_playing_screen.dart`'s `_wideFloor` idiom rather
  /// than shared — it is a two-line, well-commented duplicate, cheaper than
  /// widening a private API for one more caller.
  static const double _railFloor = 600;

  bool _wideEnoughForRail(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    return Layout.fromWidth(media.width).isAtLeastExpanded &&
        media.height >= _railFloor;
  }

  void _onAnnotationHover(List<GeniusAnnotation>? annotations) {
    _hoverGraceTimer?.cancel();
    if (annotations != null) {
      setState(() => _hoveredAnnotations = annotations);
      return;
    }
    _hoverGraceTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _hoveredAnnotations = null);
    });
  }

  /// The annotations the rail should actually show right now: only when
  /// there is room for a whole extra column beside the lyrics.
  ///
  /// Available whether the song is playing or paused. This used to require a
  /// pause, on the theory that a shining active line and a hover rail
  /// fighting for attention at once was too much motion — in practice it
  /// meant the one moment someone is actually reading along and curious what
  /// a line means is the one moment the rail refuses to appear. The rail is
  /// beside the lyrics, not over them, and the active line's own shine
  /// doesn't compete with a panel docked to the opposite edge of the screen.
  List<GeniusAnnotation>? _visibleRailAnnotations(BuildContext context) {
    if (!_wideEnoughForRail(context)) return null;
    return _hoveredAnnotations;
  }

  @override
  void didUpdateWidget(LyricsStage old) {
    super.didUpdateWidget(old);
    // A new song must not keep last song's annotation rail open — no grace
    // period, unlike an ordinary hover-out, because there is no cursor
    // travelling anywhere for this to bridge.
    if (old.track.id != widget.track.id) {
      _hoverGraceTimer?.cancel();
      setState(() => _hoveredAnnotations = null);
    }
  }

  @override
  void dispose() {
    _hoverGraceTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PosterScaffold(
      artworkPath: widget.track.artworkPath,
      seed: widget.track.albumKey,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TopBar(
            onClose: widget.onClose,
            onBackToRecord: widget.onBackToRecord,
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _LyricsBody(
                    outcome: widget.outcome,
                    loading: widget.loading,
                    player: widget.player,
                    onAnnotationHover: _onAnnotationHover,
                  ),
                ),
                _RailSlot(
                  annotations: _visibleRailAnnotations(context),
                  onEnter: () => _onAnnotationHover(_hoveredAnnotations),
                  onExit: () => _onAnnotationHover(null),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.md,
              AppSpace.xs,
              AppSpace.md,
              AppSpace.sm,
            ),
            child: _PlaybackStrip(player: widget.player),
          ),
        ],
      ),
    );
  }
}

/// The slot the hover rail slides in and out of, beside the lyrics.
///
/// Animates its own width rather than the rail animating itself, so the
/// lyrics column beside it resizes in step — a rail that appeared at full
/// width instantly would shove the lyrics sideways in one frame.
class _RailSlot extends StatefulWidget {
  const _RailSlot({
    required this.annotations,
    required this.onEnter,
    required this.onExit,
  });

  final List<GeniusAnnotation>? annotations;
  final VoidCallback onEnter;
  final VoidCallback onExit;

  @override
  State<_RailSlot> createState() => _RailSlotState();
}

class _RailSlotState extends State<_RailSlot> {
  /// The last non-empty annotation list shown, held through the close
  /// animation.
  ///
  /// Without this, the moment the hover ends [widget.annotations] goes
  /// straight to null — the same frame the width starts easing back to
  /// zero — and the card would pop to nothing rather than sliding and
  /// fading out with its content still on it.
  List<GeniusAnnotation> _lastShown = const [];

  @override
  Widget build(BuildContext context) {
    final list = widget.annotations;
    final open = list != null && list.isNotEmpty;
    if (open) _lastShown = list;

    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      width: open ? NowPlayingPanel.width : 0,
      clipBehavior: Clip.hardEdge,
      decoration: const BoxDecoration(),
      // A slide and a fade on top of the width itself, so the card arrives
      // as an object moving into place rather than as the reveal a hard clip
      // on a growing box gives for free. The offset is a few percent of the
      // card's own width — enough to read as motion, not a swoop.
      child: AnimatedSlide(
        duration: AppMotion.of(context, AppMotion.standard),
        curve: AppMotion.curve,
        offset: open ? Offset.zero : const Offset(0.08, 0),
        child: AnimatedOpacity(
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.curve,
          opacity: open ? 1 : 0,
          child: _lastShown.isEmpty
              ? const SizedBox.shrink()
              : AnnotationRail(
                  annotations: _lastShown,
                  onEnter: widget.onEnter,
                  onExit: widget.onExit,
                ),
        ),
      ),
    );
  }
}

/// A quiet, persistent relationship to the song underneath the lyrics: how
/// far in it is, and one way to stop or resume it.
///
/// Every other full-screen mode this app has — the record, watching a video —
/// keeps a transport in view. Lyrics used to be the exception: a page of text
/// with no answer to "where am I in this song" beyond the one line highlighted
/// among many. This is tap-to-seek only, not `now_playing_screen.dart`'s own
/// drag scrubber, because reaching for exact drag precision here means
/// looking away from the words for a moment, which is the one thing this
/// strip exists so nobody has to do.
class _PlaybackStrip extends StatelessWidget {
  const _PlaybackStrip({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final inkFaint = PosterSurface.inkFaintOf(context);
    // Watched, not read: the play/pause glyph is the one part of this strip
    // that depends on player state beyond the position stream, and a paused
    // song stops ticking that stream entirely.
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

/// Close, a quiet running-head label, and the way back to the record — the
/// same three slots [WatchStage]'s own top bar carries, in this screen's ink
/// instead of white glass over a picture.
class _TopBar extends StatelessWidget {
  const _TopBar({required this.onClose, required this.onBackToRecord});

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
              'LYRICS',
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

/// A flat glyph in the poster's own ink — the same shape `now_playing_screen`
/// draws its running-head buttons with, kept private to this file rather than
/// shared, the way [WatchStage] keeps its own `_GlassButton`.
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

/// Picks which of the states below to draw.
class _LyricsBody extends StatelessWidget {
  const _LyricsBody({
    required this.outcome,
    required this.loading,
    required this.player,
    required this.onAnnotationHover,
  });

  final LyricsOutcome? outcome;
  final bool loading;
  final PlayerController player;
  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;

  @override
  Widget build(BuildContext context) {
    // A plain getter on a class that is not a `ChangeNotifier` — nothing here
    // needs to rebuild when it changes, only to know it once per build.
    final lookupAllowed = context.read<LyricsService>().lookupAllowed;

    if (loading || outcome == null) return const _LoadingLyrics();

    final result = outcome!;
    if (result.kind != LyricsOutcomeKind.found) {
      return _NoLyrics(lookupAllowed: lookupAllowed);
    }

    final document = result.document!;
    final lyrics = document.lyrics;

    if (lyrics.isSynced) {
      return _SyncedLyrics(
        document: document,
        player: player,
        lookupAllowed: lookupAllowed,
        onAnnotationHover: onAnnotationHover,
      );
    }

    if ((lyrics.plain ?? '').isNotEmpty) {
      return _PlainLyrics(
        document: document,
        lookupAllowed: lookupAllowed,
        onAnnotationHover: onAnnotationHover,
      );
    }

    // LRCLIB matched the song but held nothing usable for it — the same
    // empty page as never having matched at all.
    return _NoLyrics(lookupAllowed: lookupAllowed);
  }
}

class _LoadingLyrics extends StatelessWidget {
  const _LoadingLyrics();

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AdaptiveSpinner(size: 24, color: ink),
          const SizedBox(height: AppSpace.sm),
          Text('Finding lyrics…', style: AppType.body.copyWith(color: ink)),
        ],
      ),
    );
  }
}

/// Nothing to show — LRCLIB and Genius both came up empty, or lookups are off
/// and there was nothing LRCLIB alone could answer with either.
class _NoLyrics extends StatelessWidget {
  const _NoLyrics({required this.lookupAllowed});

  final bool lookupAllowed;

  @override
  Widget build(BuildContext context) {
    if (!lookupAllowed) {
      return EmptyState(
        headline: 'LYRICS LOOKUPS\nARE OFF.',
        message:
            'Turn lyrics lookups on in Settings to search Genius and '
            'LRCLIB for this song.',
        actionLabel: 'Open Settings',
        onAction: () => AppNavigator.openLyricsSettings(context),
      );
    }

    return const EmptyState(
      headline: 'NO LYRICS\nFOUND.',
      message: 'Nothing came back for this song.',
    );
  }
}

/// Below this the annotations shown alongside the lyrics are disclosed as
/// uncertain rather than trusted outright — see [LyricsDocument.matchTier].
bool _uncertainMatch(LyricsDocument document) {
  final tier = document.matchTier;
  return document.annotations.isNotEmpty &&
      tier != null &&
      tier != MatchTier.strong &&
      tier != MatchTier.likely;
}

/// The karaoke view: [LyricsLineList], with the source attribution and the
/// "lookups are off" note either side of it.
class _SyncedLyrics extends StatelessWidget {
  const _SyncedLyrics({
    required this.document,
    required this.player,
    required this.lookupAllowed,
    required this.onAnnotationHover,
  });

  final LyricsDocument document;
  final PlayerController player;
  final bool lookupAllowed;
  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_uncertainMatch(document))
            const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpace.md,
                0,
                AppSpace.md,
                AppSpace.xs,
              ),
              child: _UncertainMatchNote(),
            ),
          Expanded(
            child: LyricsLineList(
              lines: document.lyrics.synced!,
              annotations: document.annotations,
              player: player,
              onAnnotationHover: onAnnotationHover,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.md,
              0,
              AppSpace.md,
              AppSpace.sm,
            ),
            child: _LyricsFooter(
              document: document,
              lookupAllowed: lookupAllowed,
            ),
          ),
        ],
      ),
    );
  }
}

/// The unsynced view: one scrollable block of plain text, with tappable lines
/// where an annotation landed.
class _PlainLyrics extends StatelessWidget {
  const _PlainLyrics({
    required this.document,
    required this.lookupAllowed,
    required this.onAnnotationHover,
  });

  final LyricsDocument document;
  final bool lookupAllowed;
  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;

  @override
  Widget build(BuildContext context) {
    // The same split the service effectively treats the plain text as — see
    // `LyricsStage`'s handover doc — so [MappedAnnotation.lineIndex] lands on
    // the line it was mapped against.
    final lines = document.lyrics.plain!.split('\n');
    final byLine = <int, List<MappedAnnotation>>{};
    for (final mapped in document.annotations) {
      (byLine[mapped.lineIndex] ??= []).add(mapped);
    }

    // Read once per build, non-reactive — a settings change is picked up the
    // next time this rebuilds for any other reason, which for a full-screen
    // lyrics view that is already streaming playback position is often.
    final db = context.read<AppDatabase>();
    final showPronunciation = db.getBoolSetting(
      SettingKeys.lyricsPronunciation,
    );
    final showTranslation = db.getBoolSetting(SettingKeys.translateLyrics);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_uncertainMatch(document))
            const Padding(
              padding: EdgeInsets.only(bottom: AppSpace.xs),
              child: _UncertainMatchNote(),
            ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < lines.length; i++)
                    _PlainLine(
                      text: lines[i],
                      annotations: byLine[i] ?? const [],
                      onAnnotationHover: onAnnotationHover,
                      showPronunciation: showPronunciation,
                      showTranslation: showTranslation,
                    ),
                  const SizedBox(height: AppSpace.md),
                ],
              ),
            ),
          ),
          _LyricsFooter(document: document, lookupAllowed: lookupAllowed),
          const SizedBox(height: AppSpace.sm),
        ],
      ),
    );
  }
}

class _PlainLine extends StatefulWidget {
  const _PlainLine({
    required this.text,
    required this.annotations,
    required this.onAnnotationHover,
    required this.showPronunciation,
    required this.showTranslation,
  });

  final String text;
  final List<MappedAnnotation> annotations;
  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;
  final bool showPronunciation;
  final bool showTranslation;

  @override
  State<_PlainLine> createState() => _PlainLineState();
}

class _PlainLineState extends State<_PlainLine> {
  /// See [_LyricsLineState._hovered] on the synced view's own line — same
  /// device, same reason.
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final hasAnnotation = widget.annotations.isNotEmpty;

    final line = Padding(
      // Grown from a flat 2 — see [_LyricsLine]'s own note on
      // [AppSpace.md]. The plain view is a scroll of running text rather
      // than a karaoke page, so it keeps less air than the synced view, but
      // it is not a document either.
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  widget.text.isEmpty ? ' ' : widget.text,
                  style: AppType.body.copyWith(color: ink),
                ),
              ),
              if (hasAnnotation) ...[
                const SizedBox(width: AppSpace.sm),
                _AnnotationMark(color: ink, hovered: _hovered),
              ],
            ],
          ),
          LyricsSubtitles(
            text: widget.text,
            showPronunciation: widget.showPronunciation,
            showTranslation: widget.showTranslation,
            pronunciationColor: PosterSurface.inkSoftOf(context),
            translationColor: PosterSurface.inkFaintOf(context),
          ),
        ],
      ),
    );

    final tappable = !hasAnnotation
        ? line
        : GestureDetector(
            onTap: () => unawaited(
              showAnnotationSheet(context, [
                for (final mapped in widget.annotations) mapped.annotation,
              ]),
            ),
            behavior: HitTestBehavior.opaque,
            child: line,
          );

    if (!hasAnnotation) return tappable;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onAnnotationHover?.call([
          for (final m in widget.annotations) m.annotation,
        ]);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onAnnotationHover?.call(null);
      },
      child: tappable,
    );
  }
}

/// The one signal that a line has something written about it — see
/// `lyrics_line_list.dart`'s own `_AnnotationMark`, which this duplicates
/// rather than shares. The two lines differ in the style they're set in
/// (this one has no active/inactive step to draw from) and it is a small
/// enough widget that a shared one would cost more in indirection than the
/// duplication itself.
class _AnnotationMark extends StatelessWidget {
  const _AnnotationMark({required this.color, required this.hovered});

  final Color color;
  final bool hovered;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.instant),
      width: 5,
      height: 5,
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: hovered ? 0.85 : 0.3),
      ),
    );
  }
}

/// The source attribution and, when lookups are off, the additive prompt for
/// Genius annotations — together rather than as alternatives, so LRCLIB's
/// lyrics never disappear behind a consent screen they did not need.
class _LyricsFooter extends StatelessWidget {
  const _LyricsFooter({required this.document, required this.lookupAllowed});

  final LyricsDocument document;
  final bool lookupAllowed;

  @override
  Widget build(BuildContext context) {
    final source = document.lyrics.source;
    if (source == null && lookupAllowed) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (source != null)
          Text(
            'Lyrics via $source',
            style: AppType.caption.copyWith(
              color: PosterSurface.inkFaintOf(context),
            ),
          ),
        if (!lookupAllowed) ...[
          if (source != null) const SizedBox(height: AppSpace.xxs),
          const _LookupsOffPrompt(),
        ],
      ],
    );
  }
}

/// "Possible match" — shown above the lyrics whenever the annotations came
/// off a Genius match this app is not fully sure of.
class _UncertainMatchNote extends StatelessWidget {
  const _UncertainMatchNote();

  @override
  Widget build(BuildContext context) {
    return Text(
      'Possible match — annotations for this track on Genius',
      style: AppType.caption.copyWith(color: PosterSurface.inkSoftOf(context)),
    );
  }
}

/// A small, quiet way through to turning lookups on, standing beside — never
/// instead of — whatever LRCLIB already found.
class _LookupsOffPrompt extends StatelessWidget {
  const _LookupsOffPrompt();

  @override
  Widget build(BuildContext context) {
    final soft = PosterSurface.inkSoftOf(context);
    return GestureDetector(
      onTap: () => AppNavigator.openLyricsSettings(context),
      behavior: HitTestBehavior.opaque,
      child: Text(
        'Turn on lyrics lookups in Settings for Genius annotations.',
        style: AppType.caption.copyWith(
          color: soft,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }
}
