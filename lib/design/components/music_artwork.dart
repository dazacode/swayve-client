import 'dart:io';

import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_space.dart';
import '../tokens/app_type.dart';
import 'scrolling_text.dart';

/// Album, artist and collection artwork.
///
/// The single way images enter the interface. It owns four things that were
/// previously each screen's problem: the shape that says what the thing *is*,
/// the decode size, the missing-artwork case, and the hero identity that lets a
/// cover fly from a row into the player.
///
/// ```dart
/// MusicArtwork(
///   size: AppSizes.rowArtwork,
///   shape: ArtworkShape.album,
///   path: track.artworkPath,
///   label: track.album,
/// )
/// ```
class MusicArtwork extends StatelessWidget {
  const MusicArtwork({
    required this.size,
    required this.shape,
    this.path,
    this.label,
    this.heroTag,
    super.key,
  });

  /// The edge length in logical pixels. Artwork is always square before its
  /// shape is applied — a circular artist photo is a square image clipped, not
  /// a differently proportioned one.
  final double size;

  /// What this image represents. Decides the corner treatment; see
  /// [ArtworkShape].
  final ArtworkShape shape;

  /// A file on disk. Null, missing or unreadable all land on the placeholder.
  final String? path;

  /// The album or artist name. Used only to derive initials for the
  /// placeholder, so a library of untagged files still reads as a set of
  /// distinct things rather than a wall of identical glyphs.
  final String? label;

  /// Non-null makes this a [Hero]. Used for the mini player → Now Playing
  /// transition, which is the only shared-element move in the product.
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final radius = shape.radius(size);
    final image = ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: size,
        height: size,
        child: _content(context),
      ),
    );

    if (heroTag == null) return image;

    // `flightShuttleBuilder` is left at its default deliberately. The from- and
    // to-widgets are the same class with the same shape, so Flutter's default
    // cross-fade between them is already the correct animation, and a custom
    // shuttle would only reintroduce the rounding pop it exists to avoid.
    return Hero(tag: heroTag!, child: image);
  }

  Widget _content(BuildContext context) {
    final source = path;
    if (source == null || source.isEmpty) return _Placeholder(size: size, label: label);

    // Decode to the size actually drawn, in both axes.
    //
    // A 3000×3000 cover decoded for a 44pt row costs about 36MB of image cache
    // for something occupying 44 points of screen. Capping both axes is what
    // keeps a 700-album grid inside a sane memory budget; capping only the
    // width leaves the height to be inferred and gets it wrong for any cover
    // that isn't perfectly square.
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final target = (size * ratio).round();

    return Image.file(
      File(source),
      width: size,
      height: size,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      cacheWidth: target,
      cacheHeight: target,
      // Without this, changing tracks blanks the artwork for a frame before the
      // next one decodes, which reads as a flicker in the mini player.
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => _Placeholder(size: size, label: label),
    );
  }
}

/// The missing-artwork state.
///
/// A flat surface and the thing's initials — no gradient, no sheen, no giant
/// centred note. A cover that isn't there should read as a deliberate blank in
/// the grid, and initials make each blank distinct enough that a shelf of
/// untagged albums is still navigable.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.size, this.label});

  final double size;
  final String? label;

  /// Up to two letters, taken from the first two words.
  ///
  /// Returns null for anything that yields no letters at all — CJK titles,
  /// numeric filenames, punctuation — where a glyph is the better answer than
  /// a stray character.
  static String? _initials(String? source) {
    if (source == null) return null;
    final words = source
        .split(RegExp(r'[\s\-_]+'))
        .where((word) => word.isNotEmpty)
        .toList();
    final letters = <String>[];
    for (final word in words) {
      final match = RegExp(r'[A-Za-z0-9]').firstMatch(word);
      if (match != null) letters.add(match.group(0)!.toUpperCase());
      if (letters.length == 2) break;
    }
    return letters.isEmpty ? null : letters.join();
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final initials = _initials(label);

    // The ground's greys are tuned for its own canvas: `artworkPlaceholder`
    // sits one step off it, and the mark one step off that. Inside a
    // poster there is no canvas underneath — this is the artist's hero portrait
    // or an album's own cover, drawn directly on the record's field — so the
    // same two greys read as a hole punched in the page instead of a blank on
    // it, and the mark all but disappears into its own background. A wash of
    // the poster's ink is the same "deliberate blank" idea in the poster's own
    // voice, the way the track row and its hover state already borrow it.
    final poster = PosterSurface.maybeOf(context);
    final fill = poster == null
        ? music.artworkPlaceholder
        : poster.ink.withValues(alpha: 0.12);
    final mark = poster?.inkSoft ?? music.artworkPlaceholderMark;

    return Container(
      width: size,
      height: size,
      color: fill,
      alignment: Alignment.center,
      child: initials == null
          ? Icon(
              _noteGlyph,
              size: (size * 0.3).clamp(12.0, 40.0),
              color: mark,
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: EdgeInsets.all(size * 0.2),
                child: Text(
                  initials,
                  style: AppType.display.copyWith(
                    // Scales with the tile so a 44pt row and a 320pt hero get
                    // visually the same treatment rather than the same number.
                    fontSize: (size * 0.34).clamp(11.0, 64.0),
                    color: mark,
                    letterSpacing: -0.5,
                  ),
                  maxLines: 1,
                ),
              ),
            ),
    );
  }

  /// Drawn from the Material icon font, which is already bundled.
  static const _noteGlyph = IconData(0xe405, fontFamily: 'MaterialIcons');
}

