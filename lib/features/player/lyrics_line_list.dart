/// The karaoke view: synced lyric lines that follow the song and can be
/// tapped to jump the transport, with Genius's annotations laid over the
/// lines they belong to.
///
/// No precedent for "auto-follow the active row" exists anywhere else in this
/// app, so this file owns the whole interaction rather than borrowing a shape
/// from something that was solving a different problem.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart' show SwayveLyricLine;

import '../../core/database/app_database.dart';
import '../../core/lyrics/annotation_mapper.dart';
import '../../core/lyrics/genius_models.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';
import 'annotation_sheet.dart';
import 'lyrics_subtitles.dart';

/// The synced lyric lines for the song playing, scrolling themselves to keep
/// the line at [PlayerController.positionStream]'s current position in view.
class LyricsLineList extends StatefulWidget {
  const LyricsLineList({
    required this.lines,
    required this.annotations,
    required this.player,
    this.onAnnotationHover,
    super.key,
  });

  /// In ascending [SwayveLyricLine.at] order — [LyricsStage] only ever builds
  /// this once `document.lyrics.isSynced` has already been checked.
  final List<SwayveLyricLine> lines;

  /// Genius's notes, already placed against [lines] by `annotation_mapper.dart`.
  final List<MappedAnnotation> annotations;

  final PlayerController player;

  /// Told the annotations for whichever line the pointer is over, or null
  /// once it has left — [LyricsStage] uses this to drive the hover rail
  /// docked beside the lyrics on a wide window.
  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;

  @override
  State<LyricsLineList> createState() => _LyricsLineListState();
}

class _LyricsLineListState extends State<LyricsLineList> {
  final _scrollController = ScrollController();

  /// The row last carried to the comfortable band, so a rebuild that leaves
  /// the active line unchanged does not restart the scroll animation under
  /// it.
  int? _lastAnimatedIndex;

  /// A stand-in row height, used to estimate where the active line sits
  /// without measuring every row.
  ///
  /// Not exact — the active row is set at [AppType.heading] and every other
  /// row at [AppType.body], and the two differ by more than this figure
  /// alone — but only one row on screen is ever that much taller, so the
  /// error it introduces is a few pixels against a multi-hundred-pixel
  /// scroll. "Comfortable position", not a pixel-perfect one, is what this
  /// exists to give.
  ///
  /// Tracks [_LyricsLine]'s own vertical padding — this used to be tuned
  /// against [AppSpace.xs] on each edge, and stayed a stand-in for a row that
  /// no longer exists once that padding grew to [AppSpace.md].
  static const _rowHeight = 56.0;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Map<int, List<MappedAnnotation>> _byLine() {
    final map = <int, List<MappedAnnotation>>{};
    for (final annotation in widget.annotations) {
      map
          .putIfAbsent(annotation.lineIndex, () => <MappedAnnotation>[])
          .add(annotation);
    }
    return map;
  }

  /// The last line whose [SwayveLyricLine.at] has already passed, or -1
  /// before the first line has been reached.
  int _activeIndexFor(Duration position) {
    var active = -1;
    for (var i = 0; i < widget.lines.length; i++) {
      if (widget.lines[i].at > position) break;
      active = i;
    }
    return active;
  }

  /// Carries [index] to roughly a third of the way down the viewport, unless
  /// it is already where the last animation left it.
  void _followActive(int index) {
    if (index < 0 || index == _lastAnimatedIndex) return;
    if (!_scrollController.hasClients) return;
    _lastAnimatedIndex = index;

    final position = _scrollController.position;
    final target = (index * _rowHeight - position.viewportDimension / 3).clamp(
      0.0,
      position.maxScrollExtent,
    );

    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) == true;
    if (reduceMotion) {
      _scrollController.jumpTo(target);
      return;
    }

