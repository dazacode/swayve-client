import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import '../albums/albums_screen.dart';
import '../artists/artists_screen.dart';
import '../sync/manual_download_intro.dart';
import '../sync/sync_status_chip.dart';
import 'songs_screen.dart';

/// The phone's Library tab: songs, albums and artists behind one masthead, so
/// the tab bar stays at three items.
///
/// Editorial register. The section names *are* the page's headline — set at
/// hero scale, uncropped, under whatever selects them.
///
/// ## Why the masthead stopped being the control
///
/// This screen used to say, in as many words, that "a pill segmented control
/// would say the same thing in a tenth of the space and read like a settings
/// screen", and it drew the three sections as [PosterTabs]: hero type, left
/// gutter only, the word you are not on cut by the right edge. On the desktop
/// that judgement is still right and is still what runs. A pointer lands where
/// it is aimed, the window is wide enough to show all three words at once, and
/// the crop is a composition rather than a promise — nothing about it is
/// pretending to be a gesture.
///
/// On a phone the same drawing was three separate problems.
///
/// * **The crop advertised a swipe that did not exist.** [PosterTabs] is a
///   `SingleChildScrollView` of tap targets with no controller, no snapping and
///   no link between where it is scrolled and what is selected. Dragging the
///   strip selected nothing; selecting scrolled nothing. A half-visible word at
///   the screen edge is the strongest "swipe here" an interface has, and this
///   one was decorative.
/// * **It was a Metro pivot.** Oversized words in a row, the next one bleeding
///   off the edge, is the Windows Phone pivot control — an idiom that reads as
///   another platform's furniture on both iOS and Android, and one neither
///   platform's users have been taught to drag.
/// * **It cost the fold.** At [AppType.heroFor] on a phone that is 44px at
///   weight 900, and directly beneath it the songs list drew its genre strip
///   through the same widget at display scale. Two stacked mastheads took
///   roughly 200pt above any music.
///
/// So on phones the *selecting* is handed to the platform's own segmented
/// control — Apple's sliding segments, Material's `SegmentedButton`, via
/// [AdaptiveSegmentedControl] — and the editorial type stays, underneath it,
/// showing only the section you are actually on and no longer clipped. A
/// native control selects; editorial type introduces. Neither is asked to be
/// the other, which is what the old masthead was doing badly.
///
/// The swipe the crop used to imply is now real (see `_settleSwipe`), so the
/// gesture and the control agree in both directions.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, this.pushed = false});

  /// True when the library has been pushed onto a stack rather than reached
  /// from its own tab — the one case where it needs a way back, because the tab
  /// bar is not what put you here.
  final bool pushed;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  static const _labels = ['Songs', 'Albums', 'Artists'];

  int _segment = 0;

  /// Which segments have ever been looked at.
  ///
  /// An [IndexedStack] builds every child it is given, so all three listings —
  /// a table of every song, a grid of every album, a grid of every artist —
  /// used to be constructed before the first frame of a tab showing one of
  /// them. Building them on first visit and keeping them afterwards costs one
  /// frame the first time each is opened and preserves every scroll position
  /// from then on, which is the half of [IndexedStack] worth having.
  final Set<int> _visited = {0};

  /// Whether this phone is owed the one-time explanation of how to download
  /// music by hand.
  ///
  /// Asked once, on the way in, rather than on every build: it is a fact about
  /// the database that nothing but this screen can change, and re-reading it as
  /// the library scrolls would be a query per frame for an answer that cannot
  /// have moved. It is only settled when somebody dismisses the card, so an
  /// explanation that was never actually looked at is still waiting next time.
  late bool _showIntro = ManualDownloadIntro.isOwed(context.read<AppDatabase>());

  void _dismissIntro() {
    ManualDownloadIntro.settle(context.read<AppDatabase>());
    setState(() => _showIntro = false);
  }

  void _select(int next) {
    if (next == _segment) return;
    setState(() {
      _segment = next;
      _visited.add(next);
    });
  }

  // ------------------------------------------------------------------- swipe
  //
  // The sections are swipeable on a phone, which is the gesture the old
  // cropped masthead spent its composition advertising and never had.
  //
  // ## Why this is a drag on the [IndexedStack] and not a `PageView`
  //
  // A `PageView` is the obvious answer and it is the wrong one *here*, for the
  // same reason [_visited] exists. A plain `PageView` builds all three
  // listings — every song, every album, every artist — before the first frame
  // of whichever one you asked for, which is precisely what this screen was
  // changed to stop doing. `PageView.builder` fixes the building and breaks
  // the other half: it disposes the pages either side of the current one, so
  // every scroll position in the library is thrown away on each swipe. Keeping
  // them would mean `AutomaticKeepAliveClientMixin` inside all three listing
  // screens, and those are three other screens with their own reasons for
  // being shaped the way they are.
  //
  // A drag over the stack keeps both properties for about twenty lines: the
  // laziness is untouched, every scroll position survives, the desktop path is
  // byte-for-byte the one that shipped, and the arrival is the same instant
  // switch a tap on the control already produced. What is given up is the
  // page following the finger — the content cuts rather than sliding — which
  // is a real loss and a smaller one than a library that forgets where you
  // were every time you look at the albums.
  //
  // The recogniser lives above three vertical lists, and a vertical
  // `Scrollable` only ever claims vertical drags, so the two do not compete.

  /// How far this drag has travelled, so a slow deliberate drag commits too.
  double _dragDx = 0;

  /// A flick, in logical pixels per second.
  static const _flingVelocity = 320.0;

  /// How much of the width a drag has to cross to count without a flick.
  static const _commitFraction = 0.25;

  void _settleSwipe(DragEndDetails details) {
    final travelled = _dragDx;
    _dragDx = 0;

    final velocity = details.primaryVelocity ?? 0;
    final flung = velocity.abs() >= _flingVelocity;
    final dragged =
        travelled.abs() >= MediaQuery.sizeOf(context).width * _commitFraction;
    if (!flung && !dragged) return;

    // A flick decides on its own direction rather than on where the finger
    // ended up: a fast flick that starts left and finishes slightly right of
    // where it began is still a flick left.
    final backwards = flung ? velocity > 0 : travelled > 0;
    final next = _segment + (backwards ? -1 : 1);
    if (next < 0 || next >= _labels.length) return;

    // Fired here rather than in [_select] because the segmented control
    // already buzzes for its own taps, and one gesture must not produce two.
    Haptics.toggle();
    _select(next);
  }

  @override
  Widget build(BuildContext context) {
    // Four numbers, not the store. Starting a song notifies it and none of
    // these move when it does — so the library no longer rebuilds behind the
    // player. The two collection lengths are re-derived only when the library
    // reloads, so reading them here is the same cost as reading the two counts
    // this already took.
    final (downloaded, total, listed, albumCount, artistCount, liked) =
        context.select<LibraryStore, (int, int, int, int, int, int)>(
      (library) => (
        library.downloadedCount,
        library.trackCount,
        library.visibleCount,
        library.albums.length,
        library.artists.length,
        library.likedCount,
      ),
    );
    final gutter = Layout.gutter(Layout.of(context));
    final pending = total - downloaded;
    final phone = AppTouch.isPhone;

    // What is *listed*, not what the library holds. All three count the same
    // filtered set, so a phone hiding songs it does not have shows a number
    // that agrees with the page behind it. The library's real size has its own
    // line below, as "To sync".
    final counts = [listed, albumCount, artistCount];

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.pushed ? gutter - AppSpace.xs : gutter,
              AppSpace.xs,
              gutter - AppSpace.xs,
              0,
            ),
            child: Row(
              children: [
                if (widget.pushed) ...[
                  TransportButton(
                    icon: AppIcons.back,
                    semanticLabel: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpace.xxs),
                ],
                const Spacer(),
                const SyncStatusChip(),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
            child: const UtilityLabel('Your library'),
          ),
          const SizedBox(height: AppSpace.xs),
          if (phone) ...[
            // Gutters on both sides now, which is the point: there is nothing
            // left to crop. The control is the full width of the column so all
            // three words are legible and each segment is a third of the
            // screen — a target a thumb cannot miss, where the old strip asked
            // it to land on a specific 44px word.
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: AdaptiveSegmentedControl(
                labels: _labels,
                index: _segment,
                onChanged: _select,
              ),
            ),
            const SizedBox(height: AppSpace.md),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              // Cross-faded rather than cut, because the Apple control's thumb
              // slides and a headline that hard-swaps under a sliding thumb
              // reads as two unrelated things happening. Under reduce-motion
              // `AppMotion.of` collapses this to zero and it becomes the cut
              // again, which is correct rather than a special case.
              child: AnimatedSwitcher(
                duration: AppMotion.of(context, AppMotion.fast),
                child: _SectionTitle(
                  // Keyed on the section so the switcher sees a new child; the
                  // count changing on the same section must not restart a fade.
                  key: ValueKey(_segment),
                  label: _labels[_segment],
                  count: counts[_segment],
                ),
              ),
            ),
          ] else
            Padding(
              // No right gutter, deliberately. On the desktop the section you
              // are not on is meant to be cut by the edge of the window: that
              // crop is the composition, and closing it up would turn a
              // masthead back into a tidy little control. See the note on the
              // class for why the same crop is wrong under a thumb.
              padding: EdgeInsets.only(left: gutter),
              child: PosterTabs(
                labels: _labels,
                index: _segment,
                onChanged: _select,
                // The section names are this page's headline, so they take the
                // hero ramp rather than the display one — the masthead is the
                // composition, not a control sitting above it.
                style: AppType.heroFor(MediaQuery.sizeOf(context).width),
                // Superscript figures beside each word, which is where the size
                // of a collection belongs on a page like this. It also frees the
                // line below to say only what this phone is actually holding.
                counts: counts,
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.md,
              gutter,
              AppSpace.lg,
            ),
            child: Wrap(
              spacing: AppSpace.lg,
              runSpacing: AppSpace.xs,
              children: [
                // The section's own count now rides on the masthead as a
                // superscript, so this line is left to say only what the phone
                // is holding — which is the thing the masthead cannot.
                UtilityLabel('On device', trailing: '$downloaded'),
                if (pending > 0) UtilityLabel('To sync', trailing: '$pending'),
              ],
            ),
          ),
          // Above the sections rather than beside them, and it is not a fourth
          // tab.
          //
          // Songs, Albums and Artists are three views of the same shelf: every
          // song in the library is in all three, and which one you are on
          // changes only how it has been grouped. Liked songs is not a fourth
          // grouping — it is a smaller collection made of a decision, and
          // setting it in the masthead beside the other three would say it was
          // one, as well as adding a segment that reads as selectable and leads
          // to an empty page for anybody who has never hearted anything.
          //
          // So it sits between the library's own figures and its sections: one
          // saved collection, then the shelves. It is drawn whether or not
          // there is anything in it, because a collection that appears only
          // once you have used it is a collection nobody finds — the empty
          // state behind it is what explains itself.
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              0,
              gutter - AppSpace.xs,
              AppSpace.md,
            ),
            child: _LikedShelf(count: liked),
          ),
          if (_showIntro)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: ManualDownloadIntroCard(onDismiss: _dismissIntro),
            ),
          Expanded(child: _sections(phone)),
        ],
      ),
    );
  }

  /// The three listings, and — on a phone — the drag that moves between them.
  ///
  /// The gesture is left off when this screen has been *pushed*. Pushed, it is
  /// a `CupertinoPageRoute` on Apple (see `mobile_sync_screen`), and that route
  /// puts its own horizontal drag recogniser along the left edge for the back
  /// swipe. Ours would sit deeper in the hit-test path, be entered into the
  /// arena first, and win — so the section swipe would quietly cost the reader
  /// the way back. Between "swipe between sections" and "swipe to go back" on
  /// a screen you arrived at from somewhere else, back wins.
  ///
  /// ## Where it does not fire, and why that is the right way round
  ///
  /// The same arena rule that would have eaten the back swipe applies inside
  /// the songs list: `MusicTrackRow` wraps every phone row in a `Dismissible`
  /// for swipe-to-like and swipe-to-menu, that recogniser is deeper than this
  /// one, and the deeper of two horizontal drags is entered into the arena
  /// first and wins. So a drag that *starts on a song row* likes the song
  /// rather than changing section; on the albums and artists grids, which have
  /// no row gesture, the drag runs everywhere.
  ///
  /// That is not a bug this widget should be routing around. A drag beginning
  /// on an object is about that object — every phone list ever built has
  /// taught that — and a page-level gesture that could reach in and take it
  /// would be the more surprising of the two. Nor is it avoidable by picking a
  /// different mechanism: a `PageView` here would lose to the same
  /// `Dismissible` for the same reason, and a raw `Listener`, which sidesteps
  /// the arena entirely, would fire *as well as* the row — one swipe that both
  /// likes a song and changes section is worse than one that does neither.
  ///
  /// What the reader is left with is the section switcher itself, which is a
  /// third of the screen wide and is *also* draggable on Apple, since a
  /// sliding segmented control's thumb takes a drag as well as a tap.
  Widget _sections(bool phone) {
    final stack = IndexedStack(
      index: _segment,
      children: [
        for (var i = 0; i < _labels.length; i++)
          _visited.contains(i) ? _page(i) : const SizedBox.shrink(),
      ],
    );

    if (!phone || widget.pushed) return stack;

    return GestureDetector(
      // Deliberately *not* opaque: the rows underneath have to keep their own
      // taps and long presses. Deferring to the child still enters this
      // recogniser in the arena, because the hit test that reaches a row also
      // passes through here on the way.
      onHorizontalDragStart: (_) => _dragDx = 0,
      onHorizontalDragUpdate: (details) => _dragDx += details.delta.dx,
      onHorizontalDragEnd: _settleSwipe,
      child: stack,
    );
  }

  static Widget _page(int index) => switch (index) {
        0 => const SongsScreen(embedded: true),
        1 => const AlbumsScreen(embedded: true),
        _ => const ArtistsScreen(embedded: true),
      };
}

