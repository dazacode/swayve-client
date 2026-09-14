import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/music_library.dart';
import '../../core/networking/discovery.dart';
import '../../core/networking/protocol.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';

/// Connects this computer to another computer's library.
///
/// The desktop side of what [PairingScreen] is on the phone, minus the half
/// that only makes sense with a camera in your hand: pairing is code-entry
/// only here, because there is nothing to point a lens at when both ends are
/// desks apart rather than a phone and a screen. The address, port and
/// six-character code are asked for directly rather than tucked behind
/// Advanced — for a phone, typing is the fallback and the QR is the star; for
/// a desktop pairing with a desktop, typing is the whole story.
///
/// Libraries answering on this network are still offered as a shortcut, the
/// same way `PairingScreen`'s does, and for the same reason: seeing a library
/// is not the same as being allowed into it, so the code is still needed —
/// choosing one only fills in where it is.
///
/// The Address field also accepts a whole off-Wi‑Fi link pasted in
/// (`https://xyz.trycloudflare.com`), for the two computers that are not on
/// the same network at all — see [_isLink] and [_connect]. Port is a LAN
/// concept a relay link doesn't have one of; it disables itself the moment
/// what's typed looks like a link rather than a bare address.
class DesktopConnectScreen extends StatefulWidget {
  const DesktopConnectScreen({super.key});

  @override
  State<DesktopConnectScreen> createState() => _DesktopConnectScreenState();
}