    unawaited(
      _scrollController.animateTo(
        target,
        duration: AppMotion.of(context, AppMotion.standard),
        curve: AppMotion.curve,
      ),
    );
  }

  /// Jumps the transport to [line] — the same thing Spotify's own lyrics do
  /// on a tap, and now the only thing a tap here does. This used to be
  /// conditional: a line with an annotation opened the sheet instead of
  /// seeking, which meant the one lyric line a person is most likely to tap
  /// out of curiosity — the one with something written about it — was the
  /// one line that couldn't jump the song. [_showAnnotations] is the
  /// dedicated way to reach the note now: a long-press, on both touch and a
  /// mouse, and the hover rail on a wide, paused desktop window.
  ///
  /// Confirmed in the hand, like every other control in the product that
  /// changes what is coming out of the speaker. It matters more here than on
  /// a transport button, because a lyric line does not look like a control:
  /// the tap has no press state to compress and nothing under the finger
  /// moves, so the only two things that say it landed are the impact and the
  /// song arriving somewhere else.
  void _tapLine(SwayveLyricLine line) {
    Haptics.tap();
    unawaited(widget.player.seek(line.at));
  }

  void _showAnnotations(List<MappedAnnotation> annotations) {
    // The long-press pattern [Haptics.press] exists for: the confirmation has
    // to arrive when the press is *recognised*, which is a moment before the
    // sheet has anything on screen to say so itself.
    Haptics.press();
    unawaited(
      showAnnotationSheet(context, [
        for (final mapped in annotations) mapped.annotation,
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final byLine = _byLine();

    // Read once per build, non-reactive: a settings change reaches this the
    // next time the position stream ticks, which for an on-screen karaoke
    // view is effectively every frame it matters.
    final db = context.read<AppDatabase>();
    final showPronunciation = db.getBoolSetting(
      SettingKeys.lyricsPronunciation,
    );
    final showTranslation = db.getBoolSetting(SettingKeys.translateLyrics);

    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final activeIndex = _activeIndexFor(position);

        // Driven from a rebuild, not from a listener of its own: the scroll
        // is a side effect of the position this build already has, and a
        // controller cannot be moved from inside the build laying it out.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _followActive(activeIndex);
        });

        return ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl),
          itemCount: widget.lines.length,
          itemBuilder: (context, index) {
            final line = widget.lines[index];
            final lineAnnotations = byLine[index] ?? const <MappedAnnotation>[];

            return _LyricsLine(
              text: line.text,
              active: index == activeIndex,
              distance: (index - activeIndex).abs(),
              hasAnnotation: lineAnnotations.isNotEmpty,
              annotations: [for (final m in lineAnnotations) m.annotation],
              onTap: () => _tapLine(line),
              onLongPress: lineAnnotations.isEmpty
                  ? null
                  : () => _showAnnotations(lineAnnotations),
              onAnnotationHover: widget.onAnnotationHover,
              showPronunciation: showPronunciation,
              showTranslation: showTranslation,
            );
          },
        );
      },
    );
  }
}

/// One row: the active line set large in the full ink, every other line
/// stepped back further the further it sits from the active one.
///
/// Stateful for two independent reasons that landed on the same widget at
/// once: it needs to track its own hover for the annotation rail, and it
/// needs an [AnimationController] to play the "shine" this line gets the
/// moment it becomes the one being sung — see [_flash] below.
class _LyricsLine extends StatefulWidget {
  const _LyricsLine({
    required this.text,
    required this.active,
    required this.distance,
    required this.hasAnnotation,
    required this.annotations,
    required this.onTap,
    required this.onLongPress,
    required this.onAnnotationHover,
    required this.showPronunciation,
    required this.showTranslation,
  });

  final String text;
  final bool active;

  /// Rows from the active line. Used only to fade quiet lines further as they
  /// sit further from the one being sung.
  final int distance;

  final bool hasAnnotation;

  /// The Genius notes for this line, unpacked from [MappedAnnotation] —
  /// empty whenever [hasAnnotation] is false.
  final List<GeniusAnnotation> annotations;

  final VoidCallback onTap;

  /// Opens the annotation sheet — null on a line with nothing written about
  /// it. A long-press rather than a second tap target, since this is the one
  /// row on the page where the primary gesture (tap) already means something
  /// else: jump the song here.
  final VoidCallback? onLongPress;

  final void Function(List<GeniusAnnotation>?)? onAnnotationHover;
  final bool showPronunciation;
  final bool showTranslation;

  @override
  State<_LyricsLine> createState() => _LyricsLineState();
}

