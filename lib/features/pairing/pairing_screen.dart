import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/models/device.dart';
import '../../core/networking/discovery.dart';
import '../../core/networking/protocol.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';

/// Connects the phone to a computer.
///
/// One path is the point of the screen: hold the camera up to the code on your
/// PC. Discovery and typed details are the fallbacks for a device with no
/// camera or a code that won't scan, and they are presented as fallbacks —
/// quieter, further down, and with the addresses and ports they need kept
/// behind an Advanced disclosure rather than shown to everybody who pairs.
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
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpace.xs),
                  const Expanded(
                    child: Text('Connect to your PC', style: AppType.section),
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
                children: [
                  if (_pairedWith != null)
                    _PairedNotice(name: _pairedWith!)
                  else if (_cameraAvailable) ...[
                    _ScannerFrame(
                      controller: _scanner!,
                      onDetect: _onDetect,
                      busy: _handling,
                    ),
                    const SizedBox(height: AppSpace.md),
                    Text(
                      _handling
                          ? 'Code read. Connecting…'
                          : 'On your PC, open Music Sync → Sync → Pair phone, '
                              'then point your camera at the code.',
                      style: AppType.body.copyWith(
                        color: context.music.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ] else
                    const _NoCameraNotice(),
                  if (_error != null) ...[
                    const SizedBox(height: AppSpace.lg),
                    _ProblemNotice(message: _error!),
                  ],
                  // Everything below is a way of finding a computer. Once one
                  // is found, showing more of them is noise.
                  if (_pairedWith == null) ...[
                    const SizedBox(height: AppSpace.xxl),
                    _DiscoveredSection(
                      servers: _discovered,
                      busy: _discovering,
                      onRefresh: _discover,
                      onSelect: (server) => _openManualEntry(
                        host: server.host,
                        port: server.port,
                        name: server.status.deviceName,
                      ),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    // A fallback, offered as one. Given equal weight to the
                    // camera it would read as a second way of doing the normal
                    // thing, which it is not.
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => _openManualEntry(),
                        child: const Text('Enter details manually'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openManualEntry({String? host, int? port, String? name}) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: _ManualEntrySheet(
          initialHost: host,
          initialPort: port,
          computerName: name,
        ),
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
                child: const CircularProgressIndicator(),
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
          'This phone would not open its camera. Check that Music Sync is '
          'allowed to use it, or connect by entering the details manually '
          'below.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.sm),
        _Advanced(
          children: [_DetailRow(label: 'Camera error', value: code)],
        ),
      ],
    );
  }
}

/// The moment the code was accepted, stated plainly.
class _PairedNotice extends StatelessWidget {
  const _PairedNotice({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const StatusLabel(
            'Connected',
            tone: StatusTone.positive,
          ),
          const SizedBox(height: AppSpace.md),
          Text(name, style: AppType.displayFor(width)),
          const SizedBox(height: AppSpace.sm),
          Text(
            'This phone is paired with it. Your music can come across now.',
            style: AppType.body.copyWith(color: context.music.textSecondary),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('No camera here'),
        const SizedBox(height: AppSpace.xs),
        Text(
          'This device has no camera to scan with. Pick your PC below, or '
          'enter its details by hand.',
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

/// The computers answering on this network.
///
/// A name and how much music is on it. The address that was used to find it is
/// carried into the manual sheet, where it belongs to a field rather than to a
/// line of caption text under a computer's name.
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
          count: servers.isEmpty ? null : servers.length,
          actionLabel: busy ? null : 'Refresh',
          onAction: busy ? null : onRefresh,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (busy && servers.isEmpty)
          Text(
            'Looking for your PC…',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else if (servers.isEmpty)
          Text(
            'No computers answered. Make sure Music Sync is open on your PC '
            'and both are on the same Wi‑Fi.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final server in servers)
            _ComputerRow(server: server, onTap: () => onSelect(server)),
      ],
    );
  }
}

class _ComputerRow extends StatelessWidget {
  const _ComputerRow({required this.server, required this.onTap});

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
            Icon(Icons.computer_rounded,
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
            Icon(Icons.chevron_right_rounded,
                size: 20, color: context.music.textDisabled),
          ],
        ),
      ),
    );
  }
}

/// Typing it in: the fallback when the camera can't do it.
///
/// The pairing code is the field somebody actually has in front of them. The
/// address and port are machine details, so they sit under Advanced — already
/// filled in when a computer was picked from the list, and opened for you when
/// there is nothing to fill them with.
class _ManualEntrySheet extends StatefulWidget {
  const _ManualEntrySheet({
    this.initialHost,
    this.initialPort,
    this.computerName,
  });

  final String? initialHost;
  final int? initialPort;

  /// The name of the computer picked from the list, when there was one.
  final String? computerName;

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

  /// Open only when there is nothing to connect to yet. Picking a computer
  /// from the list fills both fields, and a form that opens showing an IP
  /// address someone did not ask to see is the thing this is avoiding.
  late bool _showAddress = (widget.initialHost ?? '').isEmpty;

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
      setState(() {
        // No point telling someone a field is empty while it is hidden.
        _showAddress = true;
        _error = "Enter your PC's address as well as the pairing code.";
      });
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = 'Enter the pairing code shown on your PC.');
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
    final name = widget.computerName;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name == null ? 'Enter details manually' : 'Connect to $name',
              style: AppType.section,
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              'On your PC, open Music Sync → Sync → Pair phone. The six '
              'characters shown there are the pairing code.',
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpace.lg),
            TextField(
              controller: _code,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Pairing code',
                hintText: 'ABC123',
              ),
            ),
            const SizedBox(height: AppSpace.md),
            _Advanced(
              open: _showAddress,
              onChanged: (open) => setState(() => _showAddress = open),
              children: [
                TextField(
                  controller: _host,
                  keyboardType: TextInputType.text,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Address',
                    hintText: '192.168.1.20',
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                TextField(
                  controller: _port,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpace.md),
              _ProblemNotice(message: _error!),
            ],
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: Text(_busy ? 'Connecting…' : 'Connect'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The collapsed drawer that technical detail lives in.
///
/// §46: addresses, ports and error codes are never deleted — somebody
/// troubleshooting a network needs every one of them — but nothing about a
/// working music library should open by showing them.
class _Advanced extends StatefulWidget {
  const _Advanced({
    required this.children,
    this.open,
    this.onChanged,
  });

  final List<Widget> children;

  /// Externally controlled openness, for the one caller that has to be able to
  /// open the drawer itself. Null leaves it to this widget.
  final bool? open;
  final ValueChanged<bool>? onChanged;

  @override
  State<_Advanced> createState() => _AdvancedState();
}

class _AdvancedState extends State<_Advanced> {
  bool _open = false;

  bool get _isOpen => widget.open ?? _open;

  void _toggle() {
    final next = !_isOpen;
    widget.onChanged?.call(next);
    if (widget.open == null) setState(() => _open = next);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: _isOpen,
          label: 'Advanced',
          excludeSemantics: true,
          child: InkWell(
            onTap: _toggle,
            borderRadius: AppRadii.allSmall,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const UtilityLabel('Advanced'),
                  const SizedBox(width: AppSpace.xxs),
                  AnimatedRotation(
                    turns: _isOpen ? 0.25 : 0,
                    duration: AppMotion.of(context, AppMotion.fast),
                    curve: AppMotion.curve,
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: context.music.textDisabled,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox(width: double.infinity),
          secondChild: Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: widget.children,
            ),
          ),
          crossFadeState:
              _isOpen ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: AppMotion.of(context, AppMotion.fast),
          sizeCurve: AppMotion.curve,
        ),
      ],
    );
  }
}

/// One line of technical detail: what it is, and what it says.
class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: AppType.metadata.copyWith(
                color: context.music.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Flexible(
            child: SelectableText(
              value,
              style: AppType.monoSmall.copyWith(
                color: context.music.textSecondary,
              ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}
