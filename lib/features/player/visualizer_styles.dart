/// Eight ways of drawing the same two numbers — [LevelEnvelope.overall] and
/// [LevelEnvelope.bands] — none of them a spectrum-analyser bar chart.
///
/// The brief for every style here is the one [VinylDisc]'s own pressing
/// already holds to: one hue, [PosterSurface]'s own ink, alpha and geometry
/// doing all the work, nothing gained by inventing a second colour. What
/// varies is the *idea* each one draws — a record's own grooves actually
/// travelling, a tonearm swinging and leaving the trail a real one would, the
/// track's own title taking a letterpress impression, an etched runout
/// groove's matrix numbers — rather than eight palette swaps of one bar
/// chart. A few of these are driven by time as well as level, the way the
/// record's own spin is: [VisualizerClock] is the one ticker every
/// time-based style shares.
library;

import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';

/// One of the eight ways to draw the music. Order here is swipe order.
enum VisualizerStyle {
  /// A record's own grooves, with a pressure wave actually travelling out
  /// from the spindle to the rim.
  runout,

  /// The track's own title, letterpressed — ghost impressions of the type
  /// sinking in behind it as the music gets louder.
  impression,

  /// A tonearm swinging toward the level, with the trail a real one leaves.
  tonearm,

  /// The hand-etched matrix numbers in a runout groove, read as a waveform.
  matrixEtch,

  /// A analogue VU needle on its own arc, drawn as a manual's own diagram.
  vu,

  /// Topographic contour lines, compressing where a band is loudest.
  contours,

  /// Small bodies in orbit — bass slow and wide, treble fast and tight.
  orbit,

  /// Two reels and the tape between them, spinning up with the music.
  spool;

  String get label => switch (this) {
    VisualizerStyle.runout => 'RUNOUT',
    VisualizerStyle.impression => 'IMPRESSION',
    VisualizerStyle.tonearm => 'TONEARM',
    VisualizerStyle.matrixEtch => 'MATRIX',
    VisualizerStyle.vu => 'VU',
    VisualizerStyle.contours => 'CONTOURS',
    VisualizerStyle.orbit => 'ORBIT',
    VisualizerStyle.spool => 'SPOOL',
  };
}

/// A continuous clock, shared by whichever style page is actually mounted.
///
/// [VinylDisc]'s spin gets this for free from [RotationTransition] — a GPU
/// transform of one rasterised frame. Nothing here can do that: every style
/// below draws a different shape as time and level both move, so this
/// repaints for real, at the display's own rate, for exactly as long as one
/// of these widgets is on screen. That is the same trade a live wallpaper or
/// a game makes, and it is bounded the same way theirs is — stopped dead the
/// moment this widget leaves the tree, and never started at all under reduce
/// motion.
mixin VisualizerClock<T extends StatefulWidget>
    on State<T>, SingleTickerProviderStateMixin<T> {
  Ticker? _ticker;
  Duration _elapsed = Duration.zero;

  /// Seconds since this page mounted. Frozen at zero under reduce motion,
  /// which is what lets every style below use it unconditionally rather than
  /// each checking the setting itself.
  double get clockSeconds => _elapsed.inMicroseconds / 1e6;

  bool get reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  /// Starts the clock, or leaves it alone if it is already running.
  ///
  /// The question this asks is [Ticker.isActive] — "has this been started and
  /// not stopped" — and not [Ticker.isTicking], which was the bug. `isTicking`
  /// is `isActive` *and* the ticker is unmuted *and* the engine is producing
  /// frames, so it answers false for a ticker that is perfectly well started
  /// and merely paused: a `TickerMode` switched off because a sheet or an
  /// action menu was raised over this route, or an app in the background. Both
  /// of those arrive here as a dependency change, which is what calls this —
  /// so raising the queue sheet from the visualiser stage called `start()` on
  /// a ticker that was already going. That asserts twice over in a debug build
  /// ("a ticker was started twice", and again on the start time it never
  /// cleared), and in a release build it silently replaces the ticker's future
  /// with a second one, leaving the first to hang unresolved for good.
  ///
  /// Muting is the framework's own answer to "stop for now, carry on later",
  /// and it needs nothing from this method: `SingleTickerProviderStateMixin`
  /// has already set it by the time [didChangeDependencies] reaches here.
  void _syncTicker() {
    if (reduceMotion) {
      _ticker?.stop();
      return;
    }
    if (_ticker?.isActive ?? false) return;
    _ticker ??= createTicker((elapsed) => setState(() => _elapsed = elapsed));
    _ticker!.start();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }
}

