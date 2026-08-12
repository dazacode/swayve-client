import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/models/sync_status.dart';
import '../../mobile/mobile_controller.dart';
import 'mobile_sync_screen.dart';

/// The phone's one piece of persistent sync UI.
///
/// Sync should stay out of the way of listening, so the whole subsystem is
/// represented by this chip in the header. Tapping it opens the details.
class SyncStatusChip extends StatelessWidget {
  const SyncStatusChip({super.key});

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final (label, icon, color, spinning) = _describe(mobile);

    return GestureDetector(
      onTap: () => Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(builder: (_) => const MobileSyncScreen()),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: AppRadius.allPill,
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (spinning)
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation(color),
                ),
              )
            else
              Icon(icon, size: 14, color: color),
            const SizedBox(width: AppSpacing.sm),
            Text(
              label,
              style: AppText.caption.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  (String, IconData, Color, bool) _describe(MobileController mobile) {
    if (!mobile.isPaired) {
      return ('Connect', Icons.add_link_rounded, AppColors.accent, false);
    }

    final sync = mobile.syncStatus;
    if (sync.phase == SyncPhase.downloading) {
      return (
        '${sync.completed}/${sync.total}',
        Icons.sync_rounded,
        AppColors.accent,
        true,
      );
    }
    if (sync.phase == SyncPhase.checking) {
      return ('Checking', Icons.sync_rounded, AppColors.accent, true);
    }

    switch (mobile.link) {
      case LinkState.searching:
        return ('Looking…', Icons.wifi_find_rounded, AppColors.textSecondary, true);
      case LinkState.offline:
        return ('Offline', Icons.cloud_off_rounded, AppColors.textTertiary, false);
      case LinkState.unpaired:
        return ('Connect', Icons.add_link_rounded, AppColors.accent, false);
      case LinkState.incompatible:
        return (
          'Update needed',
          Icons.system_update_alt_rounded,
          AppColors.warning,
          false,
        );
      case LinkState.connected:
        if (mobile.pendingCount > 0) {
          return (
            '${mobile.pendingCount} new',
            Icons.arrow_circle_down_rounded,
            AppColors.accent,
            false,
          );
        }
        return ('Synced', Icons.check_rounded, AppColors.success, false);
    }
  }
}
