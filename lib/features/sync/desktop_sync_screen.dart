import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/device.dart';
import '../../core/services/library_store.dart';
import '../../core/sync/remote_library_connections.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../desktop/relay/relay_manager.dart';
import '../explore/libraries_screen.dart';

/// The computer's sync surface: how to pair a phone, and which phones are
/// already paired.
///
/// Written as a product screen rather than a server console. What it says out
/// loud is whether your music is reachable, how much of it there is and which
/// phones have it; the address it is reachable *at*, the port, the library
/// version and the folder path are all real and all still here, one tap down
/// in Advanced.
///
/// Two directions live on this one screen, in this order: sharing *your*
/// library out (This computer, Connected devices, Off‑LAN sharing) comes
/// first, since that is what a person opens this screen to check on most
/// often; connecting out to *somebody else's* (Libraries you're connected to)
/// comes second, as its own section rather than folded into Explore's
/// Libraries screen — that screen is where a library is *found*, this is
/// where a connection is *managed*, the same split [MobileSyncScreen] already
/// draws between Explore and "Your libraries".
class DesktopSyncScreen extends StatelessWidget {
  const DesktopSyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();

    return AppPage(
      title: 'Sync',
      subtitle: 'Your music, on your phone, over Wi‑Fi',
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.only(bottom: AppSpace.xxl),
          sliver: SliverList.list(
            children: [
              _ThisComputer(desktop: desktop, trackCount: library.trackCount),
              const SizedBox(height: AppSpace.xl),
              _PairedPhones(desktop: desktop),
              const SizedBox(height: AppSpace.xl),
              _OffLanSharingSection(desktop: desktop),
              const SizedBox(height: AppSpace.xl),
              _ConnectedLibraries(desktop: desktop),
              const SizedBox(height: AppSpace.xl),
              _LibrarySection(desktop: desktop, library: library),
              const SizedBox(height: AppSpace.xl),
              _AdvancedSection(desktop: desktop),
            ],
          ),
        ),
      ],
    );
  }
}

/// Whether the music on this computer can be reached, and by what.
class _ThisComputer extends StatelessWidget {
  const _ThisComputer({required this.desktop, required this.trackCount});

  final DesktopController desktop;
  final int trackCount;

  /// Turning sharing off is one question, not a silent flip: every phone and
  /// computer reading this library — on this Wi‑Fi or, if that is also on,
  /// off it — loses access the moment this returns. Turning it on asks
  /// nothing, the same asymmetry [_PairedPhones]'s Forget and every
  /// destructive [AdaptiveAction] in this app already draw.
  Future<void> _handleShareToggle(BuildContext context, bool next) async {
    if (next) {
      await desktop.startServer();
      return;
    }

    final offLan = desktop.relayStatus.state != RelayState.off;
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Stop sharing this library?',
      message: offLan
          ? 'Every paired phone and computer loses access, on this Wi‑Fi '
                'and off it — off‑Wi‑Fi sharing stops too.'
          : 'Every paired phone and computer loses access until you turn '
                'this back on.',
      confirmLabel: 'Stop sharing',
      isDestructive: true,
    );
    if (!confirmed) return;

    await desktop.stopServer();
    if (offLan) await desktop.disableOffLanSharing();
  }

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
            if (running) ...[
              const SizedBox(width: AppSpace.md),
              FilledButton(
                onPressed: () => AppNavigator.openDesktopPairing(context),
                child: const Text('Pair phone'),
              ),
            ],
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
            if (running) ...[
              const Spacer(),
              // A card somebody can save and send, distinct from "Pair
              // phone" above: that one is a code read off this screen in the
              // same room, this one is a picture made to leave it.
              TextButton(
                onPressed: () => AppNavigator.openLibraryCard(context),
                child: const Text('Share Library'),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: Text(
                'Share this library on your network',
                style: AppType.metadata.copyWith(
                  color: context.music.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.md),
            AdaptiveSwitch(
              value: running,
              onChanged: (next) => _handleShareToggle(context, next),
            ),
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
          if (desktop.serverError != null) ...[
            const SizedBox(height: AppSpace.sm),
            TextButton(
              onPressed: desktop.startServer,
              child: const Text('Try again'),
            ),
          ],
        ],
        // `DesktopController.warning` is deliberately not shown here: nothing
        // in the app surfaces it today, and a warning with no way to dismiss
        // it would sit on this screen for ever. See the note in the report.
      ],
    );
  }
}

class _PairedPhones extends StatelessWidget {
  const _PairedPhones({required this.desktop});

  final DesktopController desktop;

