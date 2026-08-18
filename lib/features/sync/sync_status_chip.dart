import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/music_library.dart';
import '../../core/models/sync_status.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';

/// The phone's one piece of persistent sync UI.
///
/// Sync should stay out of the way of listening, so the whole subsystem is
/// represented by a word in the header. Tapping it opens the details.
///
/// It is a [StatusLabel] rather than the filled capsule it used to be. A pill
/// in the corner of every screen is a permanent badge for a subsystem that is
/// supposed to be invisible when it works — a dot and a word says the same
/// thing without claiming the same amount of the header.
class SyncStatusChip extends StatelessWidget {
  const SyncStatusChip({super.key});

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final (label, tone) = _describe(mobile);

    return Semantics(
      button: true,
      label: 'Sync — $label',
      excludeSemantics: true,
      // The one permanent control in the phone's header, and until now the
      // only thing that happened when it was pressed was the screen it pushed.
      // See [Pressable].
      child: Pressable(
        onTap: () => AppNavigator.openSync(context),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
        child: ConstrainedBox(
          constraints:
              const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Center(
            widthFactor: 1,
            child: StatusLabel(label, tone: tone),
          ),
        ),
      ),
    );
  }

  /// The state of the whole subsystem, in two or three words.
  ///
  /// Deliberately never a number of bytes, an address or a phase name. The
  /// counts that do appear — "8 of 12", "12 new" — are songs, which is the
  /// only unit anybody using this has asked for.
  (String, StatusTone) _describe(MobileController mobile) {
    if (!mobile.isPaired) {
      return (LibraryWords.connectShort, StatusTone.active);
    }

    final sync = mobile.syncStatus;
    if (sync.phase == SyncPhase.downloading) {
      return ('${sync.completed} of ${sync.total}', StatusTone.active);
    }
    if (sync.phase == SyncPhase.checking) {
      return ('Checking', StatusTone.active);
    }

    return switch (mobile.link) {
      LinkState.searching => ('Looking', StatusTone.neutral),
      LinkState.offline => (Availability.offline, StatusTone.neutral),
      LinkState.unpaired => (LibraryWords.connectShort, StatusTone.active),
      LinkState.incompatible => ('Update needed', StatusTone.caution),
      LinkState.connected => mobile.pendingCount > 0
          ? ('${mobile.pendingCount} new', StatusTone.active)
          : ('Up to date', StatusTone.positive),
    };
  }
}
