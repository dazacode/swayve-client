import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/models/device.dart';
import '../../core/models/invite.dart';
import '../../core/models/music_library.dart';
import '../../core/networking/discovery.dart';
import '../../core/networking/protocol.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';

/// Connects this phone to a library.
///
/// The screen used to be called "Connect to your PC", and that name decided
/// more than it looked like it did. A library is whatever holds the music and
/// has agreed to serve it — the computer in the next room, a machine under the
/// stairs, or somebody else's laptop for the afternoon. Nothing here may assume
/// the far end belongs to the person holding the phone, because the model no
/// longer does: a [MusicLibrary] carries a [LibraryKind] and a [LibraryGrant]
/// precisely so that "your PC" stops being the only sentence the interface can
/// write.
///
/// Two ways in, and they are the two a person can actually perform: hold the
/// camera up to the code, or type the six characters printed beside it. The
/// libraries answering on this network are offered underneath as a shortcut —
/// useful, but not the thing to reach for first, because it only works when
/// both machines are on the same Wi‑Fi and it still needs the code. Addresses
/// and ports are real, still here, and behind an [AdvancedDisclosure], which is
/// the only place in the product they are allowed to appear.
class PairingScreen extends StatefulWidget {
  const PairingScreen({super.key});

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  MobileScannerController? _scanner;
  bool _handling = false;
  String? _error;
  List<DiscoveredServer> _discovered = const [];
  bool _discovering = false;

  /// The raw QR text last acted on, and when. `noDuplicates` on
  /// [MobileScannerController] only throttles how often the camera scans a
  /// frame — it does not suppress repeat values — so a code held in view
  /// keeps being reported on every eligible frame. Without this, a code that
  /// gets rejected (wrong, expired, already spent) or fails to reach the
  /// library gets resubmitted several times a second for as long as the
  /// phone stays pointed at it, instead of once.
  String? _lastAttemptedRaw;
  DateTime? _lastAttemptAt;

  static const _rescanCooldown = Duration(seconds: 3);

  /// The library this screen just connected, once it has.
  ///
  /// Set the moment a code is accepted, and the screen becomes a statement
  /// about that library rather than a camera. A QR scan gives no physical
  /// feedback of its own — the preview looks identical before and after — so
  /// without this the only evidence anything happened is the screen closing,
  /// which reads as a cancelled scan.
  ///
  /// It is the whole [MusicLibrary] rather than a name because the success
  /// state has three things to say and two of them are on this object: how much
  /// music is over there, and what the far end agreed this phone may do with
  /// it.
  MusicLibrary? _connected;

  /// A shared invite that has been decoded but not yet acted on — the
  /// "Shared with you" state. Set the moment a card's QR is recognised,
  /// whether that recognition came from the live camera or a chosen photo,
  /// and cleared only by connecting or by choosing Cancel: unlike a live
  /// pairing code, an invite is never spent just by being read.
  InvitePayload? _pendingInvite;

  /// What [_pendingInvite] turned out to be, once asked. Null while
  /// [_loadingPreview] is true, and null again on a lookup failure — in which
  /// case [_error] carries the reason instead.
  InvitePreview? _invitePreview;
  bool _loadingPreview = false;

