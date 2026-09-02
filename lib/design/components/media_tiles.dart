import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/collections.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/touch.dart';
import '../theme/music_theme.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'music_artwork.dart';
import 'pressable.dart';

/// An album, as a tile in a grid or a shelf.
///
/// Artwork first and artwork large: the cover is the content, and the label
/// under it is a caption. No card, no border, no shadow — the tile is the image
/// and two lines of type sitting on the canvas.
class AlbumTile extends StatelessWidget {
  const AlbumTile({
    required this.album,
    required this.onTap,
    this.onPlay,
    this.like,
    this.width,
    super.key,
  });

  final Album album;
  final VoidCallback onTap;

  /// Shown as a play button over the cover when a pointer is on it. Omitted on
  /// touch, where there is no hover and the tap already opens the album.
  final VoidCallback? onPlay;

  /// The heart, beside the caption.
  ///
  /// Passed in rather than built here for the reason every component in this
  /// directory is handed its data: a tile that reached into the library store
  /// would be the one widget in the design system that cannot be drawn without
  /// half the app above it, and the gallery could not show one at all.
  final Widget? like;

  /// Fixed width for a shelf. Null lets a grid decide.
  final double? width;

  @override
  Widget build(BuildContext context) {
    final catalog = context.read<PluginCatalog?>();
    final pluginPath = context.select<PluginCatalog?, String?>(
      (catalog) => catalog?.albumArtworkPath(album),
    );
    if (catalog != null) unawaited(catalog.ensureAlbumArtwork(album));
    // A cover, a caption, and one press state shared by both — see [Pressable].
    //
    // The tile is drawn inside the builder rather than beside it because the
    // hover play button is a function of the interaction, and it used to be the
    // *only* thing this tile changed when it was touched. On a phone, where a
    // hover cannot happen and [onPlay] is therefore not passed at all, pressing
    // an album drew nothing whatsoever until the next screen arrived.
    return Pressable.builder(
      onTap: onTap,
      // No wash: this control is a full-bleed piece of artwork, and a film
      // drawn behind an opaque cover is feedback nobody can see. A tile
      // compresses instead, which is the one form of press this design already
      // had — see [Pressable.cardScale].
      overlay: false,
      pressedScale: Pressable.cardScale,
      builder: (context, state) => _build(context, state, pluginPath),
    );
  }

  Widget _build(BuildContext context, PressState state, String? pluginPath) {
    final album = this.album;

    // Two semantic nodes rather than one, and only because of the heart.
    //
    // The tile used to be a single excluded node, which is right for a control
    // that reads as one thing — and it is still what the cover and the caption
    // are. But an excluded node swallows every child's own label and action,
    // and the heart has no other route from a grid of albums: there is no
    // overflow menu on a tile and no long-press behind it. A control that only
    // exists for people who can see it is not a control, so it stands outside
    // the node, exactly as [MusicTrackRow]'s does. Home's recently-added rows
    // reached the same conclusion for the same reason before they were folded
    // into the shared row, which had already settled it.
    //
    // The caption's own text is excluded rather than left to speak, because
    // the node above already reads the album and the artist and a reader
    // hearing both twice is worse than hearing them once.
    final tile = Semantics(
      button: true,
      label: joinParts([album.displayName, album.artist], separator: ', '),
      onTap: onTap,
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.maxWidth;
          return Stack(
            children: [
              MusicArtwork(
                size: size,
                shape: ArtworkShape.album,
                path: pluginPath ?? album.artworkPath,
                label: album.displayName,
              ),
              if (onPlay != null)
                Positioned(
                  right: AppSpace.xs,
                  bottom: AppSpace.xs,
                  child: _HoverPlay(visible: state.hovered, onPressed: onPlay!),
                ),
            ],
          );
        },
      ),
    );

    // Full albums just get the artist; a single or EP says so, since that is
    // the one fact about it the title alone does not carry. Null means the
    // track count cannot be trusted as the whole release — see
    // Album.releaseType — and the honest answer there is no badge at all
    // rather than a specific, possibly wrong one.
    final subtitle = joinParts([
      album.artist,
      if (album.releaseType case final type? when type != ReleaseType.album)
        type.label,
    ]);
    final caption = ExcludeSemantics(
      // A caption that walks in a shelf and holds still in a grid, asked of the
      // shelf itself rather than of any argument to this tile.
      //
      // The distinction is worth drawing — a shelf shows two and a half records
      // at once and a wall of them shows a dozen, and twelve captions sliding
      // at once is an aquarium rather than a page — but a tile cannot tell
      // which it is in from anything it is handed. [width] looks like it would
      // know, and its doc even says *fixed width for a shelf, null lets a grid
      // decide*; [EditorialGrid] passes a measured column width to every tile
      // in it, so that test answers "shelf" for the entire albums screen. The
      // container is the only thing that actually knows, so the container is
      // what gets asked.
      child: MediaTileLabel(
        title: album.displayName,
        subtitle: subtitle,
        scrolling: MediaShelf.encloses(context),
      ),
    );

    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          tile,
          if (like == null)
            caption
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Expanded, so a long album title ellipses rather than
                // pushing the heart off the edge of the tile.
                Expanded(child: caption),
                like!,
              ],
            ),
        ],
      ),
    );
  }
}

