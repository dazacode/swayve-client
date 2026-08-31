import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/music_theme.dart';
import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'music_artwork.dart';
import 'poster.dart' show PosterFalloff, PosterPaletteResolution;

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
/// The shape of that fade is [PosterFalloff]'s, not a straight line between
/// two colours — see that class for why a two-stop ramp is the one thing
/// guaranteed to read as a band with a top and a bottom rather than as a
/// field letting go of a page.
///
/// **Contract for callers**: everything meant to be read — the cover, the
/// title, the metadata, the play/shuffle/like row — has to sit inside
/// [child], which is laid out *above* the fall-off at the header's foot. That
/// region ([transitionHeight]) carries no content; it is the gradient's own
/// room to fade from field to canvas, the same layout invariant
/// [PosterEnvironment] uses in reverse. Above it the field is flat and
/// untouched, which is what keeps [PosterPalette]'s ink guarantee true — the
/// ink is measured against `field`, and every pixel any of it is drawn on
/// still *is* `field`.
class PosterHeader extends StatefulWidget {
  const PosterHeader({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
    this.blurSigma = 60,
    this.transitionHeight = AppSpace.xxxl,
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

  /// The room the field is given to fall away in at the foot of the header,
  /// field to canvas. No content may be positioned inside it; see the class
  /// doc's contract.
  ///
  /// It read `40` for as long as the fall-off was a two-stop ramp, and 40 was
  /// far too little for what it was being asked to do. Set against the width
  /// of a phone, forty points is a tenth of it: a colour travelling its
  /// entire distance inside a strip that thin is not a field falling away, it
  /// is an edge with a slight softness on it, which is exactly how it read —
  /// *an abrupt, near-hard cut partway down the screen*. Distance is half the
  /// fix and [PosterFalloff]'s eased shape is the other half; neither works
  /// without the other, because a smooth curve compressed into forty points is
  /// still over before the eye has accepted it as a decay, and a long linear
  /// ramp only makes its two kinks easier to find.
  ///
  /// ## Why one [AppSpace.xxxl] and not two
  ///
  /// It read `AppSpace.xxxl * 2` for as long as the callers stacked a
  /// section-sized bottom padding on top of it. That is the arrangement worth
  /// naming, because it is what the figure was actually tuned against: a
  /// hundred and twenty-eight points of gradient under thirty-two points of
  /// margin is a hundred and sixty points between the last control and the
  /// first song, most of it flat field with nothing in it. What that produced
  /// was not a field letting go of a page, it was a poster floating above an
  /// unrelated list — and the fall-off got the blame for the margin's crime,
  /// because the gradient is the part you can see.
  ///
  /// The margin is gone (`PosterRhythm.heroToList` is all a hero spends now),
  /// which leaves the fall-off as the *whole* distance rather than the larger
  /// half of it, and at that job sixty-four points is generous. Both reasons
  /// the long ramp existed survive the halving:
  ///
  /// * **The Mach bands** were never about distance. They came from a two-stop
  ///   ramp's slope discontinuity at each end, and [PosterFalloff]'s smoothstep
  ///   is tangent to the flat field above it and to the flat canvas below it at
  ///   any length. There is no kink to find at 64 for the same reason there is
  ///   none at 128.
  /// * **Quantisation** has an order of magnitude in hand. The arithmetic in
  ///   [PosterFalloff]'s own doc puts the worst coloured case near two device
  ///   pixels per code step at the old length on a 3x phone; halving the
  ///   distance halves that to about one, and visible contouring wants nearer
  ///   ten.
  ///
  /// The same figure on both grounds, because what changes between them is
  /// which colour the field is arriving at, not how far it has to travel to
  /// get there.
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

  /// How much of the blurred cover shows through at the very top of the
  /// header, and how far down the header the wash has finished covering it.
  /// Unchanged figures — only the curve between them moved.
  static const _washTop = 0.82;
  static const _washSettlesAt = 0.55;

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
        //
        // Through [PosterFalloff] rather than as two stops for the same
        // reason the seam below is: this one is a long, low-contrast ramp —
        // an eighteen-percent alpha change spread over half a tall header —
        // which is the shape a linear interpolation shows its ends on most
        // clearly. The blurred cover underneath hides some of that, but the
        // point at which the wash becomes fully opaque was still findable on
        // a plain sleeve, and it does not want to be.
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: PosterFalloff.vertical(
                palette.field.withValues(alpha: _washTop),
                palette.field,
                endsAt: _washSettlesAt,
              ),
            ),
          ),
        ),
        // The fall-off: field to canvas, confined to [transitionHeight] at the
        // very foot of the header. Nothing in [child] may reach into this —
        // see the class doc's contract — so ink never has to travel with it.
        //
        // It ends on `canvas` read live from the ground, which is the same
        // colour the scaffold under this header is painted in, so there is no
        // hand-off and nothing to line up: the last row of the gradient and
        // the first row of the page are the same value on either ground. A
        // fall-off that stopped a few percent short would put a seam exactly
        // where this widget exists to remove one.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: transitionHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: PosterFalloff.vertical(palette.field, canvas),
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