  bool get _cameraAvailable => Platform.isIOS || Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    if (_cameraAvailable) {
      _scanner = MobileScannerController(
        formats: const [BarcodeFormat.qrCode],
        detectionSpeed: DetectionSpeed.noDuplicates,
      );
    }
    _discover();
  }

  @override
  void dispose() {
    _scanner?.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() => _discovering = true);
    final mobile = context.read<MobileController>();
    final found = await mobile.discoverComputers();
    if (!mounted) return;
    setState(() {
      _discovered = found;
      _discovering = false;
    });
  }

  /// Decodes whatever the camera just saw and routes it — a live pairing
  /// code connects immediately, exactly as it always has; a shared invite
  /// does not, because nobody chose to be in this room for that one.
  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handling || _connected != null || _pendingInvite != null) return;
    final raw = capture.barcodes
        .map((barcode) => barcode.rawValue)
        .firstWhere((value) => value != null && value.isNotEmpty,
            orElse: () => null);
    if (raw == null) return;

    final now = DateTime.now();
    final lastAttempt = _lastAttemptAt;
    if (raw == _lastAttemptedRaw &&
        lastAttempt != null &&
        now.difference(lastAttempt) < _rescanCooldown) {
      return;
    }
    _lastAttemptedRaw = raw;
    _lastAttemptAt = now;

    await _handleScanned(raw);
  }

  /// Picks a photo from the gallery and looks for a Swayve code in it —
  /// the same recognition a live scan uses, applied to a saved image instead
  /// of a camera feed, so a Library Card someone sent still works once it has
  /// been screenshotted or saved.
  Future<void> _chooseImage() async {
    if (_handling || _connected != null || _pendingInvite != null) return;
    setState(() => _error = null);

    final XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (_) {
      setState(() => _error = "Couldn't open your photos.");
      return;
    }
    if (picked == null || !mounted) return;

    setState(() => _handling = true);

    BarcodeCapture? capture;
    try {
      capture = await _scanner!.analyzeImage(picked.path);
    } catch (_) {
      capture = null;
    }
    if (!mounted) return;

    final raw = capture?.barcodes
        .map((barcode) => barcode.rawValue)
        .firstWhere((value) => value != null && value.isNotEmpty,
            orElse: () => null);

    if (raw == null) {
      setState(() {
        _handling = false;
        _error = "That image doesn't have a Swayve code in it.";
      });
      return;
    }

    setState(() => _handling = false);
    await _handleScanned(raw);
  }

  /// The one place a decoded string becomes either a connection or an invite
  /// preview — reached from both [_onDetect] and [_chooseImage], which is the
  /// whole point: whichever way a code reached this phone, what happens next
  /// is decided in exactly one place.
  Future<void> _handleScanned(String raw) async {
    final scanned = ScannedPayload.tryDecode(raw);
    if (scanned == null) {
      setState(() => _error = "That doesn't look like a Swayve code.");
      return;
    }

    // Felt the instant a code is read, before any of the network work — the
    // phone has recognised something and should say so in the hand.
    Haptics.press();

    switch (scanned) {
      case ScannedPairing(:final payload):
        await _connectWithPairing(payload);
      case ScannedInvite(:final payload):
        await _openInvitePreview(payload);
    }
  }

  Future<void> _connectWithPairing(PairingPayload payload) async {
    setState(() {
      _handling = true;
      _error = null;
    });

    final mobile = context.read<MobileController>();
    final ok = await mobile.pairWith(payload);
    if (!mounted) return;

    if (!ok) {
      setState(() {
        _handling = false;
        _error = mobile.error ?? 'Pairing failed. Try a fresh code.';
      });
      return;
    }

    setState(() => _handling = false);
    await _announce(fallbackName: payload.deviceName);
  }

  /// Stops the camera and asks what this invite is, before anyone is shown a
  /// Connect button. The camera stops for the same reason it does once a
  /// pairing succeeds: a live preview running under a panel asking a question
  /// wastes the battery and looks like the app is still hunting for a code it
  /// has already found.
  Future<void> _openInvitePreview(InvitePayload payload) async {
    await _scanner?.stop();
    if (!mounted) return;
    setState(() {
      _pendingInvite = payload;
      _invitePreview = null;
      _loadingPreview = true;
      _error = null;
    });

    final mobile = context.read<MobileController>();
    final preview = await mobile.previewInvite(payload);
    if (!mounted) return;
    setState(() {
      _invitePreview = preview;
      _loadingPreview = false;
    });
  }

  Future<void> _confirmInvite() async {
    final payload = _pendingInvite;
    if (payload == null) return;

    setState(() {
      _handling = true;
      _error = null;
    });

    final mobile = context.read<MobileController>();
    final ok = await mobile.redeemInvite(payload);
    if (!mounted) return;

    if (!ok) {
      setState(() {
        _handling = false;
        _error = mobile.error ?? 'Connecting failed. Try again.';
      });
      return;
    }

    setState(() => _handling = false);
    await _announce(fallbackName: _invitePreview?.name ?? payload.deviceName);
  }

  /// Leaves the invite preview without connecting, and lets the camera look
  /// again — a person who opened the wrong card should be able to try another
  /// one without leaving the screen.
  void _cancelInvitePreview() {
    setState(() {
      _pendingInvite = null;
      _invitePreview = null;
      _loadingPreview = false;
      _error = null;
    });
    _scanner?.start();
  }

  /// Turns the screen into the success state.
  ///
  /// The camera stops first: leaving a live preview running under a panel that
  /// says the library is connected wastes the battery and looks like the app is
  /// still hunting for a code it has already found.
  ///
  /// This used to be a 900ms notice followed by an automatic pop, which asked
  /// somebody to read a name, a count and a status in under a second and then
  /// took all three away. Connecting a library is the one moment the phone can
  /// say what it has just gained, so it says it and waits to be told to move
  /// on.
  Future<void> _announce({required String fallbackName}) async {
    await _scanner?.stop();
    if (!mounted) return;

    final mobile = context.read<MobileController>();
    final device = mobile.server;

    Haptics.success();
    setState(() {
      // `pairWith` and `pairManually` both make the computer they just accepted
      // the active one before returning true, so `server` is the library that
      // was connected. The fallback is for the case that cannot happen — a name
      // with nothing behind it beats an empty screen.
      _connected = device == null
          ? MusicLibrary(
              // No id to give it: the registry is where library ids come from,
              // and this branch is the one where the registry did not answer.
              id: '',
              name: fallbackName,
              kind: LibraryKind.myComputer,
              trackCount: 0,
            )
          : mobile.libraryForDevice(device);
    });
  }

  /// Leaves, telling whoever opened this screen that a library was connected.
  ///
  /// The result is what makes the sync question get asked, so every way out of
  /// the success state carries it — the button and the close control alike.
  void _finish() => Navigator.of(context).pop(_connected != null);

  @override
  Widget build(BuildContext context) {
    final connected = _connected;
    final pending = _pendingInvite;

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.xs,
                AppSpace.xs,
                AppSpace.md,
                AppSpace.none,
              ),
              child: Row(
                children: [
                  TransportButton(
                    icon: Icons.close_rounded,
                    semanticLabel: 'Close',
                    onPressed: _finish,
                  ),
                  const SizedBox(width: AppSpace.xs),
                  // The title names the flow and does not move when the flow
                  // succeeds. What changed is said underneath, at the scale it
                  // deserves, rather than by quietly rewriting the chrome.
                  const Expanded(
                    child: Text(LibraryWords.connect, style: AppType.section),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.md,
                  AppSpace.lg,
                  AppSpace.md,
                  AppSpace.xxl,
                ),
                children: connected != null
                    ? [
                        _ConnectedLibrary(
                          library: connected,
                          onStart: _finish,
                        ),
                      ]
                    : pending != null
                        ? [
                            _InvitePreviewPanel(
                              payload: pending,
                              preview: _invitePreview,
                              loading: _loadingPreview,
                              busy: _handling,
                              error: _error,
                              onConnect: _confirmInvite,
                              onCancel: _cancelInvitePreview,
                            ),
                          ]
                        : [
                        if (_cameraAvailable) ...[
                          _ScannerFrame(
                            controller: _scanner!,
                            onDetect: _onDetect,
                            busy: _handling,
                          ),
                          const SizedBox(height: AppSpace.md),
                          Text(
                            _handling
                                ? 'Code read. Connecting…'
                                : 'Point the camera at the code on the '
                                    'computer holding the music. In Swayve '
                                    'there, choose Sync → Pair phone.',
                            style: AppType.body.copyWith(
                              color: context.music.textSecondary,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppSpace.lg),
                          // The second way in, offered as a genuine second way
                          // rather than as an apology. A code that will not
                          // scan — a screen too far away, a camera the phone
                          // will not open, a library read out over the phone —
                          // is the ordinary case for this button, not a
                          // failure.
                          Center(
                            child: Text(
                              'or',
                              style: AppType.body.copyWith(
                                color: context.music.textDisabled,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Row(
                            children: [
                              Expanded(
                                child: AppButton(
                                  label: 'Choose Image',
                                  variant: AppButtonVariant.secondary,
                                  expand: true,
                                  onPressed: _handling ? null : _chooseImage,
                                ),
                              ),
                              const SizedBox(width: AppSpace.sm),
                              Expanded(
                                child: AppButton(
                                  label: 'Enter Code',
                                  variant: AppButtonVariant.secondary,
                                  expand: true,
                                  onPressed: _handling
                                      ? null
                                      : () => _openPairingCode(),
                                ),
                              ),
                            ],
                          ),
                        ] else ...[
                          const _NoCameraNotice(),
                          const SizedBox(height: AppSpace.lg),
                          AppButton(
                            label: 'Enter pairing code',
                            expand: true,
                            onPressed: () => _openPairingCode(),
                          ),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: AppSpace.lg),
                          _ProblemNotice(message: _error!),
                        ],
                        const SizedBox(height: AppSpace.xxl),
                        _NetworkSection(
                          servers: _discovered,
                          busy: _discovering,
                          onRefresh: _discover,
                          onSelect: (server) => _openPairingCode(
                            host: server.host,
                            port: server.port,
                            name: server.status.deviceName,
                          ),
                        ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The typed way in, and the only place an address is ever asked for.
  ///
  /// Picking a library off the network list arrives here too, with the address
  /// already filled in and out of sight: what is left to do is the same six
  /// characters either way.
  Future<void> _openPairingCode({String? host, int? port, String? name}) async {
    final connected = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: _PairingCodeSheet(
          initialHost: host,
          initialPort: port,
          libraryName: name,
        ),
      ),
    );
    if (connected != true || !mounted) return;
    await _announce(fallbackName: name ?? 'Library');
  }
}

class _ScannerFrame extends StatelessWidget {
  const _ScannerFrame({
    required this.controller,
    required this.onDetect,
    required this.busy,
  });

  final MobileScannerController controller;
  final void Function(BarcodeCapture) onDetect;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1,
      child: ClipRRect(
        borderRadius: AppRadii.allLarge,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(
              controller: controller,
              onDetect: onDetect,
              // The camera failing is a real failure and still says so — but
              // in words, not in the enum name the plugin happens to use. The
              // code itself is one tap away for anyone diagnosing it.
              errorBuilder: (context, error) => Container(
                color: context.music.surface,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(AppSpace.lg),
                child: _CameraUnavailable(code: error.errorCode.name),
              ),
            ),
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: AppRadii.allLarge,
                  border: Border.all(color: context.music.accent, width: 2),
                ),
              ),
            ),
            if (busy)
              // The one region on this screen the ground does not control: a
              // live camera pointed at whatever happens to be in front of it.
              // The scrim is what lets the spinner and the ground's own type
              // survive being put on top of that, which is why it follows the
              // ground rather than being black in both — on the light ground
              // it pushes the preview towards white so dark ink still reads.
              Container(
                color: context.music.scrim,
                alignment: Alignment.center,
                child: const AdaptiveSpinner(size: 28),
              ),
          ],
        ),
      ),
    );
  }
}

