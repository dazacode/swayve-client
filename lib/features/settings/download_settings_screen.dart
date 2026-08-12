import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/audio/sync_profile.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import '../../mobile/mobile_controller.dart';
import '../../mobile/storage/storage_manager.dart';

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
      backgroundColor: AppColors.canvas,
      body: AppPage(
        title: 'Downloads',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        body: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: const [
            _QualityCard(),
            SizedBox(height: AppSpacing.lg),
            _StorageCard(),
            SizedBox(height: AppSpacing.lg),
            _RequoteCard(),
          ],
        ),
      ),
    );
  }
}

class _QualityCard extends StatelessWidget {
  const _QualityCard();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final current = mobile.downloadProfile;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Download quality',
            subtitle: 'What arrives on this phone. Your computer keeps the '
                'originals either way.',
          ),
          const SizedBox(height: AppSpacing.md),
          for (final profile in SyncProfile.values) ...[
            _ProfileOption(
              profile: profile,
              selected: profile.id == current.id,
              projected: _projectedBytes(library.tracks, profile),
              onSelected: () => mobile.setDownloadProfile(profile),
            ),
            if (profile != SyncProfile.values.last)
              const Divider(height: 1, color: AppColors.border),
          ],
          const SizedBox(height: AppSpacing.md),
          Text(
            'Sizes are estimates for the whole library, worked out song by '
            'song rather than from an average.',
            style: AppText.caption,
          ),
        ],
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

class _ProfileOption extends StatelessWidget {
  const _ProfileOption({
    required this.profile,
    required this.selected,
    required this.projected,
    required this.onSelected,
  });

  final SyncProfile profile;
  final bool selected;
  final int projected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onSelected,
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
                      Expanded(
                        child: Text(profile.label, style: AppText.titleSm),
                      ),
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
                  if (profile.mayCompressTwice) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Songs that were already MP3 or AAC go through a second '
                      'encoder at this setting. Most people cannot hear it; '
                      'this app will still tell you it happened.',
                      style: AppText.caption.copyWith(
                        color: AppColors.textTertiary,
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
}

class _StorageCard extends StatelessWidget {
  const _StorageCard();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final storage = mobile.storage;
    final budget = storage.budget;
    final used = library.storageUsedBytes;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Storage limit',
            subtitle: 'How much of this phone the music may use.',
          ),
          const SizedBox(height: AppSpacing.lg),
          if (budget != null) ...[
            AppProgressBar(
              value: storage.fractionUsed,
              height: 6,
              color: storage.isOverBudget ? AppColors.danger : AppColors.accent,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '${formatBytes(used)} of ${formatBytes(budget)} used'
              '${storage.isOverBudget ? ' — over the limit' : ''}',
              style: AppText.caption,
            ),
            const SizedBox(height: AppSpacing.lg),
          ] else ...[
            InfoRow(label: 'Music on this phone', value: formatBytes(used)),
            const SizedBox(height: AppSpacing.sm),
          ],
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _BudgetChip(
                label: 'No limit',
                selected: budget == null,
                onTap: () => mobile.setStorageBudget(null),
              ),
              for (final choice in StorageManager.budgetChoices)
                _BudgetChip(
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
              subtitle: 'When a sync would go over the limit, remove the songs '
                  'played longest ago until it fits. Off means a sync that '
                  'would not fit stops and says so instead.',
              value: storage.autoFree,
              onChanged: mobile.setAutoFreeSpace,
            ),
            const SizedBox(height: AppSpacing.lg),
            _FreeUpRow(),
          ],
        ],
      ),
    );
  }
}

/// Shows what a clean-up would remove, before removing it.
class _FreeUpRow extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final plan = mobile.storage.planEviction();

    if (plan.isEmpty) {
      return Text(
        'Nothing needs removing — the downloads fit inside the limit.',
        style: AppText.caption,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${pluralize(plan.tracks.length, 'song')} would be removed to get '
          'back under the limit, freeing ${formatBytes(plan.bytes)}. They stay '
          'in your library and can be downloaded again.',
          style: AppText.caption,
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          label: 'Free up ${formatBytes(plan.bytes)}',
          icon: Icons.cleaning_services_rounded,
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.small,
          onPressed: () => _confirm(context, mobile, plan.tracks.length),
        ),
      ],
    );
  }

  Future<void> _confirm(
    BuildContext context,
    MobileController mobile,
    int count,
  ) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Remove ${pluralize(count, 'song')}?',
      message: 'The ones played longest ago are removed from this phone. '
          'Nothing is deleted from your computer, and you can download them '
          'again at any time.',
      confirmLabel: 'Remove',
      isDestructive: true,
    );
    if (!confirmed) return;

    final freed = await mobile.freeUpSpace();
    if (!context.mounted) return;
    showAppMessage(context, '${formatBytes(freed)} freed.');
  }
}

/// The offer to fetch again at a newly chosen quality.
///
/// Only ever an offer. Changing a setting must not start an hour of transfers
/// on its own, and the copies already on the phone play perfectly well.
class _RequoteCard extends StatelessWidget {
  const _RequoteCard();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final stale = mobile.atOtherQuality;
    if (stale.isEmpty) return const SizedBox.shrink();

    final profile = mobile.downloadProfile;
    final currentBytes =
        stale.fold<int>(0, (total, track) => total + track.heldSize);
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

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: 'Downloaded at another quality',
            subtitle: '${pluralize(stale.length, 'song')} on this phone came '
                'over at a different setting.',
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            difference > 0
                ? 'Fetching them again at ${profile.label} would free about '
                    '${formatBytes(difference)}.'
                : 'Fetching them again at ${profile.label} would use about '
                    '${formatBytes(-difference)} more.',
            style: AppText.bodySm,
          ),
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            label: 'Download again at ${profile.label}',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            size: AppButtonSize.small,
            busy: mobile.isBusy,
            onPressed: mobile.isBusy
                ? null
                : () => mobile.redownloadAtCurrentQuality(),
          ),
        ],
      ),
    );
  }
}

class _BudgetChip extends StatelessWidget {
  const _BudgetChip({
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