/// What every painter below is handed. A record, not a base class: none of
/// these need inheritance, only the same seven fields and the same two small
/// conveniences.
class VisualizerFrame {
  const VisualizerFrame({
    required this.ink,
    required this.overall,
    required this.bands,
    required this.time,
    required this.reduceMotion,
  });

  final Color ink;

  /// Roughly 0–1.4 — see [LevelEnvelope.overall].
  final double overall;

  /// Roughly 0–1.4 per entry — see [LevelEnvelope.bands]. Never trusted to
  /// be non-empty; every style reads it through [levels]/[levelAt].
  final List<double> bands;

  /// Seconds since the page mounted, frozen at 0 under reduce motion.
  final double time;

  final bool reduceMotion;

  /// [bands], or a single-entry stand-in built from [overall] when the
  /// platform hasn't reported bands — see `SoundEngineInfo.maxLevelBands`.
  List<double> get levels => bands.isEmpty ? [overall] : bands;

  /// [levels] normalised to roughly 0–1 and wrapped, so a style that wants
  /// more points than there are bands (a dozen etch marks from five bands)
  /// can ask for any index.
  double levelAt(int index) =>
      (levels[index % levels.length] / 1.4).clamp(0, 1);

  double get o => (overall / 1.4).clamp(0, 1);
}

/// Picks the widget for [style]. Every branch fills whatever box it's given
/// — the caller (`visualizer_stage.dart`) decides the box — and reads
/// exactly [ink]/[overall]/[bands]; [trackTitle] only matters to
/// [VisualizerStyle.impression].
///
/// Four of the eight own a continuous clock and build their own
/// [VisualizerFrame] from it each tick — see [VisualizerClock]. The other
/// four are pure functions of the level data, so a placeholder `time: 0`
/// and `reduceMotion: false` cost them nothing: neither field is ever read
/// by a painter that has no motion of its own to suppress.
Widget visualizerViewFor(
  VisualizerStyle style, {
  required Color ink,
  required double overall,
  required List<double> bands,
  required String trackTitle,
}) {
  switch (style) {
    case VisualizerStyle.runout:
      return _TimedView(
        ink: ink,
        overall: overall,
        bands: bands,
        painter: _RunoutPainter.new,
      );
    case VisualizerStyle.orbit:
      return _TimedView(
        ink: ink,
        overall: overall,
        bands: bands,
        painter: _OrbitPainter.new,
      );
    case VisualizerStyle.spool:
      return _TimedView(
        ink: ink,
        overall: overall,
        bands: bands,
        painter: _SpoolPainter.new,
      );
    case VisualizerStyle.tonearm:
      return _TonearmView(ink: ink, overall: overall, bands: bands);
    case VisualizerStyle.impression:
      return _ImpressionView(
        ink: ink,
        overall: overall,
        bands: bands,
        title: trackTitle,
      );
    case VisualizerStyle.matrixEtch:
      return CustomPaint(
        painter: _MatrixEtchPainter(
          VisualizerFrame(
            ink: ink,
            overall: overall,
            bands: bands,
            time: 0,
            reduceMotion: false,
          ),
        ),
        size: Size.infinite,
      );
    case VisualizerStyle.vu:
      return CustomPaint(
        painter: _VuPainter(
          VisualizerFrame(
            ink: ink,
            overall: overall,
            bands: bands,
            time: 0,
            reduceMotion: false,
          ),
        ),
        size: Size.infinite,
      );
    case VisualizerStyle.contours:
      return CustomPaint(
        painter: _ContoursPainter(
          VisualizerFrame(
            ink: ink,
            overall: overall,
            bands: bands,
            time: 0,
            reduceMotion: false,
          ),
        ),
        size: Size.infinite,
      );
  }
}

/// Wraps a time-driven painter ([_RunoutPainter], [_OrbitPainter],
/// [_SpoolPainter]) with its own [VisualizerClock], building a fresh
/// [VisualizerFrame] every tick from whichever level data it was last given.
class _TimedView extends StatefulWidget {
  const _TimedView({
    required this.ink,
    required this.overall,
    required this.bands,
    required this.painter,
  });

  final Color ink;
  final double overall;
  final List<double> bands;
  final CustomPainter Function(VisualizerFrame) painter;

  @override
  State<_TimedView> createState() => _TimedViewState();
}