  /// A precise glyph for what paired, rather than one guess-shaped icon for
  /// everything that can pair — a phone here is no longer the only thing
  /// that can be on the other end of a code, now that another computer can
  /// type one in too. Null (a pairing made before this existed, or a peer too
  /// old to say) falls back to the phone glyph this list has always drawn,
  /// which is still the overwhelmingly common case.
  static IconData _iconFor(String? platform) => switch (platform) {
    'macos' => Icons.laptop_mac_rounded,
    'windows' => Icons.desktop_windows_rounded,
    'linux' => Icons.computer_rounded,
    'android' => Icons.phone_android_rounded,
    'ios' => Icons.phone_iphone_rounded,
    _ => Icons.smartphone_rounded,
  };

  Future<void> _confirmForget(BuildContext context, PairedDevice device) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Forget ${device.name}?',
      message:
          'It loses access to this library right away, and will need a '
          'fresh code to pair again.',
      confirmLabel: 'Forget',
      isDestructive: true,
    );
    if (confirmed) desktop.forgetDevice(device.id);
  }

  @override
  Widget build(BuildContext context) {
    final devices = desktop.pairedDevices;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Connected devices',
          count: devices.isEmpty ? null : devices.length,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (devices.isEmpty)
          Text(
            'Nothing paired yet. Choose "Pair phone" above and scan the code, '
            'or share a pairing code with another computer.',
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
                  Icon(
                    _iconFor(device.platform),
                    size: 20,
                    color: context.music.textSecondary,
                  ),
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
                    onPressed: () => _confirmForget(context, device),
                    child: const Text('Forget'),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// Redeeming a Library Card's invite from off this Wi‑Fi network, over a
/// self-hosted Cloudflare Tunnel.
///
/// Off by default — a card still works for anybody who *is* on this network,
/// which is the common case for a household, and this switch is the one
/// thing that costs a running background process and a third party in the
/// path. Turning it on widens *where* the library can be reached from; the
/// same token check every LAN request already goes through is what a
/// relayed one answers to as well.
class _OffLanSharingSection extends StatelessWidget {
  const _OffLanSharingSection({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final status = desktop.relayStatus;
    final on =
        status.state == RelayState.running ||
        status.state == RelayState.starting;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(
          title: 'Share outside this Wi‑Fi',
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: Text(
                _description(status),
                style: AppType.metadata.copyWith(
                  color: context.music.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.md),
            AdaptiveSwitch(
              value: on,
              onChanged: (next) {
                if (status.state == RelayState.starting) return;
                if (next) {
                  desktop.enableOffLanSharing();
                } else {
                  desktop.disableOffLanSharing();
                }
              },
            ),
          ],
        ),
        if (status.state == RelayState.starting) ...[
          const SizedBox(height: AppSpace.sm),
          const ProgressLine(value: null),
        ],
        if (status.state == RelayState.running && status.publicUrl != null) ...[
          const SizedBox(height: AppSpace.sm),
          SelectableText(
            status.publicUrl!,
            style: AppType.monoSmall.copyWith(
              color: context.music.textSecondary,
            ),
          ),
        ],
        if (status.state == RelayState.failed) ...[
          const SizedBox(height: AppSpace.sm),
          _Notice(
            headline: "Couldn't start",
            tone: StatusTone.negative,
            // `RelayStatus.error` is written for this line and is set on every
            // path that reaches this state, so the fallback is unreachable in
            // practice. It says what was lost rather than "something went
            // wrong", because a person who has just seen a switch fail knows
            // that much already and needs to be told what it cost.
            message:
                status.error ??
                'Off‑Wi‑Fi sharing is not running. Everything on this Wi‑Fi '
                    'network still works as it did.',
          ),
          const SizedBox(height: AppSpace.sm),
          TextButton(
            onPressed: () => desktop.enableOffLanSharing(),
            child: const Text('Try again'),
          ),
        ],
      ],
    );
  }

  static String _description(RelayStatus status) => switch (status.state) {
    RelayState.off =>
      'Invites only work while both devices are on this Wi‑Fi network.',
    RelayState.starting => 'Starting…',
    RelayState.running =>
      'A friend can redeem an invite from anywhere while this stays on.',
    RelayState.failed => 'Off-Wi‑Fi sharing is not running.',
  };
}

/// Other computers' libraries this one has connected out to — the opposite
/// direction from [_PairedPhones] above, which is who can reach *this*
/// computer's music. The same three actions [MobileSyncScreen]'s own device
/// list offers apply here for the same reason: both lists are drawn from the
/// same [RemoteLibraryConnections], just a different instance of it
/// (`desktop.remoteComputers` rather than a phone's default one) — see its
/// own doc comment on why a desktop needs both directions at once.
///
/// Reachable *only* here and from "Connect to Another Computer" in Explore's
/// Libraries screen — deliberately not folded into that screen's own rows,
/// which are for finding and browsing a library, not for ending a connection
/// to one. See [DesktopSyncScreen]'s doc comment for the split this mirrors.
class _ConnectedLibraries extends StatelessWidget {
  const _ConnectedLibraries({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final remote = desktop.remoteComputers;
    final devices = remote.devices;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: "Libraries you're connected to",
          count: devices.isEmpty ? null : devices.length,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (devices.isEmpty)
          Text(
            "Not connected to another computer's library yet. Connect to "
            'one to browse and stream its music from here.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final device in devices)
            _ConnectedLibraryRow(remote: remote, device: device),
        const SizedBox(height: AppSpace.md),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: () => AppNavigator.openDesktopConnect(context),
            child: const Text('Connect to Another Computer'),
          ),
        ),
      ],
    );
  }
}