/// The section you are on, set as the page's headline.
///
/// This is the half of the old masthead worth keeping. The word is still hero
/// type at full weight and the count is still the raised figure beside it —
/// the superscript is what makes a heading read as editorial rather than as a
/// label with a number stuck on — but there is only ever one word, it is the
/// one you are actually looking at, and no part of it is cut off. Naming the
/// other two sections is now the segmented control's job, and it does it in a
/// line of 14px type instead of in two-thirds of the fold.
///
/// The row fills its width rather than shrink-wrapping. That is for the
/// `AnimatedSwitcher` above it: the default switcher stacks the outgoing and
/// incoming children centred on one another, and three headlines of three
/// different widths would visibly slide sideways as they crossed. Same width
/// for all three, and the centring is a no-op.
class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.label, required this.count, super.key});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final style = AppType.heroFor(MediaQuery.sizeOf(context).width);

    return Semantics(
      header: true,
      label: '$label, $count',
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              label,
              style: style.copyWith(color: music.textPrimary),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpace.xxs),
          Padding(
            // Raised to sit against the cap height rather than the baseline,
            // the same fraction [PosterTabs] uses — a superscript, the way a
            // magazine sets a footnote.
            padding: EdgeInsets.only(top: (style.fontSize ?? 44) * 0.16),
            child: Text(
              '$count',
              style: AppType.utility.copyWith(color: music.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// The way into the liked songs, on the phone.
///
/// Composed as a track row is — a square at the leading edge, two lines beside
/// it, the whole thing one target — so that it reads as a piece of the library
/// rather than as a settings entry. What stands in for the artwork is a filled
/// heart on a raised square: there is no cover to show, and a grid of borrowed
/// covers behind a collection is a picture of four arbitrary records rather
/// than of the collection.
///
/// The heart is the ground's primary ink, not the accent and not red. The
/// accent means "this is the live thing" and is the playing record's own
/// colour, so a heart wearing it would change hue with the music and claim to
/// be playing; red is the product's [MusicTheme.negative], which means
/// something failed. What is left is ink, and ink is right: a like is the
/// strongest thing you have said about a song, and in a product that spends its
/// one colour on playback, strongest means full-strength ink.
class _LikedShelf extends StatelessWidget {
  const _LikedShelf({required this.count});

  final int count;

  static const _tile = AppSizes.rowArtwork;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final subtitle = count == 0
        ? 'Nothing yet'
        : '$count ${count == 1 ? 'song' : 'songs'}';

    void open() => AppNavigator.openLikedSongs(context);

    return Semantics(
      button: true,
      label: 'Liked songs, $subtitle',
      // The node carries the tap itself: excluding the children is what makes
      // this read as one collection rather than as a glyph, a name and a count,
      // and it takes the gesture detector's own action with it.
      onTap: open,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: open,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xs,
          ),
          child: Row(
            children: [
              Container(
                width: _tile,
                height: _tile,
                decoration: BoxDecoration(
                  color: music.surfaceRaised,
                  borderRadius: ArtworkShape.collection.radius(_tile),
                ),
                child: Icon(
                  Icons.favorite_rounded,
                  size: 20,
                  color: music.textPrimary,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Liked songs',
                      style: AppType.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      subtitle,
                      style: AppType.metadata
                          .copyWith(color: music.textSecondary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Icon(AppIcons.forward, size: 20, color: music.textDisabled),
            ],
          ),
        ),
      ),
    );
  }
}
