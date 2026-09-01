/// The moving cover: a plugin's [SwayveVisualKind.motionArtwork] played as
/// scenery behind the record on Now Playing.
///
/// ## Why this is a backdrop and not a screen
///
/// A visual used to have exactly one home in this app — `VisualStage`, a
/// full-screen black takeover reached from a row in the player's overflow
/// menu. That is the right shape for a *music video*, which is a thing with a
/// beginning that somebody chose to watch, and the wrong shape for everything
/// the SDK calls a motion cover. The SDK says so itself, in as many words: a
/// motion cover "is scenery: it is short, it is meant to be looked past rather
/// than at, and it is expected to run for as long as the song does". Putting
/// scenery on a black screen of its own, behind a menu, asks somebody to
/// choose to stare at wallpaper.
///
/// So the two kinds part company here. `visual.kind` had been read by nothing
/// at all; now it decides which surface the media lands on, and this file is
/// the half that never takes the page over.
///
/// ## Why not the web view
///
/// Because the frame this draws in is *behind the player*, on every track,
/// for the length of every song. `VisualStage` renders through
/// `webview_flutter` and a hand-written HTML document, which for one
/// deliberately-entered screen is a fair trade — the surface is already there
/// for plugin embeds and no new dependency was needed. As an ambient layer it
/// is not: it means a browser engine, a document parse and a platform view
/// standing up and coming down on every skip, to draw a few hundred kilobytes
/// of square MP4. `video_player` is the instrument for that, and it also fixes
/// the framing — the document's `object-fit: contain` is why the stage
/// letterboxes, and scenery has to fill its frame or it is a picture with
/// black bars behind an album cover.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayveVisual, SwayveVisualKind;
import 'package:video_player/video_player.dart';

import '../../design/design.dart';

/// One motion cover, playing muted and looping, sized to fill whatever box it
/// is given.
///
/// Draws nothing at all until the first frame has decoded — see [build] — so a
/// caller can hand this to a layout unconditionally and get the composition it
/// already had while the media is on its way, or forever if the media never
/// arrives.
class MotionBackdrop extends StatefulWidget {
  const MotionBackdrop({required this.visual, super.key});

  /// The media to play. Only [SwayveVisualKind.motionArtwork] belongs here;
  /// a [SwayveVisualKind.video] is content and goes to `VisualStage`.
  final SwayveVisual visual;

  /// Whether this platform can play one at all.
  ///
  /// Android and iOS, which is `video_player`'s coverage on the platforms this
  /// app builds for and — not by coincidence — exactly what
  /// `PluginHostContext.supportedEmbedsHere()` already answers for plugin
  /// embeds. Visuals have been a mobile feature since they existed, and the
  /// desktop composition keeps the blurred still it has always had rather than
  /// gaining a second video stack (`media_kit`) for one decorative layer.
  ///
  /// A function of the platform rather than a `const`, for the reason
  /// `supportedEmbedsHere` gives for the same shape: one constant would have
  /// to be one answer for all of them.
  static bool get supportedHere => Platform.isAndroid || Platform.isIOS;

  @override
  State<MotionBackdrop> createState() => _MotionBackdropState();
}

class _MotionBackdropState extends State<MotionBackdrop> {
  VideoPlayerController? _player;

