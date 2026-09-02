import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'music_artwork.dart';
import 'poster.dart' show PosterFalloff, PosterPaletteResolution;

/// A full-screen, artwork-derived *environment*: a heavily blurred cover
/// behind a gradient scrim of the same [PosterPalette.field], deepening to a
/// fully opaque field by [opaqueFrom]. Content placed below that line sits on
/// flat `field`, so every legibility guarantee [PosterPalette] already proves
/// for [PosterField] holds unchanged here too — this widget changes how much
/// of the screen shows blurred artwork before committing to one flat colour,
/// not the colour maths underneath it.
///
/// A sibling to [PosterField], not a mode of it. [PosterField]'s own contract
/// — "not a tint, a wash or a gradient" — is a deliberate, reasoned position
/// for the surfaces that use it today (Home's cards, an album, an artist),
/// and it stays true for them. This exists for the one screen that asked for
/// the opposite: Now Playing, where the brief wants the record's atmosphere
/// filling the whole screen.
///
/// **Contract for callers**: nothing meant to be read — a title, a timestamp,
/// a button — may be positioned above [opaqueFrom] of the screen's height.
/// That is not a runtime check, it is a layout invariant, the same way
/// [PosterField]'s ink is a pure function of the field rather than a scan of
/// what happens to be drawn on it. Above the line is decorative headroom (the
/// artwork itself); below it, everything reads exactly as it would inside a
/// [PosterField], because by that point the background *is* one.
///
/// **With one exception, and it is worth stating plainly.** A [backdrop] is
/// the whole point of the moving cover on Now Playing, and a scrim that
/// closed to solid field left it visible only in the decorative headroom
/// above the line — the record moved and the rest of the page was a flat
/// colour. So when a backdrop is present the scrim closes to a veil instead
/// of to opacity, and the motion carries all the way down. Below the line is
/// then *mostly* field rather than only field: the ink still meets the
/// colour its contrast was resolved against, over a picture that is faint,
/// blurred at source and moving slowly, but it is no longer a flat ground
/// that can be reasoned about without looking. That is the trade the feature
/// asks for; it is spent in one place, held to one number, and it applies
/// only while something is actually playing there. See [backdrop] and the
/// veil constant on `_Environment`.
class PosterEnvironment extends StatefulWidget {
  const PosterEnvironment({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
    this.backdrop,
    this.opaqueFrom = 0.46,
    this.blurSigma = 70,
    super.key,
  });

  final Widget child;

  /// The cover this environment takes its colour and backdrop from.
  final String? artworkPath;

  /// Distinguishes one release from another when there is no artwork.
  final String seed;

  /// Pins a specific palette regardless of artwork — an empty state has no
  /// record to read a colour from.
  final PosterPalette? fallback;

  /// Something moving to stand in the blurred cover's place, drawn in the
  /// headroom above [opaqueFrom] and under the same scrim.
  ///
  /// This exists for one caller — the moving cover on Now Playing — and it is
  /// a slot rather than a mode for the reason the whole class is a sibling of
  /// [PosterField] rather than a flag on it: what goes in here is a video
  /// surface, which is a `features/` concern with a plugin, a network fetch
  /// and a platform view behind it, and the design system has no business
  /// knowing any of that. It is handed a widget and it decides where in the
  /// stack the widget goes.
  ///
  /// **Where it goes is the whole of what this slot buys**, and it is
  /// deliberately not "on top". It is composited *above the blurred artwork
  /// and below the scrim*, which places it in exactly the band the blur
  /// already occupied and keeps the gradient closing over it. A backdrop
  /// layered over the scrim instead would have put arbitrary video at full
  /// strength under the title and the transport, and would have needed a
  /// second scrim of its own to undo the damage.
  ///
  /// What the scrim closes *to* is what changed: field at a veil rather than
  /// field at opacity, so the motion reads through the lower half of the page
  /// instead of stopping at [opaqueFrom]. The layer order is what makes that
  /// affordable — every pixel of this widget is still behind the same
  /// gradient, so the one number controlling how much shows through is the
  /// only thing anybody has to reason about. See the class doc for the
  /// legibility trade that number represents.
  ///
  /// The blurred cover underneath is **kept, not replaced**. It costs one
  /// occluded layer and it buys two things. The palette this whole surface is
  /// painted from is resolved from [artworkPath] rather than from anything on
  /// screen, so it is unaffected either way — but the *first frame* is not: a
  /// video takes a network round trip and a decode to produce its first
  /// picture, and an environment that had dropped the still would show flat
  /// field for that whole window and then cut to motion. With the still left
  /// in place the backdrop simply fades in over the picture that was already
  /// there. The second thing is failure: a video that never loads, or a track
  /// with no canvas at all, leaves the composition exactly as it has always
  /// looked rather than as a version of itself with a hole in it.
  final Widget? backdrop;

  /// Fraction of the screen's height at which the scrim reaches full
  /// strength — solid [PosterPalette.field] from here down, or field at a
  /// veil when a [backdrop] is playing. Fixed rather than measured, so the
  /// legibility guarantee is a layout contract instead of a runtime scan (see
  /// the class doc). The default sits just above where Now Playing's headline
  /// starts in its standard composition.
  final double opaqueFrom;

  /// How hard the backdrop is blurred. Heavy enough that the cover reads as
  /// atmosphere rather than a second, softer copy of itself sitting behind
  /// the record.
  final double blurSigma;

