/// The music video, where a plugin has one and this app cannot decode it
/// itself.
///
/// ## What this is
///
/// A plugin resolves a track to a `SwayvePlayableSource`. Most of those are a
/// media URL and go to the audio engine like anything else. One kind is not: a
/// `webEmbed` is a *page*, and the only thing a host can do with a page is
/// render it.
///
/// It used to be the only thing this did. `SwayveWebEmbed.controls` could say
/// that a page was pausable and nothing could act on it, because pausing a
/// particular service's player means calling that service's JavaScript and a
/// host that knew the call would be a host with hardcoded knowledge of one
/// plugin — which principle 2 forbids. So the video arrived as a sealed
/// rectangle: the service's chrome, the service's controls, and this app's
/// transport standing down for the duration.
///
/// `SwayveEmbedBridge` is the way out, and it does not weaken principle 2 —
/// it applies it. The plugin ships a page that loads its own player and
/// re-exposes it under fixed names; this file calls those names. Nothing here
/// knows whose player is behind the glass. The four calls below are the entire
/// vocabulary, and they would drive a Vimeo or a Bandcamp embed unchanged.
///
/// A plugin that ships no document still works exactly as before: the page is
/// navigated to, it brings its own controls, and [PluginVideoController.canDrive]
/// is false so the interface offers none of its own.
///
/// ## Only where there is a web view to render into
///
/// `PluginHostContext.supportedEmbedsHere` is the single answer to whether
/// this can exist at all, and it says Android and iOS. Everything here is
/// unreachable on the desktops, which is why the toggle that opens it is not
/// drawn there either.
library;

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../design/design.dart';

/// What the embedded player is doing, as far as this app has been told.
@immutable
class EmbedPlayback {
  const EmbedPlayback({
    this.ready = false,
    this.playing = false,
    this.position = Duration.zero,
    this.duration,
    this.ended = false,
    this.error,
  });

  /// Whether the page has said it will accept calls.
  ///
  /// Nothing is sent before this. A call made earlier lands on a player that
  /// does not exist yet, and the bridge deliberately queues nothing — a queue
  /// would turn "the page never loaded" into "the first tap did nothing, twice".
  final bool ready;

  final bool playing;
  final Duration position;

  /// Null until the player has loaded enough to say, and for a live stream,
  /// which has no end to measure against.
  final Duration? duration;

  /// Whether the item finished on its own.
  final bool ended;

  /// What went wrong, already a sentence.
  final String? error;

  EmbedPlayback copyWith({
    bool? ready,
    bool? playing,
    Duration? position,
    Duration? duration,
    bool? ended,
    String? error,
    bool clearError = false,
  }) =>
      EmbedPlayback(
        ready: ready ?? this.ready,
        playing: playing ?? this.playing,
        position: position ?? this.position,
        duration: duration ?? this.duration,
        ended: ended ?? this.ended,
        error: clearError ? null : (error ?? this.error),
      );
}

/// Drives one plugin embed, and reports what it is doing.
///
/// Owned by the screen rather than by [PluginVideoView], because the transport
/// that drives it and the picture it drives are different parts of the layout
/// and only one of them is a web view.
class PluginVideoController extends ChangeNotifier {
  PluginVideoController({required SwayveWebEmbed embed}) : _embed = embed;

  SwayveWebEmbed _embed;
  SwayveWebEmbed get embed => _embed;

  WebViewController? _web;

  EmbedPlayback _playback = const EmbedPlayback();
  EmbedPlayback get playback => _playback;

  /// Whether the adapter page was given up on and the service's own page is
  /// being shown in its place.
  ///
  /// ## Why this exists
  ///
  /// The adapter page is loaded as a *string*, under the embed's own address as
  /// its base — which is what the SDK asks for, and what lets a player API
  /// script run at all. The cost of that is subtle and it is what broke this:
  /// the page then claims to be at `www.youtube.com` without having been served
  /// from there. On iOS a web view loaded that way sends no referer, so the
  /// service is offered an origin that says one thing and a request that
  /// confirms nothing — and it does the safe thing and refuses to play,
  /// rendering its own "video unavailable" notice inside the frame.
  ///
  /// Nothing is wrong with the video. Both of the ones this was reported
  /// against report `playableInEmbed` true when asked directly; it is the page
  /// around them that is not trusted.
  ///
  /// Navigating to the embed address instead has none of that problem, because
  /// the web view genuinely *is* at that address — which is exactly the shape
  /// this feature had before the bridge existed, and it played. So a page that
  /// fails is retried that way rather than reported: the transport goes back to
  /// the service's own chrome, which is a real loss and a much smaller one than
  /// a video that will not play.
  bool _showingPlainPage = false;

  /// Whether the service's own page is up rather than the adapter.
  bool get showingPlainPage => _showingPlainPage;

