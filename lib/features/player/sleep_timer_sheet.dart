import 'package:material_ui/material_ui.dart';

import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/common.dart' show SheetGrabber;
import '../../design/design.dart';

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
    backgroundColor: context.music.surface,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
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
                AppSpace.md,
                AppSpace.xs,
                AppSpace.md,
                AppSpace.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  UtilityLabel('Sleep timer'),
                  SizedBox(height: AppSpace.xxs),
                  Text('Playback stops on its own', style: AppType.section),
                ],
              ),
            ),
            for (final option in _sleepOptions)
              _TimerOption(
                label: formatDurationLong(option),
                onTap: () => choose(option),
              ),
            _TimerOption(
              label: 'End of this song',
              onTap: () {
                Haptics.toggle();
                player.sleepAtEndOfTrack();
                Navigator.of(sheetContext).pop();
              },
            ),
            if (active) ...[
              Divider(
                height: AppSpace.md,
                color: sheetContext.music.divider,
              ),
              _TimerOption(
                label: 'Turn off timer',
                detail: 'Currently stops in '
                    '${formatDuration(player.sleepRemaining!)}',
                tone: sheetContext.music.negative,
                onTap: () => choose(null),
              ),
            ],
            const SizedBox(height: AppSpace.md),
          ],
        ),
      );
    },
  );
}

/// One row of the sheet.
///
/// Text, a hover wash and nothing else. A list of durations does not need an
/// icon per line — five identical clock faces down the left edge are noise,
/// and the numbers are already the fastest thing on the row to read.
class _TimerOption extends StatefulWidget {
  const _TimerOption({
    required this.label,
    required this.onTap,
    this.detail,
    this.tone,
  });

  final String label;
  final String? detail;
  final Color? tone;
  final VoidCallback onTap;

  @override
  State<_TimerOption> createState() => _TimerOptionState();
}

class _TimerOptionState extends State<_TimerOption> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            color: _hovered ? music.rowHover : null,
            constraints: const BoxConstraints(
              minHeight: AppSizes.minTouchTarget,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  widget.label,
                  style: AppType.body.copyWith(color: widget.tone),
                ),
                if (widget.detail != null)
                  Text(
                    widget.detail!,
                    style: AppType.metadata
                        .copyWith(color: music.textSecondary),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
