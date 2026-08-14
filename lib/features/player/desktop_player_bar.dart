import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/audio/audio_quality.dart';
import '../../core/models/track.dart';
import '../../core/services/player_controller.dart';
import '../../design/design.dart';
import 'queue_sheet.dart';
import 'seek_bar.dart';

/// The transport strip pinned to the bottom of the desktop window.
///
/// Solid, with a single hairline along its top edge and no shadow under it.
/// Nothing scrolls beneath this bar, so blurring here would cost a backdrop
/// pass to reveal a flat colour, and an elevation would be depth stated twice.
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.playerSurface,
        border: Border(top: BorderSide(color: music.playerBorder)),
      ),
      child: SizedBox(
        height: AppSizes.playerBarHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Row(
            children: const [
              // Roughly a third for what is playing, the middle for the
              // controls, and the remainder for the things you reach for once
              // a session rather than once a song.
              Expanded(flex: 3, child: _TrackLabel()),
              Expanded(flex: 5, child: _CenterControls()),
              Expanded(flex: 3, child: _RightControls()),
            ],
          ),
        ),
      ),
    );
  }
}

/// Cover, title, artist. Rebuilds only when the song itself changes.
///
/// The one way into [NowPlayingScreen] on the desktop — every other platform
/// reaches it through [MiniPlayer]'s own tap, and this bar had no equivalent,
/// which meant the record-and-text composition that screen grows into on a
/// wide window (see its own doc comment) was correct code with no way to be
/// seen. Only the label is the target, not the whole bar: the transport
/// buttons and volume beside it need their own clicks to keep working.
class _TrackLabel extends StatelessWidget {
  const _TrackLabel();

  @override
  Widget build(BuildContext context) {
    final track = context.select<PlayerController, Track?>((p) => p.current);

    if (track == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text('Nothing playing', style: AppType.metadata),
      );
    }

    return Semantics(
      button: true,
      label: 'Now playing, ${track.title}, ${track.artist}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => AppNavigator.openNowPlaying(context),
          behavior: HitTestBehavior.opaque,
          child: Row(
            children: [
              MusicArtwork(
                size: 48,
                shape: ArtworkShape.album,
                path: track.artworkPath,
                label: track.album,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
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
            ],
          ),
        ),
      ),
    );
  }
}

/// Transport over the scrubber.
class _CenterControls extends StatelessWidget {
  const _CenterControls();

  @override
  Widget build(BuildContext context) {
    // Every glyph in this column reflects player state, so this is the one
    // piece of the bar that listens to all of it.
    final player = context.watch<PlayerController>();
    final enabled = player.hasTrack;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Tip(
              message: player.shuffle ? 'Shuffle on' : 'Shuffle off',
              child: TransportButton(
                icon: Icons.shuffle_rounded,
                semanticLabel: player.shuffle ? 'Shuffle on' : 'Shuffle off',
                active: player.shuffle,
                badge: true,
                size: 30,
                iconSize: 17,
                onPressed: player.toggleShuffle,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: 'Previous',
              child: TransportButton(
                icon: Icons.skip_previous_rounded,
                semanticLabel: 'Previous',
                size: 32,
                iconSize: 21,
                onPressed: enabled ? player.previous : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: player.isPlaying ? 'Pause' : 'Play',
              child: PlayButton(
                isPlaying: player.isPlaying,
                loading: player.isBuffering,
                size: PlayButton.small,
                onPressed: enabled ? player.togglePlayPause : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: 'Next',
              child: TransportButton(
                icon: Icons.skip_next_rounded,
                semanticLabel: 'Next',
                size: 32,
                iconSize: 21,
                onPressed: enabled && player.hasNext ? player.next : null,
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            _Tip(
              message: switch (player.repeat) {
                PlayerRepeat.off => 'Repeat off',
                PlayerRepeat.all => 'Repeating queue',
                PlayerRepeat.one => 'Repeating song',
              },
              child: TransportButton(
                icon: player.repeat == PlayerRepeat.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                semanticLabel: switch (player.repeat) {
                  PlayerRepeat.off => 'Repeat off',
                  PlayerRepeat.all => 'Repeating queue',
                  PlayerRepeat.one => 'Repeating song',
                },
                active: player.repeat != PlayerRepeat.off,
                badge: true,
                size: 30,
                iconSize: 17,
                onPressed: player.cycleRepeat,
              ),
            ),
          ],
        ),
        SeekBar(
          player: player,
          labels: SeekLabels.inline,
          dense: true,
        ),
      ],
    );
  }
}

/// What the file is, the volume this machine is playing at, and the queue.
class _RightControls extends StatelessWidget {
  const _RightControls();

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();
    final hasTrack = context.select<PlayerController, bool>((p) => p.hasTrack);
    final spec = context.select<PlayerController, AudioSpec?>(
      (p) => p.current?.heldSpec,
    );

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        // Collapses itself when there's nothing worth saying — an unmeasured
        // spec or nothing playing — so no spacer is added on its behalf.
        if (spec != null && spec.tier.shortLabel.isNotEmpty) ...[
          QualityBadge(spec),
          const SizedBox(width: AppSpace.sm),
        ],
        const _VolumeControl(),
        const SizedBox(width: AppSpace.xs),
        _Tip(
          message: 'Up next',
          child: TransportButton(
            icon: Icons.queue_music_rounded,
            semanticLabel: 'Up next',
            size: 32,
            iconSize: 19,
            onPressed:
                hasTrack ? () => showQueueSheet(context, player) : null,
          ),
        ),
      ],
    );
  }
}

/// Output volume.
///
/// Deliberately local state rather than something the controller carries: this
/// is how loud *this machine* is playing, it is not part of what is playing,
/// and it is never restored on the phone.
class _VolumeControl extends StatefulWidget {
  const _VolumeControl();

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  double _volume = 1;

  /// What the slider returns to when the speaker glyph is used to unmute.
  double _restore = 1;

  void _setVolume(double next) {
    setState(() => _volume = next);
    context.read<PlayerController>().raw.setVolume(next);
  }

  @override
  Widget build(BuildContext context) {
    final muted = _volume == 0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Tip(
          message: muted ? 'Unmute' : 'Mute',
          child: TransportButton(
            icon: muted
                ? Icons.volume_off_rounded
                : (_volume < 0.5
                    ? Icons.volume_down_rounded
                    : Icons.volume_up_rounded),
            semanticLabel: muted ? 'Unmute' : 'Mute',
            size: 32,
            iconSize: 19,
            onPressed: () {
              if (!muted) _restore = _volume;
              _setVolume(muted ? (_restore == 0 ? 1 : _restore) : 0);
            },
          ),
        ),
        SizedBox(
          width: 110,
          child: AppSlider(
            value: _volume,
            trackHeight: 2,
            thumbRadius: 4,
            // Not accent. Signal Blue means "this is the live thing", and a
            // volume slider is a setting rather than playback.
            activeColor: AppColors.textSecondary,
            semanticLabel: 'Volume',
            onChanged: _setVolume,
          ),
        ),
      ],
    );
  }
}

/// Hover text, except on real Windows.
///
/// Material's `Tooltip` builds an overlay entry with its own semantics node,
/// and that structural change is what corrupts the Windows accessibility tree
/// until the process crashes — the same reason `desktop_shell.dart` routes its
/// WinUI tooltips around it. Narrator still gets the description; the popup is
/// what has to go.
class _Tip extends StatelessWidget {
  const _Tip({required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppPlatform.isWindowsDevice) {
      return Semantics(tooltip: message, child: child);
    }
    return Tooltip(message: message, child: child);
  }
}