  /// Set once the first frame has decoded and the surface is worth showing.
  ///
  /// Held separately from `_player?.value.isInitialized` because it is also
  /// what the fade is driven from, and it must survive a controller that has
  /// since reported an error — see [_watch], which takes the picture back
  /// down rather than leaving a frozen frame behind the record.
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start(widget.visual));
  }

  @override
  void didUpdateWidget(MotionBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Compared on the address rather than on the whole visual: a provider that
    // answered the same URL with a duration filled in on the second ask has
    // not given us a different film to play, and tearing the surface down to
    // find that out would be a black flash on a track change.
    if (oldWidget.visual.uri == widget.visual.uri) return;
    _stop();
    unawaited(_start(widget.visual));
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Future<void> _start(SwayveVisual visual) async {
    final player = VideoPlayerController.networkUrl(
      visual.uri,
      // The single most important line in this file. `video_player` configures
      // the platform's audio session when it starts, and on iOS the default
      // category is the exclusive one — so a muted decorative layer would
      // interrupt the song it is decorating, which is the exact opposite of
      // what a visual is for. The SDK's own contract says as much from the
      // other side: "the host keeps playing the track it resolved through
      // `SwayveStreamProvider` and renders this behind it muted". Mixing is
      // how that promise is kept.
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _player = player;

    try {
      await player.initialize();
    } catch (_) {
      // Swallowed rather than reported. There is no audience for this: nothing
      // on screen is missing — the blurred cover is still exactly where it has
      // always been — and a message about a decorative layer failing would be
      // an interruption raised over a page where nothing went wrong from the
      // listener's point of view. `PluginCatalog` has already logged anything
      // the plugin got wrong on the way to producing this address.
      await player.dispose();
      if (identical(_player, player)) _player = null;
      return;
    }

    // A skip, or this widget going away, while the round trip was in flight.
    // Whoever replaced us owns the field now.
    if (!mounted || !identical(_player, player)) {
      await player.dispose();
      return;
    }

    await player.setVolume(0);
    await player.setLooping(visual.loops);
    await player.play();
    if (!mounted || !identical(_player, player)) return;

    player.addListener(_watch);
    setState(() => _showing = true);
  }

  /// Takes the picture down if the stream fails after it has started.
  ///
  /// The alternative is worse than nothing: a network that drops mid-song
  /// leaves the platform view holding whichever frame it had last, so the
  /// "moving" cover silently becomes a still one that does not match the
  /// record and never will. Falling back to the blurred artwork underneath is
  /// the state this screen is designed around, and it is one fade away.
  void _watch() {
    final player = _player;
    if (player == null || !player.value.hasError || !_showing) return;
    setState(() => _showing = false);
  }

  void _stop() {
    final player = _player;
    _player = null;
    _showing = false;
    if (player == null) return;
    player.removeListener(_watch);
    unawaited(player.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;

    // Deliberately an empty box rather than a colour, a shimmer or anything
    // else standing in. Whatever is behind this in the stack is already the
    // right picture — see `PosterEnvironment.backdrop` — and painting over it
    // while waiting would replace a good composition with a placeholder for a
    // layer nobody asked for by name.
    if (player == null || !_showing) return const SizedBox.shrink();

    final size = player.value.size;

    return IgnorePointer(
      // Faded in rather than cut to. The still underneath and the first frame
      // of the video are two different pictures of the same record, and
      // swapping one for the other in a single frame reads as a glitch on a
      // surface whose entire job is to be atmosphere. [AppMotion.expressive]
      // is the same span the environment's own palette cross-fade uses, so the
      // two land together when a track change brings both.
      //
      // A [TweenAnimationBuilder] rather than an [AnimatedOpacity], and for a
      // reason that is easy to get wrong: this subtree does not exist at all
      // until the first frame has decoded, so an implicitly animated widget
      // would be *built* already at its target and animate nothing. The
      // builder runs its tween from the moment it is first inserted, which is
      // the moment there is something to fade. It is also what
      // [PosterEnvironment] uses one layer down, so the reduce-motion answer
      // is the same one on both.
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: 1),
        duration: AppMotion.of(context, AppMotion.expressive),
        curve: AppMotion.curve,
        builder: (context, t, child) => Opacity(opacity: t, child: child),
        child: ClipRect(
          // Cover, not contain. Scenery fills its frame; the alternative is
          // the letterboxing `VisualStage` still has, which behind a record
          // would read as a black band across the top of the page.
          //
          // A crop is unavoidable either way, because a moving cover arrives
          // in whatever shape its source authored it in and the frame it is
          // filling is a phone: TIDAL's animated covers are square, and a
          // Spotify canvas is 9:16 portrait. The only question is whether the
          // crop happens in the picture or in the page. Nothing here reads
          // `visual.aspectRatio` to decide, which is what lets a source with a
          // new shape arrive without touching this.
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              // The decoded size rather than `visual.aspectRatio`. The
              // provider's figure is what the layout is *reserved* against
              // before a byte arrives, which matters to a surface that would
              // resize under the composition; nothing here is reserved, this
              // fills whatever box it was given, and by this point the media
              // has told us what it actually is.
              width: size.width,
              height: size.height,
              child: VideoPlayer(player),
            ),
          ),
        ),
      ),
    );
  }
}