/// What the camera failing looks like to someone who is not debugging it.
class _CameraUnavailable extends StatelessWidget {
  const _CameraUnavailable({required this.code});

  /// The plugin's own error name. Kept, but not shown by default.
  final String code;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel('Camera unavailable', tone: StatusTone.caution),
        const SizedBox(height: AppSpace.xs),
        Text(
          'This phone would not open its camera. Check that Swayve is '
          'allowed to use it, or connect with a pairing code instead.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.sm),
        AdvancedDisclosure(
          children: [DetailRow(label: 'Camera error', value: code)],
        ),
      ],
    );
  }
}

/// The library that was just connected, and the one thing left to do about it.
///
/// The composition is the point: the name at display scale because a library is
/// a place and this one now has a name in this app; the size of it, because
/// that is the answer to "did it work" that a status word cannot give; the
/// status itself in words as well as colour; and a single action that leaves.
class _ConnectedLibrary extends StatelessWidget {
  const _ConnectedLibrary({required this.library, required this.onStart});

  final MusicLibrary library;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final terms = _grantNote(library.grant);

    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.lg, bottom: AppSpace.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Bounded, because this string is not ours.
          //
          // A library's default name is the machine's own hostname, so the
          // first library a tester connects is called something like
          // `DESKTOP-9J4KQ2M` — and at display scale on a 390pt phone that is
          // four lines of 32px weight-900 type, which pushes the Start button
          // under the fold on the one screen whose entire job is to say *it
          // worked*. [_ComputerHeader] on the sync screen sets the same string
          // with the same two lines; this is that, one screen earlier.
          Text(
            library.name,
            style: AppType.displayFor(width),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (library.trackCount > 0) ...[
            const SizedBox(height: AppSpace.sm),
            Text(
              pluralize(library.trackCount, 'song'),
              style: AppType.body.copyWith(color: context.music.textSecondary),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          const StatusLabel('Library connected', tone: StatusTone.positive),
          if (terms != null) ...[
            const SizedBox(height: AppSpace.sm),
            // Said once, in a sentence, and only when the library kept
            // something back. A permanent notice about what is *not* allowed
            // would make a working library read as a broken one, and there is
            // nothing to act on here — the terms are the far end's to change.
            Text(
              terms,
              style:
                  AppType.metadata.copyWith(color: context.music.textSecondary),
            ),
          ],
          const SizedBox(height: AppSpace.xl),
          AppButton(
            label: 'Start listening',
            expand: true,
            size: AppButtonSize.large,
            onPressed: onStart,
          ),
        ],
      ),
    );
  }

  /// What this library allowed, when it did not allow everything.
  ///
  /// [LibraryGrant.full] is the normal case — a person's own computer handing
  /// their own phone the lot — and it gets no sentence at all. Anything less is
  /// stated plainly at the moment of connecting, because it is the moment it
  /// can be understood: a download button that quietly does nothing three days
  /// later is the alternative.
  static String? _grantNote(LibraryGrant grant) {
    if (grant == LibraryGrant.full) return null;

    final now = DateTime.now();
    if (grant.hasExpired(now: now)) {
      return 'Access to this library has already ended. Ask for it again to '
          'listen.';
    }

    final permission = switch ((grant.allowStreaming, grant.allowDownload)) {
      (true, false) => 'This library allows listening but not downloading.',
      (false, true) =>
        'This library allows downloading but not listening over the network.',
      (false, false) =>
        'This library has not allowed listening or downloading yet.',
      (true, true) => null,
    };

    final ends = grant.expiresAt;
    final window =
        ends == null ? null : 'Access lasts ${_remaining(ends, now)}.';

    final said = [permission, window].whereType<String>().join(' ');
    // A grant that differs from `full` in no way this sentence can describe is
    // not a grant that has anything to say. Better silence than an empty line.
    return said.isEmpty ? null : said;
  }

  /// How long is left, in the units a person would use for it.
  static String _remaining(DateTime ends, DateTime now) {
    final left = ends.difference(now);
    if (left.inHours < 1) return 'less than an hour';
    if (left.inHours < 24) return pluralize(left.inHours, 'hour');
    return pluralize(left.inDays, 'day');
  }
}