class _TimedViewState extends State<_TimedView>
    with SingleTickerProviderStateMixin, VisualizerClock {
  @override
  Widget build(BuildContext context) {
    final frame = VisualizerFrame(
      ink: widget.ink,
      overall: widget.overall,
      bands: widget.bands,
      time: clockSeconds,
      reduceMotion: reduceMotion,
    );
    return RepaintBoundary(
      child: CustomPaint(painter: widget.painter(frame), size: Size.infinite),
    );
  }
}

// ---------------------------------------------------------------- runout

/// The record's own grooves, actually travelling.
///
/// [VinylDisc]'s rest-state rings are the starting point — the same five
/// radii, the same field-derived alpha — but here a pressure wave, one full
/// trip from spindle to rim every two seconds, brightens whichever groove it
/// is passing through. The wave runs whether or not anything is playing —
/// silence is a record spinning with nothing coming through the needle yet,
/// not a still photograph of one — and how sharply it brightens each groove
/// it crosses is what [overall] actually changes.
class _RunoutPainter extends CustomPainter {
  const _RunoutPainter(this.frame);
  final VisualizerFrame frame;

  static const _period = 2.0;
  static const _grooveFractions = [0.20, 0.36, 0.52, 0.68, 0.84, 1.0];

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2;
    final wave = frame.reduceMotion ? 0.0 : (frame.time / _period) % 1.0;

    for (var i = 0; i < _grooveFractions.length; i++) {
      final fraction = _grooveFractions[i];
      final distanceFromWave = (fraction - wave).abs();
      // A narrow bump: a groove lights up only while the wavefront is
      // genuinely passing through it, not for the whole revolution.
      final proximity = math.max(0, 1 - distanceFromWave * 8);
      final level = frame.levelAt(i);
      final alpha = 0.12 + proximity * (0.15 + level * 0.55);

      canvas.drawCircle(
        centre,
        maxRadius * fraction,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 + proximity * (1 + level * 2.5)
          ..color = frame.ink.withValues(alpha: alpha.clamp(0.0, 1.0)),
      );
    }

    canvas.drawCircle(
      centre,
      math.max(maxRadius * 0.03, 3),
      Paint()..color = frame.ink.withValues(alpha: 0.25 + frame.o * 0.5),
    );
  }

  @override
  bool shouldRepaint(covariant _RunoutPainter old) => true;
}

// ------------------------------------------------------------- matrix etch

/// The hand-etched matrix numbers scratched into a real pressing's runout
/// groove, read the way a barcode is: a row of hairlines whose height is a
/// band's own level, with a small per-mark jitter — seeded from the mark's
/// own index, not the clock, so it reads as an irregular hand etching rather
/// than noise — so no two ticks along the row sit at quite the height their
/// neighbours do even when the levels feeding them are identical.
class _MatrixEtchPainter extends CustomPainter {
  const _MatrixEtchPainter(this.frame);
  final VisualizerFrame frame;

  static const _markCount = 48;

  @override
  void paint(Canvas canvas, Size size) {
    final centreY = size.height / 2;
    final gap = size.width / _markCount;

    for (var i = 0; i < _markCount; i++) {
      final level = frame.levelAt(i);
      // A cheap deterministic hash, not `Random`: this has to draw the same
      // jitter every frame, or the "etching" would crawl instead of sit
      // still while only its height moves.
      final jitter = ((i * 2654435761) % 1000) / 1000;
      final height = size.height * (0.06 + level * 0.42) * (0.7 + jitter * 0.3);
      final x = gap * (i + 0.5);

      canvas.drawLine(
        Offset(x, centreY - height / 2),
        Offset(x, centreY + height / 2),
        Paint()
          ..strokeWidth = 1.4
          ..color = frame.ink.withValues(
            alpha: (0.22 + level * 0.55).clamp(0.0, 1.0),
          ),
      );
    }

    canvas.drawLine(
      Offset(0, centreY),
      Offset(size.width, centreY),
      Paint()
        ..strokeWidth = 1
        ..color = frame.ink.withValues(alpha: 0.10),
    );
  }

  @override
  bool shouldRepaint(covariant _MatrixEtchPainter old) => true;
}

// ---------------------------------------------------------------------- vu

