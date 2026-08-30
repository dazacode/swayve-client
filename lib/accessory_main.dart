/// A second, standalone Dart entrypoint — the `UITabAccessory`'s only
/// content.
///
/// Not part of the real app. `main.dart`'s bootstrap (database, audio
/// engine, every `Provider`) never runs here: this is a bare `FlutterEngine`
/// spawned natively purely to host a small, independent mirror of the real
/// mini player (`lib/features/player/mini_player.dart`). See
/// `ios/Runner/SceneDelegate.swift` for the native half.
///
/// This engine has no [PlayerController] of its own — there is no supported
/// way for two Flutter engines to share Dart-level state — so everything
/// drawn here arrives over
/// `MethodChannel('dev.seanmusic.music_sync/accessory_player_state')`:
/// native relays the real controller's snapshot in, and this file relays
/// taps back out as `playPauseTapped`/`cardTapped`, which native forwards to
/// the main engine's real `togglePlayPause`/`openNowPlaying`. See
/// `ios/Runner/NativePlayerStateBridge.swift` and
/// `lib/core/native/native_player_state_bridge.dart` for the two ends of
/// that relay. Nothing here ever pretends to toggle playback or open Now
/// Playing on its own.
///
/// ## Compact/minimized layout
///
/// iOS 26 does have a real, documented signal for whether a `UITabAccessory`
/// is running expanded or minimized/"inline" with the tab bar
/// (`UITraitTabAccessoryEnvironment`, observed natively via
/// `registerForTraitChanges` — see `SceneDelegate.swift`). Native forwards
/// that as this state's `compact` field, and [_MiniPlayerRelayState] hides
/// the title/artist column when it's set, leaving just artwork and the
/// play/pause glyph. What does *not* exist is any signal for the accessory
/// shrinking because *this engine's own* scrollable content scrolled —
/// Flutter draws scrolling internally rather than through a `UIScrollView`,
/// so there is nothing on the UIKit side to observe for that case, and nothing
/// here attempts to fake one. Row layout below leans on `Expanded`/
/// `TextOverflow.ellipsis` rather than fixed widths for the same reason: if
/// the content view is ever resized in some way this file hasn't seen yet,
/// it should degrade by clipping text, not by overflowing.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'design/design.dart';

/// The named entrypoint `FlutterEngine.run(withEntrypoint:)` looks for.
///
/// `@pragma('vm:entry-point')` is required, not decorative: without it the
/// AOT tree-shaker has no reason to believe this function is reachable from
/// `main()` and will strip it out of a release build entirely, at which
/// point the native side's `engine.run(withEntrypoint: "accessoryMain")`
/// would silently find nothing. This app's own `workmanager` background
/// callback already relies on the same mechanism for the same reason.
@pragma('vm:entry-point')
void accessoryMain() {
  runApp(const _AccessoryApp());
}

class _AccessoryApp extends StatelessWidget {
  const _AccessoryApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      // Needs no accent/seed argument to be a complete, real theme — this
      // engine has no `AccentController` to ask, so it gets the same idle
      // default (`AccentPalette.signal`) the real app falls back to when
      // nothing is playing. `context.music` resolves correctly from here
      // despite there being no `Provider` tree at all, because `MusicTheme`
      // travels as a `ThemeExtension` on `ThemeData` itself, not through
      // Provider.
      theme: AppTheme.dark(),
      // Transparent: this content is handed to `UITabAccessory` as a small
      // floating element over the tab bar, not a full page. A solid
      // `Scaffold` background would paint an opaque rectangle over whatever
      // the accessory container itself wants to show around it.
      home: const Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(child: _MiniPlayerRelay()),
      ),
    );
  }
}

/// Receives the real `PlayerController`'s state over channel 2 and draws a
/// miniature of `MiniPlayer` from it — same corner radius, same artwork
/// size, same type roles, same accent-family colours, but real state and
/// real taps instead of a static mock.
class _MiniPlayerRelay extends StatefulWidget {
  const _MiniPlayerRelay();

  @override
  State<_MiniPlayerRelay> createState() => _MiniPlayerRelayState();
}

class _MiniPlayerRelayState extends State<_MiniPlayerRelay> {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/accessory_player_state',
  );

  // Mirrors `MiniPlayer`'s own "only exists while something is loaded" rule
  // — false until native's first `updateState` call says otherwise, which
  // for a launch with nothing playing is never.
  bool _visible = false;
  bool _compact = false;
  bool _playing = false;
  bool _buffering = false;
  String _title = '';
  String _artist = '';
  String? _artworkPath;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_handleUpdate);
  }

  Future<void> _handleUpdate(MethodCall call) async {
    if (call.method != 'updateState') return;
    final state = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    setState(() {
      _visible = state['visible'] as bool? ?? false;
      _compact = state['compact'] as bool? ?? false;
      _playing = state['isPlaying'] as bool? ?? false;
      _buffering = state['isBuffering'] as bool? ?? false;
      _title = state['title'] as String? ?? '';
      _artist = state['artist'] as String? ?? '';
      _artworkPath = state['artworkPath'] as String?;
    });
  }

  void _cardTapped() {
    unawaited(_channel.invokeMethod<void>('cardTapped').catchError((Object _) {}));
  }

  void _playPauseTapped() {
    unawaited(
      _channel.invokeMethod<void>('playPauseTapped').catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Belt-and-braces alongside native hiding `bottomAccessory` entirely: a
    // moment where the accessory view is still attached but the state
    // hasn't caught up yet should still draw nothing rather than a stale
    // card.
    if (!_visible) return const SizedBox.shrink();

    final music = context.music;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      child: GestureDetector(
        onTap: _cardTapped,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: AppSizes.miniPlayerHeight,
          decoration: BoxDecoration(
            color: music.accentField,
            borderRadius: AppRadii.allLarge,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xxs,
          ),
          child: Row(
            children: [
              MusicArtwork(
                size: AppSizes.miniPlayerArtwork,
                shape: ArtworkShape.album,
                path: _artworkPath,
                label: _artist.isNotEmpty ? _artist : _title,
              ),
              // Hidden in the compact/inline environment rather than shrunk
              // — see this file's own doc comment on `compact` for what that
              // flag is and isn't. `Expanded` (not a fixed width) either
              // way, so a title too long for whatever room remains ellipses
              // instead of overflowing.
              if (!_compact) ...[
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _title,
                        style: AppType.title.copyWith(color: music.onAccentField),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_artist.isNotEmpty)
                        Text(
                          _artist,
                          style: AppType.metadata.copyWith(
                            color: music.onAccentField.withValues(alpha: 0.72),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ] else
                const Spacer(),
              const SizedBox(width: AppSpace.xs),
              _PlayPauseTarget(
                playing: _playing,
                buffering: _buffering,
                onTap: _playPauseTapped,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Play and pause, as their own smaller tap target — the same
/// nested-`GestureDetector` shape `_PlayPause` uses in the real
/// `mini_player.dart`, so a tap here toggles playback rather than also
/// opening Now Playing via the card's own tap target underneath it.
class _PlayPauseTarget extends StatelessWidget {
  const _PlayPauseTarget({
    required this.playing,
    required this.buffering,
    required this.onTap,
  });

  final bool playing;
  final bool buffering;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = context.music.onAccentField;

    return Semantics(
      button: true,
      label: playing ? 'Pause' : 'Play',
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: buffering
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(ink),
                    ),
                  )
                : Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 28,
                    color: ink,
                  ),
          ),
        ),
      ),
    );
  }
}
