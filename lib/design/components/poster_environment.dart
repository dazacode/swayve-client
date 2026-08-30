import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../theme/poster_palette.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'music_artwork.dart';
import 'poster.dart' show PosterPaletteResolution;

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
class PosterEnvironment extends StatefulWidget {
  const PosterEnvironment({
    required this.child,
    this.artworkPath,
    this.seed = '',
    this.fallback,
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

  /// Fraction of the screen's height at which the scrim reaches full
  /// opacity — solid [PosterPalette.field] from here down. Fixed rather than
  /// measured, so the legibility guarantee is a layout contract instead of a
  /// runtime scan (see the class doc). The default sits just above where Now
  /// Playing's headline starts in its standard composition.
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

/// The actual paint: blurred cover, gradient scrim, content — back to front.
class _Environment extends StatelessWidget {
  const _Environment({
    required this.palette,
    required this.artworkPath,
    required this.opaqueFrom,
    required this.blurSigma,
    required this.child,
  });

  final PosterPalette palette;
  final String? artworkPath;
  final double opaqueFrom;
  final double blurSigma;
  final Widget child;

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
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  palette.field.withValues(alpha: 0.28),
                  palette.field.withValues(alpha: 0.88),
                  palette.field,
                ],
                stops: [0.0, opaqueFrom * 0.8, opaqueFrom],
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}