/// A single analogue needle on its own arc — drawn the way a hi-fi manual's
/// own diagram would draw one: flat linework, a tick row, a small ceiling
/// mark, nothing rendered to look like glass or metal.
///
/// The needle's own swing already carries [LevelEnvelope]'s attack/release
/// ballistics — see that class — so this does not re-smooth it; a second
/// smoothing stage on top of the first is what makes a VU needle look
/// sluggish rather than alive.
class _VuPainter extends CustomPainter {
  const _VuPainter(this.frame);
  final VisualizerFrame frame;

  static const _sweep = math.pi * 0.7;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height * 0.82);
    final radius = math.min(size.width, size.height) * 0.62;
    final start = -math.pi / 2 - _sweep / 2;

    final arcRect = Rect.fromCircle(center: centre, radius: radius);
    canvas.drawArc(
      arcRect,
      start,
      _sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = frame.ink.withValues(alpha: 0.20),
    );

    for (var tick = 0; tick <= 10; tick++) {
      final angle = start + _sweep * (tick / 10);
      final inner = radius * 0.92;
      final major = tick % 5 == 0;
      canvas.drawLine(
        centre + Offset(math.cos(angle), math.sin(angle)) * inner,
        centre + Offset(math.cos(angle), math.sin(angle)) * radius,
        Paint()
          ..strokeWidth = major ? 1.6 : 1
          ..color = frame.ink.withValues(alpha: major ? 0.5 : 0.24),
      );
    }

    final needleAngle = start + _sweep * frame.o;
    final needleTip =
        centre +
        Offset(math.cos(needleAngle), math.sin(needleAngle)) * radius * 0.88;
    canvas.drawLine(
      centre,
      needleTip,
      Paint()
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..color = frame.ink.withValues(alpha: 0.85),
    );
    canvas.drawCircle(
      centre,
      4,
      Paint()..color = frame.ink.withValues(alpha: 0.7),
    );
  }

  @override
  bool shouldRepaint(covariant _VuPainter old) => true;
}

// ---------------------------------------------------------------- tonearm

/// A tonearm swinging toward the level, with a real trail behind it —
/// several ghost copies of the needle sampled from the last half-second or
/// so, each fainter than the last, the way a slow shutter would actually
/// catch one moving. [_TimedView] doesn't fit this one: a trail needs a
/// short history of readings, not just the current instant, so this widget
/// keeps its own tiny [_trail] buffer, sampled at a fixed rate off its own
/// [VisualizerClock] rather than once per rebuild — rebuilds arrive at
/// whatever rate [LevelEnvelope] happens to notify at, and sampling on that
/// would make the trail's own pacing depend on the audio rather than on
/// time, which is what actually makes a motion trail read as motion.
class _TonearmView extends StatefulWidget {
  const _TonearmView({
    required this.ink,
    required this.overall,
    required this.bands,
  });

  final Color ink;
  final double overall;
  final List<double> bands;

  @override
  State<_TonearmView> createState() => _TonearmViewState();
}

class _TonearmViewState extends State<_TonearmView>
    with SingleTickerProviderStateMixin, VisualizerClock {
  static const _sampleInterval = 0.06;
  static const _trailLength = 6;

  final List<double> _trail = [];
  double _lastSample = -1;

  void _maybeSample(double o) {
    if (reduceMotion) return;
    if (clockSeconds - _lastSample < _sampleInterval) return;
    _lastSample = clockSeconds;
    _trail.add(o);
    while (_trail.length > _trailLength) {
      _trail.removeAt(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final frame = VisualizerFrame(
      ink: widget.ink,
      overall: widget.overall,
      bands: widget.bands,
      time: clockSeconds,
      reduceMotion: reduceMotion,
    );
    _maybeSample(frame.o);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _TonearmPainter(frame, List.unmodifiable(_trail)),
        size: Size.infinite,
      ),
    );
  }
}

class _TonearmPainter extends CustomPainter {
  const _TonearmPainter(this.frame, this.trail);

  final VisualizerFrame frame;

  /// Oldest first. The current position is [frame.o], not the last trail
  /// entry — the trail is purely the ghosts left behind it.
  final List<double> trail;

  /// Where the pivot sits, as a fraction of the canvas — off to one side and
  /// low, the way a real deck's arm mounts beside the platter rather than
  /// above its centre.
  static const _pivot = Alignment(-0.55, 0.7);
  static const _sweep = math.pi * 0.32;
  static const _rest = -math.pi * 0.62;

  double _angleFor(double o) => _rest + _sweep * o;

