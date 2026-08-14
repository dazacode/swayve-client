import 'package:flutter/material.dart';

import '../../core/models/track.dart';
import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'music_artwork.dart';

/// One song, in a list.
///
/// The single track row in the product. Every list — library, album, artist,
/// search, queue — uses this one, because five hand-tuned variants of the same
/// row is exactly how a design system stops being a system.
///
/// Two rules it exists to enforce:
///
/// * **The current track is marked twice.** Accent type *and* a moving
///   equaliser glyph. Colour alone fails for anyone who can't distinguish it,
///   and on a dense list it is genuinely easy to miss.
/// * **The row shows song, artist and album — and nothing technical.** Quality
///   and file detail live behind [onMore]. A row carrying a codec badge is a row
///   that has stopped being about the music (§44).
///
/// The heart is the one thing added to this row since those two rules were
/// written, and it does not break either. It is not technical — it says nothing
/// about the file — and it is not a second way of marking the current track. It
/// is the only piece of state a person sets *about* a song, and the argument for
/// giving it a target of its own rather than leaving it in [onMore] is that a
/// like is worth exactly one tap and everything else in that menu is worth two.
/// See [_LikeButton] for where it sits and what it does on each platform.
class MusicTrackRow extends StatefulWidget {
  const MusicTrackRow({
    required this.track,
    this.onTap,
    this.onMore,
    this.onContextMenu,
    this.onArtworkTap,
    this.onArtistTap,
    this.onToggleLike,
    this.liked = false,
    this.isCurrent = false,
    this.isPlaying = false,
    this.showArtwork = true,
    this.index,
    this.subtitle,
    this.trailing,
    super.key,
  });

  final Track track;

  final VoidCallback? onTap;

  /// Sends the row's own artwork to the album it's from, instead of playing.
  /// Null wherever there's no album to go to — inside that album's own page,
  /// say, or a queue that hasn't been given a library to resolve against.
  final VoidCallback? onArtworkTap;

  /// Sends the artist line to their page, instead of playing. Only wired when
  /// [subtitle] is left at its default — a caller supplying its own subtitle
  /// text is not necessarily naming the artist, so there is nothing to send
  /// this to.
  final VoidCallback? onArtistTap;

  /// The overflow affordance. Appears on hover with a pointer, and is always
  /// present on touch, where there is no hover to reveal it.
  final VoidCallback? onMore;

  /// Flips the like on this song.
  ///
  /// Null wherever a like has nowhere to go — the component gallery, and any
  /// list built from a payload the library has not caught up to — and the slot
  /// then costs the row nothing. Passing it in rather than reaching for the
  /// store is what keeps this component a component: every other piece of the
  /// design system is handed its data, and a row that read a service would be
  /// the one widget in here that cannot be drawn without half the app above it.
  final VoidCallback? onToggleLike;

  /// Whether this song is liked *now*.
  ///
  /// Read from the store by the caller rather than off [track], and the
  /// difference is not academic. A like replaces the `Track` object inside the
  /// store's own list without replacing the list, so a row still holding the
  /// object it was built with would keep showing the answer it was built with
  /// until something unrelated rebuilt the list around it — which is to say,
  /// the heart would fill on the next play and not on the tap.
  final bool liked;

  /// Right-click, on desktop.
  final VoidCallback? onContextMenu;

  /// This is the track the player is on — whether or not it is currently
  /// making sound.
  final bool isCurrent;

  /// The player is actually running. Only animates the equaliser when true.
  final bool isPlaying;

  /// Album pages pass false: inside one album every row would carry the same
  /// cover, and twelve identical thumbnails is noise rather than information.
  final bool showArtwork;

  /// A track number, or a position in a list. Replaced by a play glyph on
  /// hover, which is the primary way to start a song with a mouse.
  final int? index;

  /// Overrides the second line. Defaults to the artist.
  final String? subtitle;

  /// Availability, duration, or anything else the calling list wants at the
  /// end of the row.
  final Widget? trailing;

