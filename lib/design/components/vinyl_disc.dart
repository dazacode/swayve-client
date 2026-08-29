import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/music_theme.dart';
import '../tokens/app_space.dart';
import '../theme/poster_palette.dart';
import 'music_artwork.dart';

/// The record itself: the artwork *as* the disc, with the pressing drawn on it.
///
/// ## Why the cover fills the whole face
///
/// This used to be a plate of flat ink with the cover confined to a circle at
/// 42% of the diameter — which is a sticker on a plate, and reads as one. The
/// giveaway is the hard concentric seam at the label radius with unrelated
/// material either side of it. Making the label bigger only makes it a bigger
/// sticker; the fix is to remove the seam.
///
/// So the face is the cover, `BoxFit.cover`, clipped to the full circle, and
/// the record's *geometry* is drawn across it. Grooves that cross the artwork
/// are what say "pressed into". Grooves that stop at a label boundary are what
/// say "stuck on". The label is a **ring**, not a fill, for exactly that
/// reason: the artwork runs continuously underneath it and the ring reads as
/// the edge of the paper the way a debossed circle does.
///
/// A circle inscribed in a square keeps π/4 — 78.5% — of the image, and the
/// 21.5% it loses is entirely in the four corners. Every alternative loses
/// more: scaling up so the circle *circumscribes* the artwork crops harder
/// still. Centred type and full-bleed photography both survive; a logo set into
/// a corner does not, which is the one family of sleeve this treatment costs
/// something.
///
/// ## What this is not
///
/// No gloss, no specular sweep, no highlight travelling across the face as it
/// turns. That is the thing every other vinyl interface does and it is the
/// thing rule 6 forbids — the moment a manufactured sheen appears, the disc
/// stops being content and becomes decoration. The hairlines here are the
/// field's own colour held back, which is the same device the disc has always
/// used, and there is no fourth colour anywhere in it.
///
/// ## Motion
///
/// Twelve seconds a revolution. A record turning at anything like a readable
/// speed is a novelty; at this rate it is barely motion, which keeps it from
/// competing with the music. It turns only while sound is actually coming out,
/// and stops dead on pause — a paused song over a turning record is the
/// interface lying about what the engine is doing.
///
/// The fill and the spin are the same idea and belong together: concentric
/// grooves on a plain plate are rotationally symmetric, so the old disc barely
/// read as turning at all. An artwork face is asymmetric, so the rotation
/// finally communicates.
class VinylDisc extends StatefulWidget {
  const VinylDisc({
    required this.size,
    required this.label,
    this.artworkPath,
    this.discImagePath,
    this.spinning = false,
    this.heroTag,
    this.level = 0,
    super.key,
  });

  /// Diameter, in logical pixels.
  final double size;

  /// The album name — initials for the placeholder, and the semantics label.
  final String label;

  /// The sleeve. Null, missing or unreadable all land on the placeholder, which
  /// is still a record: the geometry is what says vinyl, not the picture.
  final String? artworkPath;

  /// A photograph of the actual disc, when one has been found.
  ///
  /// The Cover Art Archive types its images, and one of those types is
  /// `Medium` — a scan of the physical medium, which for a vinyl release is the
  /// record. Those scans are square, tightly cropped and centred to within half
  /// a percent, so the same inscribed circle lands on the rim with no detection
  /// or cropping needed.
  ///
  /// When there is one, the synthetic grooves are **not** drawn over it: it has
  /// real ones, and painting invented rings across a photograph of a pressing
  /// is where this would start looking fake. Only the rim and the spindle stay,
  /// because the spindle is what ties the disc to the page it sits on.
  final String? discImagePath;

  /// Whether sound is coming out right now.
  final bool spinning;

  /// Non-null makes the face a [Hero] — the mini player's cover flying up into
  /// the record, which is a better idea than the flight it replaces: the sleeve
  /// *becomes* the record rather than shrinking into a label on one.
  final Object? heroTag;

  /// How loud the music is right now, roughly 0–1. Zero — the default — draws
  /// exactly the disc this widget always drew. Above zero, the pressing's own
  /// grooves breathe with it: see [_PressingPainter], which holds to the same
  /// rule as everything else here — field-derived alpha, nothing new.
  final double level;

  @override
  State<VinylDisc> createState() => _VinylDiscState();
}

