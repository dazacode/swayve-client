import 'package:flutter/services.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// Reaches a native player's "crossfadeTo" method — a capability outside
/// just_audio's own protocol, so nothing in just_audio's public [AudioPlayer]
/// API can call it.
///
/// Works on any platform whose native player answers on the per-player
/// channel just_audio's own client uses, `com.ryanheise.just_audio.methods.<id>`,
/// rather than a namespace of its own — which is Windows (`AudioGraphPlayer`
/// answers upstream's names deliberately, so no other plugin has to know the
/// engine changed) and, once forked, iOS (the plugin *is* upstream's, just
/// patched, so it was never going to use any other name). Android needs
/// nothing here: `sound_engine` already owns a differently-named channel per
/// player there, and reaches its own id directly — see
/// `SoundEnginePlatform.crossfadeTo`.
///
/// Reaching either of the two channels above just needs the id, and that is
/// the one thing just_audio does not hand back: `AudioPlayer` generates it
/// internally and never exposes it. [InitRequest] carries it, though — every
/// [JustAudioPlatform] client sees it the moment a player is created, which
/// is exactly what `SoundEnginePlatform.init` already relies on for
/// Android's differently-named channels. This does the same thing, capturing
/// the id with no other change in behaviour: everything else forwards
/// straight to whatever [JustAudioPlatform.instance] already was.
///
/// Installed the same way `JustAudioBackground.init` installs its own
/// wrapper: capture whatever instance is current, and answer for it from
/// then on. Do this before anything else touches [JustAudioPlatform.instance]
/// — an `AudioPlayer` built first would never be seen, and on iOS/Android,
/// before `JustAudioBackground.init` specifically, for the same reason its
/// own call site documents.
class JustAudioChannelCrossfade extends JustAudioPlatform {
  JustAudioChannelCrossfade(this._inner);

  final JustAudioPlatform _inner;
  String? _id;

  /// The channel name suffix for the app's one player, once it has been
  /// asked to do anything — null before that, and briefly null again if it
  /// is ever disposed and rebuilt.
  String? get playerId => _id;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) {
    _id = request.id;
    return _inner.init(request);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) {
    if (request.id == _id) _id = null;
    return _inner.disposePlayer(request);
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) {
    _id = null;
    return _inner.disposeAllPlayers(request);
  }

  /// Begins mixing [queueIndex] in under whatever is already playing,
  /// ramping one out and the other in over [fadeDuration]. A no-op before
  /// the player exists — nothing has started yet for a track to fade from.
  ///
  /// Fire-and-forget on purpose, matching the native side: the outcome shows
  /// up on the ordinary event streams once the fade finishes and the queue
  /// position flips, not as this call's return value.
  Future<void> crossfadeTo({
    required int queueIndex,
    required Duration fadeDuration,
    Duration position = Duration.zero,
    Duration fadeElapsed = Duration.zero,
  }) async {
    final id = _id;
    if (id == null) return;
    await MethodChannel('com.ryanheise.just_audio.methods.$id').invokeMethod(
      'crossfadeTo',
      {
        'index': queueIndex,
        'durationMs': fadeDuration.inMilliseconds,
        'position': position.inMicroseconds,
        'fadeElapsedMs': fadeElapsed.inMilliseconds,
      },
    );
  }
}
