import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../mobile/mobile_controller.dart';
import '../sync/sync_setup_sheet.dart';

/// Pairs a computer, then makes sure the phone actually starts mirroring it.
///
/// [AppNavigator.openPairing] deliberately does nothing after a successful
/// pairing — see its own doc comment: only the caller knows what should
/// happen next. This is that "what happens next", shared by every "Connect a
/// computer" entry point rather than something only `MobileSyncScreen`'s own
/// pairing flow remembered to ask for.
///
/// Before this existed, three call sites — Explore's "Connect" row, the
/// Libraries screen's "Connect" row, and the first-launch introduction's
/// "A computer" choice — pushed the pairing screen and threw away whatever
/// it returned. Pairing itself would succeed and the library would show as
/// Connected, but nothing had ever asked [MobileController.refresh] to run,
/// so no track ever arrived stamped with that computer's device id — a
/// library that says Connected and NOTHING MIRRORED YET, indefinitely, until
/// the app happened to be backgrounded and resumed or relaunched.
///
/// Returns the sync-setup answer when the sheet was shown and something was
/// chosen, so a caller with somewhere better to send "choose manually" to
/// (see `MobileSyncScreen._pair`, which sends it to Explore) can still act on
/// it. Null means either pairing did not happen, or nothing was asked because
/// a sync choice had already been made on an earlier pairing and
/// [MobileController.refresh] ran instead.
Future<SyncSetupChoice?> pairAndSync(BuildContext context) async {
  final paired = await AppNavigator.openPairing(context);
  if (!paired || !context.mounted) return null;

  final mobile = context.read<MobileController>();
  if (mobile.hasChosenSyncSetup) {
    await mobile.refresh(autoDownload: mobile.autoSync);
    return null;
  }

  return showSyncSetupSheet(context);
}
