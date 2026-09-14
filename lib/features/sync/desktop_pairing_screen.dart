import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';

/// Pairing a phone, as a moment rather than a settings section.
///
/// [DesktopSyncScreen] used to grow a `_PairingSection` inline, wedged between
/// "This computer" and the paired-phones list, in the same `ListView` as the
/// off-LAN sharing switch and an Advanced disclosure — everything the sync
/// screen has to say, all visible at once, with the one thing that is
/// actually happening (a code somebody is about to read off their own screen)
/// no bigger than any of it. This is that content instead, on its own page:
/// one dominant idea, watched until it resolves, with nowhere else for the
/// eye to go.
///
/// Presented rather than pushed, the same as the sound tuner and the mobile
/// pairing screen it mirrors — see `AppNavigator.openSoundTuner`'s own note:
/// this is a modal moment in the same sense those are.
///
/// This screen owns starting and cancelling the pairing session: opening it
/// begins one if none is already open, and leaving it — by Cancel, by the
/// system back gesture, or once a phone has connected — closes whatever code
/// is still live. [DesktopController.beginPairing] and `.cancelPairing` are
/// otherwise untouched; this is a presentation change, not a change to how
/// pairing itself works.
class DesktopPairingScreen extends StatefulWidget {
  const DesktopPairingScreen({super.key});

  @override
  State<DesktopPairingScreen> createState() => _DesktopPairingScreenState();
}

class _DesktopPairingScreenState extends State<DesktopPairingScreen> {
  /// Held rather than re-read from `context` in [dispose], where an ancestor
  /// lookup is unsafe — the element tree is already coming apart by then.
  late final DesktopController _desktop;

  /// Who was already paired when this screen opened, so a newly redeemed code
  /// can be told apart from a phone that paired five minutes ago and is simply
  /// still in the list.
  late final Set<String> _pairedBefore;

  @override
  void initState() {
    super.initState();
    _desktop = context.read<DesktopController>();
    _pairedBefore = _desktop.pairedDevices.map((device) => device.id).toSet();
    if (_desktop.pairingSession != null) return;
    // Deferred rather than called straight from `initState`: `beginPairing`
    // ends in `notifyListeners`, and this screen's own ancestors — the
    // `ChangeNotifierProvider` above it — are still partway through being
    // mounted at that point. Starting the session once the first frame is up
    // is the same trick `_Bootstrap` uses for its own startup work in
    // `app.dart`.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _desktop.beginPairing();
    });
  }

  @override
  void dispose() {
    // Deferred for the same reason `beginPairing` is, in `initState`: a pop
    // can reach `dispose` while the element tree is still locked for
    // mutation, and `cancelPairing` ends in `notifyListeners` — unsafe to
    // fire until that lock lifts, however harmless the call itself is. A
    // code nobody is looking at any more should not still be redeemable, and
    // this is harmless to run after a successful pairing too: the code was
    // already single-use and spent the moment it was redeemed.
    final desktop = _desktop;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      desktop.cancelPairing();
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final justPaired = desktop.pairedDevices
        .where((device) => !_pairedBefore.contains(device.id))
        .toList();

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Layout.gutter(Layout.of(context)),
            vertical: AppSpace.lg,
          ),
          child: justPaired.isEmpty
              ? _Code(
                  desktop: desktop,
                  onCancel: () => Navigator.of(context).maybePop(),
                )
              : _Connected(
                  deviceName: justPaired.first.name,
                  onDone: () => Navigator.of(context).maybePop(),
                ),
        ),
      ),
    );
  }
}

/// The code, while nobody has read it yet.
class _Code extends StatelessWidget {
  const _Code({required this.desktop, required this.onCancel});

  final DesktopController desktop;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final session = desktop.pairingSession;
    final payload = desktop.pairingPayload;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              const UtilityLabel('Pair another device'),
              const SizedBox(height: AppSpace.xs),
              Text(
                'OPEN SWAYVE\nON THE OTHER DEVICE.',
                style: AppType.heroFor(width),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                'Point its camera at this code, or type it in by hand.',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.xl),
              if (payload != null)
                // White on both grounds, because a QR code has to be: the
                // scanner is reading dark modules against a light field and a
                // quiet zone, and inverting it for the dark ground would
                // produce a code some phones simply refuse.
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(AppSpace.md),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadii.allMedium,
                    ),
                    child: QrImageView(
                      data: payload.encode(),
                      size: 240,
                      backgroundColor: Colors.white,
                      padding: EdgeInsets.zero,
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                )
              else
                Container(
                  height: 240,
                  decoration: BoxDecoration(
                    color: music.surface,
                    borderRadius: AppRadii.allMedium,
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(AppSpace.lg),
                  child: Text(
                    'This computer is not on a network yet. Join your Wi‑Fi '
                    'and the code appears here.',
                    textAlign: TextAlign.center,
                    style: AppType.body.copyWith(color: music.textSecondary),
                  ),
                ),
              const SizedBox(height: AppSpace.xl),
              if (session != null) ...[
                Center(
                  child: Column(
                    children: [
                      const UtilityLabel('Or type this code'),
                      const SizedBox(height: AppSpace.xs),
                      SelectableText(
                        session.code.split('').join(' '),
                        style: AppType.heading.copyWith(letterSpacing: 4),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: AppSpace.sm),
                      Text(
                        'Expires in ${formatDuration(session.remaining)}',
                        style: AppType.caption.copyWith(
                          color: music.textDisabled,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                Center(
                  child: TextButton(
                    onPressed: desktop.beginPairing,
                    child: const Text('New code'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpace.md),
        AppButton(
          label: 'Cancel',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.large,
          expand: true,
          onPressed: onCancel,
        ),
      ],
    );
  }
}

/// The phone that just connected, and the one thing left to do about it.
///
/// The composition mirrors `PairingScreen._ConnectedLibrary` on the phone
/// side deliberately: a name at display scale, because a device has just
/// become a real thing this library talks to, and a single action that
/// leaves. Everything else this screen could say — where the phone is, what
/// it downloaded — belongs to the ordinary "Phones" list underneath, once
/// this page is gone.
class _Connected extends StatelessWidget {
  const _Connected({required this.deviceName, required this.onDone});

  final String deviceName;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const UtilityLabel('Paired'),
                const SizedBox(height: AppSpace.xs),
                Text(
                  deviceName,
                  style: AppType.displayFor(width),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpace.sm),
                const StatusLabel(
                  'Device connected',
                  tone: StatusTone.positive,
                ),
              ],
            ),
          ),
        ),
        AppButton(
          label: 'Done',
          size: AppButtonSize.large,
          expand: true,
          onPressed: onDone,
        ),
      ],
    );
  }
}
