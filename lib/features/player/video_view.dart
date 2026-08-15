/// The music video, where a plugin has one and this app cannot decode it
/// itself.
///
/// ## What this is, and what it deliberately is not
///
/// A plugin resolves a track to a `SwayvePlayableSource`. Most of those are a
/// media URL and go to the audio engine like anything else. One kind is not: a
/// `webEmbed` is a *page*, and the only thing a host can do with a page is
/// render it. That is what this does — nothing more.
///
/// In particular it does not drive the embed. `SwayveWebEmbed.controls` lists
/// what the host "may drive", and the YouTube Music plugin lists play, pause,
/// seek, volume and position updates — but the SDK gives a host no way to know
/// *how* to drive any of them, and it is right not to: principle 2 says the
/// client has zero hardcoded knowledge of any specific plugin, and knowing
/// that `player.playVideo()` is the incantation for this particular page would
/// be exactly that knowledge. A generic host cannot speak a specific service's
/// JavaScript API.
///
/// So the embed keeps its own controls and the app's transport steps back
/// while it is on screen. That is the honest arrangement rather than a
/// shortfall: the page in front of somebody is the service's own player, with
/// the service's own branding and terms, which is where they belong at the
/// moment of playback. When a plugin can hand over real audio — a `directUrl`
/// — the app's transport drives it, and this view is the *video*, which is
/// what the toggle above it says.
///
/// ## Only where there is a web view to render into
///
/// `PluginHostContext.supportedEmbedsHere` is the single answer to whether
/// this can exist at all, and it says Android and iOS. Everything here is
/// unreachable on the desktops, which is why the toggle that opens it is not
/// drawn there either.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../design/design.dart';

/// Renders one plugin embed.
///
/// Sized by its parent. The 16:9 frame is the caller's decision because the
/// player's layout is what knows how much page is left — see
/// `now_playing_screen.dart`.
class PluginVideoView extends StatefulWidget {
  const PluginVideoView({required this.embed, super.key});

  final SwayveWebEmbed embed;

  @override
  State<PluginVideoView> createState() => _PluginVideoViewState();
}

class _PluginVideoViewState extends State<PluginVideoView> {
  late final WebViewController _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = _build(widget.embed);
  }

  @override
  void didUpdateWidget(PluginVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A different song while the view is open. The page is replaced rather
    // than the whole widget rebuilt, so the platform view is not torn down and
    // stood back up between two videos.
    if (oldWidget.embed.uri != widget.embed.uri) {
      setState(() => _failed = false);
      unawaited(_controller.loadRequest(widget.embed.uri));
    }
  }

  WebViewController _build(SwayveWebEmbed embed) {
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
      AndroidWebViewPlatform() =>
        AndroidWebViewControllerCreationParams(),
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
      ..setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (error) {
            // Only the page itself. A sub-resource that failed — one image, one
            // beacon — is not a video that failed, and reporting it would put
            // an error over a player that is about to start.
            if (!error.isForMainFrame!) return;
            if (mounted) setState(() => _failed = true);
          },
          onNavigationRequest: (request) {
            final target = Uri.tryParse(request.url);
            if (target == null) return NavigationDecision.prevent;
            // The embed and whatever it needs to play, and nothing else. An
            // end-screen link, a "watch on YouTube" button, an ad's
            // destination — none of those are this surface, and following one
            // would leave somebody inside a chromeless frame with no address
            // bar and no way back. The plugin declared which hosts it talks
            // to; anything off them is not part of playing this song.
            if (target.host != widget.embed.uri.host) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      );

    final userAgent = embed.userAgent;
    if (userAgent != null) {
      // Replayed exactly as the plugin asked. A service that serves its embed
      // differently to different clients has said which one it wants, and
      // second-guessing it is how a page renders as the mobile site inside a
      // frame drawn for the desktop one.
      controller.setUserAgent(userAgent);
    }

    unawaited(controller.loadRequest(embed.uri));
    return controller;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The platform view is not drawn by Flutter and cannot read the theme, so
    // the ground has to be pushed to it — otherwise the engine's default white
    // flashes over a near-black poster while the page loads. The same reason
    // `InAppBrowser` does this, and the same reason it does it here rather
    // than in `initState`: there is no inherited theme to ask yet at that
    // point.
    unawaited(_controller.setBackgroundColor(context.music.canvas));
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return _VideoUnavailable(host: widget.embed.uri.host);
    }
    // The album's own rounding, measured against the frame this is drawn at.
    // A video sits where the record does and is the same kind of object on the
    // page — a rectangle with a picture in it — so it wears the same corner,
    // scaled the same proportional way rather than at a fixed number that
    // would read as heavier here than on a row's thumbnail.
    return LayoutBuilder(
      builder: (context, constraints) => ClipRRect(
        borderRadius: ArtworkShape.album.radius(constraints.maxWidth),
        child: WebViewWidget(controller: _controller),
      ),
    );
  }
}

/// The page would not load.
///
/// Named as a fact about the video rather than about the app, and it says
/// which service failed — the one actionable thing here is knowing whether to
/// wait, or whether this particular song simply is not watchable. The audio is
/// unaffected and the way back to it is the same toggle that got here, which
/// is why nothing in this state offers a button of its own.
class _VideoUnavailable extends StatelessWidget {
  const _VideoUnavailable({required this.host});

  final String host;

  @override
  Widget build(BuildContext context) {
    final poster = PosterSurface.maybeOf(context);
    final ink = poster?.ink ?? context.music.textPrimary;

    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.medium),
      ),
      child: Text(
        'The video would not load from $host.',
        textAlign: TextAlign.center,
        style: AppType.metadata.copyWith(
          color: PosterSurface.inkSoftOf(context),
        ),
      ),
    );
  }
}
