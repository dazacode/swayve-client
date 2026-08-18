import 'package:material_ui/material_ui.dart';

import '../../core/models/track.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'like_button.dart';
import 'music_artwork.dart';
import 'pressable.dart';
import 'status_label.dart';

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
/// See [LikeButton] for what it draws and why it is drawn in ink.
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
    this.dimmed = false,
    this.dimmedLabel,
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

  /// Sends the second line to the artist's page, instead of playing.
  ///
  /// Wired whenever it is supplied, including under a custom [subtitle]. The
  /// rows that compose their own second line lead it with the artist and then
  /// name the song's library after it, so the target is still the right one;
  /// a caller whose subtitle is something else entirely passes null.
  final VoidCallback? onArtistTap;

  /// Everything that can be done to this song, as a menu.
  ///
  /// Reached three ways, and which of them are live depends on what is holding
  /// the device. Under a pointer it is an ellipsis that appears on hover, plus
  /// a long press. On a phone it is a swipe from the trailing edge, plus a long
  /// press, plus a spoken action for a screen reader — and *not* a button, for
  /// the reasons written where the button is built.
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

  /// This song cannot be played from here right now.
  ///
  /// On the phone: not stored on this device, and the computer that holds it is
  /// not answering. The row steps back to the ground's disabled ink and its
  /// artwork loses most of its opacity, so a list of them reads at a glance as
  /// music that is *listed* rather than music that is *ready* — which is the
  /// entire reason such rows are hidden by default.
  ///
  /// Deliberately still a target. [onTap] stays live and the caller uses it to
  /// explain what is wrong and how to fix it; a row that swallowed the tap
  /// would leave somebody pressing a song that does nothing, which is the one
  /// outcome greying it out is meant to prevent. Same reasoning as the
  /// [LikeButton]'s: a like is a fact about the song and holds whether or not
  /// this device can play it, so the heart keeps working here too.
  final bool dimmed;

  /// What to say, rather than draw, about a [dimmed] row.
  ///
  /// Appended to the row's own spoken label. It has to be carried here rather
  /// than left to the trailing mark, because the row wraps its whole body in
  /// one `excludeSemantics` node — that is what makes a reader announce a song
  /// instead of an image, a title and an artist, and it takes the trailing
  /// slot's own labels with it. A state drawn in grey and spoken nowhere would
  /// be exactly the colour-only signal §50 forbids.
  ///
  /// Defaults to the product's own word for the state — [Availability.offline]
  /// — when the caller has nothing more specific to say. It used to default to
  /// "not available", which is the framing §11 exists to remove: a library that
  /// is asleep has not failed, and a row that announces a failure teaches
  /// people the app has mislaid their music. Both callers pass a label naming
  /// the library, so this is the floor rather than the usual answer.
  final String? dimmedLabel;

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
  /// How far a row has to travel before a swipe counts as asked for.
  ///
  /// Under Flutter's own 0.4 default, because neither of these actions is
  /// destructive — the worst outcome of a stray swipe is a like that a second
  /// swipe undoes — and because 40% of a phone's width is most of the screen,
  /// which turns a flick into a drag. Above the ~0.2 where a hurried scroll
  /// that wanders sideways would start firing actions nobody asked for.
  static const double _swipeThreshold = 0.28;

  /// Whether this row answers a swipe at all.
  ///
  /// Phone only, and only where there is something for a direction to do. The
  /// second half of that is not a micro-optimisation: the queue sheet already
  /// wraps this row in its own [Dismissible] for swipe-to-remove, and two
  /// nested dismissibles means the inner one swallows every horizontal drag and
  /// the queue quietly stops being able to remove anything. The queue passes
  /// neither [MusicTrackRow.onToggleLike] nor [MusicTrackRow.onMore] — its
  /// heart lives in the trailing slot so the drag handle can keep the trailing
  /// edge — so it falls out of this test rather than having to be special-cased
  /// by name. Anything that later wants both a queue-style dismissible and
  /// these gestures has to choose, and should choose here.
  bool get _swipeable =>
      AppTouch.isPhone &&
      (widget.onToggleLike != null || widget.onMore != null);

  /// Which way, given what this row was handed.
  ///
  /// [DismissDirection.horizontal] only when both actions exist; otherwise the
  /// one direction that leads somewhere. A row that springs back from a swipe
  /// which does nothing teaches people the gesture is broken, which is worse
  /// than a row that simply doesn't move.
  DismissDirection get _swipeDirection {
    if (widget.onMore == null) return DismissDirection.startToEnd;
    if (widget.onToggleLike == null) return DismissDirection.endToStart;
    return DismissDirection.horizontal;
  }

  /// The height every song row on a phone is drawn at.
  ///
  /// The 44pt sleeve inside the row's own 8pt padding — the 60 the library has
  /// always been, which already clears both platform minimums, so this is a
  /// floor rather than a change. Stated through [AppTouch.rowMinHeight] rather
  /// than as the number 60 so that a row with no artwork — an album page, where
  /// twelve identical covers would be noise — comes out the same height as one
  /// with it, instead of being the one list in the product where the rows are
  /// eight points shorter than everywhere else.
  static double get _phoneRowHeight =>
      AppTouch.rowMinHeight(AppSizes.rowArtwork + AppSpace.xs * 2);

  /// The row's vertical padding, measured from whichever is taller.
  ///
  /// On Android the controls are 48 and the sleeve beside them is 44, so 8pt of
  /// padding above and below the *taller* of the two would make every row in
  /// the library 64 — four points a row bought for a hit area that already fit
  /// inside the 60. The padding gives those four points back instead. iOS asks
  /// for 44, which is exactly the sleeve, so nothing there moves; neither does
  /// the desktop, which never enters this branch.
  static double get _verticalPad {
    if (!AppTouch.isPhone) return AppSpace.xs;
    return ((_phoneRowHeight - AppTouch.minTarget) / 2).clamp(0.0, AppSpace.xs);
  }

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
    var primary = poster?.ink ?? music.textPrimary;
    var secondary = poster?.inkSoft ?? music.textSecondary;
    var faint = poster == null
        ? music.textDisabled
        : poster.ink.withValues(alpha: 0.45);

    // An unplayable row is drawn one step quieter than everything around it,
    // in the same ink rather than a second colour. The product spends its one
    // hue on playback; painting "you cannot play this" in a caution colour
    // would put an alarm on a row that has not failed at all — the music is
    // fine, it is simply somewhere else. Value, not hue, is what separates the
    // two, which is also what keeps it readable for anyone who cannot tell the
    // hues apart (§50) — and the row still carries the word in its semantics
    // and in its trailing mark, so colour is never the only signal.
    if (widget.dimmed) {
      primary = poster == null ? music.textDisabled : poster.ink.withValues(alpha: 0.45);
      secondary = poster == null
          ? music.textDisabled
          : poster.ink.withValues(alpha: 0.35);
      faint = poster == null
          ? music.textDisabled
          : poster.ink.withValues(alpha: 0.28);
    }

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
    // Built per interaction state rather than once, because the index column
    // inside it turns into a play glyph under a pointer. [Pressable] owns both
    // states now, so the one thing that reads them is handed them.
    Widget body(bool hovered) => Semantics(
      button: widget.onTap != null,
      selected: widget.isCurrent,
      // The state is spoken as well as drawn. A reader who is told "Squabble
      // Up, Kendrick Lamar" and then hears nothing when they press it has been
      // given none of what the grey type gives everybody else (§50).
      label: widget.dimmed
          ? joinParts([
              track.title,
              track.artist,
              if (track.explicit) 'Explicit',
              widget.dimmedLabel ?? Availability.offline,
            ], separator: ', ')
          : joinParts([
              track.title,
              track.artist,
              if (track.explicit) 'Explicit',
            ], separator: ', '),
      onTap: widget.onTap,
      // Spoken, because on a phone the ellipsis is no longer drawn and a
      // swipe is not a thing a screen reader can perform. Without this the
      // actions menu would be reachable by every phone user except the ones
      // using the accessibility tools, which is the exact inversion of who
      // needs a second route to it. Left off the desktop, where the button is
      // still there with a node of its own and adding a second announcement
      // for the same menu would only make the row more tiring to hear.
      onLongPress: _swipeable ? widget.onMore : null,
      excludeSemantics: true,
      child: Row(
        children: [
          if (widget.index != null)
            _leadingIndex(
              hovered: hovered,
              number: primary,
              idle: faint,
              current: current,
            ),
          if (widget.showArtwork) ...[
            _RowHotspot(
              onTap: widget.onArtworkTap,
              semanticLabel: 'Go to album, ${track.album}',
              child: Opacity(
                // The cover is the loudest thing in the row and would otherwise
                // shout over type that has just been stepped back — a full
                // strength sleeve beside grey text reads as a row that is
                // simply badly set rather than one that is unavailable.
                opacity: widget.dimmed ? 0.4 : 1,
                child: MusicArtwork(
                  size: AppSizes.rowArtwork,
                  shape: ArtworkShape.album,
                  path: track.artworkPath,
                  label: track.album,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        track.title,
                        style: AppType.title.copyWith(color: titleColor),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    // Beside the title rather than on the second line, because
                    // it is the one thing that distinguishes two rows a service
                    // publishes with identical text. A clean and an explicit
                    // cut of the same song are two recordings with two ids, and
                    // both are listed — without this they are a duplicate the
                    // app appears to have drawn twice.
                    if (track.explicit) ...[
                      const SizedBox(width: AppSpace.xs),
                      _ExplicitMark(color: faint),
                    ],
                  ],
                ),
                _RowHotspot(
                  // Whether the second line leads somewhere is the caller's
                  // decision, not something inferred from whether it supplied
                  // the text.
                  //
                  // This used to be `subtitle == null ? onArtistTap : null`,
                  // on the reasoning that a caller writing its own second line
                  // is not necessarily naming an artist. True in general — and
                  // it silently disabled artist navigation across the whole
                  // phone the moment rows began naming their source, because
                  // the composed line is "Kendrick Lamar · Studio PC", which
                  // does still start with the artist. A caller whose subtitle
                  // is not an artist passes null instead, which is the same
                  // decision made where the answer is actually known.
                  onTap: widget.onArtistTap,
                  semanticLabel: joinParts(
                    ['Go to artist', track.artist],
                    separator: ', ',
                  ),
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
          //
          // It stays inside this node, unlike the trailing slot below, because
          // it is decoration for a fact the node already states: `selected` is
          // what tells a reader this is the song that is playing, and a second
          // announcement for the same thing would only make the row longer to
          // hear.
          if (widget.isCurrent) ...[
            const SizedBox(width: AppSpace.xs),
            EqualizerGlyph(animating: widget.isPlaying, color: current),
          ],
        ],
      ),
    );

    // Hover *and* press, from the one primitive the whole product now uses.
    //
    // This was a `MouseRegion` over a `GestureDetector` over an
    // `AnimatedContainer` whose colour was driven by a `_hovered` bool and by
    // nothing else — which is to say that on the device most of this app's
    // listening happens on, tapping a song drew nothing at all until the audio
    // engine got round to making a sound, and people tapped it again. The press
    // state is the fix and [Pressable] is where it lives, because the same
    // omission was repeated at fifty-odd other rows, tiles and headings.
    final row = Pressable.builder(
      onTap: widget.onTap,
      onSecondaryTap: widget.onContextMenu,
      onLongPress: widget.onMore,
      // The tap that starts a song is now confirmed physically, as the heart
      // and the overflow menu beside it already were. A phone player is used
      // without being looked at, and the row was the one control in it that
      // said nothing back.
      padding: EdgeInsets.symmetric(
        horizontal: AppSpace.xs,
        vertical: _verticalPad,
      ),
      // The canvas washes are white films, which on a light poster field are
      // invisible and on a yellow one are a pale smear. Inside a poster the row
      // lifts with the field's own ink instead, at the same two strengths the
      // ground's own overlays step through.
      hoverColor: poster?.ink.withValues(alpha: 0.08),
      pressColor: poster?.ink.withValues(alpha: 0.16),
      builder: (context, state) => Row(
        children: [
          Expanded(child: body(state.hovered)),

          // Outside [body], and that is the whole point of it being here
          // rather than in the row above.
          //
          // The trailing slot is where a song's *state* lives — on this
          // phone, streaming, coming down now, or on a library that is
          // asleep — and on the phone it is also where the download button
          // lives. Inside `body` it was a descendant of an
          // `excludeSemantics` node, so every one of those words was
          // dropped and the button did not exist to assistive technology
          // at all: the one control in the row that a screen reader could
          // neither hear nor press. The like and overflow buttons were
          // moved out for exactly this reason and this slot was left
          // behind, which is the kind of omission that only shows up when
          // something asks the row what it says out loud.
          if (widget.trailing != null) ...[
            const SizedBox(width: AppSpace.sm),
            widget.trailing!,
          ],

          // The heart sits between the song and the overflow, and that
          // order is the argument for having it at all. To its left is what
          // the song *is*; to its right is everything that can be done to
          // it. A like is neither: it is the one thing a person says about
          // a song, so it stands at the boundary — the last piece of the
          // record, and the first of the controls.
          if (widget.onToggleLike != null) ...[
            const SizedBox(width: AppSpace.xxs),
            LikeButton.track(
              liked: widget.liked,
              onPressed: widget.onToggleLike!,
              semanticLabel: 'Like',
              // Full-strength ink filled, the stepped-back ink hollow — the
              // same pair the row already uses for its title and its artist
              // line, and never the accent. The accent means "this is the
              // live thing" and belongs to the record that is playing; a
              // like is a fact about a song that holds whether or not it is
              // playing, and painting it accent would put two unrelated
              // meanings on one colour.
              color: primary,
              dimColor: secondary,
            ),
          ],

          // A pointer control, and only a pointer control.
          //
          // Its visibility used to read `hovered || !_hasPointer(context)`
          // — an affordance revealed by a hover, plus an escape hatch for
          // devices that cannot hover. On a phone a hover can never
          // happen, so the whole expression collapsed to "always
          // shown" and the row carried a permanently lit ellipsis whose
          // stated reason was a hover test it could never pass. That
          // observation is also what this row's press state came out of:
          // the same sentence was true of the row's own background, and
          // there it was not paid down by anything at all. Now that
          // the row grows its controls to 48 on Android, keeping it would
          // have meant four trailing targets — sync, duration, heart,
          // ellipsis — eating about 160 points of a 390 point screen, to
          // reach a menu the swipe and the long press both already open.
          //
          // So on a phone it is not drawn, and the gesture is the
          // affordance. That is the one real cost of this change: a swipe
          // is invisible until it is discovered. It is paid down by the
          // long press this row has always had, by the spoken action on the
          // body node above, and by the fact that everything urgent in that
          // menu — like, download — has a target on the row already.
          //
          // The desktop expression is left exactly as it was, including the
          // `!_hasPointer` half, which still does real work there: a
          // Windows window dragged narrower than 600 points keeps its
          // ellipses on rather than losing them to a heuristic.
          if (widget.onMore != null && !AppTouch.isPhone) ...[
            const SizedBox(width: AppSpace.xxs),
            _MoreButton(
              onPressed: widget.onMore!,
              color: secondary,
              visible: state.hovered || !_hasPointer(context),
            ),
          ],
        ],
      ),
    );

    // Every phone row is [_phoneRowHeight], including the ones with no artwork
    // to make them that tall. See that getter for why it is a floor and not an
    // inflation.
    final sized = AppTouch.isPhone
        ? ConstrainedBox(
            constraints: BoxConstraints(minHeight: _phoneRowHeight),
            child: row,
          )
        : row;

    if (!_swipeable) return sized;

    // Right for the heart, left for the menu, and neither of them destructive.
    //
    // The directions are not arbitrary. Swiping *with* the reading direction is
    // the affirmative gesture on both platforms — mail marks as read, messages
    // pins — and a like is the only affirmative thing there is to say about a
    // song. The trailing edge is where a list keeps its "everything else", and
    // it is where the queue sheet already put its own swipe, so the two
    // gestures in the product agree about which end is which.
    //
    // Add-to-queue was the other candidate for the trailing edge and lost on
    // reach: it would have to arrive as a third callback on a component that
    // has been kept clear of the player, and it is one line inside the menu
    // this already opens.
    //
    // [Dismissible] with a [confirmDismiss] that answers false, rather than a
    // hand-written slidable, because there is no slidable package in the
    // pubspec and this app does not add a dependency for a gesture Flutter
    // ships. Answering false is what makes it a swipe *action* rather than a
    // dismissal: the row runs the action and springs back, because a song that
    // vanished from the library because it was liked would be a lie about what
    // just happened.
    return Dismissible(
      key: ValueKey('swipe-${track.id}'),
      direction: _swipeDirection,
      dismissThresholds: const {
        DismissDirection.startToEnd: _swipeThreshold,
        DismissDirection.endToStart: _swipeThreshold,
      },
      // Whichever action exists is the primary background, because
      // [Dismissible] asserts a secondary background is never given without a
      // primary one and falls back to the primary for both directions. With
      // only one of the two wired, [_swipeDirection] has already narrowed the
      // gesture to the single direction that background belongs to.
      background: _likeAction() ?? _moreAction(),
      secondaryBackground: widget.onToggleLike == null ? null : _moreAction(),
      // The tick that says the swipe has armed, fired the instant the row
      // crosses the threshold rather than on release. It is the only feedback
      // there is for "let go now and this will happen", and it is deliberately
      // the lightest of the three: the action's own haptic — a selection click
      // for the like, a medium impact for the menu — follows on release from
      // the callbacks themselves, so the two are felt as an arm-then-confirm
      // pair rather than as one buzz repeated.
      onUpdate: (details) {
        if (details.reached && !details.previousReached) Haptics.tap();
      },
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          widget.onToggleLike?.call();
        } else {
          widget.onMore?.call();
        }
        return false;
      },
      child: sized,
    );
  }

  Widget? _likeAction() {
    if (widget.onToggleLike == null) return null;
    return _SwipeAction(
      icon: widget.liked
          ? Icons.favorite_rounded
          : Icons.favorite_border_rounded,
      // What the swipe will do, not what the song currently is. A background
      // reading "Liked" under a song that is about to be unliked is the label
      // describing the state it is leaving.
      label: widget.liked ? 'Unlike' : 'Like',
      alignment: Alignment.centerLeft,
    );
  }

  Widget? _moreAction() {
    if (widget.onMore == null) return null;
    return const _SwipeAction(
      icon: Icons.more_horiz_rounded,
      label: 'Actions',
      alignment: Alignment.centerRight,
    );
  }

  /// The index column, which becomes a play button under the pointer.
  ///
  /// This swap is the main way a song is started with a mouse, and it is worth
  /// the width it costs: without it, starting a track on the desktop means
  /// finding a row's overflow menu.
  Widget _leadingIndex({
    required bool hovered,
    required Color number,
    required Color idle,
    required Color current,
  }) {
    final showPlay = hovered && widget.onTap != null;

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

  /// Whether the window is wide enough to assume a hover will happen in it.
  ///
  /// Only ever consulted off a phone now — [AppTouch.isPhone] answers the
  /// device question properly, and does it without waiting for a pointer event
  /// that arrives too late to decide whether to reserve the space. What is left
  /// here is the narrow-window case on the desktop, where a hover-revealed
  /// ellipsis in a 500-point window is a control with almost nowhere to hover
  /// that isn't already the row. Kept exactly as it was, because the desktop
  /// build is finished.
  static bool _hasPointer(BuildContext context) {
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

  /// Whether the controller should be running at all.
  ///
  /// Reduce-motion is asked here and not only at paint time, which is the same
  /// correction [VinylDisc] already carries and for the same reason. Declining
  /// to *use* a running controller is not the same as not running one: the
  /// ticker still fires every frame, and a ticker that fires every frame holds
  /// the engine in continuous-frame mode. On a device with animations turned
  /// off this glyph was driving nothing, sixty times a second, for as long as
  /// any list with a playing song in it was on screen.
  bool _wants(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return widget.animating && !reduceMotion;
  }

  void _sync() {
    if (!mounted) return;
    final wants = _wants(context);
    if (wants == _controller.isAnimating) return;
    if (wants) {
      _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Covers the first frame and any later change to the accessibility setting.
    _sync();
  }

  @override
  void didUpdateWidget(EqualizerGlyph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animating != oldWidget.animating) _sync();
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

    return RepaintBoundary(
      // The one thing in a song row that moves, given a layer of its own.
      //
      // Without this the bars' repaint escapes upwards to the nearest boundary,
      // and inside a scrolling list that is the list — so three fourteen-pixel
      // rectangles changing height were re-rasterising a screenful of artwork
      // and type, every frame, for the entire time something was playing. It is
      // the cheapest possible boundary to add and the largest area it can
      // possibly save.
      child: SizedBox(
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

/// The overflow affordance on a row.
///
/// Built only under a pointer — see the row's own reasoning where it is placed
/// — but sized through [AppTouch.minTarget] rather than the 32 it used to hard
/// code, so that the day something does draw it on a phone it arrives at thumb
/// size instead of quietly reintroducing an 18pt glyph in a box a third too
/// small. On the desktop that constant *is* 32, so this is the same button.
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
              width: AppTouch.minTarget,
              height: AppTouch.minTarget,
              child: Icon(Icons.more_horiz_rounded, size: 18, color: color),
            ),
          ),
        ),
      ),
    );
  }
}

