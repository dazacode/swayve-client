import 'package:material_ui/material_ui.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../../core/models/track.dart';
import 'video_view.dart';

/// Full-screen host surface for a plugin-provided direct visual media URL.
///
/// The plugin supplies the URL and metadata; the host owns the muted video
/// element and its lifecycle. This deliberately uses the same web surface as
/// plugin video embeds, so no plugin-specific player code is needed here.
///
/// ## One of two surfaces now, not the only one
///
/// This is where a [SwayveVisualKind.video] goes, and nothing else. A music
/// video is content in its own right — the SDK's own words — so a screen of
/// its own, entered on purpose from the player's overflow menu, is the honest
/// shape for it.
///
/// A [SwayveVisualKind.motionArtwork] is not content, it is scenery, and it
/// now goes to `motion_backdrop.dart` instead: a layer behind the record on
/// Now Playing that nobody navigates to. That distinction is what `kind` was
/// always for, and until this split existed nothing in the app read it — every
/// visual, of either kind, was dropped onto this black screen behind a menu
/// row, which is why a moving *cover* appeared to be a feature that did
/// nothing.
///
/// Nothing about this class changed in the split. It is documented here
/// because "why is my canvas not on this screen" is the question somebody
/// reading this file will have arrived with.
class VisualStage extends StatelessWidget {
  const VisualStage({
    required this.controller,
    required this.track,
    required this.onBackToRecord,
    required this.onClose,
    super.key,
  });

  final PluginVideoController controller;
  final Track track;
  final VoidCallback onBackToRecord;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(
      fit: StackFit.expand,
      children: [
        Center(child: PluginVideoView(controller: controller)),
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Back to record',
                  color: Colors.white,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: onBackToRecord,
                ),
                Expanded(
                  child: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  color: Colors.white,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// Wraps a direct visual URL in the host-owned muted, inline video document.
SwayveWebEmbed visualAsEmbed(SwayveVisual visual) => SwayveWebEmbed(
  kind: SwayveWebEmbedKind.inAppWebView,
  uri: visual.uri,
  document: '''<!doctype html>
<html><head><meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body,video{margin:0;width:100%;height:100%;background:#000}video{object-fit:contain}</style>
</head><body><video autoplay muted playsinline ${visual.loops ? 'loop' : ''} src="${_attribute(visual.uri.toString())}"></video></body></html>''',
);

String _attribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