  @override
  State<MusicTrackRow> createState() => _MusicTrackRowState();
}

class _MusicTrackRowState extends State<MusicTrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final track = widget.track;

    // On a poster the row is drawn in the field's ink, because the ground's
    // text colours are chosen for the ground's own canvas and this background
    // is not it: `textPrimary` white on a yellow album page measures about
    // 1.5:1. Off a poster these resolve to the ground's own three text values,
    // so this is additive on either.
    final poster = PosterSurface.maybeOf(context);
    final primary = poster?.ink ?? music.textPrimary;
    final secondary = poster?.inkSoft ?? music.textSecondary;
    final faint = poster == null
        ? music.textDisabled
        : poster.ink.withValues(alpha: 0.45);

    // The now-playing accent is the record's own colour, which on a saturated
    // field would be a second hue arguing with the record's own. Inside a
    // poster the current row is marked by full-strength ink against the
    // stepped-back ink of its neighbours — and the equaliser glyph, which is
    // what actually carries the state, follows the same colour.
    final current = poster?.ink ?? music.nowPlaying;
    final titleColor = widget.isCurrent ? current : primary;

    // The song itself: everything tapping the row acts on. Wrapped in one
    // semantics node so a screen reader is read "Squabble Up, Kendrick Lamar"
    // rather than an image, a line of title and a line of artist — and the node
    // carries [MusicTrackRow.onTap] itself, because `excludeSemantics` drops
    // the gesture detector's own action along with the children it is there to
    // hide. This used to wrap the *whole* row, controls included, which meant
    // the row was a button assistive technology could read and not press and
    // the overflow button did not exist to it at all. The controls are now
    // siblings of this node rather than descendants of it, which is the only
    // arrangement in which each of them can speak.
    final body = Semantics(
      button: widget.onTap != null,
      selected: widget.isCurrent,
      label: '${track.title}, ${track.artist}',
      onTap: widget.onTap,
      excludeSemantics: true,
      child: Row(
        children: [
          if (widget.index != null)
            _leadingIndex(
              number: primary,
              idle: faint,
              current: current,
            ),
          if (widget.showArtwork) ...[
            _RowHotspot(
              onTap: widget.onArtworkTap,
              semanticLabel: 'Go to album, ${track.album}',
              child: MusicArtwork(
                size: AppSizes.rowArtwork,
                shape: ArtworkShape.album,
                path: track.artworkPath,
                label: track.album,
              ),
            ),
            const SizedBox(width: AppSpace.sm),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.title,
                  style: AppType.title.copyWith(color: titleColor),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                _RowHotspot(
                  onTap: widget.subtitle == null ? widget.onArtistTap : null,
                  semanticLabel: 'Go to artist, ${track.artist}',
                  child: Text(
                    widget.subtitle ?? track.artist,
                    style: AppType.metadata.copyWith(color: secondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),

          // The equaliser sits between the title and the trailing slot so it
          // reads as belonging to the song rather than to the row's controls.
          if (widget.isCurrent) ...[
            const SizedBox(width: AppSpace.xs),
            EqualizerGlyph(animating: widget.isPlaying, color: current),
          ],

          if (widget.trailing != null) ...[
            const SizedBox(width: AppSpace.sm),
            widget.trailing!,
          ],
        ],
      ),
    );

    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onSecondaryTap: widget.onContextMenu,
        onLongPress: widget.onMore,
        behavior: HitTestBehavior.opaque,
        // The row's semantics are [body]'s, above. Left in, this detector would
        // add a second tappable node with no label wrapped around the labelled
        // one, and a reader would be told there are two buttons here.
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.instant),
          decoration: BoxDecoration(
            // The canvas hover is a white wash, which on a light poster field
            // is invisible and on a yellow one is a pale smear. Inside a
            // poster the row lifts with its own ink instead.
            color: !_hovered
                ? const Color(0x00000000)
                : poster == null
                    ? music.rowHover
                    : poster.ink.withValues(alpha: 0.08),
            borderRadius: AppRadii.allSmall,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xs,
          ),
          child: Row(
            children: [
              Expanded(child: body),

              // The heart sits between the song and the overflow, and that
              // order is the argument for having it at all. To its left is what
              // the song *is*; to its right is everything that can be done to
              // it. A like is neither: it is the one thing a person says about
              // a song, so it stands at the boundary — the last piece of the
              // record, and the first of the controls.
              if (widget.onToggleLike != null) ...[
                const SizedBox(width: AppSpace.xxs),
                _LikeButton(
                  liked: widget.liked,
                  onPressed: widget.onToggleLike!,
                  // Full-strength ink filled, the stepped-back ink hollow — the
                  // same pair the row already uses for its title and its artist
                  // line, and never the accent. The accent means "this is the
                  // live thing" and belongs to the record that is playing; a
                  // like is a fact about a song that holds whether or not it is
                  // playing, and painting it accent would put two unrelated
                  // meanings on one colour.
                  color: widget.liked ? primary : secondary,
                  // A filled heart is always drawn — it is state, and state
                  // that only appears under the pointer is state nobody can
                  // see. A hollow one appears with the row on a pointer device
                  // and never on touch: an outline on every row of a long list
                  // is a column of identical furniture, and on a phone the
                  // menu behind [onMore] carries the same action for the rows
                  // that have not been hearted yet.
                  visible: widget.liked || _hovered,
                ),
              ],

              if (widget.onMore != null) ...[
                const SizedBox(width: AppSpace.xxs),
                _MoreButton(
                  onPressed: widget.onMore!,
                  color: secondary,
                  // On a touch device there is no hover to reveal it, so it
                  // stays. On a pointer device it appears with the row, which
                  // keeps a long list free of repeated ellipses.
                  visible: _hovered || !_hasPointer(context),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The index column, which becomes a play button under the pointer.
  ///
  /// This swap is the main way a song is started with a mouse, and it is worth
  /// the width it costs: without it, starting a track on the desktop means
  /// finding a row's overflow menu.
  Widget _leadingIndex({
    required Color number,
    required Color idle,
    required Color current,
  }) {
    final showPlay = _hovered && widget.onTap != null;

    return SizedBox(
      width: 28,
      child: Center(
        child: showPlay
            ? Icon(Icons.play_arrow_rounded, size: 18, color: number)
            : Text(
                '${widget.index}',
                style: AppType.monoSmall.copyWith(
                  color: widget.isCurrent ? current : idle,
                ),
              ),
      ),
    );
  }

  static bool _hasPointer(BuildContext context) {
    // A rough but reliable proxy: touch devices are narrow. Reading the actual
    // pointer kind would mean waiting for a pointer event, which is too late to
    // decide whether to reserve the space.
    return MediaQuery.sizeOf(context).shortestSide >= 600;
  }
}

/// The moving bars beside the playing track.
///
/// Three bars on one controller. It runs only while sound is actually coming
/// out, and stops dead when paused — a paused song with a dancing equaliser is
/// the interface lying about what the audio engine is doing.
class EqualizerGlyph extends StatefulWidget {
  const EqualizerGlyph({required this.animating, this.color, super.key});

  final bool animating;
  final Color? color;

  @override
  State<EqualizerGlyph> createState() => _EqualizerGlyphState();
}

class _EqualizerGlyphState extends State<EqualizerGlyph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  /// Phase offsets, so the three bars don't move as one block.
  static const _phases = <double>[0.0, 0.35, 0.7];

  @override
  void initState() {
    super.initState();
    if (widget.animating) _controller.repeat();
  }

  @override
  void didUpdateWidget(EqualizerGlyph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animating == oldWidget.animating) return;
    if (widget.animating) {
      _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.music.nowPlaying;

    // Reduced motion gets the same glyph, held still. It still marks the row —
    // the meaning survives without the movement.
    final reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return SizedBox(
      width: 14,
      height: 14,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final phase in _phases)
                Container(
                  width: 3,
                  height: _barHeight(phase, reduceMotion),
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  double _barHeight(double phase, bool reduceMotion) {
    if (reduceMotion || !widget.animating) return 6;
    // A triangle wave rather than a sine: the bars should look like they are
    // being driven by something, and a sine reads as a decorative pulse.
    final t = (_controller.value + phase) % 1.0;
    final wave = t < 0.5 ? t * 2 : (1 - t) * 2;
    return 3 + wave * 9;
  }
}

/// A patch of a row that goes somewhere other than what tapping the row does.
///
/// A no-op (rather than the row's own [MusicTrackRow.onTap]) when [onTap] is
/// null, so an album or artist that can't be resolved — a queue row with
/// nothing to look it up against, say — quietly falls back to the row's
/// normal behaviour instead of claiming a destination it doesn't have.
class _RowHotspot extends StatelessWidget {
  const _RowHotspot({
    required this.onTap,
    required this.semanticLabel,
    required this.child,
  });

  final VoidCallback? onTap;
  final String semanticLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return child;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Semantics(
        button: true,
        label: semanticLabel,
        excludeSemantics: true,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: child,
        ),
      ),
    );
  }
}

/// The heart on a row.
///
/// A toggle, and it announces itself as one: the label stays "Like" in both
/// states and the state is carried by the semantics node's toggled flag. A
/// label that flips between "Like" and "Unlike" describes the *action* and
/// leaves a reader to infer the state backwards from it — the state travels on
/// the node's own toggled flag instead, which is the channel every platform's
/// screen reader already announces.
///
/// Filled or hollow, never a colour change alone — the same rule the sync marks
/// and the transport's mode buttons follow (§50). That is also what lets the
/// filled state be drawn in the ordinary primary ink instead of reaching for a
/// second hue: the shape carries the meaning, so the colour only has to be
/// readable.
///
/// Never a spinner and never an error. A like is written to this device before
/// anything is sent anywhere, and what happens after that — a phone queueing it
/// for a computer that is asleep — is deliberately not this button's business.
/// Anything that could take time here would be an interface lying about where
/// the work is.
class _LikeButton extends StatelessWidget {
  const _LikeButton({
    required this.liked,
    required this.onPressed,
    required this.visible,
    required this.color,
  });

  final bool liked;
  final VoidCallback onPressed;

  /// False leaves the slot in place and empty rather than removing it. A row
  /// whose heart is absent is 36pt narrower than the row above it, and a
  /// duration column that steps in and out as the list scrolls is worse than
  /// 36pt of quiet space.
  final bool visible;

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      toggled: liked,
      label: 'Like',
      // The node carries the tap itself. `excludeSemantics` hides the gesture
      // detector below along with everything else, and a toggle a reader can
      // hear the state of and not change is not a control.
      onTap: onPressed,
      excludeSemantics: true,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: AppMotion.of(context, AppMotion.instant),
        child: IgnorePointer(
          ignoring: !visible,
          child: GestureDetector(
            onTap: onPressed,
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              // The same 32 the overflow beside it takes, and short of the
              // 44pt minimum for the same reason the sync affordance is: a row
              // this dense cannot spend 44 on something that is not the row's
              // own action, and the whole row is already a target.
              width: 32,
              height: 32,
              child: Icon(
                liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                size: 18,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The overflow affordance on a row.
class _MoreButton extends StatelessWidget {
  const _MoreButton({
    required this.onPressed,
    required this.visible,
    required this.color,
  });

  final VoidCallback onPressed;
  final bool visible;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: AppMotion.of(context, AppMotion.instant),
      child: IgnorePointer(
        ignoring: !visible,
        child: Semantics(
          button: true,
          label: 'More actions',
          excludeSemantics: true,
          child: GestureDetector(
            onTap: onPressed,
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Icon(Icons.more_horiz_rounded, size: 18, color: color),
            ),
          ),
        ),
      ),
    );
  }
}
