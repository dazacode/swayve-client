import 'package:flutter/widgets.dart' show BuildContext;

import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';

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
///
/// A list of durations to choose one of, plus one to turn a running timer off
/// — exactly the shape [showAdaptiveMenu] exists for, so this no longer hand-
/// rolls its own bottom sheet and row widget. On Apple platforms that gets it
/// a real action sheet for free; a hand-drawn Material sheet was previously
/// the only option on every platform including iOS.
void showSleepTimerSheet(BuildContext context, PlayerController player) {
  final active = player.sleepAt != null;

  void choose(Duration? duration) {
    Haptics.toggle();
    player.setSleepTimer(duration);
  }

  showAdaptiveMenu(
    context,
    title: 'Sleep timer',
    message: 'Playback stops on its own',
    actions: [
      for (final option in _sleepOptions)
        AdaptiveAction(
          label: formatDurationLong(option),
          onPressed: () => choose(option),
        ),
      AdaptiveAction(
        label: 'End of this song',
        onPressed: () {
          Haptics.toggle();
          player.sleepAtEndOfTrack();
        },
      ),
      // The detail (how long is left) is folded into the label rather than
      // carried as a subtitle: a real `CupertinoActionSheetAction` has no
      // subtitle slot on iOS, so anything passed as one would silently
      // vanish there while still showing on the Material fallback — this
      // way both platforms say the same thing.
      if (active)
        AdaptiveAction(
          label:
              'Turn off timer — stops in '
              '${formatDuration(player.sleepRemaining!)}',
          isDestructive: true,
          onPressed: () => choose(null),
        ),
    ],
  );
}
