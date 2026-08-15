import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';

/// The computer's sync surface: how to pair a phone, and which phones are
/// already paired.
///
/// Written as a product screen rather than a server console. What it says out
/// loud is whether your music is reachable, how much of it there is and which
/// phones have it; the address it is reachable *at*, the port, the library
/// version and the folder path are all real and all still here, one tap down
/// in Advanced.
class DesktopSyncScreen extends StatelessWidget {
  const DesktopSyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();

    return AppPage(
      title: 'Sync',
      subtitle: 'Your music, on your phone, over Wi‑Fi',
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpace.xxl),
        children: [
          _ThisComputer(desktop: desktop, trackCount: library.trackCount),
          if (desktop.pairingSession != null) ...[
            const SizedBox(height: AppSpace.xl),
            _PairingSection(desktop: desktop),
          ],
          const SizedBox(height: AppSpace.xl),
          _PairedPhones(desktop: desktop),
          const SizedBox(height: AppSpace.xl),
          _LibrarySection(desktop: desktop, library: library),
          const SizedBox(height: AppSpace.xl),
          _AdvancedSection(desktop: desktop),
        ],
      ),
    );
  }
}

/// Whether the music on this computer can be reached, and by what.
class _ThisComputer extends StatelessWidget {
  const _ThisComputer({required this.desktop, required this.trackCount});

  final DesktopController desktop;
  final int trackCount;

  @override
  Widget build(BuildContext context) {
    final running = desktop.isServerRunning;
    final width = MediaQuery.sizeOf(context).width;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('This computer'),
        const SizedBox(height: AppSpace.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                desktop.identity.name,
                style: AppType.displayFor(width),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            if (running)
              FilledButton(
                onPressed: desktop.beginPairing,
                child: Text(
                  desktop.pairingSession == null ? 'Pair phone' : 'New code',
                ),
              )
            else
              FilledButton(
                onPressed: desktop.startServer,
                child: const Text('Try again'),
              ),
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            StatusLabel(
              running ? 'Ready to sync' : 'Not sharing',
              tone: running ? StatusTone.positive : StatusTone.negative,
            ),
            const SizedBox(width: AppSpace.md),
            UtilityLabel('Songs', trailing: '$trackCount'),
          ],
        ),
        if (!running) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            desktop.serverError == null
                ? 'Your phone cannot reach this library at the moment.'
                : 'Your phone cannot reach this library at the moment. The '
                    'reason is under Advanced, below.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          ),
        ],
        // `DesktopController.warning` is deliberately not shown here: nothing
        // in the app surfaces it today, and a warning with no way to dismiss
        // it would sit on this screen for ever. See the note in the report.
      ],
    );
  }
}

