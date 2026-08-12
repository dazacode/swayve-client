import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';

/// Shows what's playing and what's coming, and lets the queue be edited.
void showQueueSheet(BuildContext context, PlayerController player) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
    ),
    builder: (_) => QueueSheet(player: player),
  );
}

/// The queue as a working list rather than a read-only preview.
///
/// Songs can be reordered by dragging and dropped by swiping — the two things
/// people reach for when the next song isn't the one they wanted. Both work
/// whether or not shuffle is on, because the running order is the player's own
/// list rather than something the audio backend decides.
class QueueSheet extends StatefulWidget {
  const QueueSheet({required this.player, super.key});

  final PlayerController player;

  @override
  State<QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<QueueSheet> {
  PlayerController get _player => widget.player;

  @override
  void initState() {
    super.initState();
    _player.addListener(_onPlayerChanged);
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final current = _player.current;
    final upcoming = _player.upcomingIndices;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetGrabber(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.sm,
                AppSpacing.md,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SectionHeader(
                      title: 'Queue',
                      subtitle: _player.queueTitle ?? 'Your library',
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.shuffle_rounded,
                    iconSize: 20,
                    color: _player.shuffle
                        ? AppColors.accent
                        : AppColors.textTertiary,
                    tooltip: _player.shuffle ? 'Shuffle on' : 'Shuffle off',
                    toggled: _player.shuffle,
                    onPressed: () {
                      Haptics.toggle();
                      _player.toggleShuffle();
                    },
                  ),
                  AppIconButton(
                    icon: _player.repeat == PlayerRepeat.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    iconSize: 20,
                    color: _player.repeat != PlayerRepeat.off
                        ? AppColors.accent
                        : AppColors.textTertiary,
                    toggled: _player.repeat != PlayerRepeat.off,
                    tooltip: switch (_player.repeat) {
                      PlayerRepeat.off => 'Repeat off',
                      PlayerRepeat.all => 'Repeating queue',
                      PlayerRepeat.one => 'Repeating song',
                    },
                    onPressed: () {
                      Haptics.toggle();
                      _player.cycleRepeat();
                    },
                  ),
                ],
              ),
            ),
            if (current != null) ...[
              const _QueueLabel('Now playing'),
              _QueueRow(
                index: _player.index,
                player: _player,
                isCurrent: true,
                onTap: null,
              ),
            ],
            const _QueueLabel('Next up'),
            Flexible(
              child: upcoming.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        AppSpacing.sm,
                        AppSpacing.lg,
                        AppSpacing.xl,
                      ),
                      child: Text(
                        'Nothing after this one.',
                        style: AppText.bodySm,
                      ),
                    )
                  : ReorderableListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
                      buildDefaultDragHandles: false,
                      itemCount: upcoming.length,
                      onReorderItem: _reorder,
                      itemBuilder: (context, position) {
                        final queueIndex = upcoming[position];
                        return _QueueRow(
                          key: ValueKey(_player.queue[queueIndex].id),
                          index: queueIndex,
                          player: _player,
                          isCurrent: false,
                          dragHandleIndex: position,
                          onTap: () {
                            Haptics.tap();
                            _player.jumpTo(queueIndex);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// [from] and [to] index into "Next up"; the queue itself starts one earlier.
  void _reorder(int from, int to) {
    final offset = _player.index + 1;
    Haptics.tap();
    _player.reorderQueue(offset + from, offset + to);
  }
}

class _QueueLabel extends StatelessWidget {
  const _QueueLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Text(text, style: AppText.eyebrow),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.index,
    required this.player,
    required this.isCurrent,
    required this.onTap,
    this.dragHandleIndex,
    super.key,
  });

  final int index;
  final PlayerController player;
  final bool isCurrent;
  final VoidCallback? onTap;

  /// Position within the reorderable list. Null for the pinned "Now playing"
  /// row, which sits outside that list and so can't be dragged.
  final int? dragHandleIndex;

  @override
  Widget build(BuildContext context) {
    final track = player.queue[index];

    final row = InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Artwork(size: 44, path: track.artworkPath, seed: track.albumKey),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    track.title,
                    style: AppText.titleSm.copyWith(
                      color:
                          isCurrent ? AppColors.accent : AppColors.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    track.artist,
                    style: AppText.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Text(formatDuration(track.duration), style: AppText.caption),
            if (dragHandleIndex != null) ...[
              const SizedBox(width: AppSpacing.sm),
              ReorderableDragStartListener(
                index: dragHandleIndex!,
                child: const Padding(
                  padding: EdgeInsets.all(AppSpacing.xs),
                  child: Icon(
                    Icons.drag_handle_rounded,
                    size: 20,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (isCurrent) return row;

    return Dismissible(
      key: ValueKey('dismiss-${track.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: AppSpacing.xl),
        color: AppColors.danger.withValues(alpha: 0.18),
        child: const Icon(Icons.remove_circle_outline_rounded,
            size: 20, color: AppColors.danger),
      ),
      onDismissed: (_) {
        Haptics.tap();
        player.removeFromQueue(index);
      },
      child: row,
    );
  }
}
