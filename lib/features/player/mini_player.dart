import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';

/// The persistent bar above the phone's tab bar.
///
/// A solid strip in [MusicTheme.playerSurface] with a hairline above it —
/// deliberately not a floating card and deliberately not blurred. The player is
/// the one piece of chrome that never goes away, and separating it with a
/// surface value costs nothing where a backdrop pass costs a frame's worth of
/// GPU on every scroll behind it.
///
/// It only exists while something is loaded. Tapping or swiping up opens the
/// full Now Playing screen; swiping sideways changes track without opening
/// anything, which is the gesture people actually use one-handed.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final player = context.read<PlayerController>();

    // Only the identity of the song rebuilds this bar. Play state, buffering
    // and position each belong to a leaf below, so a play/pause does not
    // re-decode the artwork.
    final track = context.select<PlayerController, Track?>((p) => p.current);

    return AnimatedSize(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      alignment: Alignment.bottomCenter,
      child: track == null
          ? const SizedBox(width: double.infinity)
          : GestureDetector(
              onTap: () => AppNavigator.openNowPlaying(context),
              onVerticalDragEnd: (details) {
                if ((details.primaryVelocity ?? 0) < -120) {
                  AppNavigator.openNowPlaying(context);
                }
              },
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity.abs() < 200) return;
                if (velocity < 0) {
                  if (!player.hasNext) return;
                  Haptics.tap();
                  player.next();
                } else {
                  if (!player.hasPrevious) return;
                  Haptics.tap();
                  player.previous();
                }
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: music.playerSurface,
                  border: Border(
                    top: BorderSide(color: music.playerBorder),
                  ),
                ),
                child: SizedBox(
                  height: AppSizes.miniPlayerHeight,
                  child: Column(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.sm,
                          ),
                          child: Row(
                            children: [
                              MusicArtwork(
                                size: AppSizes.rowArtwork,
                                shape: ArtworkShape.album,
                                path: track.artworkPath,
                                label: track.album,
                                heroTag: 'now-playing-artwork',
                              ),
                              const SizedBox(width: AppSpace.sm),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track.title,
                                      style: AppType.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      track.artist,
                                      style: AppType.metadata,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: AppSpace.xs),
                              const _PlayPause(),
                              const _NextButton(),
                            ],
                          ),
                        ),
                      ),
                      _MiniProgress(player: player),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// The one filled accent circle on the bar.
class _PlayPause extends StatelessWidget {
  const _PlayPause();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final isPlaying =
        context.select<PlayerController, bool>((p) => p.isPlaying);
    final buffering =
        context.select<PlayerController, bool>((p) => p.isBuffering);

    return SizedBox(
      width: AppSizes.minTouchTarget,
      height: AppSizes.minTouchTarget,
      child: Center(
        child: PlayButton(
          isPlaying: isPlaying,
          loading: buffering,
          size: PlayButton.small,
          onPressed: () {
            Haptics.tap();
            player.togglePlayPause();
          },
        ),
      ),
    );
  }
}

class _NextButton extends StatelessWidget {
  const _NextButton();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final hasNext = context.select<PlayerController, bool>((p) => p.hasNext);

    return TransportButton(
      icon: Icons.skip_next_rounded,
      semanticLabel: 'Next',
      size: AppSizes.minTouchTarget,
      iconSize: 24,
      onPressed: hasNext
          ? () {
              Haptics.tap();
              player.next();
            }
          : null,
    );
  }
}

/// Two pixels of progress along the bottom edge.
///
/// It answers "how far into this song am I?" without opening anything, and
/// costs one thin rectangle — the reason every music app has one. The
/// [StreamBuilder] is the whole of what rebuilds ten times a second.
class _MiniProgress extends StatelessWidget {
  const _MiniProgress({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snapshot) {
        final total = player.duration.inMilliseconds;
        final position = snapshot.data?.inMilliseconds ?? 0;
        final fraction = total <= 0
            ? 0.0
            : (position / total).clamp(0.0, 1.0).toDouble();

        return ProgressLine(value: fraction, height: 2);
      },
    );
  }
}
