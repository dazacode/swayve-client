import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../app/router.dart';
import '../../design/theme/poster_palette.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../services/accent_controller.dart';
import '../services/animated_background_resolver.dart';
import '../services/player_controller.dart';
import '../plugins/plugin_catalog.dart';
import '../models/track.dart';

/// The Dart half of `NativeNowPlayingBridge.swift` — everything the native
/// iOS 26 Now Playing accessory knows, and the only route a tap on it takes
/// back into the app.
///
/// One channel, in both directions: [NativeNowPlayingRelay] pushes
/// [PlayerController]'s state out, and [NativeNowPlayingInbound] answers when
/// native reports a tap on the accessory. Nothing on this side draws the
/// accessory or knows what it looks like — it is a UIKit view now, not a
/// second Flutter engine, and the `accessoryMain` entrypoint that used to
/// exist for exactly that purpose is gone. See `NowPlayingAccessoryView.swift`
/// for why.
///
/// The same snapshot is also what the Lock Screen, the Dynamic Island and
/// Control Center are drawn from: `NowPlayingInfoPublisher` on the native side
/// builds `MPNowPlayingInfoCenter`'s dictionary out of it rather than leaving
/// that to `just_audio_background`, so the mini player and the Lock Screen
/// cannot disagree about what is playing. See that class for why two writers
/// to one dictionary is a Lock Screen that goes blank mid-track. This relay
/// never treats the ordinary playback video as album art in Dart or
/// manufactures animation; a moving cover reaches iOS only when a source
/// actually published one.
///
/// On iOS below 26, and on every non-Apple platform, there is no accessory
/// and no channel registered for it. Nothing here checks the OS version or
/// platform first, following the same idiom `NativeTabBarBridge` already
/// uses for a native surface that may or may not exist: [NativeNowPlayingRelay]
/// just makes the call and swallows the failure, and
/// [NativeNowPlayingInbound]'s handler simply never gets invoked because
/// nothing native ever calls it.
const MethodChannel _channel = MethodChannel(
  'dev.seanmusic.music_sync/native_player_state',
);

/// Pushes [PlayerController]'s state to native every time it notifies.
///
/// Built once in `main()`, right alongside `AccentController` — for the same
/// reason that class gives for building itself outside the widget tree: it
/// has to already be listening before native can ask for the current state,
/// and there is no widget build to construct it inside of this early.
///
/// No `dispose()`. `PlayerController` and `AccentController` both live for
/// the whole process today — `main.dart` never tears either down — and a
/// listener with the same lifetime needs no removal path that has no
/// precedent anywhere else at this point in the app's life.
class NativeNowPlayingRelay {
  NativeNowPlayingRelay({
    required PlayerController player,
    AccentController? accent,
    PluginCatalog? catalog,
  }) : _player = player,
       _accent = accent,
       _catalog = catalog,
       _animatedBackground = catalog == null
           ? null
           : AnimatedBackgroundResolver(catalog) {
    try {
      _player.addListener(_playerChanged);
      _accent?.addListener(_playerChanged);
      // Position is not on `PlayerController`'s notifier at all — it is a
      // stream — so the progress line in the accessory would sit frozen
      // without this. Sampled hard on the way out; see [_positionChanged].
      // Not held for cancellation, for the same reason this class has no
      // `dispose()` at all: `PlayerController` outlives the process's whole
      // UI and there is nothing to tear down before it.
      _player.positionStream.listen(_positionChanged);
      // Seeds native immediately rather than waiting for the first change —
      // `ChangeNotifier` only notifies on an actual change, and by the time
      // this constructor runs `PlayerController` may already have nothing (or
      // something) loaded that native has never been told about.
      _playerChanged();
    } catch (error, stack) {
      // Diagnostic-only: a fresh install crashing blank-white before its
      // first frame, with no crash log yet retrievable, is exactly the
      // failure mode this line exists to catch — see `main.dart`'s own
      // bracketing `Log.info` calls around where this constructor runs.
      Log.error(
        LogSubsystem.playback,
        'NativeNowPlayingRelay constructor failed',
        error: error,
        stack: stack,
      );
    }
  }

  final PlayerController _player;

  /// Optional so a test can build this without one. Supplies the one colour
  /// the native accessory tints itself with — see [_accentArgb].
  final AccentController? _accent;
  final PluginCatalog? _catalog;
  final AnimatedBackgroundResolver? _animatedBackground;
  String? _visualTrackId;

  /// The last `visible` actually relayed, so the log below records the two
  /// transitions that matter rather than one line per position tick.
  bool? _lastVisible;

