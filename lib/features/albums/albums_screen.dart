import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../library/like_actions.dart';
import '../player/play_actions.dart';
import '../setup/setup_screen.dart';

/// Every album, laid out as a spread rather than as a grid.
///
/// This page shows hundreds of records, so no single one of them gets to
/// colour it — the poster register here is carried by scale and composition on
/// the bare canvas instead: a masthead set far above the page's own type ramp,
/// and covers at several sizes that offset one another down the page.
///
/// That is the reason this screen survives the light ground unchanged while an
/// album page has to think about it. Nothing here is holding a colour: the
/// masthead reads [PosterSurface.inkOf], which is the ground's own primary ink
/// when there is no poster above it, and everything else is artwork.
class AlbumsScreen extends StatelessWidget {
  const AlbumsScreen({super.key, this.embedded = false});

  /// True when hosted inside the phone's Library tab, which supplies its own
  /// page heading.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    // Only the derived list. It is replaced wholesale when the library
    // reloads and left alone when a song is played, so playback no longer
    // rebuilds a grid of several hundred covers.
    final albums = context.select<LibraryStore, List<Album>>((s) => s.albums);
    final gutter = Layout.gutter(Layout.of(context));

    if (albums.isEmpty) {
      // A stranger reaches this before any music exists, so it is a
      // first-session screen rather than an edge case. The old copy explained
      // where albums come from and then stopped, which left somebody holding a
      // fact and no way to act on it.
      final empty = NoMusicYet(
        headline: 'NO ALBUMS\nYET.',
        message:
            'Albums group themselves out of your songs, so a record '
            'appears here as soon as its music does. None has arrived yet.',
      );
      return embedded ? empty : SafeArea(child: empty);
    }

    final view = CustomScrollView(
      slivers: [
        if (!embedded)
          SliverToBoxAdapter(
            child: EditorialMasthead(title: 'Albums', count: albums.length),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            0,
            gutter,
            listBottomPadding(context).bottom,
          ),
          sliver: EditorialGrid(
            itemCount: albums.length,
            itemBuilder: (context, index, width) {
              final album = albums[index];
              return AlbumTile(
                album: album,
                width: width,
                onTap: () => AppNavigator.openAlbum(context, album),
                onPlay: () => playAndShow(
                  context,
                  album.tracks,
                  queueTitle: album.displayName,
                ),
                like: AlbumLikeButton(album: album),
              );
            },
          ),
        ),
      ],
    );

    return embedded ? view : SafeArea(bottom: false, child: view);
  }
}

/// What a derived listing says when the library behind it is empty.
///
/// Albums and artists are not collections anybody fills. Both are grouped out
/// of the songs already in the library, which means the only thing that can be
/// done about an empty one is to go and get some music — and that is the
/// sentence these two screens were missing. Shared between them for the same
/// reason [EditorialGrid] is: they are meant to read as a pair, and two copies
/// of one sentence drift apart.
///
/// ## Why the action depends on the role
///
/// "Where does music come from" has two genuinely different answers here, and
/// neither works on the other machine. A phone reaches music through Explore,
/// which needs nothing paired and nothing installed; a computer reaches it by
/// being pointed at its own disks, which is what the setup flow does. Sending
/// somebody to a phone tab from a Windows window would select whichever sidebar
/// destination happened to share that index, and offering a disk sweep on a
/// phone would offer something the phone cannot do. So the role picks, exactly
/// as it does for Home's own empty state.
class NoMusicYet extends StatelessWidget {
  const NoMusicYet({required this.headline, required this.message, super.key});

  /// Stacked across lines by the copy itself, house style.
  final String headline;

  final String message;

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.read<AppRole>().isDesktop;

    return EmptyState(
      headline: headline,
      message: message,
      // The computer's wording is Home's, deliberately word for word: the two
      // pages are offering the same errand and a person who has read one of
      // them should recognise the other.
      actionLabel: isDesktop ? 'Find my music' : 'Find music',
      onAction: isDesktop
          ? () => unawaited(openSetup(context))
          : () => ShellNavigation.goToTab(ShellNavigation.exploreTab),
    );
  }
}

