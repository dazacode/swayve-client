import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/audio/sync_profile.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../../mobile/storage/storage_manager.dart';
// For [confirmRemoveDownloads] — the app's one removal confirmation.
import '../library/track_list_view.dart';
import 'settings_kit.dart';

/// How much of the library comes to this phone, and how much room it may take.
///
/// The two settings on this screen are the same question asked twice — how big
/// should the music be — so they belong on one page where the answers can be
/// read against each other. Choosing a quality shows what the whole library
/// would weigh at it, measured from the songs actually in it rather than from
/// an average someone made up.
class DownloadSettingsScreen extends StatelessWidget {
  const DownloadSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: 'Downloads',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        slivers: [
          SettingsList.sliver(
            children: const [
              _OverviewSection(),
              _QualitySection(),
              _StorageSection(),
              _RequoteSection(),
              _RemoveDownloadsSection(),
            ],
          ),
        ],
      ),
    );
  }
}

/// The numbers that answer "how much of my library is actually here" before
/// the sections below get into quality and limits.
///
/// Moved from the settings root, which used to show this on its own under a
/// "Storage" heading — one more scroll away from the controls that change any
/// of it. Folding it in here means it now also shows up wherever else the app
/// already links to this screen (album and library detail, home, the sync
/// status chip), which is a bonus rather than a design decision this screen
/// made on its own.
class _OverviewSection extends StatelessWidget {
  const _OverviewSection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final storage = mobile.storage;
    final budget = storage.budget;

    return SettingsSection(
      title: 'Storage',
      rows: [
        SettingsRow(
          label: 'Downloaded songs',
          value: pluralize(library.downloadedCount, 'song'),
        ),
        SettingsRow(
          label: 'Space used',
          value: formatBytes(library.storageUsedBytes),
          mono: true,
        ),
        if (budget != null)
          SettingsRow(
            label: 'Limit',
            value: formatBytes(budget),
            mono: true,
            valueColor: storage.isOverBudget ? context.music.negative : null,
          ),
        SettingsRow(
          label: 'In library',
          value: pluralize(library.trackCount, 'song'),
        ),
      ],
      footer: budget == null
          ? null
          : ProgressLine(
              value: storage.fractionUsed,
              height: AppSpace.xxs,
              color: storage.isOverBudget
                  ? context.music.negative
                  : context.music.accent,
            ),
    );
  }
}

class _QualitySection extends StatelessWidget {
  const _QualitySection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final current = mobile.downloadProfile;

    // Named where the phone knows a name. A converted copy is only a reassuring
    // thing to hear about if it is obvious the original survived somewhere, and
    // "your computer" is a guess about ownership this product no longer makes —
    // the machine holding the master may be somebody else's (§9).
    final origin = mobile.server?.name ?? 'The library it came from';

    return SettingsSection(
      title: 'Download quality',
      header: SettingsNote(
        'What arrives on this phone. $origin keeps the originals either way.',
      ),
      rows: [
        for (final profile in SyncProfile.values)
          SettingsOptionRow(
            title: profile.label,
            selected: profile.id == current.id,
            // The whole library, as the footer below promises — including the
            // songs the phone is not currently listing, since those are exactly
            // the ones this estimate is about fetching.
            value:
                '≈ ${formatBytes(_projectedBytes(library.allTracks, profile))}',
            summary: profile.summary,
            note: profile.mayCompressTwice
                ? 'Songs that were already MP3 or AAC go through a second '
                      'encoder at this setting. Most people cannot hear it; this '
                      'app will still tell you it happened.'
                : null,
            onTap: () => mobile.setDownloadProfile(profile),
          ),
      ],
      footer: const SettingsNote(
        'Sizes are estimates for the whole library, worked out song by song '
        'rather than from an average.',
        quiet: true,
      ),
    );
  }

  /// What the entire library would occupy at [profile].
  static int _projectedBytes(List<Track> tracks, SyncProfile profile) {
    return tracks.fold<int>(
      0,
      (total, track) =>
          total +
          profile.estimateBytes(
            source: track.spec,
            duration: track.duration,
            sourceBytes: track.fileSize,
          ),
    );
  }
}

class _StorageSection extends StatelessWidget {
  const _StorageSection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final storage = mobile.storage;
    final budget = storage.budget;
    final used = library.storageUsedBytes;

    return SettingsSection(
      title: 'Storage limit',
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote('How much of this phone the music may use.'),
          if (budget != null) ...[
            const SizedBox(height: AppSpace.md),
            ProgressLine(
              value: storage.fractionUsed,
              height: 4,
              color: storage.isOverBudget
                  ? context.music.negative
                  : context.music.accent,
            ),
            const SizedBox(height: AppSpace.xs),
            SettingsNote(
              '${formatBytes(used)} of ${formatBytes(budget)} used'
              '${storage.isOverBudget ? ' — over the limit' : ''}',
              quiet: true,
              color: storage.isOverBudget ? context.music.negative : null,
            ),
          ],
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              SettingsChip(
                label: 'No limit',
                selected: budget == null,
                onTap: () => mobile.setStorageBudget(null),
              ),
              for (final choice in StorageManager.budgetChoices)
                SettingsChip(
                  label: formatBytes(choice),
                  selected: budget == choice,
                  mono: true,
                  onTap: () => mobile.setStorageBudget(choice),
                ),
            ],
          ),
        ],
      ),
      rows: [
        if (budget == null)
          SettingsRow(
            label: 'Music on this phone',
            value: formatBytes(used),
            mono: true,
          )
        else
          SettingsSwitchRow(
            title: 'Make room automatically',
            subtitle:
                'When a sync would go over the limit, remove the songs '
                'played longest ago until it fits. Off means a sync that would '
                'not fit stops and says so instead.',
            value: storage.autoFree,
            onChanged: mobile.setAutoFreeSpace,
          ),
      ],
      footer: budget == null ? null : const _FreeUpBlock(),
    );
  }
}