/// What a shared invite turned out to be, and the one decision left to make
/// about it: Connect, or not.
///
/// Shown the instant a card's QR is recognised and never skipped, even when
/// the preview comes back valid in a fraction of a second — an invite that
/// connected on its own, without anyone reading what it was an invite *to*,
/// would be exactly the silent grant the whole card system exists to avoid.
class _InvitePreviewPanel extends StatelessWidget {
  const _InvitePreviewPanel({
    required this.payload,
    required this.preview,
    required this.loading,
    required this.busy,
    required this.error,
    required this.onConnect,
    required this.onCancel,
  });

  final InvitePayload payload;
  final InvitePreview? preview;
  final bool loading;
  final bool busy;
  final String? error;
  final VoidCallback onConnect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpace.xxl),
        child: Column(
          children: [
            const AdaptiveSpinner(size: 28),
            const SizedBox(height: AppSpace.md),
            Text(
              'Looking up this invite…',
              style: AppType.body.copyWith(color: context.music.textSecondary),
            ),
          ],
        ),
      );
    }

    final width = MediaQuery.sizeOf(context).width;
    final result = preview;
    final invalid = result != null && !result.valid;

    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.lg, bottom: AppSpace.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Bounded for the same reason as [_ConnectedLibrary]'s, and with
          // more cause: this one is a name the *far end* sent us, so nothing
          // on this device has ever had a say in how long it is.
          Text(
            result?.name ?? payload.deviceName,
            style: AppType.displayFor(width),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (result != null && result.trackCount > 0) ...[
            const SizedBox(height: AppSpace.sm),
            Text(
              '${pluralize(result.trackCount, 'song')} · '
              '${pluralize(result.albumCount, 'album')}',
              style: AppType.body.copyWith(color: context.music.textSecondary),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          if (invalid)
            StatusLabel(_reasonLabel(result.reason), tone: StatusTone.negative)
          else if (result != null)
            const StatusLabel('Shared with you', tone: StatusTone.active),
          if (error != null) ...[
            const SizedBox(height: AppSpace.md),
            _ProblemNotice(message: error!),
          ],
          const SizedBox(height: AppSpace.xl),
          AppButton(
            label: 'Connect',
            expand: true,
            size: AppButtonSize.large,
            busy: busy,
            onPressed: (invalid || busy) ? null : onConnect,
          ),
          const SizedBox(height: AppSpace.sm),
          TextButton(
            onPressed: busy ? null : onCancel,
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  static String _reasonLabel(String? reason) => switch (reason) {
        'revoked' => 'This invite was revoked',
        'expired' => 'This invite has expired',
        'exhausted' => 'This invite has already been used',
        _ => 'This invite is no longer valid',
      };
}

class _NoCameraNotice extends StatelessWidget {
  const _NoCameraNotice();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('No camera here'),
        const SizedBox(height: AppSpace.xs),
        Text(
          'This device has no camera to scan with. Pick a library below, or '
          'type in the pairing code.',
          style: AppType.body.copyWith(color: context.music.textSecondary),
        ),
      ],
    );
  }
}