/// A row of artwork placeholders used while a shelf is still loading.
///
/// Deliberately not a shimmer. A pulsing gradient across a grid is more
/// movement than the arrival of the real covers, and it draws the eye to the
/// part of the screen that has nothing in it yet.
class ArtworkSkeleton extends StatelessWidget {
  const ArtworkSkeleton({required this.size, required this.shape, super.key});

  final double size;
  final ArtworkShape shape;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: shape.radius(size),
      child: Container(
        width: size,
        height: size,
        color: context.music.surfaceRaised,
      ),
    );
  }
}

/// The label under a tile: title over a quieter second line.
///
/// Lives beside the artwork component because the two are always used together
/// and their vertical rhythm has to agree — [MediaTileLabel.height] is what
/// lets a horizontal shelf size itself without measuring text at runtime.
class MediaTileLabel extends StatelessWidget {
  const MediaTileLabel({
    required this.title,
    this.subtitle,
    this.centered = false,
    this.scrolling = true,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool centered;

  /// Whether a caption too long for its tile walks itself past the edge.
  ///
  /// On by default, which is the opposite of the rule the song rows follow, and
  /// the difference is density rather than inconsistency. A tile is between 132
  /// and 188 points wide and its caption is the *only* place its name appears —
  /// when the cover is a placeholder note glyph, the caption is the whole
  /// identification — so at that width the majority of real titles are cut, and
  /// a rule that only moved the one that happened to be playing would leave an
  /// entire shelf permanently unreadable. That is the complaint this widget was
  /// built for: *Five Little Ducks | Num…* and *yumeHolic - Loliless W…* were
  /// both captions on Home's shelf, and neither was playing.
  ///
  /// A shelf shows two and a half tiles at a time and a wall of them shows a
  /// dozen, so the tiles that are laid out in a grid pass false. See
  /// [AlbumTile] for where that decision is actually taken — from the container
  /// the tile is standing in, which is the only thing that knows.
  final bool scrolling;

  /// The height this label occupies at a given text scale.
  ///
  /// Each line is rounded **up** independently, because that is what the text
  /// painter does. Computing `13 * 1.35 = 17.55` and reserving that exact
  /// figure leaves the shelf 0.45 of a pixel short of the line it actually
  /// paints, and Flutter reports the difference as an overflow stripe across
  /// every tile in the row. Rounding each line the same way the painter will is
  /// the fix; adding a fudge constant would only move the problem to the next
  /// font size.
  static double heightFor(BuildContext context) {
    final scaler = MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final titleLine =
        (scaler.scale(AppType.title.fontSize!) * AppType.title.height!)
            .ceilToDouble();
    final subLine =
        (scaler.scale(AppType.metadata.fontSize!) * AppType.metadata.height!)
            .ceilToDouble();
    return AppSpace.xs + titleLine + subLine;
  }

  @override
  Widget build(BuildContext context) {
    final lines = Column(
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ScrollingText(
          title,
          style: AppType.title,
          active: scrolling,
          textAlign: centered ? TextAlign.center : TextAlign.start,
        ),
        if (subtitle != null)
          ScrollingText(
            subtitle!,
            // The poster's soft ink where there is one, and the ground's
            // secondary text colour where there is not. A tile label appears
            // both on the ordinary page and inside a masthead, and
            // `inkSoftOf` is the one call that answers correctly in both
            // places — reading `context.music.textSecondary` directly would
            // put grey type on a record's field.
            style: AppType.metadata
                .copyWith(color: PosterSurface.inkSoftOf(context)),
            // The second line moves on the same terms as the first. Holding the
            // artist still under a title that walks would read as one of the
            // two lines being broken rather than as restraint, and on a tile the
            // artist is cut about as often as the record is.
            active: scrolling,
            textAlign: centered ? TextAlign.center : TextAlign.start,
          ),
      ],
    );

    return Column(
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [const SizedBox(height: AppSpace.xs), lines],
    );
  }
}