  @override
  State<PosterEnvironment> createState() => _PosterEnvironmentState();
}

class _PosterEnvironmentState extends State<PosterEnvironment>
    with PosterPaletteResolution<PosterEnvironment> {
  @override
  String? get artworkPath => widget.artworkPath;
  @override
  String get paletteSeed => widget.seed;
  @override
  PosterPalette? get paletteFallback => widget.fallback;

  @override
  void didUpdateWidget(PosterEnvironment oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artworkPath == widget.artworkPath) return;
    handleArtworkPathChanged();
  }

  /// Same fade as [PosterField]: the whole palette travels with the
  /// animation so the ink never lands a frame ahead of the field it is meant
  /// to be legible against. See that class's build method for the longer
  /// version of this reasoning — it applies unchanged here.
  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      key: ValueKey(palette.field.toARGB32()),
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.of(context, AppMotion.expressive),
      curve: AppMotion.curve,
      builder: (context, t, child) {
        final resolved = PosterPalette.lerp(paletteFrom, palette, t);
        return _Environment(
          palette: resolved,
          artworkPath: widget.artworkPath,
          backdrop: widget.backdrop,
          opaqueFrom: widget.opaqueFrom,
          blurSigma: widget.blurSigma,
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

/// The actual paint: blurred cover, backdrop, gradient scrim, content — back
/// to front.
class _Environment extends StatelessWidget {
  const _Environment({
    required this.palette,
    required this.artworkPath,
    required this.backdrop,
    required this.opaqueFrom,
    required this.blurSigma,
    required this.child,
  });

  final PosterPalette palette;
  final String? artworkPath;
  final Widget? backdrop;
  final double opaqueFrom;
  final double blurSigma;
  final Widget child;

  /// How much of the blurred cover shows through at the top of the screen,
  /// before the scrim starts closing over it. Unchanged — only the curve
  /// between here and full opacity moved.
  static const _scrimTop = 0.28;

  /// How much field the scrim still lays down over a [backdrop] at its
  /// strongest, instead of the solid [PosterPalette.field] it closes to when
  /// there is no moving cover.
  ///
  /// Without this the scrim reached alpha 1 by [opaqueFrom] and a canvas was
  /// only ever visible in the top half of the page — the record sat in
  /// motion and everything below it was a flat colour. A moving cover the
  /// page hides most of is not worth the round trip that fetched it.
  ///
  /// It is a veil rather than nothing at all because the type has to survive
  /// it. [PosterPalette] derives ink and field together from the cover, and
  /// that contrast is computed against the field — so the ink is legible on
  /// *this* colour, and on arbitrary video it is legible on nothing in
  /// particular. Holding most of the field in place keeps the ground the
  /// palette was resolved for and lets the motion read through it.
  ///
  /// One number, deliberately, rather than a per-caller knob: this is the
  /// point where "you can see the canvas" and "you can read the title" are
  /// traded off against each other, and it should be answered the same way
  /// everywhere the environment is used.
  static const _backdropVeil = 0.58;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    // At least as large as the long edge of the screen, so the square crop
    // still reaches past [opaqueFrom] on a short, wide window — a landscape
    // phone or a resized desktop test window — rather than only ever being
    // sized for portrait.
    final backdropSize = math.max(media.width, media.height) * 1.15;

    return ColoredBox(
      // The base fill. Below [opaqueFrom] this is all anyone ever sees, and
      // above it, it is what the artwork and gradient sit on top of before
      // the gradient itself takes over — so the very first frame, before the
      // cover has decoded, is already the right colour rather than a flash
      // of whatever the ambient canvas was.
      color: palette.field,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (artworkPath != null && artworkPath!.isNotEmpty)
            ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(
                    sigmaX: blurSigma,
                    sigmaY: blurSigma,
                    tileMode: TileMode.decal,
                  ),
                  child: Opacity(
                    // Faded rather than shown at full strength — this is
                    // meant to read as the record's atmosphere, not as a
                    // second, softer copy of the cover sitting behind it.
                    opacity: 0.55,
                    child: MusicArtwork(
                      size: backdropSize,
                      shape: ArtworkShape.album,
                      path: artworkPath,
                    ),
                  ),
                ),
              ),
            ),
          // Over the still, under the scrim. See [PosterEnvironment.backdrop]
          // for why this is the one place in the stack it can go, and why the
          // blurred cover above stays composed underneath it rather than
          // being swapped out for it.
          if (backdrop case final Widget moving) moving,
          // Through [PosterFalloff] rather than as three hand-placed stops.
          // The endpoints and the distance are the ones this screen was tuned
          // with — 0.28 alpha at the top, fully opaque field by [opaqueFrom] —
          // and the middle is within a few percent of where the old stop at
          // `opaqueFrom * 0.8` put it. What changes is the two kinks that
          // triple gave it: one where the scrim started steepening and one
          // where it arrived at flat field, each of which the eye reads as a
          // faint horizontal edge across a screen that is meant to be
          // atmosphere. See [PosterFalloff] for the longer version.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: PosterFalloff.vertical(
                palette.field.withValues(alpha: _scrimTop),
                // Solid field when the still is all there is, a veil when
                // something is moving under it — see [_backdropVeil].
                backdrop == null
                    ? palette.field
                    : palette.field.withValues(alpha: _backdropVeil),
                endsAt: opaqueFrom,
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}