/// Something went wrong, said once, without a coloured panel around it.
class _ProblemNotice extends StatelessWidget {
  const _ProblemNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusLabel("Didn't connect", tone: StatusTone.negative),
        const SizedBox(height: AppSpace.xs),
        Text(
          message,
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
      ],
    );
  }
}

/// The libraries answering on this Wi‑Fi.
///
/// A shortcut rather than a way in of its own: choosing one fills in where it
/// is, and the six characters are still needed, because being able to see a
/// library is not the same as being allowed into it. The address that found it
/// travels into the sheet, where it belongs to a field behind Advanced rather
/// than to a line of caption text under a name.
class _NetworkSection extends StatelessWidget {
  const _NetworkSection({
    required this.servers,
    required this.busy,
    required this.onRefresh,
    required this.onSelect,
  });

  final List<DiscoveredServer> servers;
  final bool busy;
  final VoidCallback onRefresh;
  final ValueChanged<DiscoveredServer> onSelect;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Libraries on this network',
          count: servers.isEmpty ? null : servers.length,
          actionLabel: busy ? null : 'Refresh',
          onAction: busy ? null : onRefresh,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (busy && servers.isEmpty)
          Text(
            'Looking for libraries…',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else if (servers.isEmpty)
          Text(
            'Nothing answered here. A library shows up when Swayve is open on '
            'the computer holding it and both are on the same Wi‑Fi.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final server in servers)
            _LibraryRow(server: server, onTap: () => onSelect(server)),
      ],
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({required this.server, required this.onTap});

  final DiscoveredServer server;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadii.allSmall,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        child: Row(
          children: [
            Icon(Icons.library_music_rounded,
                size: 20, color: context.music.textSecondary),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    server.status.deviceName,
                    style: AppType.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  UtilityLabel(
                    'Songs',
                    trailing: '${server.status.trackCount}',
                  ),
                ],
              ),
            ),
            Icon(AppIcons.forward, size: 20, color: context.music.textDisabled),
          ],
        ),
      ),
    );
  }
}