/// The word at the top of a listing, set as large as the page will bear.
///
/// The size deliberately overshoots the page's own hero ramp: [AppType.heroFor]
/// answers the size a heading should be for a column of that width, and a
/// masthead is not a heading — it is the largest thing on the page and it is
/// meant to feel one size too big. Passing the ramp a wider notional column is
/// how that is asked for in the type system's own vocabulary rather than by
/// writing a font size into a screen.
///
/// [BleedHeadline] rather than [Text] so a long word crops at the edge instead
/// of shrinking; the whole string stays in semantics either way.
class EditorialMasthead extends StatelessWidget {
  const EditorialMasthead({
    required this.title,
    required this.count,
    super.key,
  });

  final String title;

  /// How many records are below. Set as a small superscript beside the word,
  /// which is the magazine form of a count and costs no second line.
  final int count;

  /// One step up the ramp, near enough.
  static const _oversize = 1.8;

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final width = MediaQuery.sizeOf(context).width;

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpace.xl, gutter, AppSpace.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: BleedHeadline(
              title,
              maxLines: 1,
              style: AppType.heroFor(
                width * _oversize,
              ).copyWith(color: PosterSurface.inkOf(context)),
            ),
          ),
          const SizedBox(width: AppSpace.xs),
          Padding(
            // Raised to sit against the cap line of the masthead, which is what
            // makes it read as a superscript rather than as a second word.
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Semantics(
              label: '$count ${title.toLowerCase()}',
              excludeSemantics: true,
              child: UtilityLabel('$count'),
            ),
          ),
        ],
      ),
    );
  }
}

/// A lazy, deliberately uneven grid of artwork.
///
/// Equal tiles in equal rows is the dashboard reflex, and it is what a library
/// of a thousand covers looks like when nobody has decided which of them
/// matters. This keeps every column the same width — the page still has a
/// structure — and varies how much of that column each cover fills, on a short
/// repeating rhythm. A masonry sliver then packs each tile into whichever
/// column is currently shortest, so a large cover ends up beside two small ones
/// and the rows stop lining up, which is the whole effect.
///
/// The rhythm has five steps against three to six columns, and five shares no
/// factor with three, four or six, so the pattern cannot fall into step with
/// the column count and draw a stripe of identical sizes down the page. It does
/// share one with five columns, and even there the stripe never forms: a
/// masonry sliver hands each tile to whichever column is currently shortest, so
/// which column an index lands in is not fixed the way it is in a plain grid.
///
/// Two columns is the exception and it is a phone, where the rhythm is switched
/// off — see [EditorialGrid._rhythm] for the arithmetic that draws that line
/// and why the desktop keeps the rhythm at every width it can be dragged to.
///
/// Lazy, like every other list in the product (§11) — the masonry sliver builds
/// only the tiles the viewport can see.
class EditorialGrid extends StatelessWidget {
  const EditorialGrid({
    required this.itemCount,
    required this.itemBuilder,
    this.alignment = Alignment.topLeft,
    super.key,
  });

  final int itemCount;

  /// Handed the width its artwork should be drawn at, which is a fraction of
  /// the column rather than the whole of it.
  final Widget Function(BuildContext context, int index, double width)
  itemBuilder;

  /// Where a tile narrower than its column sits in it. Albums hang from the
  /// left like a shelf of records; circles are centred.
  final AlignmentGeometry alignment;

