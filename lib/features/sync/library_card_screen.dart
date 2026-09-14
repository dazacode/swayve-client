import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/music_library.dart';
import '../../core/models/invite.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';

/// Generates, shows and shares a Library Card: the designed image a shared
/// invite's QR is drawn into, made to leave this screen the way a photo does.
///
/// This one screen is deliberately both "Show QR" and the save/copy source —
/// the card on it is exactly what gets exported, not a second render built to
/// match. Desktop only: the card is generated where the library lives.
class LibraryCardScreen extends StatefulWidget {
  const LibraryCardScreen({super.key});

  @override
  State<LibraryCardScreen> createState() => _LibraryCardScreenState();
}

class _LibraryCardScreenState extends State<LibraryCardScreen> {
  final _cardKey = GlobalKey();

  /// The invite this screen's card currently points at.
  ///
  /// Chosen once, when the screen opens — the first still-redeemable invite
  /// this computer has, or a fresh one when it has none — rather than
  /// re-picked on every rebuild. Redeeming it from another phone while this
  /// screen happens to be open must not swap the QR out from under whoever is
  /// mid-scan of the one already on screen.
  Invite? _invite;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_invite != null) return;

    final desktop = context.read<DesktopController>();
    for (final invite in desktop.invites) {
      if (invite.isRedeemable) {
        _invite = invite;
        return;
      }
    }

    // No existing invite to show yet — a fresh install with none redeemed
    // hits this the very first time the screen opens. Creating one calls
    // `DesktopController.createShareInvite`, which notifies listeners, and
    // this screen's first build (didChangeDependencies runs as part of it)
    // is exactly the moment Flutter forbids marking a provider scope dirty:
    // the tree is already mid-build. `build` already renders a loading state
    // for a null `_invite` (see the `payload == null` branch below), so
    // deferring the creation one frame and populating it via `setState` once
    // that build has actually finished is free — nothing above cares which
    // frame the QR first appears on.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _invite = desktop.createShareInvite());
    });
  }

  Future<Uint8List?> _renderPng() async {
    final boundary = _cardKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _saveImage(String suggestedName) async {
    final bytes = await _renderPng();
    if (bytes == null) {
      if (mounted) {
        showAppMessage(context, "Couldn't create the image.", isError: true);
      }
      return;
    }

    final location = await getSaveLocation(
      suggestedName: '$suggestedName.png',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PNG image', extensions: ['png']),
      ],
    );
    if (location == null || !mounted) return;

    var path = location.path;
    if (!path.toLowerCase().endsWith('.png')) path = '$path.png';
    await File(path).writeAsBytes(bytes);
    if (!mounted) return;
    showAppMessage(context, 'Saved the Library Card.');
  }

  Future<void> _copyInvite(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showAppMessage(context, 'Copied.');
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();
    final invite = _invite;

    final libraryName = "${desktop.identity.name}'s Library";
    final payload = invite == null
        ? null
        : InvitePayload(
            deviceId: desktop.identity.id,
            deviceName: desktop.identity.name,
            host: desktop.primaryAddress ?? '127.0.0.1',
            port: desktop.serverPort ?? kDefaultServerPort,
            inviteId: invite.id,
            relayUrl: desktop.relayStatus.publicUrl,
          );

    return AppPage(
      title: 'Share Library',
      subtitle: 'A card for your library, made to be sent.',
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.only(bottom: AppSpace.xxl),
          sliver: SliverList.list(
            children: [
              Center(
                child: payload == null
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: AppSpace.xxl),
                        child: AdaptiveSpinner(size: 28),
                      )
                    : RepaintBoundary(
                        key: _cardKey,
                        child: LibraryShareCard(
                          libraryName: libraryName,
                          trackCount: library.trackCount,
                          albumCount: library.albumCount,
                          qrData: payload.encode(),
                          seed: desktop.identity.id,
                        ),
                      ),
              ),
              const SizedBox(height: AppSpace.lg),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: payload == null
                          ? null
                          : () => _saveImage(libraryName),
                      child: const Text('Save Image'),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: TextButton(
                      onPressed: invite == null
                          ? null
                          : () => _copyInvite(
                              '$libraryName — ${library.trackCount} tracks, '
                              '${library.albumCount} albums. Open Swayve → '
                              // Read by somebody who has the app open in front
                              // of them and is looking for the words on screen,
                              // so it has to be the words on screen — see
                              // [LibraryWords].
                              '${LibraryWords.connect} → Enter Code: '
                              '${invite.shortCode}',
                            ),
                      child: const Text('Copy Invite'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.xl),
              _ActiveInvites(desktop: desktop),
            ],
          ),
        ),
      ],
    );
  }
}

/// Every invite this computer has issued, and the one thing to do about a
/// live one: turn it off.
class _ActiveInvites extends StatelessWidget {
  const _ActiveInvites({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final invites = desktop.invites;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Invites',
          count: invites.isEmpty ? null : invites.length,
          expressive: false,
        ),
        const SizedBox(height: AppSpace.sm),
        if (invites.isEmpty)
          Text(
            'No invites yet. Saving or copying the card above makes one.',
            style: AppType.metadata.copyWith(
              color: context.music.textSecondary,
            ),
          )
        else
          for (final invite in invites)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
              child: Row(
                children: [
                  Icon(
                    Icons.qr_code_rounded,
                    size: 20,
                    color: context.music.textSecondary,
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(invite.label ?? 'Invite', style: AppType.title),
                        const SizedBox(height: AppSpace.xxs),
                        // Shown plainly and made to be read, not only carried
                        // inside "Copy Invite"'s clipboard text: a desktop
                        // connecting to another desktop has nothing to scan
                        // this with, and types the code by hand instead.
                        SelectableText(
                          invite.shortCode,
                          style: AppType.body.copyWith(
                            fontWeight: FontWeight.w600,
                            letterSpacing: 2,
                          ),
                        ),
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          _statusLine(invite),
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
                    onPressed: invite.revoked
                        ? null
                        : () => desktop.revokeInvite(invite.id),
                    child: Text(invite.revoked ? 'Revoked' : 'Revoke'),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  static String _statusLine(Invite invite) {
    if (invite.revoked) return 'Revoked';
    switch (invite.invalidReason) {
      case 'expired':
        return 'Expired';
      case 'exhausted':
        return 'Fully redeemed';
      default:
        return invite.redemptionCount == 0
            ? 'Not yet redeemed'
            : pluralize(invite.redemptionCount, 'redemption');
    }
  }
}