/// One library this computer connects out to: what it is called, whether it
/// is answering, and — tapped — what can be done about it. See
/// [MobileSyncScreen]'s own `_DeviceRow`, which this is a trimmed mirror of:
/// no "Sync with this one" here, since a desktop has no equivalent notion of
/// which remote library its own sync controls act on.
class _ConnectedLibraryRow extends StatelessWidget {
  const _ConnectedLibraryRow({required this.remote, required this.device});

  final RemoteLibraryConnections remote;
  final PairedDevice device;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final library = remote.libraryForDevice(device);
    final label = library.statusLabel;
    final tone = LibraryRow.toneFor(library);

    final seen = library.lastConnectedAt;
    final lastConnected = library.isReachable || seen == null
        ? null
        : 'Last connected ${formatRelativeTime(seen).toLowerCase()}';

    return Semantics(
      button: true,
      label:
          '${device.name}, $label'
          '${library.hidden ? ', hidden from browsing' : ''}'
          '${lastConnected == null ? '' : ', $lastConnected'}',
      excludeSemantics: true,
      child: Pressable(
        onTap: () => _open(context),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xxs,
          vertical: AppSpace.sm,
        ),
        child: Row(
          children: [
            Icon(
              LibraryRow.iconFor(library),
              size: 20,
              color: library.isReachable
                  ? music.textPrimary
                  : music.textDisabled,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          device.name,
                          style: AppType.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (library.hidden) ...[
                        const SizedBox(width: AppSpace.xs),
                        Text(
                          'Hidden',
                          style: AppType.caption.copyWith(
                            color: music.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  StatusLabel(label, tone: tone),
                  if (lastConnected != null) ...[
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      lastConnected,
                      style: AppType.caption.copyWith(
                        color: music.textDisabled,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Icon(AppIcons.forward, size: 20, color: music.textDisabled),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final library = remote.libraryForDevice(device);
    final connected = library.isReachable;

    await showAdaptiveMenu(
      context,
      title: device.name,
      message: [if (library.hidden) 'Hidden', library.statusLabel].join(' · '),
      actions: [
        if (!connected)
          AdaptiveAction(
            label: 'Reconnect to ${device.name}',
            subtitle: 'Both need to be awake and on the same Wi‑Fi.',
            icon: Icons.refresh_rounded,
            onPressed: () async {
              await remote.connectTo(device);
              if (!context.mounted) return;
              showAppMessage(
                context,
                remote.isReachable(device.id)
                    ? '${device.name} is connected.'
                    : '${device.name} is still away.',
              );
            },
          ),
        AdaptiveAction(
          label: library.hidden ? 'Show ${device.name}' : 'Hide ${device.name}',
          subtitle: library.hidden
              ? 'Puts its songs back into the lists you browse.'
              : 'Takes its songs out of the lists you browse. It stays '
                    'connected and keeps syncing.',
          icon: library.hidden
              ? Icons.visibility_rounded
              : Icons.visibility_off_rounded,
          onPressed: () => library.hidden
              ? showLibrary(context, remote, library)
              : hideLibrary(context, remote, library),
        ),
        AdaptiveAction(
          label: 'Disconnect',
          subtitle: 'You can connect to it again any time with a fresh code.',
          icon: Icons.link_off_rounded,
          isDestructive: true,
          onPressed: () => _confirmDisconnect(context),
        ),
      ],
    );
  }

  Future<void> _confirmDisconnect(BuildContext context) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Disconnect ${device.name}?',
      message: 'Its songs stop showing up here until you connect to it again.',
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) await remote.unpairDevice(device.id);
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
            message:
                '${pluralize(desktop.issues.length, 'file')} could not be '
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
        _DetailRow(
          label: 'Library version',
          value: '${desktop.libraryVersion}',
        ),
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
          crossFadeState: _open
              ? CrossFadeState.showSecond
              : CrossFadeState.showFirst,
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
