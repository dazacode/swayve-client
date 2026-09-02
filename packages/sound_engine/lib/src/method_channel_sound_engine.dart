// Vendored from just_audio_platform_interface 4.6.0, MIT licensed:
// lib/method_channel_just_audio.dart
// Copyright (c) 2020 Ryan Heise and the project contributors.
// The licence is reproduced verbatim in LICENSE.just_audio at the root of this
// package.
//
// Changed from upstream:
//   * the classes renamed — MethodChannelJustAudio to SoundEnginePlatform and
//     MethodChannelAudioPlayer to SoundEnginePlayer;
//   * the four channel names moved out of `com.ryanheise.just_audio.*` and into
//     this plugin's namespace, which is the entire reason this file was copied:
//     the app still depends on `just_audio`, so the real Android plugin still
//     registers itself, and two plugins cannot own one channel name. Windows
//     needed none of this because no `just_audio_windows` is present to argue
//     with, so it answers upstream's names and upstream's client reaches it;
//   * the `id` constructor parameter became a super parameter, which this
//     repository's lints ask for and upstream's do not.
// Every other line is upstream's, deliberately: this is a wire client for a
// protocol somebody else owns, and every gratuitous improvement to it is a way
// for the next version to be harder to merge. The one addition — crossfadeTo,
// on both classes below — is called out at its own definition rather than
// here, because it isn't a change to upstream's protocol at all: it's a
// method outside it, the Android side of the same `crossfadeTo` this app's
// Windows engine already answers. See sound_engine.dart's own doc comment.
import 'dart:async';

import 'package:flutter/services.dart';

import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// An implementation of [JustAudioPlatform] that uses method channels.
class SoundEnginePlatform extends JustAudioPlatform {
  static const _mainChannel = MethodChannel(
    'dev.seanmusic.sound_engine/player.methods',
  );

