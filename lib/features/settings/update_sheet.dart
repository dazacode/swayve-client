import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/theme/platform.dart';
import '../../core/app_info.dart';
import '../../core/services/update_checker.dart';
import '../../core/services/updates/update_artifact.dart';
import '../../core/services/updates/update_service.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';

/// Opens the updater on whatever this platform calls a modal.
///
/// [release] is the one the caller already found, so the panel opens with the
/// answer rather than asking GitHub a second time — the launch check and the
/// About screen both have it in hand by the time somebody presses a button.
Future<void> showUpdateSheet(BuildContext context, {ReleaseInfo? release}) {
  final service = context.read<UpdateService>();
  if (release != null) {
    // Not awaited: it only reads the release and, on Android, asks the phone
    // what processors it has. The panel renders its own busy state.
    service.adopt(release);
  }

  if (AppPlatform.isFluent) {
    return fluent.showDialog<void>(
      context: context,
      builder: (dialogContext) => fluent.ContentDialog(
        constraints: const BoxConstraints(maxWidth: 460),
        content: ChangeNotifierProvider<UpdateService>.value(
          value: service,
          child: const UpdatePanel(),
        ),
        actions: [
          fluent.Button(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: context.music.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetGrabber(),
              ChangeNotifierProvider<UpdateService>.value(
                value: service,
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(
                    AppSpace.md,
                    AppSpace.sm,
                    AppSpace.md,
                    AppSpace.md,
                  ),
                  child: UpdatePanel(),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// What is new, what will happen, and the one button that does it.
///
/// Public so the same panel can be dropped into a settings pane later without
/// a modal around it.
class UpdatePanel extends StatelessWidget {
  const UpdatePanel({super.key});

  @override
  Widget build(BuildContext context) {
    final service = context.watch<UpdateService>();
    final release = service.release;
    final music = context.music;

    if (release == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpace.lg),
        child: Center(child: AdaptiveSpinner()),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const UtilityLabel('Update'),
        const SizedBox(height: AppSpace.xs),
        Text(
          release.name,
          style: AppType.title.copyWith(color: music.textPrimary),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'You have $kAppVersion.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),

        if (release.notes.trim().isNotEmpty) ...[
          const SizedBox(height: AppSpace.md),
          ConstrainedBox(
            // Release notes are written for a page, not a sheet. Enough to see
            // what changed, scrollable for the rest, and never so tall that
            // the button goes off the bottom of a phone.
            constraints: const BoxConstraints(maxHeight: 180),
            child: SingleChildScrollView(
              child: Text(
                release.notes.trim(),
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
            ),
          ),
        ],

        const SizedBox(height: AppSpace.md),
        _WhatWillHappen(service: service),

        if (service.stage == UpdateStage.downloading) ...[
          const SizedBox(height: AppSpace.sm),
          _DownloadProgress(service: service),
        ],

        if (service.stage == UpdateStage.failed && service.message != null) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            service.message!,
            style: AppType.metadata.copyWith(color: music.negative),
          ),
        ],

        if (service.stage == UpdateStage.handedOff) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            service.message ??
                'Handed over. Finish the install where it opened.',
            style: AppType.metadata.copyWith(color: music.positive),
          ),
        ],

        const SizedBox(height: AppSpace.md),
        _Actions(service: service),
      ],
    );
  }
}

/// The sentence that says what pressing the button will actually do.
///
/// Written per platform because the four are genuinely different experiences,
/// and the one thing everybody wants to know before pressing it — "do I lose
/// my music" — has a different reason for its answer on each.
class _WhatWillHappen extends StatelessWidget {
  const _WhatWillHappen({required this.service});

  final UpdateService service;

  @override
  Widget build(BuildContext context) {
    final size = service.artifact?.size ?? 0;
    final download = size > 0 ? ' (${formatBytes(size)})' : '';

    final text = switch (service.installKind) {
      _ when service.artifact == null =>
        'This release has nothing this device can install. Open the releases '
            'page to see what it does have.',
      InstallKind.windowsFolder =>
        'Swayve will download the new build$download, close, replace itself '
            'and open again. Your library, settings and pairings are stored '
            'elsewhere and are untouched.',
      InstallKind.linuxAppImage =>
        'Swayve will download the new AppImage$download, replace the one it '
            'is running from and restart. Your library is stored elsewhere '
            'and is untouched.',
      InstallKind.androidPackage =>
        'Swayve will download the new build$download and hand it to Android, '
            'which asks you to confirm. It installs over this one, so your '
            'downloads, likes and pairing stay.',
      InstallKind.iosSideload =>
        'This opens AltStore or SideStore, which fetches the build$download, '
            'signs it with your Apple ID and installs it over this app — '
            'keeping everything on it.',
      InstallKind.linuxSystemPackage =>
        'This build came from a package manager, so the update belongs to it. '
            'The releases page has the new .deb and .rpm.',
      InstallKind.unknown =>
        'Swayve cannot update itself on this platform. The releases page has '
            'the new build.',
    };

    return Text(
      text,
      style: AppType.metadata.copyWith(color: context.music.textSecondary),
    );
  }
}

class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({required this.service});

  final UpdateService service;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final fraction = service.progress;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.pill),
          child: LinearProgressIndicator(
            // Null is a real state — a server that sent no length — and
            // `LinearProgressIndicator` already draws that as the indeterminate
            // sweep, which is the honest picture of "downloading, length
            // unknown".
            value: fraction,
            minHeight: 4,
            backgroundColor: music.dividerStrong,
            valueColor: AlwaysStoppedAnimation<Color>(music.accent),
          ),
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          fraction == null
              ? 'Downloading…'
              : 'Downloading… ${(fraction * 100).round()}%',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
      ],
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({required this.service});

  final UpdateService service;

  @override
  Widget build(BuildContext context) {
    if (service.stage == UpdateStage.downloading) {
      return AppButton(
        label: 'Cancel',
        variant: AppButtonVariant.ghost,
        onPressed: service.cancel,
      );
    }

    if (service.stage == UpdateStage.applying) {
      return AppButton(
        label: service.message ?? 'Installing…',
        onPressed: null,
        busy: true,
      );
    }

    final release = service.release;
    if (release == null) return const SizedBox.shrink();

    final label = switch (service.installKind) {
      _ when service.artifact == null => 'Open releases',
      InstallKind.iosSideload => 'Open in AltStore',
      InstallKind.linuxSystemPackage ||
      InstallKind.unknown => 'Open releases',
      _ => 'Update now',
    };

    return AppButton(
      label: label,
      onPressed: () async {
        if (service.artifact == null) {
          await openReleasePage(context, release.page);
          return;
        }
        await service.downloadAndInstall();
      },
    );
  }
}

/// Opens a release page, saying the address out loud if nothing can open it.
///
/// No `context` handed to [openExternalUrl] on purpose: this ends in a
/// download, and Android's in-app browser is for pages to be read. Same
/// reasoning as `_open` in `about_settings_screen.dart`.
Future<void> openReleasePage(BuildContext context, Uri page) async {
  final opened = await openExternalUrl(page);
  if (opened || !context.mounted) return;
  showAppMessage(context, 'Open $page in a browser to download it.');
}
