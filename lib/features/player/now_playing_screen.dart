import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/ambient_backdrop.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import 'queue_sheet.dart';
import 'seek_bar.dart';
import 'sleep_timer_sheet.dart';

/// Full-screen player. Artwork dominates; controls sit under it.
class NowPlayingScreen extends StatelessWidget {
  const NowPlayingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final track = player.current;

    if (track == null) {
      return const Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyState(
          icon: Icons.music_note_rounded,
          title: 'Nothing playing',
          message: 'Pick a song from your library to start listening.',
        ),
      );
    }

    final size = Responsive.of(context);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AmbientBackdrop(
        artworkPath: track.artworkPath,
        seed: track.albumKey,
        child: SafeArea(
          child: Column(
            children: [
              _TopBar(
                queueTitle: player.queueTitle,
                onClose: () => Navigator.of(context).maybePop(),
                onMore: () => _showTrackMenu(context, player, track),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: Responsive.pagePadding(size),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: AppSpacing.xl),
                      _SwipeableArtwork(player: player, track: track),
                      const SizedBox(height: AppSpacing.xxl),
                      _TrackHeadline(track: track),
                      const SizedBox(height: AppSpacing.xl),
                      SeekBar(player: player),
                      const SizedBox(height: AppSpacing.sm),
                      _Transport(player: player),
                      const SizedBox(height: AppSpacing.lg),
                      _BottomBar(player: player),
                      if (player.lastError != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        _PlaybackError(message: player.lastError!),
                      ],
                      const SizedBox(height: AppSpacing.xl),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showTrackMenu(
    BuildContext context,
    PlayerController player,
    Track track,
  ) {
    final library = context.read<LibraryStore>();
    final album = library.albumByKey(track.albumKey);
    final artist = library.artistByKey(track.albumArtist.trim().toLowerCase());

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetGrabber(),
            if (album != null)
              ListTile(
                leading: const Icon(Icons.album_rounded),
                title: const Text('Go to album', style: AppText.body),
                subtitle: Text(album.name, style: AppText.caption),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  AppNavigator.openAlbum(context, album);
                },
              ),
            if (artist != null)
              ListTile(
                leading: const Icon(Icons.person_rounded),
                title: const Text('Go to artist', style: AppText.body),
                subtitle: Text(artist.name, style: AppText.caption),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  AppNavigator.openArtist(context, artist);
                },
              ),
            ListTile(
              leading: const Icon(Icons.bedtime_rounded),
              title: const Text('Sleep timer', style: AppText.body),
              subtitle: Text(
                player.sleepAt == null
                    ? 'Stop playing after a while'
                    : 'Stops in ${formatDuration(player.sleepRemaining!)}',
                style: AppText.caption,
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showSleepTimerSheet(context, player);
              },
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.onClose,
    required this.onMore,
    this.queueTitle,
  });

  final VoidCallback onClose;
  final VoidCallback onMore;
  final String? queueTitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: Icons.keyboard_arrow_down_rounded,
            iconSize: 28,
            onPressed: onClose,
            tooltip: 'Close',
          ),
          Expanded(
            child: Column(
              children: [
                Text('PLAYING FROM', style: AppText.eyebrow),
                const SizedBox(height: 2),
                Text(
                  queueTitle ?? 'Your library',
                  style: AppText.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          AppIconButton(
            icon: Icons.more_horiz_rounded,
            onPressed: onMore,
            tooltip: 'More',
          ),
        ],
      ),
    );
  }
}

/// The cover, sized to the screen, shrinking while paused and responding to a
/// horizontal flick the way a record player's stack of singles would.
class _SwipeableArtwork extends StatelessWidget {
  const _SwipeableArtwork({required this.player, required this.track});

  final PlayerController player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final artSize = math.min(
      media.width - AppSpacing.xxl * 2,
      math.min(media.height * 0.44, 420.0),
    );