  /// The player [init] most recently built, so [crossfadeTo] has an id to
  /// call without the app needing to hold or thread one through itself — it
  /// already has to reach `JustAudioPlatform.instance` to install this class
  /// at all, which is exactly what a Windows/iOS caller would otherwise be
  /// doing the equivalent of via `JustAudioChannelCrossfade`.
  SoundEnginePlayer? _lastPlayer;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    await _mainChannel.invokeMethod<void>('init', request.toMap());
    return _lastPlayer = SoundEnginePlayer(request.id);
  }

  /// Begins mixing [queueIndex] in under whatever is already playing, ramping
  /// one out and the other in over [fadeDuration]. A no-op before a player
  /// exists — nothing has started yet for a track to fade from.
  ///
  /// See [SoundEnginePlayer.crossfadeTo] for what actually happens: unlike
  /// Windows, the incoming track plays outside sound_engine's own DSP chain
  /// for the length of the fade, because two players summing through one
  /// chain is the exact race [DspChain]'s class comment warns against.
  Future<void> crossfadeTo({
    required int queueIndex,
    required Duration fadeDuration,
    Duration position = Duration.zero,
    Duration fadeElapsed = Duration.zero,
  }) async {
    await _lastPlayer?.crossfadeTo(
      queueIndex: queueIndex,
      fadeDuration: fadeDuration,
      position: position,
    );
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    return DisposePlayerResponse.fromMap(
      (await _mainChannel.invokeMethod<Map<dynamic, dynamic>>(
        'disposePlayer',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    return DisposeAllPlayersResponse.fromMap(
      (await _mainChannel.invokeMethod<Map<dynamic, dynamic>>(
        'disposeAllPlayers',
        request.toMap(),
      ))!,
    );
  }
}

/// An implementation of [AudioPlayerPlatform] that uses method channels.
class SoundEnginePlayer extends AudioPlayerPlatform {
  final MethodChannel _channel;

  SoundEnginePlayer(super.id)
    : _channel = MethodChannel('dev.seanmusic.sound_engine/player.methods.$id');

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      EventChannel('dev.seanmusic.sound_engine/player.events.$id')
          .receiveBroadcastStream()
          .cast<Map<dynamic, dynamic>>()
          .map((map) => PlaybackEventMessage.fromMap(map));

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream =>
      EventChannel(
        'dev.seanmusic.sound_engine/player.data.$id',
      ).receiveBroadcastStream().map(
        (dynamic map) =>
            PlayerDataMessage.fromMap(map as Map<dynamic, dynamic>),
      );

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    return LoadResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'load',
        request.toMap(),
      ))!,
    );
  }

  /// Outside just_audio's own protocol — see this file's header comment —
  /// so there is no upstream method for this to override. Fire-and-forget,
  /// matching the native side: the outcome shows up on the ordinary event
  /// streams once the fade finishes and the queue position flips, not as
  /// this call's return value.
  Future<void> crossfadeTo({
    required int queueIndex,
    required Duration fadeDuration,
    Duration position = Duration.zero,
    Duration fadeElapsed = Duration.zero,
  }) async {
    await _channel.invokeMethod<void>('crossfadeTo', {
      'index': queueIndex,
      'durationMs': fadeDuration.inMilliseconds,
      'position': position.inMicroseconds,
      'fadeElapsedMs': fadeElapsed.inMilliseconds,
    });
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    return PlayResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'play',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    return PauseResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'pause',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    return SetVolumeResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setVolume',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    return SetSpeedResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setSpeed',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async {
    return SetPitchResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setPitch',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async {
    return SetSkipSilenceResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setSkipSilence',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    return SetLoopModeResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setLoopMode',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async {
    return SetShuffleModeResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setShuffleMode',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async {
    return SetShuffleOrderResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setShuffleOrder',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async {
    return SetAutomaticallyWaitsToMinimizeStallingResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setAutomaticallyWaitsToMinimizeStalling',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
  setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async {
    return SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setCanUseNetworkResourcesForLiveStreamingWhilePaused',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
    SetPreferredPeakBitRateRequest request,
  ) async {
    return SetPreferredPeakBitRateResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setPreferredPeakBitRate',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetAllowsExternalPlaybackResponse> setAllowsExternalPlayback(
    SetAllowsExternalPlaybackRequest request,
  ) async {
    return SetAllowsExternalPlaybackResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setAllowsExternalPlayback',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    return SeekResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'seek',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async {
    return SetAndroidAudioAttributesResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setAndroidAudioAttributes',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    return DisposeResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'dispose',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest request,
  ) async {
    return ConcatenatingInsertAllResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'concatenatingInsertAll',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async {
    return ConcatenatingRemoveRangeResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'concatenatingRemoveRange',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
    ConcatenatingMoveRequest request,
  ) async {
    return ConcatenatingMoveResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'concatenatingMove',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(
    AudioEffectSetEnabledRequest request,
  ) async {
    return AudioEffectSetEnabledResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'audioEffectSetEnabled',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<AndroidLoudnessEnhancerSetTargetGainResponse>
  androidLoudnessEnhancerSetTargetGain(
    AndroidLoudnessEnhancerSetTargetGainRequest request,
  ) async {
    return AndroidLoudnessEnhancerSetTargetGainResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'androidLoudnessEnhancerSetTargetGain',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<AndroidEqualizerGetParametersResponse> androidEqualizerGetParameters(
    AndroidEqualizerGetParametersRequest request,
  ) async {
    return AndroidEqualizerGetParametersResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'androidEqualizerGetParameters',
        request.toMap(),
      ))!,
    );
  }

  @override
  Future<AndroidEqualizerBandSetGainResponse> androidEqualizerBandSetGain(
    AndroidEqualizerBandSetGainRequest request,
  ) async {
    return AndroidEqualizerBandSetGainResponse.fromMap(
      (await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'androidEqualizerBandSetGain',
        request.toMap(),
      ))!,
    );
  }
}
