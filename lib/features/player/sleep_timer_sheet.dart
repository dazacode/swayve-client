import 'package:flutter/material.dart';

import '../../app/theme/tokens.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/common.dart';

/// Durations offered by the sleep timer, matching what music players settle on.
const _sleepOptions = <Duration>[
  Duration(minutes: 5),
  Duration(minutes: 15),
  Duration(minutes: 30),
  Duration(minutes: 45),
  Duration(hours: 1),
];

/// Lets playback stop by itself — the control a bedside player needs and a
/// desktop one never thinks about.
void showSleepTimerSheet(BuildContext context, PlayerController player) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
    ),
    builder: (sheetContext) {
      final active = player.sleepAt != null;

      void choose(Duration? duration) {
        Haptics.toggle();
        player.setSleepTimer(duration);
        Navigator.of(sheetContext).pop();
      }

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetGrabber(),
            const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.md,
              ),
              child: SectionHeader(
                title: 'Sleep timer',
                subtitle: 'Playback stops on its own',
              ),
            ),
            for (final option in _sleepOptions)
              ListTile(
                leading: const Icon(Icons.schedule_rounded),
                title: Text(
                  formatDurationLong(option),
                  style: AppText.body,
                ),
                onTap: () => choose(option),
              ),
            ListTile(
              leading: const Icon(Icons.music_note_rounded),
              title: const Text('End of this song', style: AppText.body),
              onTap: () {
                Haptics.toggle();
                player.sleepAtEndOfTrack();
                Navigator.of(sheetContext).pop();
              },
            ),
            if (active) ...[
              const Divider(height: 1, color: AppColors.border),
              ListTile(
                leading: const Icon(Icons.close_rounded,
                    color: AppColors.danger),
                title: const Text(
                  'Turn off timer',
                  style: TextStyle(color: AppColors.danger),
                ),
                subtitle: Text(
                  'Currently stops in ${formatDuration(player.sleepRemaining!)}',
                  style: AppText.caption,
                ),
                onTap: () => choose(null),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      );
    },
  );
}