  /// The last position relayed, and when. `positionStream` is already sampled
  /// to a tenth of a second for the sake of the on-screen scrubber, which is
  /// still ten platform-channel round trips a second for a two-point progress
  /// line that moves roughly one pixel per second. A second's granularity is
  /// finer than that line can render and an order of magnitude less traffic.
  DateTime _lastPositionSent = DateTime.fromMillisecondsSinceEpoch(0);

  Duration _position = Duration.zero;

  void _positionChanged(Duration position) {
    _position = position;
    final now = DateTime.now();
    if (now.difference(_lastPositionSent) < const Duration(seconds: 1)) return;
    _lastPositionSent = now;
    _push();
  }

  void _playerChanged() {
    try {
      final track = _player.current;
      // Whether Dart believes a track is loaded is the first fork in "why is
      // the mini player not showing", and it is the half a native geometry
      // report cannot answer. `Log.info`, not `Log.debug`: the report somebody
      // sends after seeing the bug is the one that will not have had verbose
      // logging turned on.
      final visible = track != null;
      if (visible != _lastVisible) {
        _lastVisible = visible;
        Log.info(
          LogSubsystem.playback,
          'Relaying mini player visibility to native',
          data: {'visible': visible, 'title': track?.title ?? ''},
        );
      }
      // A transport or metadata change always goes out immediately, whatever
      // the position sampler last did — the throttle above governs position
      // ticks only, and a play/pause that waited up to a second to reach the
      // accessory would read as a dead button.
      _lastPositionSent = DateTime.now();
      _push();
      if (track?.id != _visualTrackId) {
        _visualTrackId = track?.id;
        if (track != null) {
          // P0: make the plugin thumbnail available to Now Playing first.
          // Only then start canonical enrichment, so MusicBrainz can never
          // race the first usable image into becoming a rendering dependency.
          final catalog = _catalog;
          if (catalog != null) {
            unawaited(
              catalog
                  .ensureArtwork(track)
                  .then((_) => catalog.ensureCanonicalArtwork(track)),
            );
          }
        }
        unawaited(_refreshAnimatedArtwork(track));
      }
    } catch (error, stack) {
      Log.error(
        LogSubsystem.playback,
        'NativeNowPlayingRelay failed to relay a player change',
        error: error,
        stack: stack,
      );
    }
  }

  void _push() {
    final track = _player.current;
    unawaited(
      _channel
          .invokeMethod<void>('updateState', <String, Object?>{
            'visible': track != null,
            'title': track?.title ?? '',
            'artist': track?.artist ?? '',
            // For the Lock Screen's third line. The accessory has no room for
            // an album and ignores it; see NowPlayingInfoPublisher.
            'album': track?.album ?? '',
            'artworkPath': track?.artworkPath,
            'isPlaying': _player.isPlaying,
            'isBuffering': _player.isBuffering,
            // Doubles, not `Duration`, because the platform channel has no
            // notion of one. Zero for "unknown", which is what the native
            // side hides its progress line on.
            'durationSeconds': _player.duration.inMilliseconds / 1000.0,
            'positionSeconds': _position.inMilliseconds / 1000.0,
            'accentArgb': _accentArgb(),
            // The record's own colours, so the accessory and the full player
            // are reading from one answer rather than two that happen to
            // agree — see [_posterArgb].
            'fieldArgb': _posterArgb((p) => p.field),
            'inkArgb': _posterArgb((p) => p.ink),
          })
          .catchError((Object _) {}),
    );
  }

  Future<void> _refreshAnimatedArtwork(Track? track) async {
    // The one place in this file that does look at the platform first, and
    // deliberately unlike the idiom described at the top: every other call
    // here is a channel invocation that costs nothing when nothing is
    // listening, whereas this one asks [PluginCatalog.visualFor] first, and
    // that is a network round-trip through every installed visuals plugin —
    // once per track change, on Android and Windows, for a dictionary only
    // `MPNowPlayingInfoCenter` on iOS 26 can ever read.
    if (!Platform.isIOS) return;
    final visual = track == null
        ? null
        : await _animatedBackground?.resolve(track);
    if (track == null || visual == null) {
      await _channel
          .invokeMethod<void>('updateAnimatedArtwork', <String, Object?>{
            'trackId': track?.id,
          })
          .catchError((Object _) {});
      return;
    }
    await _channel
        .invokeMethod<void>('updateAnimatedArtwork', <String, Object?>{
          'trackId': track.id,
          'artworkPath': track.artworkPath,
          'videoUrl': visual.uri.toString(),
          'aspectRatio': visual.aspectRatio,
          'loops': visual.loops,
        })
        .catchError((Object _) {});
  }

