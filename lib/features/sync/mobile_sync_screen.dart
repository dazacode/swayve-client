import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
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
import '../../mobile/sync/sync_run.dart';
import '../library/library_screen.dart';
import 'sync_setup_sheet.dart';

/// The phone's sync details screen, reached from the status chip.
///
/// Stateful for one reason, and it is not the screen's own appearance: pairing
/// is driven from here and outlives the card that starts it. The moment a
/// computer is accepted this screen rebuilds without its "connect" card, so a
/// flow anchored to that card's context would find itself unmounted half way
/// through and quietly stop — after pairing had already succeeded. The state
/// object survives the rebuild, so the flow does too.
class MobileSyncScreen extends StatefulWidget {
  const MobileSyncScreen({super.key});

  @override
  State<MobileSyncScreen> createState() => _MobileSyncScreenState();
}

class _MobileSyncScreenState extends State<MobileSyncScreen> {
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
              _ConnectCard(onConnect: _pair)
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

  /// Pairs, then asks how this phone wants to sync, then follows the answer.
  ///
  /// The sheet comes after the pairing rather than being part of it, so a phone
  /// that has already answered once is not asked again — it simply starts
  /// syncing the way it was told to.
  ///
  /// Only one of the two answers leaves anything to do here. "Download
  /// everything" has already started and this screen is exactly where someone
  /// would want to watch it from. "Let me choose" starts nothing, and leaving
  /// someone on a screen whose every control is about syncing the whole library
  /// is the opposite of the choice they just made — so they go to the library,
  /// which is where the controls that download one song or one album actually
  /// live, and where the explanation of them is waiting.
  Future<void> _pair() async {
    final paired = await AppNavigator.openPairing(context);
    if (!paired || !mounted) return;

    final mobile = context.read<MobileController>();
    if (mobile.hasChosenSyncSetup) {
      await mobile.refresh(autoDownload: mobile.autoSync);
      return;
    }

    final choice = await showSyncSetupSheet(context);
    if (choice != SyncSetupChoice.chooseManually || !mounted) return;
    await _openLibrary(context);
  }
}

/// Sends someone to their library, where the controls they just chose to use
/// actually are.
///
/// The Library tab is shown rather than a library being pushed on top of this
/// screen. Pushing one would leave the app holding two: the new one in front,
/// and the real one still sitting behind its own tab with its own scroll
/// position — so tapping Library afterwards would appear to lose the place you
/// were just in.
///
/// The fallback matters for the desktop and for tests, where there is no tabbed
/// shell to move around in and pushing is the only thing that can be done.
Future<void> _openLibrary(BuildContext context) async {
  if (ShellNavigation.goToTab(ShellNavigation.libraryTab)) {
    // This screen sits pushed inside whichever tab opened it, and switching
    // tabs does not disturb that. Left alone, it would be waiting there the
    // next time that tab was tapped — a question already answered, asked again
    // by being still on screen.
    Navigator.of(context).maybePop();
    return;
  }

  // A tab is handed its background by the shell around it. Pushed, it is a
  // route with nothing behind it, so it brings its own.
  const library = Scaffold(
    backgroundColor: AppColors.canvas,
    body: LibraryScreen(pushed: true),
  );

  await Navigator.of(context).pushReplacement<void, void>(
    AppPlatform.isCupertino
        ? CupertinoPageRoute<void>(builder: (_) => library)
        : PageRouteBuilder<void>(
            transitionDuration: AppMotion.normal,
            reverseTransitionDuration: AppMotion.fast,
            pageBuilder: (_, _, _) => library,
            transitionsBuilder: (context, animation, _, child) {
              final curved =
                  CurvedAnimation(parent: animation, curve: AppMotion.curve);
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0.03, 0),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            },
          ),
  );
}

class _ConnectCard extends StatelessWidget {
  const _ConnectCard({required this.onConnect});

  final VoidCallback onConnect;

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
            onPressed: onConnect,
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
    // Deliberately without a context, so this one still leaves the app even on
    // Android. The page exists to hand over a file, and the in-app WebView has
    // nowhere to put a download — the system browser does.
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
              Expanded(
                child: Text(
                  mobile.isStopping ? 'Stopping' : 'Syncing',
                  style: AppText.titleLg,
                ),
              ),
              AppButton(
                label: mobile.isStopping ? 'Stopping…' : 'Stop',
                variant: AppButtonVariant.ghost,
                size: AppButtonSize.small,
                // Disabled rather than removed once pressed: a button that
                // still invites a second press is a button that looks like it
                // ignored the first.
                onPressed: mobile.isStopping ? null : mobile.cancelSync,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            mobile.isStopping
                ? 'Finishing the current transfer. What has arrived stays on '
                    'this phone.'
                : status.phase == SyncPhase.checking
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
    final paused = mobile.pausedRun;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (paused != null) ...[
            _PausedRun(mobile: mobile, run: paused),
          ] else if (pending.isEmpty) ...[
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
          // A paused run states its own case above; repeating the engine's
          // "sync stopped" line underneath would say it twice.
          if (status.message != null && paused == null) ...[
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
                  label: switch (paused) {
                    final run? => 'Continue — ${pluralize(run.remaining, 'song')} left',
                    _ => pending.isEmpty ? 'Check for new music' : 'Sync all',
                  },
                  icon: paused == null && pending.isEmpty
                      ? Icons.refresh_rounded
                      : Icons.download_rounded,
                  expand: true,
                  busy: mobile.isBusy,
                  onPressed: mobile.isBusy
                      ? null
                      : () => paused != null || pending.isNotEmpty
                          ? mobile.syncAll()
                          : mobile.refresh(),
                ),
              ),
              if (paused != null) ...[
                const SizedBox(width: AppSpacing.md),
                AppButton(
                  label: 'Start over',
                  variant: AppButtonVariant.ghost,
                  size: AppButtonSize.small,
                  onPressed: mobile.isBusy ? null : mobile.forgetPausedRun,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// What is left of a sync that stopped part-way.
///
/// Worth its own panel because the fear it answers is specific: closing the app
/// during a long transfer *looks* like it threw the work away. Naming both
/// halves — what arrived and what is left — is what makes it obvious that
/// nothing has to be done twice.
class _PausedRun extends StatelessWidget {
  const _PausedRun({required this.mobile, required this.run});

  final MobileController mobile;
  final SyncRun run;

  @override
  Widget build(BuildContext context) {
    final done = run.completed;
    final total = run.total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.pause_circle_outline_rounded,
                size: 20, color: AppColors.accent),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text('Sync paused', style: AppText.titleLg),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '$done of ${pluralize(total, 'song')} arrived and stayed. The rest '
          'picks up from where it stopped — nothing is downloaded twice.',
          style: AppText.bodySm,
        ),
        const SizedBox(height: AppSpacing.lg),
        AppProgressBar(value: total == 0 ? null : done / total, height: 6),
      ],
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