    return GestureDetector(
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
      child: Center(
        child: AnimatedScale(
          // Paused artwork sits back; playing artwork comes forward. It is the
          // same signal a record player gives from across the room.
          scale: player.isPlaying ? 1.0 : 0.88,
          duration: AppMotion.slow,
          curve: AppMotion.emphasized,
          child: AnimatedContainer(
            duration: AppMotion.slow,
            curve: AppMotion.emphasized,
            decoration: BoxDecoration(
              borderRadius: AppRadius.allXl,
              boxShadow:
                  player.isPlaying ? AppShadows.raised : AppShadows.card,
            ),
            child: Artwork(
              size: artSize,
              path: track.artworkPath,
              seed: track.albumKey,
              radius: AppRadius.allXl,
              heroTag: 'now-playing-artwork',
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackHeadline extends StatelessWidget {
  const _TrackHeadline({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                track.title,
                style: AppText.headline,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                track.artist,
                style: AppText.titleMd.copyWith(
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        // The one thing a streaming app never has to say: where this audio is
        // coming from. Silent when the file is on the device, because that is
        // the normal case.
        if (!track.isPlayableOffline) ...[
          const SizedBox(width: AppSpacing.md),
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.xs),
            child: StatusPill(
              label: 'From your PC',
              icon: Icons.cast_connected_rounded,
              color: AppColors.warning,
            ),
          ),
        ],
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _ShuffleButton(player: player),
        AppIconButton(
          icon: Icons.skip_previous_rounded,
          size: 52,
          iconSize: 34,
          color: AppColors.textPrimary,
          onPressed: () {
            Haptics.tap();
            player.previous();
          },
        ),
        _PlayButton(player: player),
        AppIconButton(
          icon: Icons.skip_next_rounded,
          size: 52,
          iconSize: 34,
          color: AppColors.textPrimary,
          onPressed: player.hasNext
              ? () {
                  Haptics.tap();
                  player.next();
                }
              : null,
        ),
        _RepeatButton(player: player),
      ],
    );
  }
}

class _ShuffleButton extends StatelessWidget {
  const _ShuffleButton({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return _ModeButton(
      icon: Icons.shuffle_rounded,
      active: player.shuffle,
      tooltip: player.shuffle ? 'Shuffle on' : 'Shuffle off',
      onPressed: () {
        Haptics.toggle();
        player.toggleShuffle();
      },
    );
  }
}

class _RepeatButton extends StatelessWidget {
  const _RepeatButton({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return _ModeButton(
      icon: player.repeat == PlayerRepeat.one
          ? Icons.repeat_one_rounded
          : Icons.repeat_rounded,
      active: player.repeat != PlayerRepeat.off,
      tooltip: switch (player.repeat) {
        PlayerRepeat.off => 'Repeat off',
        PlayerRepeat.all => 'Repeating queue',
        PlayerRepeat.one => 'Repeating song',
      },
      onPressed: () {
        Haptics.toggle();
        player.cycleRepeat();
      },
    );
  }
}

/// A transport toggle that shows its "on" state as accent colour plus a dot,
/// so the state survives a glance and doesn't rely on colour alone.
class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.icon,
    required this.active,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final bool active;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIconButton(
          icon: icon,
          iconSize: 22,
          size: 44,
          color: active ? AppColors.accent : AppColors.textTertiary,
          onPressed: onPressed,
          tooltip: tooltip,
          toggled: active,
        ),
        // The dot repeats the on/off state without relying on colour alone.
        ExcludeSemantics(
          child: AnimatedContainer(
            duration: AppMotion.fast,
            width: 4,
            height: 4,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? AppColors.accent : Colors.transparent,
            ),
          ),
        ),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: player.isPlaying ? 'Pause' : 'Play',
      child: GestureDetector(
        onTap: () {
          Haptics.tap();
          player.togglePlayPause();
        },
        child: Container(
          width: 72,
          height: 72,
          decoration: const BoxDecoration(
            color: AppColors.accent,
            shape: BoxShape.circle,
            boxShadow: AppShadows.accentGlow,
          ),
          child: player.isBuffering
              ? const Padding(
                  padding: EdgeInsets.all(22),
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    valueColor: AlwaysStoppedAnimation(Colors.white),
                  ),
                )
              : AnimatedSwitcher(
                  duration: AppMotion.fast,
                  child: Icon(
                    player.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    key: ValueKey(player.isPlaying),
                    color: Colors.white,
                    size: 38,
                  ),
                ),
        ),
      ),
    );
  }
}

/// The row under the transport: an active sleep timer on the left, the queue
/// on the right.
class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.player});

  final PlayerController player;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (player.sleepAt != null)
          _SleepCountdown(player: player)
        else
          const SizedBox.shrink(),
        const Spacer(),
        AppIconButton(
          icon: Icons.queue_music_rounded,
          iconSize: 22,
          onPressed: () => showQueueSheet(context, player),
          tooltip: 'Up next',
        ),
      ],
    );
  }
}

/// Counts a running sleep timer down.
///
/// Coarse while there is a while to go — "Sleeps in 44 min", refreshed once a
/// minute — and second-by-second only in the last minute, when the number is
/// actually worth watching. A per-second tick for three quarters of an hour
/// would rebuild this subtree, and republish it to assistive technology, sixty
/// times more often than anyone needs.
class _SleepCountdown extends StatefulWidget {
  const _SleepCountdown({required this.player});

  final PlayerController player;

  @override
  State<_SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<_SleepCountdown> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _schedule() {
    _ticker?.cancel();
    final remaining = widget.player.sleepRemaining;
    if (remaining == null) return;

    _ticker = Timer(
      remaining.inMinutes >= 1 ? const Duration(seconds: 20) : const Duration(seconds: 1),
      () {
        if (!mounted) return;
        setState(_schedule);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.player.sleepRemaining;
    if (remaining == null) return const SizedBox.shrink();

    final label = remaining.inMinutes >= 1
        ? formatDurationLong(remaining)
        : formatDuration(remaining);

    return GestureDetector(
      onTap: () => showSleepTimerSheet(context, widget.player),
      child: StatusPill(
        label: 'Sleeps in $label',
        icon: Icons.bedtime_rounded,
        color: AppColors.accent,
      ),
    );
  }
}

class _PlaybackError extends StatelessWidget {
  const _PlaybackError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.12),
        borderRadius: AppRadius.allMd,
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded,
              size: 18, color: AppColors.danger),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(message, style: AppText.bodySm)),
        ],
      ),
    );
  }
}
