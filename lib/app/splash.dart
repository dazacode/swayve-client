import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../core/audio/launch_sting.dart';
import '../core/native/chrome_bridge.dart';
import '../design/brand/swayve_mark.dart';
import '../design/tokens/app_colors.dart';

/// The launch animation, and the rule about when it is allowed to leave.
///
/// The mark assembles itself: the S arrives alone in the middle of the screen,
/// then slides left into its place in the lockup while the four bars deal out
/// from behind it, each one springing past its mark and settling back. The
/// ground travels from Signal Blue through violet to magenta underneath, and
/// the whole thing scales up a touch and dissolves into the app.
///
/// ## Why it is a gate rather than a screen
///
/// Because a splash that is only a splash is dead time, and this one is not
/// meant to be. [ready] says whether the app behind it has finished the work
/// `_Bootstrap` starts after the first frame — opening the sync engine,
/// restoring plugins, waking the audio stack. The animation and that work run
/// **at the same time**, and the overlay leaves when the later of the two
/// finishes, so on a cold launch the person is watching the logo instead of
/// watching a half-built Home, and on a warm one they lose nothing at all: the
/// animation is the floor, never an addition to it.
///
/// The wait has a ceiling ([_maxHold]) for the case the gate cannot see. A
/// first-run sync or a plugin reaching for a network that is not there can take
/// as long as it likes, and a splash that waited for it would be a logo somebody
/// has to force-quit. Past the ceiling the app is revealed mid-load, which is
/// what every screen in it is already written to survive.
///
/// The child is built and laid out for the whole time this is on screen. That
/// is the point — it is warming up behind the animation, not waiting for it.
class SplashGate extends StatefulWidget {
  const SplashGate({required this.ready, required this.child, super.key});

  /// Whether startup work has finished. Latching it is the caller's business;
  /// this only ever watches it turn true once.
  final bool ready;

  final Widget child;

  /// How long the mark takes to assemble itself.
  static const Duration _intro = Duration(milliseconds: 1250);

  /// The dissolve into the app. Public because startup has one thing it must
  /// not do until the overlay has gone, and guessing at the number would be a
  /// second copy of it.
  static const Duration exitDuration = Duration(milliseconds: 350);