class _VinylDiscState extends State<VinylDisc>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );

  /// Whether the controller should be running at all.
  ///
  /// Reduce-motion is checked here rather than only at paint time, and that is
  /// a fix rather than a preference. The implementation this replaces started
  /// the controller in `initState` without asking, and merely declined to *use*
  /// it in `build` — so on a device with animations turned off a repeating
  /// controller ticked forever driving nothing, holding the engine in
  /// continuous-frame mode for as long as the screen was open.
  bool _wants(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return widget.spinning && !reduceMotion;
  }

  void _sync() {
    if (!mounted) return;
    final wants = _wants(context);
    if (wants == _spin.isAnimating) return;
    if (wants) {
      _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Covers the first frame and any later change to the accessibility setting.
    _sync();
  }

  @override
  void didUpdateWidget(VinylDisc old) {
    super.didUpdateWidget(old);
    if (widget.spinning != old.spinning) _sync();
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = PosterSurface.maybeOf(context);
    // Both fallbacks are for a disc drawn outside a poster — the component
    // gallery does this, the screens do not. They read the ground rather than
    // the dark constants for the obvious reason: a record drawn in the dark
    // ground's near-white ink, on a light page, is a white circle that has
    // disappeared into the paper with a black hole floating in the middle of
    // nothing.
    final field = palette?.field ?? context.music.canvas;
    final ink = palette?.ink ?? context.music.textPrimary;

    final size = widget.size;
    final real = widget.discImagePath != null;

    // The face. A real scan is drawn plainly; a sleeve goes through
    // [MusicArtwork] so it keeps the placeholder, the decode cap and the hero.
    final face = ClipOval(
      child: MusicArtwork(
        size: size,
        shape: ArtworkShape.album,
        path: widget.discImagePath ?? widget.artworkPath,
        label: widget.label,
        heroTag: widget.heroTag,
      ),
    );

    // Rasterised once and then transformed, so the rotation is a GPU matrix
    // rather than an image and a painter re-composited every frame on the
    // largest object in the product.
    final pressed = RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            face,
            Positioned.fill(
              // Its own boundary, separate from the face: the pressing is
              // what repaints as [level] moves, roughly thirty times a
              // second while the ambient reaction is on, and isolating it
              // here means that repaint rasterises a handful of hairlines
              // rather than the record's own decoded artwork alongside them.
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _PressingPainter(
                    field: field,
                    ink: ink,
                    synthetic: !real,
                    level: widget.level,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Semantics(
      image: true,
      label: 'Artwork, ${widget.label}',
      // The record is one image, not a picture with a placeholder's initials
      // and a painter inside it. Without this the node merges with whatever
      // `MusicArtwork` put underneath and a reader is handed the album name
      // twice.
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            RotationTransition(turns: _spin, child: pressed),
            // Outside the rotation, deliberately. A circle at the centre of a
            // spinning disc is rotationally symmetric, so turning it costs a
            // composited layer to produce an identical picture.
            _Spindle(size: math.max(size * 0.032, 7), color: field),
          ],
        ),
      ),
    );
  }
}

/// The hole through the middle, in the page's own colour.
///
/// The field rather than a dark constant, because it is a *hole*: what shows
/// through a record's spindle is whatever the record is lying on.
class _Spindle extends StatelessWidget {
  const _Spindle({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );
}

/// The pressing, drawn over whatever the face happens to be.
///
/// One painter rather than a stack of bordered `Container`s. The version this
/// replaces used three of them and three rings was all it could afford; seven
/// hairlines is the difference between a diagram of a record and a pressing,
/// and as widgets that would be seven composited layers turning at 120Hz.
///
/// Every colour here is [field] held back at a low alpha — the same device the
/// disc has always used, and never a third hue invented for the purpose.
class _PressingPainter extends CustomPainter {
  const _PressingPainter({
    required this.field,
    required this.ink,
    required this.synthetic,
    this.level = 0,
  });

  final Color field;
  final Color ink;

  /// False when the face is a photograph of a real disc, which has its own
  /// grooves and its own label. Then only the rim is drawn — enough to stop the
  /// scan dissolving into a field of a similar colour, and nothing more.
  final bool synthetic;

  /// See [VinylDisc.level]. Clamped on the way in rather than trusted: the
  /// envelope that feeds this can overshoot 1 on a hot buffer, and an alpha
  /// past 1 is a paint call away from an assertion, not a louder line.
  final double level;

  /// How far [level] is allowed to lift a groove's alpha above its rest
  /// value. Small on purpose — this is a record breathing, not one flashing:
  /// the grooves are already legible at rest, and the motion should read as
  /// the same object under more energy rather than as a different drawing.
  static const _reactiveLift = 0.10;

  /// Radii as a fraction of the disc's own radius.
  ///
  /// The label sits at 0.42 because that is where it has always sat, and the
  /// two discs in the product have to agree about the size of a record label.
  static const _rim = 1.0;
  static const _land = 0.96;
  static const _grooves = [0.93, 0.86, 0.78, 0.70, 0.62];
  static const _labelRing = 0.42;
  static const _innerLand = 0.20;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final lift = level.clamp(0.0, 1.4) / 1.4 * _reactiveLift;

    void ring(double fraction, double alpha) {
      canvas.drawCircle(
        centre,
        radius * fraction,
        Paint()
          ..style = PaintingStyle.stroke
          // A hairline at any density, which is what keeps the pressing
          // readable on a phone and unobtrusive on a desktop.
          ..strokeWidth = 1
          ..color = field.withValues(alpha: (alpha + lift).clamp(0.0, 1.0)),
      );
    }

    // Drawn on both paths. Without it a dark sleeve on a dark field has no
    // edge, and the record stops being an object.
    ring(_rim, 0.20);
    if (!synthetic) return;

    ring(_land, 0.10);
    for (final groove in _grooves) {
      ring(groove, 0.12);
    }
    // The one that does the work: a ring rather than a filled circle, so the
    // artwork runs underneath it and the label reads as pressed paper instead
    // of as a second object laid on top.
    ring(_labelRing, 0.22);
    ring(_innerLand, 0.14);
  }

  @override
  bool shouldRepaint(_PressingPainter old) =>
      old.field != field ||
      old.ink != ink ||
      old.synthetic != synthetic ||
      old.level != level;
}