class _DesktopConnectScreenState extends State<DesktopConnectScreen> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '$kDefaultServerPort');
  final _code = TextEditingController();

  List<DiscoveredServer> _discovered = const [];
  bool _discovering = false;
  bool _busy = false;
  String? _error;

  /// The library this screen just connected, once it has — see
  /// `PairingScreen._connected`, which this mirrors.
  MusicLibrary? _connected;

  /// Whether the Address field currently holds a link rather than a bare
  /// LAN address — read by [build] to grey the Port field out, and by
  /// [_connect] to decide what to send [RemoteLibraryConnections.pairManually].
  Uri? get _pastedLink {
    final uri = Uri.tryParse(_host.text.trim());
    if (uri == null || uri.host.isEmpty) return null;
    return (uri.scheme == 'http' || uri.scheme == 'https') ? uri : null;
  }

  @override
  void initState() {
    super.initState();
    _discover();
    // Redraws the Port field's enabled state as what looks like a link
    // starts, or stops, looking like one.
    _host.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() => _discovering = true);
    final desktop = context.read<DesktopController>();
    final found = await desktop.remoteComputers.discoverComputers();
    if (!mounted) return;
    setState(() {
      _discovered = found;
      _discovering = false;
    });
  }

  void _choose(DiscoveredServer server) {
    setState(() {
      _host.text = server.host;
      _port.text = '${server.port}';
      _error = null;
    });
  }

  Future<void> _connect() async {
    final raw = _host.text.trim();
    final code = _code.text.trim().toUpperCase();

    if (raw.isEmpty) {
      setState(() {
        _error =
            'Enter the address of the computer holding the library, or '
            'paste an off-Wi‑Fi link.';
      });
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = 'Enter the six-character pairing code.');
      return;
    }

    // A pasted link carries its own scheme and, usually, no separate port —
    // a quick-tunnel address is TLS-only at 443, and typing that into a
    // field built for a LAN port would be one more thing to get wrong for
    // no reason. The bare-address path below is untouched.
    final link = _pastedLink;
    final host = link?.host ?? raw;
    final scheme = link?.scheme ?? 'http';
    final port = link != null
        ? (link.hasPort ? link.port : null)
        : int.tryParse(_port.text.trim()) ?? kDefaultServerPort;

    setState(() {
      _busy = true;
      _error = null;
    });

    final remote = context.read<DesktopController>().remoteComputers;
    final ok = await remote.pairManually(
      host: host,
      port: port,
      scheme: scheme,
      code: code,
    );
    if (!mounted) return;

    if (!ok) {
      setState(() {
        _busy = false;
        _error = remote.error ?? 'Pairing failed. Try a fresh code.';
      });
      return;
    }

    // Pairing alone leaves nothing mirrored: it only exchanges a token, and
    // nobody else is going to ask `refresh` to pull the track listing down
    // on this computer's behalf. `pairAndSync` names the exact same gap on
    // the phone's side, three call sites deep before anyone noticed — a
    // library sitting at Connected and NOTHING MIRRORED YET forever, because
    // pairing succeeding looks identical to pairing having synced. Awaited
    // here rather than fired-and-forgotten so the library this screen hands
    // back already has its song list by the time anyone can look at it.
    await remote.refresh();
    if (!mounted) return;

    // `pairManually` makes the computer it just accepted the primary one
    // before returning true, so this is the library that was connected.
    final device = remote.primaryDevice;
    setState(() {
      _busy = false;
      _connected = device == null
          ? const MusicLibrary(
              id: '',
              name: 'Library',
              kind: LibraryKind.myComputer,
              trackCount: 0,
            )
          : remote.libraryForDevice(device);
    });
  }

  void _finish() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final connected = _connected;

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
                  const Expanded(
                    child: Text(
                      'Connect to Another Computer',
                      style: AppType.section,
                    ),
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
                    ? [_ConnectedLibrary(library: connected, onDone: _finish)]
                    : [
                        Text(
                          'Open Swayve on the other computer and choose '
                          'Sync → Pair another device. Type the address and '
                          'the six-character code shown there.',
                          style: AppType.body.copyWith(
                            color: context.music.textSecondary,
                          ),
                        ),
                        const SizedBox(height: AppSpace.lg),
                        AppTextField(
                          controller: _host,
                          label: 'Address',
                          hint: '192.168.1.20, or an off-Wi‑Fi link',
                          autofocus: true,
                        ),
                        const SizedBox(height: AppSpace.sm),
                        AppTextField(
                          controller: _port,
                          label: _pastedLink == null
                              ? 'Port'
                              : "Port (a link doesn't need one)",
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                        ),
                        const SizedBox(height: AppSpace.sm),
                        AppTextField(
                          controller: _code,
                          label: 'Pairing code',
                          hint: 'K7M2QX',
                          inputFormatters: [
                            TextInputFormatter.withFunction(
                              (previous, next) =>
                                  next.copyWith(text: next.text.toUpperCase()),
                            ),
                          ],
                          onSubmitted: (_) {
                            if (!_busy) _connect();
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: AppSpace.lg),
                          _ProblemNotice(message: _error!),
                        ],
                        const SizedBox(height: AppSpace.lg),
                        AppButton(
                          label: 'Connect',
                          expand: true,
                          busy: _busy,
                          onPressed: _busy ? null : _connect,
                        ),
                        const SizedBox(height: AppSpace.xxl),
                        _NetworkSection(
                          servers: _discovered,
                          busy: _discovering,
                          onRefresh: _discover,
                          onSelect: _choose,
                        ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The library that was just connected, and the one thing left to do about
/// it — see `PairingScreen._ConnectedLibrary`, which this mirrors.
class _ConnectedLibrary extends StatelessWidget {
  const _ConnectedLibrary({required this.library, required this.onDone});

  final MusicLibrary library;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.lg, bottom: AppSpace.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
          const SizedBox(height: AppSpace.xl),
          AppButton(
            label: 'Done',
            expand: true,
            size: AppButtonSize.large,
            onPressed: onDone,
          ),
        ],
      ),
    );
  }
}

/// Something went wrong, said once, without a coloured panel around it — see
/// `PairingScreen._ProblemNotice`, which this mirrors.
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

/// The libraries answering on this network — see
/// `PairingScreen._NetworkSection`, which this mirrors.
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
          title: 'Computers on this network',
          count: servers.isEmpty ? null : servers.length,
          actionLabel: busy ? null : 'Refresh',
          onAction: busy ? null : onRefresh,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (busy && servers.isEmpty)
          Text(
            'Looking for computers…',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else if (servers.isEmpty)
          Text(
            'Nothing answered here. A computer shows up when Swayve is open '
            'on it and both are on the same Wi‑Fi.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final server in servers)
            _ServerRow(server: server, onTap: () => onSelect(server)),
      ],
    );
  }
}

class _ServerRow extends StatelessWidget {
  const _ServerRow({required this.server, required this.onTap});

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
            Icon(
              Icons.computer_rounded,
              size: 20,
              color: context.music.textSecondary,
            ),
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
