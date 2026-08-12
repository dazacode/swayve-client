import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/app_info.dart';
import '../../core/models/sync_status.dart';
import '../../core/models/track.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../mobile/mobile_controller.dart';

/// The phone's sync details screen, reached from the status chip.
class MobileSyncScreen extends StatelessWidget {
  const MobileSyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AppPage(
        title: 'Sync',
        subtitle: mobile.isPaired ? mobile.server!.name : 'No computer yet',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        body: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            if (!mobile.isPaired)
              const _ConnectCard()
            else ...[
              _StatusCard(mobile: mobile),
              const SizedBox(height: AppSpacing.lg),
              if (mobile.link == LinkState.incompatible)
                _UpdateRequiredCard(mobile: mobile)
              else if (mobile.syncStatus.isRunning)
                _ProgressCard(status: mobile.syncStatus, mobile: mobile)
              else
                _ActionsCard(mobile: mobile),
              const SizedBox(height: AppSpacing.lg),
              _StorageCard(mobile: mobile, library: library),
              const SizedBox(height: AppSpacing.lg),
              _SettingsCard(mobile: mobile),
            ],
          ],
        ),
      ),
    );
  }
}

class _ConnectCard extends StatelessWidget {
  const _ConnectCard();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Connect to your computer', style: AppText.titleLg),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Open Music Sync on your PC and choose "Pair phone". Then scan the '
            'code shown there. Both devices need to be on the same Wi‑Fi.',
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.xl),
          AppButton(
            label: 'Scan QR code',
            icon: Icons.qr_code_scanner_rounded,
            expand: true,
            onPressed: () => AppNavigator.openPairing(context),
          ),
        ],
      ),
    );
  }
}

/// Shown when the two halves of the app can't work together.
///
/// It names which device is behind and what version each is on, because
/// "update the app" is useless advice when you own both and don't know which
/// one is stale. Downloaded music is unaffected, and the card says so — this
/// is a blocked sync, not a broken player.
class _UpdateRequiredCard extends StatelessWidget {
  const _UpdateRequiredCard({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final onThisPhone = mobile.updateNeeded == Compatibility.updateThisDevice;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.system_update_alt_rounded,
                  size: 20, color: AppColors.warning),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  onThisPhone ? 'Update this phone' : 'Update your computer',
                  style: AppText.titleLg,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            mobile.error ??
                'These two copies of Music Sync are too far apart to sync.',
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.lg),
          InfoRow(label: 'This phone', value: kAppVersion),
          InfoRow(
            label: mobile.server?.name ?? 'Computer',
            value: mobile.serverVersion.isEmpty
                ? 'Unknown'
                : mobile.serverVersion,
          ),
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.1),
              borderRadius: AppRadius.allMd,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.check_circle_outline_rounded,
                    size: 17, color: AppColors.success),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    'Music already on this phone keeps playing normally.',
                    style: AppText.bodySm,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Get the latest version',
                  icon: Icons.open_in_new_rounded,
                  expand: true,
                  onPressed: () => _openReleases(context),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              AppButton(
                label: 'Retry',
                variant: AppButtonVariant.secondary,
                busy: mobile.isBusy,
                onPressed: mobile.isBusy ? null : () => mobile.connect(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openReleases(BuildContext context) async {
    final url = releasesPage();
    final opened = await openExternalUrl(url);
    if (opened || !context.mounted) return;
    // No browser, or the platform refused. The address is short enough to
    // type, so show it rather than failing silently.
    showAppMessage(context, 'Open $url on a computer to download it.');
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final stale = mobile.link == LinkState.incompatible;

    // Being out of date is not being offline: the computer answered. Showing a
    // "disconnected" icon here would contradict the card below it.
    final (tint, glyph) = switch (mobile.link) {
      LinkState.connected => (AppColors.success, Icons.computer_rounded),
      LinkState.incompatible =>
        (AppColors.warning, Icons.system_update_alt_rounded),
      _ => (AppColors.textTertiary, Icons.cloud_off_rounded),
    };

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.14),
                  borderRadius: AppRadius.allMd,
                ),
                child: Icon(glyph, size: 21, color: tint),
              ),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(mobile.server!.name, style: AppText.titleMd),
                    const SizedBox(height: 2),
                    Text(
                      switch (mobile.link) {
                        LinkState.connected => 'Connected',
                        LinkState.searching => 'Looking for it…',
                        LinkState.offline =>
                          'Not reachable — your music still plays offline',
                        LinkState.incompatible =>
                          'Reachable, but one of you needs updating',
                        LinkState.unpaired => 'Not paired',
                      },
                      style: AppText.bodySm,
                    ),
                  ],
                ),
              ),
              AppIconButton(
                icon: Icons.refresh_rounded,
                onPressed: mobile.isBusy ? null : () => mobile.connect(),
                tooltip: 'Check again',
              ),
            ],
          ),
          // When the pair is out of date the card below states the case in
          // full, so repeating it here would just be the same sentence twice.
          if (mobile.error != null && !stale) ...[
            const SizedBox(height: AppSpacing.lg),
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.1),
                borderRadius: AppRadius.allMd,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline_rounded,
                      size: 17, color: AppColors.warning),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: Text(mobile.error!, style: AppText.bodySm)),
                ],
              ),
            ),
          ],
          if (mobile.lastSyncAt != null) ...[
            const SizedBox(height: AppSpacing.md),
            InfoRow(
              label: 'Last sync',
              value: formatRelativeTime(mobile.lastSyncAt!),
            ),
          ],
        ],
      ),
    );
  }
}