/// Typing the code in.
///
/// The pairing code is the field somebody actually has in front of them — six
/// characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, printed beside the QR on
/// the other machine and good for five minutes. Where the library is at is a
/// machine detail, so it sits under Advanced: already filled in when a library
/// was picked off the network list, and opened for you when there is nothing to
/// fill it with.
class _PairingCodeSheet extends StatefulWidget {
  const _PairingCodeSheet({
    this.initialHost,
    this.initialPort,
    this.libraryName,
  });

  final String? initialHost;
  final int? initialPort;

  /// The name of the library picked from the list, when there was one.
  final String? libraryName;

  @override
  State<_PairingCodeSheet> createState() => _PairingCodeSheetState();
}

class _PairingCodeSheetState extends State<_PairingCodeSheet> {
  late final TextEditingController _host =
      TextEditingController(text: widget.initialHost ?? '');
  late final TextEditingController _port = TextEditingController(
    text: '${widget.initialPort ?? kDefaultServerPort}',
  );
  final _code = TextEditingController();

  /// Held so that a failure which can only be fixed inside the drawer can open
  /// it. Telling somebody a field is empty while it is hidden is the bug this
  /// exists to prevent.
  final _advanced = GlobalKey<AdvancedDisclosureState>();

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? kDefaultServerPort;
    final code = _code.text.trim().toUpperCase();

