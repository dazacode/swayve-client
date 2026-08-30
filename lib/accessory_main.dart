/// A second, standalone Dart entrypoint — the `UITabAccessory` proof-of-
/// concept's only content.
///
/// Not part of the real app. `main.dart`'s bootstrap (database, audio
/// engine, every `Provider`) never runs here: this is a bare `FlutterEngine`
/// spawned natively purely to answer one question — does Flutter render
/// correctly, and does touch still work, inside iOS 26's brand-new
/// `UITabAccessory` container? See `ios/Runner/SceneDelegate.swift` for the
/// native half and the plan this exists to test.
///
/// Everything drawn here is a static mock: a hardcoded title and artist, a
/// play/pause icon that only ever flips its own local `bool` — there is no
/// [PlayerController] in this engine to read, and there is nothing here to
/// wire one to yet. If this proves out, the real mini-player's actual state
/// is a separate, much larger problem (native-side state, synced across
/// engines by platform channel) that this file deliberately does not
/// attempt.
library;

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
      // engine has no track playing and no `AccentController` to ask, so it
      // gets the same idle default (`AccentPalette.signal`) the real app
      // falls back to when nothing is playing. `context.music` resolves
      // correctly from here despite there being no `Provider` tree at all,
      // because `MusicTheme` travels as a `ThemeExtension` on `ThemeData`
      // itself, not through Provider.
      theme: AppTheme.dark(),
      // Transparent: this content is handed to `UITabAccessory` as a small
      // floating element over the tab bar, not a full page. A solid
      // `Scaffold` background would paint an opaque rectangle over whatever
      // the accessory container itself wants to show around it.
      home: const Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(child: _MiniPlayerMock()),
      ),
    );
  }
}

/// Reads like the real mini player (`lib/features/player/mini_player.dart`)
/// at a glance — same corner radius, same artwork size, same type roles,
/// same accent-family colours — carrying none of its actual state.
class _MiniPlayerMock extends StatefulWidget {
  const _MiniPlayerMock();

  @override
  State<_MiniPlayerMock> createState() => _MiniPlayerMockState();
}

class _MiniPlayerMockState extends State<_MiniPlayerMock> {
  // Local and disconnected from anything real — this exists only to prove a
  // tap lands, i.e. that hit-testing works for Flutter content hosted inside
  // a `UITabAccessory`. See the class doc.
  bool _playing = true;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      child: GestureDetector(
        onTap: () => setState(() => _playing = !_playing),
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
              Container(
                width: AppSizes.miniPlayerArtwork,
                height: AppSizes.miniPlayerArtwork,
                decoration: BoxDecoration(
                  color: music.onAccentField.withValues(alpha: 0.14),
                  borderRadius: AppRadii.allSmall,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Go Ghost',
                      style: AppType.title.copyWith(color: music.onAccentField),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'TV Girl',
                      style: AppType.metadata.copyWith(
                        color: music.onAccentField.withValues(alpha: 0.72),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.xs),
              Icon(
                _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 28,
                color: music.onAccentField,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
