import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../models/track.dart';
import '../plugins/plugin_catalog.dart';

/// Resolves an approved ambient motion asset independently of cover art.
///
/// In particular, ordinary plugin music videos are content and are not
/// eligible here. A Canvas/motion-artwork result is scenery only.
class AnimatedBackgroundResolver {
  const AnimatedBackgroundResolver(this._catalog);

  final PluginCatalog _catalog;

  Future<SwayveVisual?> resolve(
    Track track, {
    bool animationsAllowed = true,
  }) async {
    if (!animationsAllowed) return null;
    final visual = await _catalog.visualFor(track);
    if (visual == null || visual.kind != SwayveVisualKind.motionArtwork) {
      return null;
    }
    return visual;
  }
}