  /// Whether this app may draw its own transport for this embed.
  ///
  /// Both halves are required: a document with no declared controls promises
  /// nothing, and declared controls with no document is a promise with no way
  /// to keep it. When false the page keeps its own controls and the interface
  /// says so rather than drawing buttons that would do nothing.
  ///
  /// False once [_showingPlainPage] is set, for the same reason: the bridge is
  /// not on that page, so every call this app could make would land on nothing.
  bool get canDrive => !_showingPlainPage && _embed.isDrivable;

  bool get canSeek =>
      canDrive && _embed.controls.contains(SwayveEmbedControl.seek);

  /// Whether the page reports where it has got to.
  ///
  /// Without it there is no scrubber to draw, only a play button — which is
  /// still worth having, and is why this is asked separately from [canSeek].
  bool get reportsPosition =>
      canDrive && _embed.controls.contains(SwayveEmbedControl.positionUpdates);

  /// Points this at a different song without tearing the web view down.
  void retarget(SwayveWebEmbed embed) {
    if (embed.uri == _embed.uri) return;
    _embed = embed;
    _playback = const EmbedPlayback();
    // A new song gets the adapter page again. The refusal is per page rather
    // than per service — and even if it were not, one wasted load is cheaper
    // than giving up the host's transport for the rest of the session over a
    // song that has since changed.
    _showingPlainPage = false;
    notifyListeners();
  }

  /// Gives up on the adapter page and shows the service's own.
  ///
  /// Returns false when there is nothing left to fall back to — no document was
  /// in play, or this has already happened — which is what makes the failure
  /// real rather than another retry.
  bool _fallBackToPlainPage() {
    if (_showingPlainPage || _embed.document == null) return false;
    _showingPlainPage = true;
    // Cleared rather than kept. What is on screen a moment from now is a
    // different page, and carrying the old page's complaint onto it would put
    // an error over a video that is about to play.
    _playback = const EmbedPlayback();
    notifyListeners();
    return true;
  }

  void play() => _call(SwayveEmbedBridge.play);

  void pause() => _call(SwayveEmbedBridge.pause);

  void seek(Duration to) {
    if (!canSeek) return;
    // Reported immediately rather than waited for. The page will confirm within
    // a quarter of a second, and a scrubber that snaps back to where it was
    // until it does is a scrubber that feels broken.
    _emit(_playback.copyWith(position: to));
    _call(
      SwayveEmbedBridge.seek,
      // Seconds, per the bridge — every web media API measures in them.
      argument: '${to.inMilliseconds / 1000}',
    );
  }

  void setMuted({required bool muted}) =>
      _call(SwayveEmbedBridge.setMuted, argument: muted ? 'true' : 'false');

  /// Calls one of the bridge's functions on the page.
  ///
  /// Silently does nothing before the page is ready, which is the honest
  /// behaviour: there is no player yet, and the alternative — holding the call
  /// until there is — makes a failed load indistinguishable from a slow one.
  void _call(String function, {String? argument}) {
    final web = _web;
    if (web == null || !_playback.ready) return;
    // Guarded on the page's side as well as this one. The object is defined by
    // a document this app did not write, and a page that failed halfway through
    // its own script would otherwise throw a ReferenceError into the console on
    // every tap.
    final object = SwayveEmbedBridge.objectName;
    unawaited(
      web.runJavaScript(
        'if (window.$object && window.$object.$function) '
        'window.$object.$function(${argument ?? ''});',
      ),
    );
  }

  /// Attaches the web view once it exists. Called by [PluginVideoView].
  void _attach(WebViewController web) => _web = web;

  void _emit(EmbedPlayback next) {
    _playback = next;
    notifyListeners();
  }

  /// Reads one message from the page.
  ///
  /// Exposed for tests because it is the app's one untrusted input: a string
  /// from a page this app did not write. Everything a plugin author gets wrong
  /// arrives here first.
  @visibleForTesting
  void receive(String raw) => _onMessage(raw);

  /// Reads one message from the page.
  ///
  /// Everything here is defensive, and deliberately so: this is the one input
  /// to the app that arrives as a string from a page written by a plugin
  /// author. A malformed message is dropped rather than thrown over — a bad
  /// event must not be able to take down the player it is describing.
  void _onMessage(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, Object?>) return;