/// The code a phone is pointed at.
class _PairingSection extends StatelessWidget {
  const _PairingSection({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final session = desktop.pairingSession;
    final payload = desktop.pairingPayload;

    if (session == null) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Pair your phone', expressive: false),
        const SizedBox(height: AppSpace.sm),
        Text(
          'Open Swayve on your phone and point it at this code.',
          style: AppType.body.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.lg),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (payload != null)
              // White on both grounds, because a QR code has to be: the
              // scanner is reading dark modules against a light field and a
              // quiet zone, and inverting it for the dark ground would produce
              // a code some phones simply refuse. This one rectangle is a
              // machine-readable object rather than a piece of the interface,
              // which is why it is the only thing on the screen that does not
              // take its colours from the ground.
              Container(
                padding: const EdgeInsets.all(AppSpace.sm),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: AppRadii.allSmall,
                ),
                child: QrImageView(
                  data: payload.encode(),
                  size: 190,
                  backgroundColor: Colors.white,
                  padding: EdgeInsets.zero,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                ),
              )
            else
              Container(
                width: 214,
                height: 214,
                decoration: BoxDecoration(
                  color: context.music.surface,
                  borderRadius: AppRadii.allSmall,
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.all(AppSpace.md),
                child: Text(
                  'This computer is not on a network yet. Join your Wi‑Fi and '
                  'the code appears here.',
                  textAlign: TextAlign.center,
                  style: AppType.metadata.copyWith(
                    color: context.music.textSecondary,
                  ),
                ),
              ),
            const SizedBox(width: AppSpace.xl),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const UtilityLabel('Or type this code'),
                  const SizedBox(height: AppSpace.xs),
                  SelectableText(
                    session.code.split('').join(' '),
                    style: AppType.heading.copyWith(letterSpacing: 4),
                  ),
                  const SizedBox(height: AppSpace.md),
                  Text(
                    'Expires in ${formatDuration(session.remaining)}',
                    style: AppType.caption.copyWith(
                      color: context.music.textDisabled,
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                  TextButton(
                    onPressed: desktop.cancelPairing,
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PairedPhones extends StatelessWidget {
  const _PairedPhones({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final devices = desktop.pairedDevices;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Phones',
          count: devices.isEmpty ? null : devices.length,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (devices.isEmpty)
          Text(
            'No phones yet. Choose "Pair phone" above and scan the code.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final device in devices)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: Row(
                children: [
                  Icon(Icons.smartphone_rounded,
                      size: 20, color: context.music.textSecondary),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(device.name, style: AppType.title),
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          device.lastSeen == null
                              ? 'Paired ${formatRelativeTime(device.pairedAt)}'
                              : 'Last seen '
                                  '${formatRelativeTime(device.lastSeen!)}',
                          style: AppType.caption.copyWith(
                            color: context.music.textDisabled,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.music.negative,
                    ),
                    onPressed: () => desktop.forgetDevice(device.id),
                    child: const Text('Forget'),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

class _LibrarySection extends StatelessWidget {
  const _LibrarySection({required this.desktop, required this.library});

  final DesktopController desktop;
  final LibraryStore library;

  /// The folder as somebody thinks of it — its name, not its route through the
  /// disk. The whole path is in Advanced.
  static String _folderName(String? path) {
    if (path == null || path.isEmpty) return 'Not chosen yet';
    final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    final scan = desktop.scanProgress;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Library',
          count: library.trackCount,
          actionLabel: desktop.isScanning ? null : 'Rescan',
          onAction: desktop.isScanning ? null : desktop.rescan,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          _folderName(desktop.musicFolder),
          style: AppType.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          desktop.isWatching
              ? 'New music added to this folder appears on your phone on its '
                  'own.'
              : 'This folder is not being watched, so new music arrives on the '
                  'next rescan.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        if (desktop.lastScanAt != null && !desktop.isScanning) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            'Last checked ${formatRelativeTime(desktop.lastScanAt!)}',
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ],
        if (desktop.isScanning) ...[
          const SizedBox(height: AppSpace.md),
          ProgressLine(value: scan?.fraction),
          const SizedBox(height: AppSpace.xs),
          Text(
            scan == null
                ? 'Looking through your music…'
                : '${scan.processed} of ${scan.total}',
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ],
        if (desktop.issues.isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          _Notice(
            headline: 'Some files were skipped',
            tone: StatusTone.caution,
            message: '${pluralize(desktop.issues.length, 'file')} could not be '
                'imported. ${desktop.issues.first.reason}',
          ),
        ],
      ],
    );
  }
}

/// Everything a person only wants when something is wrong.
class _AdvancedSection extends StatelessWidget {
  const _AdvancedSection({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final address = desktop.primaryAddress;
    final others = desktop.addresses.skip(1).toList();

    return _Advanced(
      children: [
        _DetailRow(
          label: 'Address',
          value: address == null
              ? 'None'
              : '$address:${desktop.serverPort ?? '—'}',
        ),
        if (others.isNotEmpty)
          _DetailRow(label: 'Other addresses', value: others.join(', ')),
        _DetailRow(label: 'Library version', value: '${desktop.libraryVersion}'),
        _DetailRow(
          label: 'Music folder',
          value: desktop.musicFolder ?? 'Not selected',
        ),
        if (desktop.serverError != null)
          _DetailRow(label: 'Sharing error', value: desktop.serverError!),
      ],
    );
  }
}

/// A warning or a failure, said in words rather than drawn as a coloured card.
class _Notice extends StatelessWidget {
  const _Notice({
    required this.headline,
    required this.message,
    required this.tone,
  });

  final String headline;
  final String message;
  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StatusLabel(headline, tone: tone),
        const SizedBox(height: AppSpace.xxs),
        Text(
          message,
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
      ],
    );
  }
}

/// The collapsed technical drawer.
///
/// §46: addresses, ports, versions and paths are never deleted — somebody
/// troubleshooting a network needs every one of them — but nothing about a
/// working music library should open by showing them.
class _Advanced extends StatefulWidget {
  const _Advanced({required this.children});

  final List<Widget> children;

  @override
  State<_Advanced> createState() => _AdvancedState();
}

class _AdvancedState extends State<_Advanced> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: 'Advanced',
          excludeSemantics: true,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            borderRadius: AppRadii.allSmall,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const UtilityLabel('Advanced'),
                  const SizedBox(width: AppSpace.xxs),
                  AnimatedRotation(
                    turns: _open ? 0.25 : 0,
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
              _open ? CrossFadeState.showSecond : CrossFadeState.showFirst,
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
