import 'package:material_ui/material_ui.dart';

import '../../core/models/collections.dart';
import '../../core/utils/touch.dart';
import '../theme/music_theme.dart';
import '../tokens/app_space.dart';

/// The heart. One control, everywhere a song or a record appears.
///
/// **Shape carries the state, never colour.** Filled, half-filled, outlined —
/// three silhouettes, so the control still reads for somebody who cannot
/// separate the two inks, and the state travels on the semantics node as well
/// (§50). That is also what lets the filled state be drawn in the ordinary
/// primary ink rather than reaching for a second hue.
///
/// **Never the accent, and never red.** The accent means exactly one thing in
/// this product — *this is the live thing* — and it is the playing record's own
/// colour, so it changes every three minutes. A like is a fact about a song
/// that stays true when the music stops. Red is worse: the only red in either
/// ground is [MusicTheme.negative], and negative means something failed.
///
/// **Never a spinner, and never an error.** A like is written to this device
/// before anything is sent anywhere, and what happens after that — a phone
/// queueing it for a computer that is asleep — is deliberately not this
/// button's business. Anything here that could take time would be an interface
/// lying about where the work is.
///
/// **Always drawn.** It used to appear under the pointer only, on the argument
/// that an outline on every row of a long list is a column of identical
/// furniture. That argument loses to a plainer one: there is no hover on a
/// phone, so on the device most of this app runs on the heart did not exist —
/// liking a song meant opening its overflow menu, and a control most people
/// cannot find is not a control.
class LikeButton extends StatelessWidget {
  const LikeButton({
    required this.state,
    required this.onPressed,
    required this.semanticLabel,
    this.color,
    this.dimColor,
    this.iconSize = 18,
    this.target,
    super.key,
  });

  /// The two-state form, for a single song.
  const LikeButton.track({
    required bool liked,
    required VoidCallback onPressed,
    required String semanticLabel,
    Color? color,
    Color? dimColor,
    double iconSize = 18,
    double? target,
    Key? key,
  }) : this(
          state: liked ? LikeState.all : LikeState.none,
          onPressed: onPressed,
          semanticLabel: semanticLabel,
          color: color,
          dimColor: dimColor,
          iconSize: iconSize,
          target: target,
          key: key,
        );

  final LikeState state;
  final VoidCallback onPressed;

  /// Names the thing being liked — "Like", or "Like GNX". The state is added
  /// here rather than folded into the caller's string, so every heart in the
  /// product announces itself the same way.
  final String semanticLabel;

  /// The ink a liked heart is drawn in. Defaults to the ground's primary text
  /// colour, or the poster's ink inside one.
  final Color? color;

  /// The ink an unliked heart is drawn in — one step back, so a column of
  /// hollow hearts recedes behind the songs it belongs to.
  final Color? dimColor;

  final double iconSize;

  /// The tap target, or null for whatever the device this is running on needs.
  ///
  /// This used to default to a flat 32, with a note saying a list row this
  /// dense cannot spend 44 on something that is not the row's own action. That
  /// is a true statement about a mouse, which lands exactly where it is
  /// pointed, and it was written as though it were a statement about width. It
  /// isn't: a thumb lands within about a centimetre of where it aimed, so the
  /// same 32 on a phone is a heart people miss, hit the row underneath instead,
  /// and stop reaching for.
  ///
  /// So null now resolves through [AppTouch.minTarget] — 44 on Apple, 48 on
  /// Android, and the same 32 the pointer build was drawn to on the desktop,
  /// which is why nothing on Windows moves. What grows is the *box*: [iconSize]
  /// is not touched, and an 18pt heart in a 48pt square is still an 18pt heart.
  ///
  /// Callers that want a particular size still get it — an album header passes
  /// [AppSizes.minTouchTarget] to make its heart deliberately larger than the
  /// floor. On a phone an explicit value is raised to the minimum if it falls
  /// under it, because a caller asking for 28 is asking for a proportion of a
  /// header and not for a control a thumb cannot hit. That floor is phone-only
  /// on purpose: applied everywhere it would round the desktop's own small
  /// hearts up to 32 and change a shipping layout to serve a device it isn't.
  final double? target;

  /// [target] once the device has had its say. See that field for the argument.
  double get _resolvedTarget {
    final wanted = target ?? AppTouch.minTarget;
    if (!AppTouch.isPhone) return wanted;
    return wanted < AppTouch.minTarget ? AppTouch.minTarget : wanted;
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final on = color ?? music.textPrimary;
    final off = dimColor ?? music.textSecondary;

    return Semantics(
      button: true,
      toggled: state.isComplete,
      // Spoken as well as drawn. `some` has no toggled value that is true —
      // it is neither on nor off — so it says so in words rather than rounding
      // itself down to "not liked", which is the one reading that would make
      // the next press look destructive.
      label: state == LikeState.some
          ? '$semanticLabel, some songs liked'
          : semanticLabel,
      // The node carries the tap itself. `excludeSemantics` hides the gesture
      // detector below along with everything else, and a toggle a reader can
      // hear the state of and not change is not a control.
      onTap: onPressed,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onPressed,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: _resolvedTarget,
          height: _resolvedTarget,
          child: Center(child: _glyph(on, off)),
        ),
      ),
    );
  }

  Widget _glyph(Color on, Color off) => switch (state) {
        LikeState.none =>
          Icon(Icons.favorite_border_rounded, size: iconSize, color: off),
        LikeState.all =>
          Icon(Icons.favorite_rounded, size: iconSize, color: on),
        // The outline, with the filled heart clipped to its left half laid over
        // it. Both glyphs are the same silhouette in this icon set, so the two
        // register exactly and the result is one heart half filled in — which
        // is a shape anybody can read as "part of this", and is the only way to
        // say it without inventing a colour for it.
        LikeState.some => SizedBox(
            width: iconSize,
            height: iconSize,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(Icons.favorite_border_rounded, size: iconSize, color: on),
                ClipRect(
                  clipper: const _LeftHalf(),
                  child: Icon(
                    Icons.favorite_rounded,
                    size: iconSize,
                    color: on,
                  ),
                ),
              ],
            ),
          ),
      };
}

class _LeftHalf extends CustomClipper<Rect> {
  const _LeftHalf();

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width / 2, size.height);

  @override
  bool shouldReclip(covariant CustomClipper<Rect> oldClipper) => false;
}