/// An artist, as a tile.
///
/// Circular, and centred under its circle. The shape is the whole signal — a
/// round image in this product means a person, and it needs no other label to
/// say so.
class ArtistTile extends StatelessWidget {
  const ArtistTile({
    required this.artist,
    required this.onTap,
    this.width,
    super.key,
  });

  final Artist artist;
  final VoidCallback onTap;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final catalog = context.read<PluginCatalog?>();
    final pluginPath = context.select<PluginCatalog?, String?>(
      (catalog) => catalog?.artistArtworkPath(artist),
    );
    if (catalog != null) unawaited(catalog.ensureArtistArtwork(artist));
    return Semantics(
      button: true,
      label: artist.name,
      excludeSemantics: true,
      // The same compression [AlbumTile] takes, and for the same reason: a
      // circular portrait is opaque artwork, so there is nothing behind it for
      // a wash to be seen on. This tile had no feedback of any kind before —
      // not even the hover the album tile at least gave a pointer.
      child: Pressable(
        onTap: onTap,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, constraints) => MusicArtwork(
                  size: constraints.maxWidth,
                  shape: ArtworkShape.artist,
                  path: pluginPath ?? artist.artworkPath,
                  label: artist.name,
                ),
              ),
              MediaTileLabel(
                title: artist.name,
                subtitle: _countLabel,
                centered: true,
                // Shelf walks, grid holds still — see [AlbumTile], where the
                // same question is asked and argued.
                scrolling: MediaShelf.encloses(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String get _countLabel {
    final albums = artist.albumCount;
    final tracks = artist.tracks.length;
    if (albums > 1) return '$albums albums · $tracks songs';
    return '$tracks ${tracks == 1 ? 'song' : 'songs'}';
  }
}

/// The play affordance that appears over a cover under the pointer.
///
/// It moves up as it fades in — a small piece of weight that makes it feel
/// attached to the tile rather than switched on over it.
class _HoverPlay extends StatelessWidget {
  const _HoverPlay({required this.visible, required this.onPressed});

  final bool visible;
  final VoidCallback onPressed;

  /// A step above [AppTouch.pointerTarget] — big enough to carry a play glyph
  /// legibly over artwork, small enough not to cover the cover.
  static const double _hoverPlaySize = AppTouch.pointerTarget + AppSpace.xxs;

  @override
  Widget build(BuildContext context) {
    return AnimatedSlide(
      offset: visible ? Offset.zero : const Offset(0, 0.25),
      duration: AppMotion.of(context, AppMotion.fast),
      curve: AppMotion.curve,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: AppMotion.of(context, AppMotion.fast),
        child: IgnorePointer(
          ignoring: !visible,
          child: Semantics(
            button: true,
            label: 'Play',
            excludeSemantics: true,
            child: GestureDetector(
              onTap: onPressed,
              child: Container(
                // Between the 32 a pointer needs to aim at and the 44 a thumb
                // does, because this control only ever exists under a pointer —
                // it is revealed by a hover, and a phone has none. Stated
                // through the token rather than as the number 36 so it moves if
                // the pointer floor ever does.
                width: _hoverPlaySize,
                height: _hoverPlaySize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: context.music.accentField,
                ),
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 22,
                  color: context.music.onAccentField,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A horizontal run of tiles.
///
/// Lazy, because a library shelf can be twenty items and there is no reason to
/// build twenty covers to show two and a half. The trailing fraction is
/// deliberate: a partially visible tile at the right edge is what tells the eye
/// the row scrolls, without an arrow or a dot indicator.
class MediaShelf extends StatelessWidget {
  const MediaShelf({
    required this.itemCount,
    required this.itemBuilder,
    this.maxItemWidth = 168,
    this.padding = const EdgeInsets.symmetric(horizontal: AppSpace.md),
    this.centeredLabels = false,
    super.key,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index, double width)
  itemBuilder;
  final double maxItemWidth;
  final EdgeInsets padding;

  /// Artist shelves centre their captions, album shelves don't. Only affects
  /// the height reservation, which is the same either way today but would not
  /// be if the label gained a line.
  final bool centeredLabels;

  /// How many tiles are visible at once. The fraction is what reveals the cut
  /// tile at the edge.
  static const _visibleTiles = 2.3;

  /// Whether [context] is inside a shelf.
  ///
  /// The one thing a tile cannot work out for itself. A tile is handed a width,
  /// a record and a callback, and every one of those is the same in a shelf as
  /// in a grid — so the question of how many other tiles are on screen beside
  /// it can only be answered by whatever put them there.
  ///
  /// False off a shelf, which is the answer a grid wants and also the answer a
  /// tile drawn on its own in the gallery wants.
  static bool encloses(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ShelfScope>() != null;

  @override
  Widget build(BuildContext context) {
    if (itemCount == 0) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - padding.horizontal;
        final itemWidth = (available / _visibleTiles).clamp(
          112.0,
          maxItemWidth,
        );

        // The shelf has to declare a height before its children are laid out,
        // so the label block is computed rather than measured. Scaling it by
        // the text scaler is what stops the captions being clipped for anyone
        // running large type.
        final height = itemWidth + MediaTileLabel.heightFor(context);

        return SizedBox(
          height: height,
          child: _ShelfScope(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: padding,
              itemCount: itemCount,
              clipBehavior: Clip.none,
              // One tile beyond the viewport, built before it is needed.
              //
              // The framework's default reserve is 250 logical pixels whatever
              // is in the list, which on a shelf of 112-to-168pt tiles is
              // somewhere between one tile and three — so whether the next
              // record exists before it is scrolled to depends on a figure that
              // knows nothing about this shelf. It matters more here than on a
              // vertical list because of what a tile contains: a cover has to
              // be read off disk and decoded, and a tile built at the moment it
              // becomes visible does that decode during the fling. Stated as
              // the tile and the gap after it, so the reserve stays exactly one
              // record whatever width the clamp above settles on.
              scrollCacheExtent: ScrollCacheExtent.pixels(
                itemWidth + AppSpace.sm,
              ),
              separatorBuilder: (_, _) => const SizedBox(width: AppSpace.sm),
              itemBuilder: (context, index) => SizedBox(
                width: itemWidth,
                child: itemBuilder(context, index, itemWidth),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The mark a [MediaShelf] leaves on everything inside it.
///
/// Carries nothing. Being there is the whole message, which is why it never
/// notifies: a shelf does not stop being a shelf.
class _ShelfScope extends InheritedWidget {
  const _ShelfScope({required super.child});

  @override
  bool updateShouldNotify(_ShelfScope oldWidget) => false;
}
