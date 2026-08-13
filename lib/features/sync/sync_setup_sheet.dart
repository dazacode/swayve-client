/// The one question worth asking a phone the moment it is paired.
///
/// Pairing used to end by silently downloading the entire library. On a real
/// collection that is tens of minutes and several gigabytes decided by nobody,
/// and the settings that would have changed it — quality, a size limit, whether
/// to sync at all without being asked — live two screens away in a menu that a
/// person who has just scanned a QR code has no reason to have found yet.
///
/// So it is asked here, once, while the subject is obviously relevant, with the
/// actual numbers of the actual library in front of them. Everything on this
/// sheet also exists in Downloads, and nothing here is a decision that cannot be
/// changed later.
///
/// Two answers come out of it and neither is a refusal of the other. Taking the
/// whole library is one way to own a copy of your music; choosing what goes on
/// a phone that also holds photographs and messages is the other, and it is the
/// one every streaming app makes hardest. It ends by turning off the syncing
/// that would have quietly undone it, and by putting someone where they can act
/// on it.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/audio/sync_profile.dart';
import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import '../../mobile/mobile_controller.dart';
import '../../mobile/storage/storage_manager.dart';
import 'manual_download_intro.dart';

/// The two ways this can end, and they are genuinely two.
///
/// The caller needs to know which one happened, because only one of them leaves
/// something to be done: a phone that asked for everything is already busy, and
/// a phone that will pick its own songs has to be shown where and how.
enum SyncSetupChoice { downloadEverything, chooseManually }

/// Presents the setup sheet and starts whatever was chosen.
///
/// Safe to call whenever a pairing has just succeeded; it reads the library
/// first so the sizes it quotes are the real ones. Resolves to null when the
/// sheet was dragged away without an answer, which is not an answer — the
/// question is asked again on the next pairing.
Future<SyncSetupChoice?> showSyncSetupSheet(BuildContext context) async {
  final mobile = context.read<MobileController>();

  // The library has to be known before it can be described. Metadata only —
  // no audio moves until this sheet says so, which is the point of it.
  final pending = mobile.refresh();

  return showModalBottomSheet<SyncSetupChoice>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.topXl),
    builder: (sheetContext) => _SyncSetupSheet(loading: pending),
  );
}

class _SyncSetupSheet extends StatefulWidget {
  const _SyncSetupSheet({required this.loading});

  /// The library read that was started before the sheet opened.
  final Future<void> loading;

  @override
  State<_SyncSetupSheet> createState() => _SyncSetupSheetState();
}