/// The "Syncing 12 of 36" panel, with the song currently transferring.
class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.status, required this.mobile});

  final SyncStatus status;
  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Syncing', style: AppText.titleLg)),
              AppButton(
                label: 'Stop',
                variant: AppButtonVariant.ghost,
                size: AppButtonSize.small,
                onPressed: mobile.cancelSync,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            status.phase == SyncPhase.checking
                ? 'Checking for new music…'
                : '${status.completed} of ${pluralize(status.total, 'song')}',
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.lg),
          AppProgressBar(value: status.progress, height: 6),
          if (status.currentTitle != null) ...[
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                const AdaptiveSpinner(),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        status.currentTitle!,
                        style: AppText.titleSm,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        status.currentArtist ?? '',
                        style: AppText.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ActionsCard extends StatelessWidget {
  const _ActionsCard({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final plan = mobile.plan;
    final pending = plan?.missing ?? const [];
    final status = mobile.syncStatus;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (pending.isEmpty) ...[
            Row(
              children: [
                const Icon(Icons.check_circle_rounded,
                    size: 20, color: AppColors.success),
                const SizedBox(width: AppSpacing.md),
                const Expanded(
                  child: Text('Everything is on this phone',
                      style: AppText.titleSm),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'New music you add on your computer will appear here '
              'automatically.',
              style: AppText.bodySm,
            ),
          ] else ...[
            Text(
              '${pluralize(pending.length, 'song')} to sync',
              style: AppText.titleLg,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${formatBytes(plan!.missingBytes)} will be downloaded to this '
              'phone.',
              style: AppText.bodySm,
            ),
            const SizedBox(height: AppSpacing.lg),
            _UpcomingPreview(tracks: pending.take(3).toList()),
          ],
          if (status.message != null) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              status.message!,
              style: AppText.bodySm.copyWith(
                color: status.phase == SyncPhase.failed
                    ? AppColors.warning
                    : AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: pending.isEmpty ? 'Check for new music' : 'Sync all',
                  icon: pending.isEmpty
                      ? Icons.refresh_rounded
                      : Icons.download_rounded,
                  expand: true,
                  busy: mobile.isBusy,
                  onPressed: mobile.isBusy
                      ? null
                      : () => pending.isEmpty
                          ? mobile.refresh()
                          : mobile.syncAll(),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UpcomingPreview extends StatelessWidget {
  const _UpcomingPreview({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final track in tracks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Row(
              children: [
                Artwork(size: 34, path: track.artworkPath, seed: track.albumKey),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    '${track.title} — ${track.artist}',
                    style: AppText.bodySm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(formatBytes(track.fileSize), style: AppText.caption),
              ],
            ),
          ),
      ],
    );
  }
}

class _StorageCard extends StatelessWidget {
  const _StorageCard({required this.mobile, required this.library});

  final MobileController mobile;
  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    final orphaned = mobile.plan?.orphaned ?? const [];

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(title: 'On this phone'),
          const SizedBox(height: AppSpacing.md),
          InfoRow(
            label: 'Downloaded',
            value: pluralize(library.downloadedCount, 'song'),
          ),
          InfoRow(
            label: 'Space used',
            value: formatBytes(library.storageUsedBytes),
          ),
          InfoRow(
            label: 'Quality',
            value: mobile.downloadProfile.label,
            trailing: const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: AppColors.textTertiary,
            ),
          ),
          if (mobile.storage.budget case final budget?) ...[
            const SizedBox(height: AppSpacing.xs),
            AppProgressBar(
              value: mobile.storage.fractionUsed,
              height: 6,
              color: mobile.storage.isOverBudget
                  ? AppColors.danger
                  : AppColors.accent,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Limit ${formatBytes(budget)}'
              '${mobile.storage.isOverBudget ? ' — over it' : ''}',
              style: AppText.caption,
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: 'Download settings',
            icon: Icons.tune_rounded,
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            onPressed: () => AppNavigator.openDownloads(context),
          ),
          if (orphaned.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              '${pluralize(orphaned.length, 'song')} on this phone '
              '${orphaned.length == 1 ? 'is' : 'are'} no longer in your '
              "computer's library.",
              style: AppText.bodySm,
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Free up space',
              icon: Icons.cleaning_services_rounded,
              variant: AppButtonVariant.secondary,
              size: AppButtonSize.small,
              onPressed: () async {
                final freed = await mobile.freeUpOrphaned();
                if (context.mounted) {
                  showAppMessage(context, 'Freed ${formatBytes(freed)}.');
                }
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdaptiveSwitchRow(
            title: 'Sync automatically',
            subtitle: 'Download new music whenever the app opens near your '
                'computer.',
            value: mobile.autoSync,
            onChanged: mobile.setAutoSync,
          ),
          const Divider(height: AppSpacing.xl),
          AppButton(
            label: 'Disconnect this computer',
            variant: AppButtonVariant.danger,
            size: AppButtonSize.small,
            onPressed: () => _confirmUnpair(context),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmUnpair(BuildContext context) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Disconnect computer?',
      message: 'Your downloaded music stays on this phone and keeps playing. '
          "You'll need to pair again to sync new songs.",
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) mobile.unpair();
  }
}
