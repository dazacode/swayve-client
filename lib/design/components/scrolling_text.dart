/// A single line that walks itself past the edge when it is too long to sit
/// still.
///
/// Ellipsis is a good answer to "this does not fit" and a bad answer to "what
/// is this called". *Five Little Ducks | Num…* and *yumeHolic - Loliless W…*
/// are both a title the reader cannot finish, and on a phone the column is
/// never getting any wider — so the words move instead.
///
/// ## What it does not do
///
/// It does not loop like a ticker. A line that slides continuously in one
/// direction never shows the beginning of the name except in the instant it
/// wraps around, so the thing you most want to read is the thing least often on
/// screen. This walks to the end, waits, walks back, and **rests at the start**,
/// which means a glance at any moment is most likely to catch the front of the
/// title — and the resting state of the whole screen is the same as it was
/// before this widget existed.
///
/// It also does not animate anything that fits. A title inside its column gets
/// a plain [Text] with no ticker, no clip and no shader, which matters because
/// the overwhelming majority of rows in an ordinary library are exactly that.
/// The cost of this widget is paid only by the lines that need it.
///
/// ## Reduced motion
///
/// Honoured, and it costs something real: with animations switched off there is
/// no way to read the rest of a long title, so it falls back to the ellipsis it
/// replaced. Moving text is the feature, and somebody who has asked the system
/// for less movement has asked for this too. The alternative — exempting
/// ourselves because our motion is "useful" — is the reasoning behind every
/// animation that setting exists to stop.
library;

import 'package:material_ui/material_ui.dart';

/// [text] on one line, scrolled past the edge if it does not fit.
class ScrollingText extends StatefulWidget {
  const ScrollingText(
    this.text, {
    required this.style,
    this.textAlign,
    this.active = true,
    super.key,
  });

  final String text;
  final TextStyle style;
  final TextAlign? textAlign;

  /// Whether this line may move at all.
  ///
  /// False leaves it ellipsised. Exists so a caller can hold a whole list still
  /// and let one row walk — a page of twenty simultaneously sliding titles is
  /// legible only in the sense that all of it is technically readable.
  final bool active;

  @override
  State<ScrollingText> createState() => _ScrollingTextState();
}