    if (host.isEmpty) {
      _advanced.currentState?.open();
      setState(() {
        _error = 'This library has to be told where to look, as well as given '
            'the code. The address is the field under Advanced.';
      });
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = 'Enter the six-character pairing code.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final mobile = context.read<MobileController>();
    final ok = await mobile.pairManually(host: host, port: port, code: code);
    if (!mounted) return;

    if (ok) {
      // Only the sheet closes. The screen underneath is where the success is
      // said, because it has the room to say it and because a sheet that
      // announced a connection and then dismissed itself would be the 900ms
      // flash this flow was built to stop being.
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _error = mobile.error ?? 'Pairing failed.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.libraryName;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name == null ? 'Enter pairing code' : 'Connect to $name',
              style: AppType.section,
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              'Open Swayve on the computer holding the music and choose '
              'Sync → Pair phone. The six characters shown there are the '
              'pairing code, and they last five minutes.',
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpace.lg),
            AppTextField(
              controller: _code,
              label: 'Pairing code',
              // Drawn from the same alphabet the desktop generates from —
              // `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, which has no I, O, 0 or 1
              // in it. A placeholder showing characters that can never appear
              // in a real code teaches the wrong thing at a glance.
              hint: 'K7M2QX',
              autofocus: true,
              // The code is printed in capitals and read back in capitals. The
              // field matches rather than correcting on submit, so what is on
              // screen is what is being sent.
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (previous, next) =>
                      next.copyWith(text: next.text.toUpperCase()),
                ),
              ],
              onSubmitted: (_) {
                if (!_busy) _submit();
              },
            ),
            const SizedBox(height: AppSpace.md),
            AdvancedDisclosure(
              key: _advanced,
              // Open only when there is nothing to connect to yet. Picking a
              // library off the list fills both fields, and a form that opens
              // showing an IP address nobody asked to see is the whole thing
              // this drawer exists to avoid.
              initiallyOpen: (widget.initialHost ?? '').isEmpty,
              children: [
                AppTextField(
                  controller: _host,
                  label: 'Address',
                  hint: '192.168.1.20',
                ),
                const SizedBox(height: AppSpace.sm),
                AppTextField(
                  controller: _port,
                  label: 'Port',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpace.md),
              _ProblemNotice(message: _error!),
            ],
            const SizedBox(height: AppSpace.lg),
            AppButton(
              label: 'Connect',
              expand: true,
              busy: _busy,
              onPressed: _busy ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}