  /// The five steps, and the column counts they are true for.
  ///
  /// A step is a fraction of a column, so what it is *worth* depends entirely
  /// on how wide the column is — and the column count comes from
  /// [Layout.gridColumns], which divides the content width by
  /// [AppSizes.gridMinTile]. That gives every count a guaranteed column: n
  /// columns needs at least `168 * (n + 1)` of width, so the column is at least
  /// `(168 * (n + 1) - 16 * (n - 1)) / n`, which is 213pt at three columns,
  /// 198 at four, 189 at five and 183 at six. Every one of those clears the
  /// 168pt floor the design system declares for a tile, which is what taking
  /// one column fewer than a uniform grid buys.
  ///
  /// The 0.58 step does not clear that floor and is not trying to: solving
  /// `0.58 * column >= 168` wants a 290pt column, wider than any count here
  /// guarantees. [AppSizes.gridMinTile] is the floor for the *column*; the
  /// rhythm then varies tiles inside a column that has already cleared it, and
  /// a 124pt cover beside a 213pt one reads as scale contrast precisely because
  /// the page around it is plainly wide enough to have drawn it large.
  ///
  /// That argument runs out at two columns, and only there. Two is the one
  /// count the clamp hands back rather than the arithmetic: a 390pt phone has
  /// 358pt of content, `floor(358 / 168)` is already 2 before the `- 1`
  /// happens, and `.clamp(2, 6)` puts back the column the subtraction took. The
  /// column is then 171pt on that phone and 156pt on a 360pt Android one —
  /// level with the 168pt floor or under it, not comfortably above it. Scaling
  /// *down* from a column that is itself the smallest a tile may be gives
  /// covers of 99, 123, 106 and 147pt beside a 171pt one, and a cover 41% under
  /// the floor does not read as composition. It reads as a grid that failed to
  /// line up, and on artists it is five different circle diameters doing it.
  /// Phones at two columns get [_flat] instead.
  static const _rhythm = <double>[1.0, 0.58, 0.72, 0.62, 0.86];

  /// One step: every tile is its whole column, so the rows line up.
  ///
  /// Not a gentler rhythm. A pair like 1.0 and 0.86 at two columns was the
  /// obvious middle way and is the worst of the three — a few pixels out looks
  /// like a mistake, where a flat grid looks like a decision and a 1.7:1
  /// contrast looks like a layout. If the unevenness cannot be large enough to
  /// be read as intent, it should not be there at all.
  static const _flat = <double>[1.0];

  /// The column count from which [_rhythm] is composition rather than damage.
  ///
  /// Three, not four: three is the first count [Layout.gridColumns] arrives at
  /// by arithmetic rather than by its clamp, and so the first with a column
  /// guaranteed to be 213pt — 27% of headroom over the floor for the small
  /// steps to spend. Four is not an improvement on that and picking it would be
  /// superstition: the guaranteed column *falls* as the count rises (198 at
  /// four, 183 at six), because what a wider page buys is more columns, not
  /// wider ones. In practice three columns is a small tablet in portrait; a
  /// phone of any size is always two.
  static const _rhythmFromColumns = 3;

  /// Which rhythm this grid gets.
  ///
  /// Gated on the device as well as the count, because the desktop build is
  /// finished: a Windows window dragged narrow enough for two columns keeps
  /// exactly the tiles it has today. Nothing about the desktop is being
  /// defended here beyond that it is not part of this pass — the phone is the
  /// case the rhythm was never sized for, and it is the only one being changed.
  static List<double> _rhythmFor(int columns) {
    if (!AppTouch.isPhone) return _rhythm;
    return columns >= _rhythmFromColumns ? _rhythm : _flat;
  }

  @override
  Widget build(BuildContext context) {
    // A sliver builder rather than [MediaQuery]: on the desktop this grid sits
    // inside a sidebar and a max-width clamp, and the window's width is not the
    // width the covers have.
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        const spacing = AppSpace.md;

        // One column fewer than a uniform grid of the same width would take.
        // The tiles here are not all full width, so matching the uniform count
        // would leave the small ones too small to read a cover from.
        //
        // The subtraction is inert on a phone, and worth knowing before
        // reaching for it as the fix: at 358pt of content the uniform grid is
        // already two columns, so `- 1` asks for one and `.clamp(2, 6)` gives
        // the two back. The phone is at two columns because two is all that
        // fits — the rhythm on top of them is the part that was wrong.
        final columns = (Layout.gridColumns(width) - 1).clamp(2, 6);
        final column = (width - spacing * (columns - 1)) / columns;
        final rhythm = _rhythmFor(columns);

        return SliverMasonryGrid.count(
          crossAxisCount: columns,
          crossAxisSpacing: spacing,
          mainAxisSpacing: AppSpace.xl,
          childCount: itemCount,
          itemBuilder: (context, index) => Align(
            alignment: alignment,
            child: itemBuilder(
              context,
              index,
              column * rhythm[index % rhythm.length],
            ),
          ),
        );
      },
    );
  }
}