class _LyricsLineState extends State<_LyricsLine>
    with SingleTickerProviderStateMixin {
  /// Whether the pointer is over this line right now — drives how bright
  /// [_AnnotationMark] sits, the same way [Pressable] brightens a control
  /// under a cursor. Touch never sets this; a phone finds the mark by its
  /// own presence rather than a hover it cannot produce.
  bool _hovered = false;

  /// A one-shot flash played the instant this line becomes the active one.
  ///
  /// Kept apart from the sustained glow [AnimatedDefaultTextStyle] already
  /// gives the active line, because the two are answering different
  /// questions. The sustained glow says "this is the line playing right
  /// now", or would if it just snapped on — a state that lasts for however
  /// long the line is sung needs no controller of its own, only two style
  /// values for the implicit animation to interpolate between. This
  /// controller exists only for the *arrival*: the split second the line
  /// stops being "coming up" and starts being "now", which is a genuine
  /// event with a beginning and an end, not a level that is either on or
  /// off. Played forward once and never reversed — there is nothing to
  /// animate on the way out, since the sustained glow already eases down on
  /// its own.
  late final AnimationController _flash;

  static final _flashTween = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 30,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.0,
      ).chain(CurveTween(curve: Curves.easeIn)),
      weight: 70,
    ),
  ]);

  @override
  void initState() {
    super.initState();
    _flash = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    // A line can be built already active — a big scroll jump, or opening
    // straight onto a song mid-play — and that arrival deserves the same
    // flash a line reaching activation mid-scroll gets. Deferred to after
    // the first frame rather than fired here directly: `_playFlash` reads
    // `MediaQuery` off this context, and an `InheritedWidget` lookup is not
    // yet safe to make during `initState`.
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playFlash();
      });
    }
  }

  @override
  void didUpdateWidget(_LyricsLine old) {
    super.didUpdateWidget(old);
    // Only the false→true edge fires the flash. A line going quiet again is
    // not an arrival, and re-flashing on every rebuild that merely confirms
    // "still active" would turn a highlight into a strobe.
    if (!old.active && widget.active) _playFlash();
  }

  void _playFlash() {
    // A one-shot decorative flash has no meaningful "end state" to jump to —
    // unlike a size or colour change, skipping it entirely is what honouring
    // reduce-motion means here, not an instant completion.
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) return;
    _flash
      ..reset()
      ..forward();
  }

  @override
  void dispose() {
    _flash.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Stepped back harder than before, and one row sooner — [distance] of 1
    // used to still read at the soft ink, which was most of why a synced
    // page read as a wall of equally-weighted text rather than one line
    // being sung and the rest merely coming up. Only the line either side of
    // the active one keeps the soft step now; everything past that goes
    // straight to faint.
    final color = widget.active
        ? PosterSurface.inkOf(context)
        : widget.distance <= 1
        ? PosterSurface.inkSoftOf(context)
        : PosterSurface.inkFaintOf(context);

    // The record's own colour, not a fixed accent — so that two different
    // songs' active lines shine in two different colours, the way the poster
    // field itself already does. `.ink` is deliberately not used here: it is
    // only ever black or white, and a shine in one of those two colours would
    // look identical for every record with the same background brightness. A
    // monochrome or artwork-less record's `.field` is a flat neutral
    // graphite, and the glow is honestly subtler there rather than being
    // given a colour the record does not have — see `PosterPalette.neutral`'s
    // own doc comment for the same argument made about the poster field
    // itself.
    final glowColor =
        PosterSurface.maybeOf(context)?.field ?? PosterSurface.inkOf(context);

    final style = (widget.active ? AppType.heading : AppType.body).copyWith(
      color: color,
    );

    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        // Grown from [AppSpace.xs] — see [_rowHeight]'s own note. This is
        // most of what makes the page read as lyrics somebody is following
        // rather than a document somebody is reading: the eye needs air
        // around the line it's on before it reads as *the* line rather than
        // one of many.
        vertical: AppSpace.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: AnimatedBuilder(
                  animation: _flash,
                  builder: (context, child) {
                    final flashValue = _flashTween.evaluate(_flash);
                    return Transform.scale(
                      scale: 1.0 + 0.03 * flashValue,
                      alignment: Alignment.centerLeft,
                      child: AnimatedDefaultTextStyle(
                        duration: AppMotion.of(context, AppMotion.standard),
                        curve: AppMotion.curve,
                        style: style.copyWith(
                          shadows: [
                            // The sustained glow: on at a soft, steady level for
                            // as long as this line is active, and interpolated
                            // to nothing when it is not — one `Shadow` in both
                            // states, never an empty list versus a populated
                            // one, so `TextStyle.lerp` can ease blur and alpha
                            // rather than popping between "no shadow" and "a
                            // shadow".
                            Shadow(
                              color: glowColor.withValues(
                                alpha: widget.active ? 0.45 : 0.0,
                              ),
                              blurRadius: widget.active ? 14 : 0,
                            ),
                            // The one-shot arrival flash, layered on top and
                            // scaled by the tween above — brighter and wider
                            // than the resting glow at its peak, easing down
                            // into it.
                            Shadow(
                              color: glowColor.withValues(
                                alpha: 0.7 * flashValue,
                              ),
                              blurRadius: 24 * flashValue,
                            ),
                          ],
                        ),
                        child: child!,
                      ),
                    );
                  },
                  child: Text(
                    widget.text.isEmpty ? ' ' : widget.text,
                    style: style,
                  ),
                ),
              ),
              if (widget.hasAnnotation) ...[
                const SizedBox(width: AppSpace.sm),
                _AnnotationMark(color: color, hovered: _hovered),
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

    final tappable = GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      behavior: HitTestBehavior.opaque,
      child: content,
    );

    if (!widget.hasAnnotation) return tappable;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        widget.onAnnotationHover?.call(widget.annotations);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        widget.onAnnotationHover?.call(null);
      },
      child: tappable,
    );
  }
}

/// The one signal that a line has something written about it: a small dot,
/// the same device the transport row already uses to say "this control has a
/// state worth marking" (see `_Glyph`'s own badge dot in
/// `now_playing_screen.dart`).
///
/// A permanent underline was tried first and read as a hyperlink on every
/// line that carried one — with a Genius annotation on a large share of most
/// songs, the whole page read as a document of links rather than lyrics. A
/// dot at rest is quiet enough to sit on every annotated line without
/// shouting; it only brightens under a cursor, which is the same "discover
/// it, don't advertise it" bar Genius's own crowd notes deserve here.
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
      // Pulled up to sit against the cap height of the line beside it rather
      // than its baseline, the way [PosterTabs] raises its own count mark.
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: hovered ? 0.85 : 0.3),
      ),
    );
  }
}