  /// The longest the finished mark will sit there waiting for [ready].
  static const Duration _maxHold = Duration(milliseconds: 2500);

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: SplashGate._intro,
  );
  late final AnimationController _exit = AnimationController(
    vsync: this,
    duration: SplashGate.exitDuration,
  );

  /// A very small breath, and only while the mark is held waiting on startup.
  /// A logo frozen perfectly still for two seconds reads as a hang; the same
  /// logo moving three per cent reads as a machine that is busy. It never runs
  /// on a launch that was ready in time, which is nearly all of them.
  late final AnimationController _held = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  Timer? _ceiling;

  /// Set once the overlay has finished leaving, at which point it stops being
  /// built at all — an invisible full-screen layer that still eats taps is a
  /// bug people report as "the first tap after opening does nothing".
  bool _gone = false;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;

    // The native tab bar is not Flutter's to stack under this overlay — it is
    // a `UITabBarController` drawn by UIKit above everything the engine
    // renders, so "in front of everything" is not something this widget can
    // achieve by being painted last. It has to ask.
    //
    // `ChromeBridge.holdForBoot` already keeps the bar away from launch, and
    // it is not enough on its own: this gate is an overlay *over* the shell,
    // built at the same time so the app can warm up behind the animation — so
    // `MobileShell` mounts, quite correctly reports that its four tabs now
    // exist, and releases that hold while the logo is still on screen. This
    // entry is the splash's own, and it outlives the shell's release.
    ChromeBridge.enter(this, ChromePresentationKind.immersive);

    // "Reduce motion" is not a request for a faster animation, it is a request
    // for no animation, and this is the one screen in the app whose entire
    // content is movement. So it keeps the brand — a moment of Signal Blue with
    // the finished mark on it, which is also what the native launch screen
    // shows — and drops every part that travels.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _intro.duration = Duration.zero;
      _exit.duration = const Duration(milliseconds: 120);
    }

    // On the same frame as the animation, and that is the whole contract with
    // `LaunchSting`: the file was decoded during startup precisely so that
    // firing it here costs nothing and the four notes land on the four frames
    // they were written for. It answers with silence whenever the setting is
    // off or somebody else is already using the speaker, so there is nothing to
    // ask about here.
    //
    // Not under the reduce-motion branch above. Someone who has asked for less
    // movement has not asked for less sound, and the two settings are separate
    // on every platform that offers them.
    LaunchSting.start();
    _intro.forward().whenComplete(_maybeLeave);
    if (!widget.ready) {
      _ceiling = Timer(SplashGate._maxHold, _leave);
    }
  }

  @override
  void didUpdateWidget(SplashGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ready && !oldWidget.ready) _maybeLeave();
  }

  @override
  void dispose() {
    // Safety net for the paths that never reach the exit's completion — a
    // rebuild that swaps this gate out, a hot restart. Leaving a stale entry
    // behind would hide the tab bar for the rest of the process.
    ChromeBridge.leave(this);
    _ceiling?.cancel();
    _intro.dispose();
    _exit.dispose();
    _held.dispose();
    super.dispose();
  }

  /// True from the moment the overlay starts leaving. Nothing may restart the
  /// hold or re-trigger the exit past this point — the ceiling can fire while
  /// the intro is still running on a slow enough device, and the intro
  /// completing *afterwards* must not set the mark breathing on its way out.
  bool get _leaving => _exit.isAnimating || _exit.isCompleted || _gone;

  /// Leaves only when both halves are done. Called from each half, so whichever
  /// finishes second is the one that actually starts the exit.
  void _maybeLeave() {
    if (_leaving || !_intro.isCompleted) return;
    if (!widget.ready) {
      if (!_held.isAnimating) _held.repeat(reverse: true);
      return;
    }
    _leave();
  }

  void _leave() {
    if (_leaving) return;
    _ceiling?.cancel();
    _held.stop();
    // From wherever the intro got to. The ceiling can fire mid-assembly on a
    // machine slow enough that the animation itself is behind, and cutting to
    // a finished mark before dissolving it would be a jump on exactly the
    // device least able to hide one.
    _exit.forward().whenComplete(() {
      // Released as the dissolve finishes rather than when it starts, so the
      // bar arrives into the app rather than appearing through the logo.
      ChromeBridge.leave(this);
      if (mounted) setState(() => _gone = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_gone) return widget.child;

    return Stack(
      // Tight constraints for the shell underneath, exactly as it would get
      // standing on its own as `home`. Left loose it would size itself against
      // an unbounded box on the one frame that matters most.
      fit: StackFit.expand,
      children: [
        widget.child,
        // Absorbs everything while it is up. The app underneath is live and
        // laid out, and a tap that landed on a row nobody can see would open a
        // screen nobody asked for.
        Positioned.fill(
          child: AbsorbPointer(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: Listenable.merge([_intro, _exit, _held]),
                builder: (context, _) => CustomPaint(
                  painter: _SplashPainter(
                    intro: _intro.value,
                    exit: _exit.value,
                    held: _held.isAnimating ? _held.value : 0,
                  ),
                  size: Size.infinite,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The ground's journey, stated once in the palette and read here.
///
/// The three values used to live in this file, which was fine while the splash
/// was the only thing that swept blue to magenta. It isn't: `ConfettiBurst`
/// throws the same three, so they are a brand fact now rather than a detail of
/// this animation. See [AppColors.skyStart].
const Color _skyStart = AppColors.skyStart;
const Color _skyMid = AppColors.skyMid;
const Color _skyEnd = AppColors.skyEnd;

/// Where the mark sits, and how much of the screen it takes.
const double _markFraction = 0.52;
const double _markMaxWidth = 300;

/// Fractions of the intro. Written as a schedule rather than as four separate
/// controllers because they overlap on purpose — the S is still settling when
/// the first bar leaves, and the bars are still landing while the lockup
/// finishes sliding into place. Timelines that overlap read as one movement;
/// timelines that queue read as a list of things happening.
const double _glyphIn = 0.30;
const double _shiftFrom = 0.32;
const double _shiftTo = 0.90;
const double _barsFrom = 0.34;
const double _barStagger = 0.044;
const double _barTravel = 0.44;

/// Paints the whole splash: ground, then the bars behind the S, then the S.
class _SplashPainter extends CustomPainter {
  const _SplashPainter({
    required this.intro,
    required this.exit,
    required this.held,
  });

  /// The mark assembling, 0 to 1.
  final double intro;

  /// The dissolve, 0 to 1.
  final double exit;

  /// The hold breath, 0 to 1, and 0 whenever it is not running.
  final double held;

  @override
  void paint(Canvas canvas, Size size) {
    final leaving = Curves.easeInCubic.transform(exit);
    final opacity = 1 - leaving;
    if (opacity <= 0) return;

    _paintGround(canvas, size, opacity);

    // How big the mark is drawn, before anything animates it. The cap matters
    // on a tablet and on the desktop window, where half the width is a logo
    // the size of a dinner plate.
    final markWidth = math.min(size.width * _markFraction, _markMaxWidth);
    final scale = markWidth / SwayveMark.viewBox.width;

    // Three things move the mark as a whole, and they are separate because
    // they mean different things: the arrival (a small pop as the S appears),
    // the breath (only ever while held), and the exit (drifting larger as it
    // dissolves, so it reads as passing over the viewer rather than shrinking
    // away from them).
    final arrival = Curves.easeOutBack.transform(
      (intro / _glyphIn).clamp(0.0, 1.0),
    );
    final breath = math.sin(held * math.pi) * 0.02;
    final grow = 0.88 + 0.12 * arrival + breath + 0.14 * leaving;

    // The S starts centred on the screen and ends where it belongs in the
    // lockup, which is left of centre because there are four bars to its right.
    // Half the difference in the two boxes' widths is exactly that distance.
    final shift =
        (SwayveMark.viewBox.width - SwayveMark.glyphRight) /
        2 *
        (1 -
            Curves.easeOutCubic.transform(
              ((intro - _shiftFrom) / (_shiftTo - _shiftFrom)).clamp(0.0, 1.0),
            ));

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(grow * scale);
    // Logo space from here down, with the artboard's centre at the origin.
    canvas.translate(
      shift - SwayveMark.viewBox.width / 2,
      -SwayveMark.viewBox.height / 2,
    );

    // The S fades in over the same stretch it pops in over, so it arrives
    // rather than appearing. Linear rather than on [arrival], which overshoots
    // past one and would clip an alpha.
    final ink = Paint()
      ..color = const Color(
        0xFFFFFFFF,
      ).withValues(alpha: opacity * (intro / _glyphIn).clamp(0.0, 1.0))
      ..isAntiAlias = true;

    _paintBars(canvas, ink);
    canvas.drawPath(SwayveMark.glyph, ink);
    canvas.restore();
  }

  /// The ground: one hue travelling from blue through violet to magenta, drawn
  /// as a gradient between a lifted and a deepened version of wherever it has
  /// got to, so a flat fill does not read as flat.
  void _paintGround(Canvas canvas, Size size, double opacity) {
    final journey = Curves.easeInOutSine.transform(
      (intro / _shiftTo).clamp(0.0, 1.0),
    );
    final hue = journey < 0.5
        ? Color.lerp(_skyStart, _skyMid, journey * 2)!
        : Color.lerp(_skyMid, _skyEnd, (journey - 0.5) * 2)!;

    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              hue,
              const Color(0xFFFFFFFF),
              0.12,
            )!.withValues(alpha: opacity),
            Color.lerp(
              hue,
              const Color(0xFF000000),
              0.32,
            )!.withValues(alpha: opacity),
          ],
        ).createShader(rect),
    );
  }

  /// The four bars, sliding out from behind the S.
  ///
  /// The clip is what makes that sentence true rather than approximately true.
  /// Every bar starts far enough left that its right edge is at the S's, and
  /// the layer is clipped to everything right of that line — so a bar on its
  /// way out is genuinely hidden by the initial rather than merely painted
  /// under it, which would leave it showing through the letterform's counters.
  void _paintBars(Canvas canvas, Paint ink) {
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(
        SwayveMark.glyphRight,
        // Generous vertically and to the right: the spring overshoots past the
        // artboard's right edge on the way to settling, and a clip drawn to the
        // viewBox would chop the overshoot off — which is the one frame of the
        // movement anybody would actually notice being wrong.
        -SwayveMark.viewBox.height,
        SwayveMark.viewBox.width * 2,
        SwayveMark.viewBox.height * 2,
      ),
    );

    for (var i = 0; i < SwayveMark.bars.length; i++) {
      final start = _barsFrom + i * _barStagger;
      final progress = ((intro - start) / _barTravel).clamp(0.0, 1.0);
      if (progress <= 0) continue;

      // Each bar begins with its right edge on the S's, which is a different
      // starting point per bar — they are stacked behind the initial, not
      // queued behind each other — and therefore a different distance to
      // travel. Leaving together and arriving at four different times is what
      // makes it read as a hand of cards being fanned rather than as four
      // identical slides.
      final from = SwayveMark.glyphRight - SwayveMark.barWidth[i];
      final travelled = _spring.transform(progress);
      final dx = (from - SwayveMark.barLeft[i]) * (1 - travelled);

      canvas.save();
      canvas.translate(dx, 0);
      canvas.drawPath(SwayveMark.bars[i], ink);
      canvas.restore();
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_SplashPainter old) =>
      old.intro != intro || old.exit != exit || old.held != held;
}

/// Overshoot, deliberately softer than [Curves.easeOutBack].
///
/// The overshoot is a *proportion* of the distance travelled, and the four bars
/// travel four different distances — so the outermost bar springs furthest past
/// its mark. That is not a defect to be normalised away: a thing moving faster
/// overshoots more, and correcting for it would make the fan look like four
/// unrelated objects that happen to stop at the same moment. What the softer
/// tension buys is that even the longest of those overshoots stays inside the
/// screen on a narrow phone.
const Curve _spring = _Overshoot(1.05);

class _Overshoot extends Curve {
  const _Overshoot(this.tension);

  final double tension;

  @override
  double transformInternal(double t) {
    final u = t - 1;
    return 1 + (tension + 1) * u * u * u + tension * u * u;
  }
}