    final event = SwayveEmbedEvent.fromJson(decoded);
    // A page that says it cannot play this is a page worth replacing before it
    // is believed. See [_fallBackToPlainPage]: the commonest reason a service
    // refuses here is the frame it has been put in rather than the video, and
    // the plain page is the frame it does not object to.
    if (event.type == SwayveEmbedEventType.error && _fallBackToPlainPage()) {
      return;
    }
    _emit(
      switch (event.type) {
        SwayveEmbedEventType.ready => _playback.copyWith(
            ready: true,
            clearError: true,
          ),
        // Handled before the switch runs — see the guard above — so by the
        // time this is reached the adapter page has already had its second
        // chance and this is the answer that stands.
        SwayveEmbedEventType.error => _playback.copyWith(
            playing: false,
            error: event.message ?? 'The video could not be played.',
          ),
        SwayveEmbedEventType.ended => _playback.copyWith(
            playing: false,
            ended: true,
            // Held at the end rather than reset to zero. "It finished" and "it
            // is back at the start" are different things, and only one of them
            // happened.
            position: event.duration ?? _playback.position,
            duration: event.duration ?? _playback.duration,
          ),
        SwayveEmbedEventType.state => _playback.copyWith(
            playing: event.playing,
            position: event.position,
            duration: event.duration ?? _playback.duration,
            ended: false,
          ),
      },
    );
  }

  void _fail(String message) {
    // The same second chance the error event gets, and for the same reason: a
    // main-frame load that failed is most often the adapter page rather than
    // the video behind it.
    if (_fallBackToPlainPage()) return;
    _emit(_playback.copyWith(playing: false, error: message));
  }
}

/// Renders one plugin embed.
///
/// Sized by its parent. The frame is the caller's decision because the player's
/// layout is what knows how much page is left — see `now_playing_screen.dart`.
class PluginVideoView extends StatefulWidget {
  const PluginVideoView({required this.controller, super.key});

  final PluginVideoController controller;

  @override
  State<PluginVideoView> createState() => _PluginVideoViewState();
}

class _PluginVideoViewState extends State<PluginVideoView> {
  late final WebViewController _web;