  @override
  void paint(Canvas canvas, Size size) {
    final pivot = _pivot.withinRect(Offset.zero & size);
    final length = math.min(size.width, size.height) * 0.62;

    for (var i = 0; i < trail.length; i++) {
      final age = trail.length - i;
      final alpha = 0.28 * (1 - age / (trail.length + 1));
      if (alpha <= 0.01) continue;
      final angle = _angleFor(trail[i]);
      canvas.drawLine(
        pivot,
        pivot + Offset(math.cos(angle), math.sin(angle)) * length,
        Paint()
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round
          ..color = frame.ink.withValues(alpha: alpha.clamp(0.0, 1.0)),
      );
    }

    final angle = _angleFor(frame.o);
    canvas.drawLine(
      pivot,
      pivot + Offset(math.cos(angle), math.sin(angle)) * length,
      Paint()
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = frame.ink.withValues(alpha: 0.85),
    );
    canvas.drawCircle(
      pivot,
      5,
      Paint()..color = frame.ink.withValues(alpha: 0.6),
    );

    // The record it's tracking — a single rim, quiet, so the arm reads
    // against something rather than floating in empty field.
    canvas.drawCircle(
      pivot + Offset(length * 0.7, 0),
      length * 0.62,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = frame.ink.withValues(alpha: 0.12),
    );
  }

  @override
  bool shouldRepaint(covariant _TonearmPainter old) => true;
}

// ------------------------------------------------------------- impression

/// The track's own title, letterpressed.
///
/// Three ghost copies of the title sit behind the live one, each offset in a
/// different direction and driven by a different band, at low alpha — the
/// way ink spreads a little under a letterpress plate the harder it's
/// struck. This is the one style here that draws from the product's own
/// stated identity: "the interface's identity is largely typographic," per
/// `pubspec.yaml`'s own note on why Geist is bundled at all — so the
/// visualiser that leans into that is words, not a chart.
class _ImpressionView extends StatelessWidget {
  const _ImpressionView({
    required this.ink,
    required this.overall,
    required this.bands,
    required this.title,
  });

  final Color ink;
  final double overall;
  final List<double> bands;
  final String title;

