import 'dart:async';

import 'package:flutter/services.dart';

import '../../app/router.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../services/player_controller.dart';

/// The Dart half of `NativePlayerStateBridge.swift` — the main engine's side
/// of `dev.seanmusic.music_sync/native_player_state`.
///
/// This is the one channel this engine has any part in; the accessory
/// engine's own state and its inbound taps are a separate channel that
/// native relays into this one, so from here the only two things that exist
/// are "push the real snapshot out" ([NativePlayerStateRelay]) and "answer
/// when native asks this engine to act on a tap" ([NativePlayerStateInbound]).
/// Neither knows the accessory engine exists at all — see
/// `ios/Runner/NativePlayerStateBridge.swift` for the native relay that sits
/// between the two.
///
/// On iOS below 26, and on every non-Apple platform, there is no accessory
/// and no channel registered for it. Nothing here checks the OS version or
/// platform first, following the same idiom `NativeTabBarBridge` already
/// uses for a native surface that may or may not exist: [NativePlayerStateRelay]
/// just makes the call and swallows the failure, and
/// [NativePlayerStateInbound]'s handler simply never gets invoked because
/// nothing native ever calls it.
const MethodChannel _channel = MethodChannel(
  'dev.seanmusic.music_sync/native_player_state',
);

/// Pushes [PlayerController]'s state to native every time it notifies.
///
/// Built once in `main()`, right alongside `AccentController` — for the same
/// reason that class gives for building itself outside the widget tree: it
/// has to already be listening before native (and, through it, a
/// late-attaching accessory engine) can ask for the current state, and there
/// is no widget build to construct it inside of this early.
///
/// No `dispose()`. `PlayerController` and `AccentController` both live for
/// the whole process today — `main.dart` never tears either down — and a
/// listener with the same lifetime needs no removal path that has no
/// precedent anywhere else at this point in the app's life.
class NativePlayerStateRelay {
  NativePlayerStateRelay({required PlayerController player}) : _player = player {
    try {
      _player.addListener(_playerChanged);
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
        'NativePlayerStateRelay constructor failed',
        error: error,
        stack: stack,
      );
    }
  }

  final PlayerController _player;

  /// The last `visible` actually relayed, so the log below records the two
  /// transitions that matter rather than one line per position tick.
  bool? _lastVisible;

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
      unawaited(
        _channel
            .invokeMethod<void>('updateState', <String, Object?>{
              'visible': track != null,
              'title': track?.title ?? '',
              'artist': track?.artist ?? '',
              'artworkPath': track?.artworkPath,
              'isPlaying': _player.isPlaying,
              'isBuffering': _player.isBuffering,
            })
            .catchError((Object _) {}),
      );
    } catch (error, stack) {
      Log.error(
        LogSubsystem.playback,
        'NativePlayerStateRelay failed to relay a player change',
        error: error,
        stack: stack,
      );
    }
  }
}

/// Answers native's `togglePlayPause`/`openNowPlaying` calls on this same
/// channel — the other half of why the accessory never gets a play/pause
/// button that pretends to work on its own: every tap it reports is relayed
/// by native all the way back here, to the one real controller and the one
/// real navigation stack.
abstract final class NativePlayerStateInbound {
  /// Registers the handler. Call once, from `main()`, right beside where
  /// [NativePlayerStateRelay] is built.
  static void install(PlayerController player) {
    _channel.setMethodCallHandler((call) async {
      try {
        switch (call.method) {
          case 'togglePlayPause':
            await player.togglePlayPause();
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
          'NativePlayerStateInbound failed to handle a native call',
          data: {'method': call.method},
          error: error,
          stack: stack,
        );
      }
      return null;
    });
  }

  const NativePlayerStateInbound._();
}
