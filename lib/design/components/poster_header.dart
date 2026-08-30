import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'music_artwork.dart';
import 'poster.dart' show PosterPaletteResolution;

/// A bounded, artwork-derived header that introduces a page and then lets go
/// of it — a blurred backdrop and a gradient wash of [PosterPalette.field],
/// fading into the ordinary ground canvas at the header's own foot.
///
/// The opposite fade from [PosterEnvironment]'s: that widget is a full-screen
/// takeover that settles into its *own* field, because Now Playing never
/// stops being a poster. This is for a page that starts as one and then
/// becomes an ordinary list — an album's or an artist's track list, set in
/// the app's own text tokens rather than in poster ink, because
/// [PosterSurface.inkOf] already resolves to the ground's own colours the
/// moment nothing above it provides a palette. Put a [PosterHeader] at the
/// top of a sliver list and leave the rest of the list alone; no ink anywhere
/// below it needs to change for the hand-off to be correct.
///
/// **Contract for callers**: everything meant to be read — the cover, the
/// title, the metadata, the play/shuffle/like row — has to sit inside
/// [child], which is laid out *above* the transition seam at the header's
/// foot. That seam ([transitionHeight]) carries no content; it is the
/// gradient's own room to fade from field to canvas, the same layout
/// invariant [PosterEnvironment] uses in reverse.
class PosterHeader extends StatefulWidget {
  const PosterHeader({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
    this.blurSigma = 60,
    this.transitionHeight = 40,
    super.key,
  });

  final Widget child;

  /// The cover this header takes its colour and backdrop from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Pins a specific palette regardless of artwork.
  final PosterPalette? fallback;

  /// How hard the backdrop is blurred — see [PosterEnvironment.blurSigma].
  final double blurSigma;

  /// The pure-gradient seam at the foot of the header, field to canvas. No
  /// content may be positioned inside it; see the class doc's contract.
  final double transitionHeight;

  @override
  State<PosterHeader> createState() => _PosterHeaderState();
}

class _PosterHeaderState extends State<PosterHeader>
    with PosterPaletteResolution<PosterHeader> {
  @override
  String? get artworkPath => widget.artworkPath;
  @override
  String get paletteSeed => widget.seed;
  @override
  PosterPalette? get paletteFallback => widget.fallback;

  @override
  void didUpdateWidget(PosterHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkPath == widget.artworkPath) return;
    handleArtworkPathChanged();
  }

  @override
  Widget build(BuildContext context) {
    final canvas = context.music.canvas;

    return TweenAnimationBuilder<double>(
      key: ValueKey(palette.field.toARGB32()),
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.of(context, AppMotion.expressive),
      curve: AppMotion.curve,
      builder: (context, t, child) {
        final resolved = PosterPalette.lerp(paletteFrom, palette, t);
        return _Header(
          palette: resolved,
          canvas: canvas,
          artworkPath: widget.artworkPath,
          blurSigma: widget.blurSigma,
          transitionHeight: widget.transitionHeight,
          child: PosterSurface(
            palette: resolved,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: resolved.ink),
              child: child!,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.palette,
    required this.canvas,
    required this.artworkPath,
    required this.blurSigma,
    required this.transitionHeight,
    required this.child,
  });

  final PosterPalette palette;
  final Color canvas;
  final String? artworkPath;
  final double blurSigma;
  final double transitionHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            // First-frame fill, same reasoning as [PosterEnvironment]'s: the
            // right colour before the cover has decoded, rather than a flash
            // of the page it is about to introduce.
            color: palette.field,
          ),
        ),
        if (artworkPath != null && artworkPath!.isNotEmpty)
          Positioned.fill(
            child: ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(
                    sigmaX: blurSigma,
                    sigmaY: blurSigma,
                    tileMode: TileMode.decal,
                  ),
                  child: Opacity(
                    opacity: 0.5,
                    child: Builder(
                      builder: (context) {
                        // Sized off the header's own box, not the screen —
                        // this header is bounded, never full-bleed.
                        final size = MediaQuery.sizeOf(context).width;
                        return MusicArtwork(
                          size: math.max(size, 320) * 1.3,
                          shape: ArtworkShape.album,
                          path: artworkPath,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        // The wash over the blur, field at the top so a saturated cover still
        // reads as one colour rather than as a photograph with a filter on
        // it — bounded headers show much more of the blurred image relative
        // to their own height than Now Playing's full-screen environment
        // does, so without this the header would read as "a blurred photo"
        // rather than as "the record's colour introducing the page".
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  palette.field.withValues(alpha: 0.82),
                  palette.field,
                ],
                stops: const [0.0, 0.55],
              ),
            ),
          ),
        ),
        // The seam: field to canvas, confined to [transitionHeight] at the
        // very foot of the header. Nothing in [child] may reach into this —
        // see the class doc's contract — so ink never has to travel with it.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: transitionHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [palette.field, canvas],
              ),
            ),
          ),
        ),
        // Bottom-padded by exactly [transitionHeight], so the content's own
        // foot never reaches into the seam — the layout contract enforced as
        // a measurement rather than left to whoever composes [child].
        Padding(
          padding: EdgeInsets.only(bottom: transitionHeight),
          child: child,
        ),
      ],
    );
  }
}