/// What is revealed behind a row being swiped.
///
/// A surface value and a word, in the same language the queue sheet's own swipe
/// already speaks: a glyph, a label, and no block of colour behind either. The
/// label is the point — a bare heart sliding out from under a row is a shape
/// somebody has to guess at, and the whole reason for the gesture is that it
/// stands in for a button whose meaning was legible without being learned.
///
/// Poster-aware, because these rows appear on album and artist pages where the
/// ground's own greys are invisible against the record's colour. Inside one it
/// is drawn as a wash of the field's own ink, which is what every other lifted
/// surface on those pages does.
class _SwipeAction extends StatelessWidget {
  const _SwipeAction({
    required this.icon,
    required this.label,
    required this.alignment,
  });

  final IconData icon;
  final String label;

  /// Which edge the action sits against — the edge the swipe came *from*, so
  /// the label appears out of the same side the thumb started on.
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final poster = PosterSurface.maybeOf(context);
    final music = context.music;
    final ink = poster?.ink ?? music.textPrimary;

    return Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      decoration: BoxDecoration(
        color: poster == null
            ? music.surfaceRaised
            : poster.ink.withValues(alpha: 0.12),
        // The same corner the row itself is drawn with, so the reveal reads as
        // something behind the row rather than as a second rectangle.
        borderRadius: AppRadii.allSmall,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: ink),
          const SizedBox(width: AppSpace.xs),
          Text(label, style: AppType.control.copyWith(color: ink)),
        ],
      ),
    );
  }
}

/// The mark that says a recording is the explicit one.
///
/// A letter in a box, which is the convention every music service already uses
/// and therefore the one thing here nobody has to learn. It is drawn in the
/// row's own faint ink rather than in a colour of its own: this is a label on
/// a recording, not a warning about it, and a red badge would be the interface
/// having an opinion about somebody's music.
///
/// Deliberately not a filter and deliberately not hidden behind a setting. Both
/// cuts of a song are real and both are listed; this only says which is which.
class _ExplicitMark extends StatelessWidget {
  const _ExplicitMark({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 14,
        height: 14,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          'E',
          // Sized here rather than taken from a token. Every scale in [AppType]
          // is meant to be read as language; this is a glyph in a 14-pixel box
          // and the box is what it has to fit.
          style: TextStyle(
            color: color,
            fontSize: 9,
            height: 1,
            fontWeight: FontWeight.w700,
            letterSpacing: 0,
          ),
        ),
      );
}