class _SyncSetupSheetState extends State<_SyncSetupSheet> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    widget.loading.whenComplete(() {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final pending = mobile.plan?.missing ?? const <Track>[];
    final profile = mobile.downloadProfile;
    final projected = _projectedBytes(pending, profile);

    // Three states, not two: the library is still being read, the computer
    // never said what it has, or the numbers are real. Only the last of them
    // can put a size on either choice, and neither choice needs one to be made.
    final counted = _ready && mobile.plan != null;
    final everythingDetail = counted
        ? 'All ${pluralize(pending.length, 'song')} come over at '
            '${profile.label}, about ${formatBytes(projected)}. It can be '
            'stopped part-way, and whatever has arrived stays.'
        : _ready
            ? 'Your whole library comes over at ${profile.label} as soon as '
                'your computer answers.'
            : 'Working out how much there is to bring over…';
    final chooseDetail = counted
        ? 'Nothing is downloaded now. All '
            '${pluralize(pending.length, 'song')} still appear in your '
            'library, and you bring them over a song or an album at a time.'
        : 'Nothing is downloaded now. Your library still lists every song on '
            'your computer, and you bring them over a song or an album at a '
            'time.';

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.xxl,
        ),
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.border,
                borderRadius: AppRadius.allPill,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            'How should this phone sync?',
            style: AppText.headline,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            _summary(
              ready: _ready,
              planKnown: mobile.plan != null,
              count: pending.length,
              bytes: projected,
            ),
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.xl),
          _QualitySection(
            profile: profile,
            tracks: pending.isEmpty ? library.tracks : pending,
            onChanged: mobile.setDownloadProfile,
          ),
          const SizedBox(height: AppSpacing.lg),
          _LimitSection(mobile: mobile),
          const SizedBox(height: AppSpacing.lg),
          AppCard(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: AdaptiveSwitchRow(
              title: 'Keep it up to date on its own',
              subtitle: 'New music added on your computer arrives whenever this '
                  'app is open near it. Off means nothing downloads until you '
                  'ask.',
              value: mobile.autoSync,
              onChanged: mobile.setAutoSync,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          // Two options, weighted the same, because they are the same size of
          // decision. The old shape — a filled button over an apologetic "not
          // now" link — asked the question and answered it in the same breath,
          // and picking your own music is not a refusal to sync.
          if (counted && pending.isEmpty)
            AppButton(
              label: 'Done',
              expand: true,
              onPressed: () => _finish(context, null),
            )
          else ...[
            _ChoiceCard(
              icon: Icons.download_rounded,
              title: 'Download everything now',
              detail: everythingDetail,
              onTap: _ready
                  ? () => _finish(context, SyncSetupChoice.downloadEverything)
                  : null,
            ),
            const SizedBox(height: AppSpacing.md),
            _ChoiceCard(
              icon: Icons.touch_app_rounded,
              title: 'Let me choose what to sync',
              detail: chooseDetail,
              // The consequence stated rather than performed. Leaving "keep it
              // up to date on its own" switched on would contradict the choice
              // within a minute of it being made: the next time the app opened
              // near the computer it would quietly fetch the whole library
              // anyway, which is the thing that was just declined.
              note: 'Keeping up to date on its own switches off with this, so '
                  'nothing arrives unasked. Downloads can turn it back on.',
              onTap: () => _finish(context, SyncSetupChoice.chooseManually),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Text(
            'All of this lives in Downloads afterwards, and a sync can be '
            'stopped at any time without losing what has already arrived.',
            style: AppText.caption,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// Records the answer and acts on it, then gets out of the way.
  ///
  /// A null [choice] is the case where there was nothing to decide — the phone
  /// already holds everything the computer has — so the question is marked as
  /// asked and nothing else happens.
  void _finish(BuildContext context, SyncSetupChoice? choice) {
    final mobile = context.read<MobileController>();
    mobile.markSyncSetupDone();

    if (choice == SyncSetupChoice.chooseManually) {
      mobile.setAutoSync(false);
      ManualDownloadIntro.owe(context.read<AppDatabase>());
    }

    Navigator.of(context).pop(choice);
    if (choice == SyncSetupChoice.downloadEverything) mobile.syncAll();
  }

  static String _summary({
    required bool ready,
    required bool planKnown,
    required int count,
    required int bytes,
  }) {
    if (!ready) return 'Reading your library…';
    // "Nothing to bring over" and "we never found out" both leave the same
    // empty list, and only one of them is good news. Saying the phone already
    // holds everything when the computer simply went quiet would be the sheet's
    // one outright untruth.
    if (!planKnown) {
      return 'Your computer went quiet before it could say what it has. The '
          'answers below still hold, and take effect as soon as the two find '
          'each other again.';
    }
    if (count == 0) {
      return 'Everything on your computer is already on this phone.';
    }
    return '${pluralize(count, 'song')} to bring over, about '
        '${formatBytes(bytes)} at the quality below.';
  }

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

/// One of the two ways this can end: a heading, what actually happens, and —
/// where there is one — the setting the choice carries with it.
class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
    this.note,
  });

  final IconData icon;
  final String title;
  final String detail;
  final String? note;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      color: AppColors.surfaceHigh,
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.accentWash,
              borderRadius: AppRadius.allMd,
            ),
            child: Icon(
              icon,
              size: 19,
              color: enabled ? AppColors.accent : AppColors.textTertiary,
            ),
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppText.titleMd.copyWith(
                    color: enabled
                        ? AppColors.textPrimary
                        : AppColors.textTertiary,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(detail, style: AppText.bodySm),
                if (note != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(note!, style: AppText.caption),
                ],
              ],
            ),
          ),
          // The same marker the pairing screen puts on a computer you can
          // choose. Two panels of prose with nothing on them would read as
          // things to consider rather than things to press.
          const SizedBox(width: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Icon(
              AppIcons.forward,
              size: 20,
              color: enabled ? AppColors.textSecondary : AppColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Quality, quoted in the size it would make *this* library.
class _QualitySection extends StatelessWidget {
  const _QualitySection({
    required this.profile,
    required this.tracks,
    required this.onChanged,
  });

  final SyncProfile profile;
  final List<Track> tracks;
  final ValueChanged<SyncProfile> onChanged;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Quality',
            subtitle: 'Your computer keeps the originals either way.',
          ),
          const SizedBox(height: AppSpacing.md),
          for (final option in SyncProfile.values)
            _ProfileRow(
              profile: option,
              selected: option.id == profile.id,
              projected: _SyncSetupSheetState._projectedBytes(tracks, option),
              onTap: () => onChanged(option),
            ),
        ],
      ),
    );
  }
}

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    required this.profile,
    required this.selected,
    required this.projected,
    required this.onTap,
  });

  final SyncProfile profile;
  final bool selected;
  final int projected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.allMd,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 20,
                color: selected ? AppColors.accent : AppColors.textTertiary,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(profile.label, style: AppText.titleSm)),
                      const SizedBox(width: AppSpacing.md),
                      Text(
                        '≈ ${formatBytes(projected)}',
                        style: AppText.label.copyWith(
                          color: selected
                              ? AppColors.accent
                              : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(profile.summary, style: AppText.caption),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The storage ceiling, set here rather than found later.
class _LimitSection extends StatelessWidget {
  const _LimitSection({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final budget = mobile.storage.budget;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Storage limit',
            subtitle: 'The most of this phone the music may ever use.',
          ),
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _LimitChip(
                label: 'No limit',
                selected: budget == null,
                onTap: () => mobile.setStorageBudget(null),
              ),
              for (final choice in StorageManager.budgetChoices)
                _LimitChip(
                  label: formatBytes(choice),
                  selected: budget == choice,
                  onTap: () => mobile.setStorageBudget(choice),
                ),
            ],
          ),
          if (budget != null) ...[
            const Divider(height: AppSpacing.xl, color: AppColors.border),
            AdaptiveSwitchRow(
              title: 'Make room automatically',
              subtitle: 'When a sync would go over, the songs played longest '
                  'ago come off first. Off means it stops and tells you '
                  'instead.',
              value: mobile.storage.autoFree,
              onChanged: mobile.setAutoFreeSpace,
            ),
          ],
        ],
      ),
    );
  }
}

class _LimitChip extends StatelessWidget {
  const _LimitChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentWash : AppColors.surfaceHigh,
          borderRadius: AppRadius.allPill,
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Text(
          label,
          style: AppText.label.copyWith(
            color: selected ? AppColors.accent : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}
