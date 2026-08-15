import 'package:material_ui/material_ui.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../library/like_actions.dart';
import '../player/play_actions.dart';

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
      const empty = EmptyState(
        headline: 'NO ALBUMS\nYET.',
        message: "Albums are grouped automatically from your songs' tags.",
      );
      return embedded ? empty : const SafeArea(child: empty);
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
            listBottomPadding(context, extra: AppSizes.miniPlayerHeight).bottom,
          ),
          sliver: EditorialGrid(
            itemCount: albums.length,
            itemBuilder: (context, index, width) {
              final album = albums[index];
              return AlbumTile(
                album: album,
                width: width,
                onTap: () => AppNavigator.openAlbum(context, album),
                onPlay: () =>
                    playAndShow(context, album.tracks, queueTitle: album.name),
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
              style: AppType.heroFor(width * _oversize).copyWith(
                color: PosterSurface.inkOf(context),
              ),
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
/// The rhythm has five steps and the page has two to six columns: five shares
/// no factor with any of them, so the pattern never falls into step with the
/// column count and draws a stripe of identical sizes down the page.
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

  static const _rhythm = <double>[1.0, 0.58, 0.72, 0.62, 0.86];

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
        final columns = (Layout.gridColumns(width) - 1).clamp(2, 6);
        final column = (width - spacing * (columns - 1)) / columns;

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
              column * _rhythm[index % _rhythm.length],
            ),
          ),
        );
      },
    );
  }
}