  @override
  void initState() {
    super.initState();
    _web = _build();
    widget.controller
      .._attach(_web)
      ..addListener(_onControllerChanged);
    _load(
      widget.controller.embed,
      plain: widget.controller.showingPlainPage,
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Uri _loaded = Uri();

  /// Whether what is currently loaded is the service's own page rather than the
  /// adapter, so that giving up on the adapter is noticed as a change even
  /// though the address either way is the same.
  bool _loadedPlain = false;

  void _onControllerChanged() {
    // A different song while the view is open, or the adapter page having been
    // given up on. The page is replaced rather than the whole widget rebuilt,
    // so the platform view is not torn down and stood back up between two
    // videos.
    final embed = widget.controller.embed;
    final plain = widget.controller.showingPlainPage;
    if (embed.uri != _loaded || plain != _loadedPlain) {
      _load(embed, plain: plain);
    }
  }

  void _load(SwayveWebEmbed embed, {required bool plain}) {
    _loaded = embed.uri;
    _loadedPlain = plain;
    final document = embed.document;
    if (plain || document == null) {
      unawaited(_web.loadRequest(embed.uri));
      return;
    }
    // Loaded under the embed's own address rather than as a bare string. A page
    // served from `about:blank` has no origin, and a player API script checks
    // one before it will run — so a document loaded without this renders a
    // permanently empty frame with nothing in the log to say why.
    unawaited(_web.loadHtmlString(document, baseUrl: embed.uri.toString()));
  }

  WebViewController _build() {
    // Inline playback, and no extra tap. Both are platform settings rather
    // than anything `WebViewController` itself exposes, which is why the two
    // implementation packages are named in the pubspec.
    //
    // Without the WebKit half, iOS takes a video full-screen the moment it
    // starts — the page's own `playsinline` is a request the web view has to
    // be willing to honour. Without the gesture setting, the tap that asked
    // for the video is not the tap that starts it, and somebody has to press
    // twice for one decision.
    final params = switch (WebViewPlatform.instance) {
      WebKitWebViewPlatform() => WebKitWebViewControllerCreationParams(
          allowsInlineMediaPlayback: true,
          mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
        ),
      AndroidWebViewPlatform() => AndroidWebViewControllerCreationParams(),
      _ => const PlatformWebViewControllerCreationParams(),
    };

    final controller = WebViewController.fromPlatformCreationParams(params);
    if (controller.platform case final AndroidWebViewController android) {
      android.setMediaPlaybackRequiresUserGesture(false);
    }

    controller
      // An embedded player is JavaScript from end to end; there is no version
      // of this that works with it off.
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // Registered before anything loads, per the bridge's contract. A document
      // that is ready the moment it parses would otherwise post its one `ready`
      // event into nothing, and the player would sit there accepting no calls
      // for a reason nobody could see.
      ..addJavaScriptChannel(
        SwayveEmbedBridge.channelName,
        onMessageReceived: (message) =>
            widget.controller._onMessage(message.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (error) {
            // Only the page itself. A sub-resource that failed — one image, one
            // beacon — is not a video that failed, and reporting it would put
            // an error over a player that is about to start.
            if (!error.isForMainFrame!) return;
            widget.controller._fail(
              'The video would not load from ${widget.controller.embed.uri.host}.',
            );
          },
          onNavigationRequest: (request) {
            final target = Uri.tryParse(request.url);
            if (target == null) return NavigationDecision.prevent;
            // The embed and whatever it needs to play, and nothing else. An
            // end-screen link, a "watch on YouTube" button, an ad's
            // destination — none of those are this surface, and following one
            // would leave somebody inside a chromeless frame with no address
            // bar and no way back.
            //
            // `about:` passes because it is what the engine navigates to while
            // a document string is being installed, and refusing it would block
            // the page this view exists to draw. It carries no content of its
            // own, so nothing is being let through by allowing it.
            if (target.scheme == 'about') return NavigationDecision.navigate;
            if (target.host != widget.controller.embed.uri.host) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      );

    final userAgent = widget.controller.embed.userAgent;
    if (userAgent != null) {
      // Replayed exactly as the plugin asked. A service that serves its embed
      // differently to different clients has said which one it wants, and
      // second-guessing it is how a page renders as the mobile site inside a
      // frame drawn for the desktop one.
      controller.setUserAgent(userAgent);
    }

    return controller;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The platform view is not drawn by Flutter and cannot read the theme, so
    // the ground has to be pushed to it — otherwise the engine's default white
    // flashes over a near-black poster while the page loads.
    unawaited(_web.setBackgroundColor(context.music.canvas));
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _web);
}

/// There is no video to watch, and why.
///
/// ## Why this grew buttons
///
/// It used to be a translucent panel with one sentence in it, drawn over a web
/// view that was still on screen. That was two mistakes at once. The panel was
/// translucent because it was meant to sit over a picture, and what it actually
/// sat over was the service's own refusal notice — so the two messages read
/// through each other, in a grey band across the middle of a black screen. And
/// the reasoning behind having no buttons — that the way back is the toggle
/// that got here — was true of the toggle and false of everything else: the
/// service's notice carries a "watch on YouTube" button, that button is inside
/// a frame whose navigation this app blocks, and pressing it did nothing.
///
/// So the frame comes down and this stands on its own ground, which is why it
/// is opaque now. The two things somebody can actually do are the two things
/// offered. [onOpen] is the honest answer to the commonest failure by far —
/// a rights holder who allows a video on YouTube and nowhere else, which is
/// not a fault to be worked around but a fact about where the video lives.
class VideoUnavailable extends StatelessWidget {
  const VideoUnavailable({
    required this.message,
    this.onOpen,
    this.onBack,
    super.key,
  });

  /// Why there is nothing to watch, already a sentence.
  final String message;

  /// Opens the video where it is allowed to be watched. Null where there is
  /// nowhere to send anybody.
  final VoidCallback? onOpen;

  /// Returns to the record, which is where the audio still is.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      // Measured rather than filling the screen. A sentence set the full width
      // of a phone in landscape is a line nobody's eye can track back from.
      constraints: const BoxConstraints(maxWidth: 340),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.videocam_off_rounded,
              size: 32,
              color: Colors.white.withValues(alpha: 0.45),
            ),
            const SizedBox(height: AppSpace.md),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppType.metadata.copyWith(color: Colors.white),
            ),
            const SizedBox(height: AppSpace.xs),
            // Said out loud, because it is the thing somebody is most likely to
            // be worried about at this exact moment and the least likely to
            // guess: nothing stopped, and going back is not starting over.
            Text(
              'The song is still in the queue.',
              textAlign: TextAlign.center,
              style: AppType.caption.copyWith(
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: AppSpace.lg),
            if (onOpen != null)
              _StageAction(
                label: 'Watch on the web',
                filled: true,
                onPressed: onOpen!,
              ),
            if (onOpen != null && onBack != null)
              const SizedBox(height: AppSpace.xs),
            if (onBack != null)
              _StageAction(
                label: 'Back to the record',
                filled: false,
                onPressed: onBack!,
              ),
          ],
        ),
      ),
    );
  }
}

/// A button sized for a black screen with nothing else on it.
class _StageAction extends StatelessWidget {
  const _StageAction({
    required this.label,
    required this.filled,
    required this.onPressed,
  });

  final String label;

  /// Whether this is the answer being recommended. Exactly one of a pair is.
  final bool filled;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onPressed,
        child: Container(
          width: double.infinity,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: filled ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadii.medium),
            border: filled
                ? null
                : Border.all(color: Colors.white.withValues(alpha: 0.3)),
          ),
          child: Text(
            label,
            style: AppType.metadata.copyWith(
              color: filled ? Colors.black : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
