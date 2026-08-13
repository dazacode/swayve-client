import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/models/device.dart';
import '../../core/networking/discovery.dart';
import '../../core/networking/protocol.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import '../../mobile/mobile_controller.dart';

/// Connects the phone to a computer.
///
/// Scanning the QR is the happy path; discovery and manual entry are there for
/// when a camera isn't available or the code won't scan.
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

  /// Set the moment a code is accepted, so the screen can say so before it
  /// goes away. A QR scan gives no physical feedback of its own — the camera
  /// looks identical before and after — so without this the only evidence that
  /// anything happened is the screen closing, which reads as a cancelled scan.
  String? _pairedWith;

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

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handling) return;
    final raw = capture.barcodes
        .map((barcode) => barcode.rawValue)
        .firstWhere((value) => value != null && value.isNotEmpty,
            orElse: () => null);
    if (raw == null) return;

    final payload = PairingPayload.tryDecode(raw);
    if (payload == null) {
      setState(() => _error = "That doesn't look like a Music Sync code.");
      return;
    }

    setState(() {
      _handling = true;
      _error = null;
    });
    // Felt the instant the code is read, before any of the network work — the
    // camera has recognised something and the phone should say so in the hand.
    HapticFeedback.mediumImpact();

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

    // Connected, and shown as connected. The camera stops first: leaving a
    // live preview running under a success panel wastes the battery and looks
    // like the app is still hunting for a code it has already found.
    await _scanner?.stop();
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    setState(() {
      _handling = false;
      _pairedWith = mobile.server?.name ?? payload.deviceName;
    });

    // Long enough to be read, short enough not to be a wait. What comes next —
    // choosing how this phone syncs — is a screen of its own.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(
                children: [
                  AppIconButton(
                    icon: Icons.close_rounded,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  const Expanded(
                    child: Text('Connect to computer', style: AppText.titleMd),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  if (_pairedWith != null)
                    _PairedNotice(name: _pairedWith!)
                  else if (_cameraAvailable) ...[
                    _ScannerFrame(
                      controller: _scanner!,
                      onDetect: _onDetect,
                      busy: _handling,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      _handling
                          ? 'Code read. Connecting…'
                          : 'On your PC, open Music Sync → Sync → Pair phone, '
                              'then point your camera at the code.',
                      style: AppText.bodySm,
                      textAlign: TextAlign.center,
                    ),
                  ] else
                    const _NoCameraNotice(),
                  if (_error != null) ...[
                    const SizedBox(height: AppSpacing.lg),
                    _ErrorBanner(message: _error!),
                  ],
                  // Everything below is a way of finding a computer. Once one
                  // is found, showing more of them is noise.
                  if (_pairedWith == null) ...[
                  const SizedBox(height: AppSpacing.xxl),
                  _DiscoveredSection(
                    servers: _discovered,
                    busy: _discovering,
                    onRefresh: _discover,
                    onSelect: (server) => _openManualEntry(
                      host: server.host,
                      port: server.port,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  AppButton(
                    label: 'Enter code manually',
                    icon: Icons.keyboard_rounded,
                    variant: AppButtonVariant.secondary,
                    expand: true,
                    onPressed: () => _openManualEntry(),
                  ),
                  ],
                  const SizedBox(height: AppSpacing.xxl),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openManualEntry({String? host, int? port}) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: _ManualEntrySheet(initialHost: host, initialPort: port),
      ),
    );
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
        borderRadius: AppRadius.allXl,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(
              controller: controller,
              onDetect: onDetect,
              errorBuilder: (context, error) => Container(
                color: AppColors.surface,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Text(
                  'Camera unavailable: ${error.errorCode.name}. '
                  'You can still pair by entering the code manually.',
                  textAlign: TextAlign.center,
                  style: AppText.bodySm,
                ),
              ),
            ),
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: AppRadius.allXl,
                  border: Border.all(color: AppColors.accent, width: 2),
                ),
              ),
            ),
            if (busy)
              Container(
                color: AppColors.scrim,
                alignment: Alignment.center,
                child: const CircularProgressIndicator(),
              ),
          ],
        ),
      ),
    );
  }
}

/// The moment the code was accepted, stated plainly.
class _PairedNotice extends StatelessWidget {
  const _PairedNotice({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      child: Column(
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              size: 44,
              color: AppColors.success,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          const Text('Connected', style: AppText.headline),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'This phone is paired with $name.',
            style: AppText.bodySm,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _NoCameraNotice extends StatelessWidget {
  const _NoCameraNotice();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('No camera on this device', style: AppText.titleSm),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Pick your computer below, or enter its address and pairing code '
            'by hand.',
            style: AppText.bodySm,
          ),
        ],
      ),
    );
  }
}

class _DiscoveredSection extends StatelessWidget {
  const _DiscoveredSection({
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
          title: 'On this network',
          actionLabel: busy ? null : 'Refresh',
          onAction: busy ? null : onRefresh,
        ),
        const SizedBox(height: AppSpacing.md),
        if (busy && servers.isEmpty)
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppSpacing.md),
              Text('Looking for computers…', style: AppText.bodySm),
            ],
          )
        else if (servers.isEmpty)
          Text(
            'No computers found. Make sure Music Sync is open on your PC and '
            'both devices are on the same Wi‑Fi.',
            style: AppText.bodySm,
          )
        else
          for (final server in servers)
            AppCard(
              padding: const EdgeInsets.all(AppSpacing.md),
              onTap: () => onSelect(server),
              child: Row(
                children: [
                  const Icon(Icons.computer_rounded,
                      size: 20, color: AppColors.textSecondary),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(server.status.deviceName, style: AppText.titleSm),
                        Text(
                          '${server.host} · ${server.status.trackCount} songs',
                          style: AppText.caption,
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded,
                      size: 20, color: AppColors.textTertiary),
                ],
              ),
            ),
      ],
    );
  }
}

class _ManualEntrySheet extends StatefulWidget {
  const _ManualEntrySheet({this.initialHost, this.initialPort});

  final String? initialHost;
  final int? initialPort;

  @override
  State<_ManualEntrySheet> createState() => _ManualEntrySheetState();
}

class _ManualEntrySheetState extends State<_ManualEntrySheet> {
  late final TextEditingController _host =
      TextEditingController(text: widget.initialHost ?? '');
  late final TextEditingController _port = TextEditingController(
    text: '${widget.initialPort ?? kDefaultServerPort}',
  );
  final _code = TextEditingController();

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

    if (host.isEmpty || code.isEmpty) {
      setState(() => _error = 'Enter both the address and the pairing code.');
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
      // The sheet, then the pairing screen under it — and the screen carries
      // the result, so whoever opened it knows to offer the sync setup.
      Navigator.of(context).pop();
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
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Enter pairing details', style: AppText.titleLg),
            const SizedBox(height: AppSpacing.lg),
            AppTextField(
              controller: _host,
              label: 'Computer address',
              hint: '192.168.1.20',
              prefixIcon: Icons.lan_outlined,
              keyboardType: TextInputType.text,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _port,
              label: 'Port',
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _code,
              label: 'Pairing code',
              hint: 'ABC123',
              prefixIcon: Icons.key_outlined,
              errorText: _error,
            ),
            const SizedBox(height: AppSpacing.xl),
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

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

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