class _ScrollingTextState extends State<ScrollingText>
    with TickerProviderStateMixin {
  /// How fast the words travel, in logical pixels per second.
  ///
  /// Slow on purpose. This is text somebody is reading rather than a marquee
  /// demanding attention, and a line that outruns the eye has to be waited out
  /// twice.
  static const _pixelsPerSecond = 34.0;

  /// How long it sits still at each end. The pause at the start is the longer
  /// of the two because it is the one that decides whether a title is readable
  /// at a glance without waiting for anything.
  static const _restAtStart = Duration(milliseconds: 2200);
  static const _restAtEnd = Duration(milliseconds: 1400);

  /// How much of the width the edges fade over, so the line dissolves at the
  /// boundary rather than being guillotined by it.
  static const _fade = 0.06;

  AnimationController? _controller;
  Animation<double>? _offset;
  double _overflow = 0;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  /// Builds — or tears down — the walk for a line that overflows by [overflow].
  ///
  /// Called from layout, so it must not call `setState`: the animation it
  /// creates drives an [AnimatedBuilder] below rather than a rebuild of this
  /// widget, and the value it needs on this frame is returned rather than
  /// stored and awaited.
  void _retune(double overflow) {
    if (overflow == _overflow && _controller != null) return;
    _overflow = overflow;

    _controller?.dispose();
    _controller = null;
    _offset = null;
    if (overflow <= 0) return;

    final travel = Duration(
      milliseconds: (overflow / _pixelsPerSecond * 1000).round().clamp(
        900,
        14000,
      ),
    );
    // The return leg is quicker than the outward one. Going back is not
    // reading — the words have been read by then — and matching the two speeds
    // makes the whole cycle feel twice as long as it needs to be.
    final back = Duration(milliseconds: (travel.inMilliseconds * 0.62).round());
    final total = _restAtStart + travel + _restAtEnd + back;

    final controller = AnimationController(vsync: this, duration: total);
    double weight(Duration part) =>
        part.inMilliseconds / total.inMilliseconds * 100;

    _offset = TweenSequence<double>([
      TweenSequenceItem(
        tween: ConstantTween<double>(0),
        weight: weight(_restAtStart),
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0,
          end: -overflow,
        ).chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: weight(travel),
      ),
      TweenSequenceItem(
        tween: ConstantTween<double>(-overflow),
        weight: weight(_restAtEnd),
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: -overflow,
          end: 0,
        ).chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: weight(back),
      ),
    ]).animate(controller);

    _controller = controller;
    controller.repeat();
  }

  @override
  Widget build(BuildContext context) {
    // Whatever a parent has already decided about this text — a
    // `DefaultTextStyle` on a poster field, an inherited colour — merged the
    // way [Text] itself would merge it, so a line that starts scrolling does
    // not also change colour.
    final resolved = DefaultTextStyle.of(context).style.merge(widget.style);

    final still = Text(
      widget.text,
      style: widget.style,
      textAlign: widget.textAlign,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    if (!widget.active ||
        MediaQuery.maybeDisableAnimationsOf(context) == true) {
      _retune(0);
      return still;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // An unbounded width means nothing is cutting this line off, so there
        // is nothing to scroll past — and measuring against infinity would make
        // every line look like it overflows by an infinite amount.
        if (!constraints.hasBoundedWidth) {
          _retune(0);
          return still;
        }

        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: resolved),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        // Half a pixel of slack. A line that measures a hair over its column
        // because of rounding would otherwise walk back and forth forever to
        // reveal nothing.
        final overflow = painter.width - constraints.maxWidth;
        // The same paragraph the still [Text] would lay out, so the height taken
        // from it *is* the height of the line this widget replaces. That is the
        // whole reason it is measured rather than derived from `fontSize *
        // height`: the two disagree by a fraction of a pixel at most sizes, and
        // a row that changes height by a fraction of a pixel when a title gets
        // long is a row that ripples the list it sits in.
        final line = painter.height;
        painter.dispose();

        _retune(overflow > 0.5 ? overflow : 0);
        final offset = _offset;
        if (offset == null) return still;

        return SizedBox(
          // The line's own measured height, stated here so that everything
          // below it may be as wide as it likes without also being as tall as
          // it likes. [OverflowBox], which is what actually lets the words
          // exceed the column, sizes itself to the *biggest* its constraints
          // allow — and inside a column the height allowed is infinite.
          height: line,
          child: ClipRect(
            child: ShaderMask(
              // Both edges, not just the trailing one. On the return leg the
              // words are entering from the right and leaving at the left, and
              // a fade on one side only makes half the cycle look like a
              // rendering fault.
              shaderCallback: (bounds) => LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: const [
                  Color(0x00000000),
                  Color(0xFF000000),
                  Color(0xFF000000),
                  Color(0x00000000),
                ],
                stops: const [0, _fade, 1 - _fade, 1],
              ).createShader(bounds),
              blendMode: BlendMode.dstIn,
              child: AnimatedBuilder(
                animation: offset,
                builder: (context, child) => Transform.translate(
                  offset: Offset(offset.value, 0),
                  child: child,
                ),
                // Built once and slid, rather than laid out per frame. The line
                // is wider than its box by definition here, so it is given the
                // room it actually wants and moved inside the clip.
                //
                // [OverflowBox] and not a [SizedBox] of the measured width,
                // which is what this used to be and which silently did nothing:
                // a sized box *enforces* the constraints handed to it, so a box
                // asked for 686 points inside a 120 point column comes out 120
                // points wide, the paragraph is clipped to its own edge, and
                // sliding it left reveals blank space where the rest of the
                // title should have been. Relaxing the constraint is the only
                // thing that actually hands the words the room; letting the
                // text take its natural width also means the walk and the
                // measurement can never disagree by a rounding error.
                child: OverflowBox(
                  maxWidth: double.infinity,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    widget.text,
                    style: widget.style,
                    textAlign: widget.textAlign,
                    maxLines: 1,
                    softWrap: false,
                    // No ellipsis on this copy. It has been given its full
                    // width, so there is nothing to shorten — and
                    // `TextOverflow.clip` is what lets the shader do the fading
                    // instead of three dots appearing mid-walk.
                    overflow: TextOverflow.clip,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