  @override
  Widget build(BuildContext context) {
    final frame = VisualizerFrame(
      ink: ink,
      overall: overall,
      bands: bands,
      time: 0,
      reduceMotion: false,
    );
    final upper = title.toUpperCase();

    return LayoutBuilder(
      builder: (context, constraints) {
        // Scaled off the box rather than a fixed size, so this reads the
        // same on a phone's portrait stage and a desktop window.
        final fontSize = (constraints.maxWidth / 9).clamp(28.0, 96.0);
        final style = TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w900,
          height: 1.02,
          fontSize: fontSize,
          color: ink,
        );

        Widget ghost(Offset offset, double level, {double weight = 1}) =>
            Transform.translate(
              offset: offset * (0.4 + level * weight),
              child: Opacity(
                opacity: (0.08 + level * 0.22).clamp(0.0, 1.0),
                child: Text(
                  upper,
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            );

        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.xl),
            child: Stack(
              alignment: Alignment.center,
              children: [
                ghost(const Offset(10, 10), frame.levelAt(0)),
                ghost(const Offset(-9, 8), frame.levelAt(1)),
                ghost(const Offset(0, -11), frame.levelAt(2), weight: 1.2),
                Text(
                  upper,
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// --------------------------------------------------------------- contours

/// A topographic reading of the same five bands: the circle is cut into one
/// wedge per band, and within a wedge the contour lines pull closer together
/// as that band gets louder — "steeper terrain" — rather than any one line
/// moving. Nothing here is a ring at a fixed radius the way [_RunoutPainter]
/// draws one; every arc's radius is a function of how loud its wedge is.
class _ContoursPainter extends CustomPainter {
  const _ContoursPainter(this.frame);
  final VisualizerFrame frame;

  static const _ringsPerWedge = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2;
    final levels = frame.levels;
    final wedgeAngle = (2 * math.pi) / levels.length;

    for (var band = 0; band < levels.length; band++) {
      final level = frame.levelAt(band);
      // Louder = the rings crowd toward the rim, leaving a wide plain near
      // the centre; quiet = the rings spread out evenly. `pow` bends the
      // spacing rather than scaling it, which is what makes the crowding
      // read as compression instead of as a simple resize.
      final start = wedgeAngle * band - math.pi / 2;
      for (var ring = 1; ring <= _ringsPerWedge; ring++) {
        final t = ring / _ringsPerWedge;
        final bent = math.pow(t, 1 + level * 2.2).toDouble();
        final radius = maxRadius * (0.15 + bent * 0.85);

        canvas.drawArc(
          Rect.fromCircle(center: centre, radius: radius),
          start,
          wedgeAngle,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = frame.ink.withValues(
              alpha: 0.10 + (1 - t) * 0.18 + level * 0.12,
            ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ContoursPainter old) => true;
}

// ------------------------------------------------------------------ orbit

/// Small bodies in orbit rather than anything pulsing in place — the one
/// style here whose motion never stops even if the level held perfectly
/// still, the way real orbits don't. Bass is the slow, wide, outer body;
/// treble is the fast, tight one nearest the centre, the same low-outside /
/// high-inside relationship [_RunoutPainter]'s grooves and [VinylDisc]'s own
/// pressing both hold — a physical record's outer grooves genuinely carry
/// more low-frequency headroom than its inner ones, and every style here
/// that arranges bands radially keeps that the same way round.
class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.frame);
  final VisualizerFrame frame;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2;
    final levels = frame.levels;
    final step = maxRadius / (levels.length + 1);

    canvas.drawCircle(
      centre,
      math.max(maxRadius * 0.02, 2.5),
      Paint()..color = frame.ink.withValues(alpha: 0.4),
    );

    for (var band = 0; band < levels.length; band++) {
      final level = frame.levelAt(band);
      // Outermost (band 0) is slowest, matching the bass-outer convention.
      final speed = 0.15 + band * 0.22;
      final angle = frame.time * speed * 2 * math.pi;
      final radius = maxRadius - band * step + level * step * 0.35;

      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = frame.ink.withValues(alpha: 0.08),
      );

      final body = centre + Offset(math.cos(angle), math.sin(angle)) * radius;
      canvas.drawCircle(
        body,
        2.5 + level * 5,
        Paint()
          ..color = frame.ink.withValues(
            alpha: (0.35 + level * 0.55).clamp(0.0, 1.0),
          ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _OrbitPainter old) => true;
}

// ------------------------------------------------------------------ spool

/// Two reels and the tape between them — the one style here that borrows
/// from a different physical medium than the record itself, on purpose: Now
/// Playing already spends the rest of its page insisting this is a record;
/// letting one visualiser style be a cassette instead is a wink rather than
/// a contradiction; it is still nothing but flat linework, one hue, alpha
/// doing the work.
class _SpoolPainter extends CustomPainter {
  const _SpoolPainter(this.frame);
  final VisualizerFrame frame;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.min(size.width * 0.22, size.height * 0.32);
    final left = Offset(size.width * 0.28, size.height / 2);
    final right = Offset(size.width * 0.72, size.height / 2);
    final spinSpeed = 0.3 + frame.o * 2.2;
    final angle = frame.time * spinSpeed * 2 * math.pi;

    for (final hub in [left, right]) {
      canvas.drawCircle(
        hub,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = frame.ink.withValues(alpha: 0.22),
      );
      canvas.drawCircle(
        hub,
        radius * 0.16,
        Paint()..color = frame.ink.withValues(alpha: 0.5),
      );

      for (var spoke = 0; spoke < 4; spoke++) {
        final spokeAngle = angle + spoke * math.pi / 2;
        canvas.drawLine(
          hub,
          hub +
              Offset(math.cos(spokeAngle), math.sin(spokeAngle)) *
                  radius *
                  0.85,
          Paint()
            ..strokeWidth = 1
            ..color = frame.ink.withValues(alpha: 0.30),
        );
      }
    }

    // The tape: a shallow catenary-ish sag between the reels, thickened by
    // a band mapped across its own length rather than by one flat value —
    // the reel end nearest the bass sags and thickens differently than the
    // end nearest the treble.
    final levels = frame.levels;
    final path = Path()..moveTo(left.dx + radius, left.dy);
    const segments = 24;
    for (var i = 1; i <= segments; i++) {
      final t = i / segments;
      final x = left.dx + radius + (right.dx - radius - (left.dx + radius)) * t;
      final sag =
          math.sin(t * math.pi) *
          (6 + frame.levelAt((t * levels.length).floor()) * 14);
      path.lineTo(x, left.dy + sag);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 + frame.o * 2
        ..color = frame.ink.withValues(alpha: 0.35 + frame.o * 0.3),
    );
  }

  @override
  bool shouldRepaint(covariant _SpoolPainter old) => true;
}