/// Shows what a clean-up would remove, before removing it.
class _FreeUpBlock extends StatelessWidget {
  const _FreeUpBlock();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final plan = mobile.storage.planEviction();

    if (plan.isEmpty) {
      return const SettingsNote(
        'Nothing needs removing — the downloads fit inside the limit.',
        quiet: true,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsNote(
          '${pluralize(plan.tracks.length, 'song')} would be removed to get '
          'back under the limit, freeing ${formatBytes(plan.bytes)}. They stay '
          'in your library.',
        ),
        const SizedBox(height: AppSpace.md),
        SettingsActions([
          SettingsAction(
            label: 'Free up ${formatBytes(plan.bytes)}',
            onPressed: () => _confirm(context, mobile, plan.tracks),
          ),
        ]),
      ],
    );
  }

  /// Clears the least recently played downloads, through the app's one removal
  /// confirmation.
  ///
  /// This used to write its own, and its own promised that everything here
  /// "can be downloaded again at any time" — which is true of a library on the
  /// same Wi‑Fi and false of one that is asleep, whose access has lapsed, or
  /// which lends without giving. An eviction picks by *when a song was last
  /// played*, and the songs nobody has played for months are disproportionately
  /// the ones from a library nobody has been near for months, so this is the
  /// flow most likely to quietly strand something.
  ///
  /// The plan's own track list is handed over rather than a count, which is
  /// what lets the shared confirmation say how many of them could not be
  /// fetched back. [MobileController.freeUpSpace] still performs the removal —
  /// it re-plans against the budget, which is the operation this screen is
  /// about — and answers with the same bytes.
  Future<void> _confirm(
    BuildContext context,
    MobileController mobile,
    List<Track> going,
  ) async {
    await confirmRemoveDownloads(
      context,
      remote: mobile.remote,
      tracks: going,
      title: 'Remove ${pluralize(going.length, 'song')}?',
      confirmLabel: 'Remove',
      remove: mobile.freeUpSpace,
    );
  }
}

/// The offer to fetch again at a newly chosen quality.
///
/// Only ever an offer. Changing a setting must not start an hour of transfers
/// on its own, and the copies already on the phone play perfectly well.
class _RequoteSection extends StatelessWidget {
  const _RequoteSection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final stale = mobile.atOtherQuality;
    if (stale.isEmpty) return const SizedBox.shrink();

    final profile = mobile.downloadProfile;
    final currentBytes = stale.fold<int>(
      0,
      (total, track) => total + track.heldSize,
    );
    final projected = stale.fold<int>(
      0,
      (total, track) =>
          total +
          profile.estimateBytes(
            source: track.spec,
            duration: track.duration,
            sourceBytes: track.fileSize,
          ),
    );
    final difference = currentBytes - projected;

    return SettingsSection(
      title: 'Downloaded at another quality',
      rows: [
        SettingsRow(
          label: 'Came over at a different setting',
          value: pluralize(stale.length, 'song'),
        ),
        SettingsRow(
          label: difference > 0
              ? 'Fetching again would free'
              : 'Fetching again would use',
          value: formatBytes(difference.abs()),
          mono: true,
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(
            'Roughly, and at ${profile.label}. Nothing moves until you ask.',
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Download again at ${profile.label}',
              busy: mobile.isBusy,
              onPressed: mobile.isBusy
                  ? null
                  : () => mobile.redownloadAtCurrentQuality(),
            ),
          ]),
        ],
      ),
    );
  }
}

/// The one destructive thing on this screen: clearing every download.
///
/// Moved from the settings root's old "Remove" section, minus the
/// "Disconnect a library" action that used to sit beside it — that one is
/// about pairing, not storage, and now lives on the Library & Sync screen.
class _RemoveDownloadsSection extends StatelessWidget {
  const _RemoveDownloadsSection();

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final downloaded = library.downloadedCount;

    return SettingsSection(
      title: 'Remove',
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'Nothing here touches your libraries. Anything removed can be '
            'downloaded again.',
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Remove all downloads',
              tone: SettingsActionTone.danger,
              onPressed: downloaded == 0
                  ? null
                  : () => _confirmRemoveAll(context),
            ),
          ]),
        ],
      ),
    );
  }

  /// Clears every download, through the app's one removal confirmation. See
  /// the identical reasoning that used to sit on the old `_RemoveSection`.
  Future<void> _confirmRemoveAll(BuildContext context) async {
    final mobile = context.read<MobileController>();
    final library = context.read<LibraryStore>();

    await confirmRemoveDownloads(
      context,
      remote: mobile.remote,
      tracks: library.downloadedTracks,
      title: 'Remove all downloads?',
      confirmLabel: 'Remove all',
      remove: mobile.removeAllDownloads,
    );
  }
}