  /// The record's colour, as a packed ARGB int native can unpack without
  /// needing to know anything about Flutter's `Color`.
  ///
  /// Null is a real answer, not a failure: `AccentController` resolves the
  /// colour from artwork asynchronously and legitimately has none for a track
  /// with no cover. Native falls back to `.label` there, which is the correct
  /// system appearance rather than a guessed colour.
  int? _accentArgb() {
    final seed = _accent?.seed;
    return seed?.toARGB32();
  }

  /// One channel of the poster palette this record paints with, packed the
  /// same way [_accentArgb] packs the accent.
  ///
  /// The same palette, not a second derivation of it. `AccentController`
  /// publishes the tint it resolved from the cover, and
  /// [PosterPalette.fromTint] is exactly what `PosterEnvironment` puts that
  /// tint through — so the field this hands native is the field the full
  /// player is painted on, to the bit, whenever the accent is coming from
  /// artwork at all.
  ///
  /// **The ink is sent but is not what the accessory tints its controls
  /// with, and that is deliberate.** [PosterPalette] proves ink against
  /// *field*; the accessory has no field, it is `backgroundColor = .clear`
  /// over the system's tab-accessory material, which is light or dark with
  /// the OS rather than with the record. A near-black ink chosen for a pale
  /// cover is unreadable on that material in dark mode, and the accent the
  /// accessory already uses is the one colour `AccentPalette` has proven
  /// against the app's real canvas. So the ink travels for the surfaces that
  /// do sit on the field, and the accent keeps the transport.
  int? _posterArgb(Color Function(PosterPalette) channel) {
    final seed = _accent?.seed;
    if (seed == null) return null;
    return channel(PosterPalette.fromTint(seed)).toARGB32();
  }
}

/// Answers native's calls on this same channel — the other half of why the
/// accessory never gets a play/pause button that pretends to work on its own:
/// every tap it reports is relayed by native all the way back here, to the one
/// real controller and the one real navigation stack.
///
/// Two callers, and they use different halves of this list. iOS sends
/// `togglePlayPause` and `openNowPlaying`, the accessory's two gestures, and
/// nothing else: the Lock Screen's own transport belongs to audio_service
/// there, which registers its own `MPRemoteCommandCenter` targets, and a
/// second set on the same commands would handle every tap twice — see
/// `NowPlayingInfoPublisher`'s doc comment.
///
/// macOS sends all of them. `main.dart` calls `JustAudioBackground.init` only
/// on iOS and Android, so nothing over there owns the commands and
/// `MacNowPlayingBridge` takes them, which is what puts Swayve on the media
/// keys and in the Control Centre transport. That is the whole reason the
/// explicit `play` and `pause` exist beside the toggle: a media key sends the
/// toggle, but Control Centre's buttons say which one they mean, and turning
/// both of those into a toggle is how a pause arriving while already paused
/// starts the music.
abstract final class NativeNowPlayingInbound {
  /// Registers the handler. Call once, from `main()`, right beside where
  /// [NativeNowPlayingRelay] is built.
  static void install(PlayerController player) {
    _channel.setMethodCallHandler((call) async {
      try {
        switch (call.method) {
          case 'togglePlayPause':
            await player.togglePlayPause();
          case 'play':
            // Guarded rather than passed straight to the toggle, because they
            // are not the same request: `play` arriving while something is
            // already playing has to be a no-op, and a toggle would stop the
            // music. `PlayerController` has no bare `play()` — starting is
            // what the toggle's other branch does — so this is the honest
            // spelling of "start if stopped" against the API that exists.
            if (!player.isPlaying) await player.togglePlayPause();
          case 'pause':
            if (player.isPlaying) await player.pause(reason: 'remote_command');
          case 'next':
            await player.next();
          case 'previous':
            await player.previous();
          case 'seek':
            // Seconds on the wire — the platform channel has no `Duration`,
            // which is the same reason the outbound half sends doubles. Read
            // as `num` because the Control Centre scrubber can land exactly on
            // a whole second, and a `double` cast would drop that one.
            final seconds =
                (call.arguments as Map?)?['positionSeconds'] as num?;
            if (seconds != null && seconds >= 0) {
              await player.seek(
                Duration(milliseconds: (seconds * 1000).round()),
              );
            }
          case 'openNowPlaying':
            // No shell registered (a screen under test standing on its own,
            // or a moment before the shell has attached its navigator) — do
            // nothing rather than reach for some other navigator, exactly the
            // guard `ShellNavigation.current`'s own doc comment describes.
            final context = ShellNavigation.current?.context;
            if (context != null) {
              await AppNavigator.openNowPlaying(context);
            }
        }
      } catch (error, stack) {
        Log.error(
          LogSubsystem.playback,
          'NativeNowPlayingInbound failed to handle a native call',
          data: {'method': call.method},
          error: error,
          stack: stack,
        );
      }
      return null;
    });
  }

  const NativeNowPlayingInbound._();
}
