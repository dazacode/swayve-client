import 'package:flutter_test/flutter_test.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'package:music_sync/features/player/visual_stage.dart';

void main() {
  test('visual media is rendered through a muted looping host document', () {
    final visual = SwayveVisual(
      uri: Uri.parse('https://cdn.tidal.com/video.mp4'),
      kind: SwayveVisualKind.video,
      loops: true,
    );

    final embed = visualAsEmbed(visual);

    expect(embed.kind, SwayveWebEmbedKind.inAppWebView);
    expect(embed.uri, visual.uri);
    expect(embed.document, contains('autoplay muted playsinline loop'));
    expect(embed.document, contains('https://cdn.tidal.com/video.mp4'));
  });

  test('visual URLs are escaped before entering HTML attributes', () {
    final visual = SwayveVisual(
      uri: Uri.parse('https://cdn.tidal.com/video.mp4?a=1&b=2'),
      kind: SwayveVisualKind.video,
    );

    expect(visualAsEmbed(visual).document, contains('&amp;'));
  });
}
