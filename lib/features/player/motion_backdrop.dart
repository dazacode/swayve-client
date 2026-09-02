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
///
/// ## Except on Windows
///
/// `video_player` has no Windows implementation, so the choice there is not
/// between two players — it is between a web view and nothing. The argument
/// above still holds on its own terms (a document parse per skip is real
/// cost), it is just no longer an argument against anything: the alternative
/// is a desktop that never shows a canvas at all. So Windows draws the same
/// media through `flutter_inappwebview`, which this app already ships for
/// plugin sign-in pages — see `plugin_webview_controller_desktop.dart` — with
/// `object-fit: cover` written into the document, so the framing matches the
/// mobile path rather than `VisualStage`'s letterbox.
///
/// The two implementations are chosen between in [MotionBackdrop.build] and
/// share nothing below that, deliberately: a player and a browser have
/// nothing to factor out, and the mobile path must not grow a desktop branch
/// inside it. `_VideoBackdrop` opens a network stream from `initState`, so
/// one widget deciding per-platform in `build` would still have paid for a
/// video controller Windows can never use.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayveVisual, SwayveVisualKind;
import 'package:video_player/video_player.dart';

import '../../core/database/app_database.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../design/design.dart';

/// One motion cover, playing muted and looping, sized to fill whatever box it
/// is given.
///
/// Draws nothing at all until the media is ready — see `_VideoBackdrop.build`
/// — so a caller can hand this to a layout unconditionally and get the
/// composition it already had while the media is on its way, or forever if the
/// media never arrives.
class MotionBackdrop extends StatelessWidget {
  const MotionBackdrop({required this.visual, super.key});

  /// The media to play. Only [SwayveVisualKind.motionArtwork] belongs here;
  /// a [SwayveVisualKind.video] is content and goes to `VisualStage`.
  final SwayveVisual visual;

  /// Whether this platform can play one at all.
  ///
  /// Android and iOS through `video_player`, Windows through the web view the
  /// desktop plugin surface already stands up — see the library doc comment
  /// for why those are two implementations rather than one. macOS and Linux
  /// have neither, and keep the blurred still the composition has always had.
  ///
  /// A function of the platform rather than a `const`, for the reason
  /// `supportedEmbedsHere` gives for the same shape: one constant would have
  /// to be one answer for all of them.
  static bool get supportedHere =>
      Platform.isAndroid || Platform.isIOS || Platform.isWindows;

  @override
  Widget build(BuildContext context) => Platform.isWindows
      ? _WebViewBackdrop(visual: visual)
      : _VideoBackdrop(visual: visual);
}

/// Whether a moving cover should be fetched for whatever is playing, without
/// anybody having asked for this one in particular.
///
/// Four questions, cheapest first, and each of them is a fact about the
/// device or the install rather than about the song:
///
/// * **Can this platform play one.** See [MotionBackdrop.supportedHere];
///   macOS and Linux keep the blurred still.
/// * **Has this person asked for less motion.** A moving cover is exactly
///   the kind of unrequested movement `disableAnimations` is about, and it
///   is the one thing on these surfaces that moves continuously for three
///   minutes. It is checked here, on the automatic path, and deliberately
///   *not* inside [MotionBackdrop] — somebody who reaches into the overflow
///   menu and asks for the visual by name has asked for it, and a system
///   preference about incidental animation should not overrule a direct
///   request.
/// * **Is there anything that could answer.** No visuals plugin installed
///   means no round trip and no question.
/// * **Is the switch on.** Last because it is the only one of the four that
///   touches the settings table. Absent means on; see
///   [SettingKeys.movingVisuals] for why this is the rare default-on setting
///   in a file full of default-off ones.
///
/// One function rather than a check each surface makes for itself, because
/// every surface owes all four: Now Playing and the desktop panel both hang
/// one of these behind the same record, and a gate honoured on one screen and
/// forgotten on the other is a setting that only half works.
bool wantsMotionVisuals(BuildContext context) {
  if (!MotionBackdrop.supportedHere) return false;
  if (MediaQuery.disableAnimationsOf(context)) return false;
  if (!context.read<PluginCatalog>().canFetchVisuals) return false;
  return context.read<AppDatabase>().getBoolSetting(
    SettingKeys.movingVisuals,
    fallback: true,
  );
}

/// The mobile implementation: one muted, looping `video_player` surface.
class _VideoBackdrop extends StatefulWidget {
  const _VideoBackdrop({required this.visual});

  final SwayveVisual visual;

  @override
  State<_VideoBackdrop> createState() => _VideoBackdropState();
}

class _VideoBackdropState extends State<_VideoBackdrop> {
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
  void didUpdateWidget(_VideoBackdrop oldWidget) {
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

/// The Windows implementation: the same media, in as small a document as a
/// video can be described in.
///
/// Scripting is off. Nothing here needs it, and a page built around an
/// address a plugin supplied should not be able to run anything, which leaves
/// the element's own attributes to do all of the work: `autoplay` and `muted`
/// together are what a browser requires before a video may start without a
/// click, and `muted` is separately the promise the SDK makes about scenery —
/// "the host keeps playing the track it resolved and renders this behind it
/// muted".
///
/// The framing lives in the stylesheet rather than in Flutter, and has to:
/// `object-fit: cover` inside the document is the exact counterpart of the
/// [FittedBox] the mobile path wraps its surface in, and without it a 9:16
/// canvas would letterbox behind a square cover. Nothing is blurred or dimmed
/// here — a caller wanting either composes it, the same way it would over the
/// mobile surface.
class _WebViewBackdrop extends StatelessWidget {
  const _WebViewBackdrop({required this.visual});

  final SwayveVisual visual;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: InAppWebView(
      initialData: InAppWebViewInitialData(data: _document()),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: false,
        // The desktop counterpart of the mobile path's `mixWithOthers`: this
        // has to be allowed to start on its own, because there is nobody to
        // click it, and it must never become the thing being listened to.
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        transparentBackground: true,
      ),
    ),
  );

  String _document() =>
      '<!doctype html>'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<style>'
      'html,body{margin:0;width:100%;height:100%;overflow:hidden;'
      'background:transparent}'
      'video{position:absolute;inset:0;display:block;width:100%;height:100%;'
      'object-fit:cover;background:transparent}'
      '</style>'
      '<video autoplay muted playsinline${visual.loops ? ' loop' : ''} '
      'src="${_escapeAttribute(visual.uri.toString())}"></video>';

  /// Escapes [value] for use inside a double-quoted HTML attribute.
  ///
  /// The address came from a plugin, and a plugin is not the host: an `&` in a
  /// signed media URL is ordinary and has to survive intact, and a `"` in one —
  /// however it got there — must not be able to close the attribute and start
  /// writing markup of its own. `&` is replaced first, because replacing it
  /// after the others would go back and mangle the escapes they just wrote.
  static String _escapeAttribute(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}
