import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/theme/tokens.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import '../../desktop/desktop_controller.dart';

/// The computer's sync surface: how to pair a phone, and which phones are
/// already paired.
class DesktopSyncScreen extends StatelessWidget {
  const DesktopSyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();

    return AppPage(
      title: 'Sync',
      subtitle: 'Share this library with your phone over Wi‑Fi',
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          _ServerCard(desktop: desktop, trackCount: library.trackCount),
          const SizedBox(height: AppSpacing.lg),
          if (desktop.pairingSession != null) ...[
            _PairingCard(desktop: desktop),
            const SizedBox(height: AppSpacing.lg),
          ],
          _PairedDevicesCard(desktop: desktop),
          const SizedBox(height: AppSpacing.lg),
          _LibraryStatusCard(desktop: desktop, library: library),
        ],
      ),
    );
  }
}

class _ServerCard extends StatelessWidget {
  const _ServerCard({required this.desktop, required this.trackCount});

  final DesktopController desktop;
  final int trackCount;

  @override
  Widget build(BuildContext context) {
    final running = desktop.isServerRunning;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: running
                      ? AppColors.success.withValues(alpha: 0.14)
                      : AppColors.danger.withValues(alpha: 0.14),
                  borderRadius: AppRadius.allMd,
                ),
                child: Icon(
                  running ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
                  color: running ? AppColors.success : AppColors.danger,
                  size: 22,
                ),
              ),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(desktop.identity.name, style: AppText.titleLg),
                    const SizedBox(height: 2),
                    Text(
                      running
                          ? 'Ready to sync · ${pluralize(trackCount, 'song')}'
                          : 'Not sharing',
                      style: AppText.bodySm,
                    ),
                  ],
                ),
              ),
              if (running)
                AppButton(
                  label: desktop.pairingSession == null
                      ? 'Pair phone'
                      : 'New code',
                  icon: Icons.qr_code_rounded,
                  onPressed: desktop.beginPairing,
                )
              else
                AppButton(
                  label: 'Retry',
                  icon: Icons.refresh_rounded,
                  onPressed: desktop.startServer,
                ),
            ],
          ),
          if (desktop.serverError != null) ...[
            const SizedBox(height: AppSpacing.lg),
            _Banner(
              tone: EmptyStateTone.error,
              message: desktop.serverError!,
            ),
          ],
          if (running) ...[
            const SizedBox(height: AppSpacing.lg),
            const Divider(),
            const SizedBox(height: AppSpacing.sm),
            InfoRow(
              label: 'Address',
              value: desktop.primaryAddress == null
                  ? 'Unavailable'
                  : '${desktop.primaryAddress}:${desktop.serverPort}',
            ),
            InfoRow(
              label: 'Library version',
              value: '${desktop.libraryVersion}',
            ),
            if (desktop.addresses.length > 1)
              InfoRow(
                label: 'Other addresses',
                value: desktop.addresses.skip(1).join(', '),
              ),
          ],
        ],
      ),
    );
  }
}

class _PairingCard extends StatelessWidget {
  const _PairingCard({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final session = desktop.pairingSession;
    final payload = desktop.pairingPayload;

    if (session == null) return const SizedBox.shrink();

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Pair your phone',
            subtitle: 'Open Music Sync on your phone and scan this code',
          ),
          const SizedBox(height: AppSpacing.xl),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (payload != null)
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: AppRadius.allMd,
                  ),
                  child: QrImageView(
                    data: payload.encode(),
                    size: 190,
                    backgroundColor: Colors.white,
                    padding: EdgeInsets.zero,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                  ),
                )
              else
                Container(
                  width: 214,
                  height: 214,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceHigh,
                    borderRadius: AppRadius.allMd,
                  ),
                  alignment: Alignment.center,
                  child: const Padding(
                    padding: EdgeInsets.all(AppSpacing.lg),
                    child: Text(
                      'No network address available.\nConnect this computer to '
                      'your Wi‑Fi to pair.',
                      textAlign: TextAlign.center,
                      style: AppText.bodySm,
                    ),
                  ),
                ),
              const SizedBox(width: AppSpacing.xl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Or type it in manually', style: AppText.titleSm),
                    const SizedBox(height: AppSpacing.md),
                    InfoRow(
                      label: 'Address',
                      value: payload == null
                          ? '—'
                          : '${payload.host}:${payload.port}',
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    const Text('Pairing code', style: AppText.caption),
                    const SizedBox(height: AppSpacing.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                        vertical: AppSpacing.md,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceHigh,
                        borderRadius: AppRadius.allMd,
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Text(
                        session.code.split('').join(' '),
                        style: AppText.titleLg.copyWith(
                          letterSpacing: 3,
                          fontFeatures: const [],
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Row(
                      children: [
                        const Icon(Icons.timer_outlined,
                            size: 15, color: AppColors.textTertiary),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          'Expires in ${formatDuration(session.remaining)}',
                          style: AppText.caption,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    AppButton(
                      label: 'Cancel',
                      variant: AppButtonVariant.ghost,
                      size: AppButtonSize.small,
                      onPressed: desktop.cancelPairing,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PairedDevicesCard extends StatelessWidget {
  const _PairedDevicesCard({required this.desktop});

  final DesktopController desktop;

  @override
  Widget build(BuildContext context) {
    final devices = desktop.pairedDevices;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(title: 'Paired devices'),
          const SizedBox(height: AppSpacing.lg),
          if (devices.isEmpty)
            Text(
              'No phones paired yet. Choose "Pair phone" above to add one.',
              style: AppText.bodySm,
            )
          else
            for (final device in devices)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Row(
                  children: [
                    const Icon(Icons.smartphone_rounded,
                        size: 20, color: AppColors.textSecondary),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(device.name, style: AppText.titleSm),
                          Text(
                            device.lastSeen == null
                                ? 'Paired ${formatRelativeTime(device.pairedAt)}'
                                : 'Last seen ${formatRelativeTime(device.lastSeen!)}',
                            style: AppText.caption,
                          ),
                        ],
                      ),
                    ),
                    AppButton(
                      label: 'Forget',
                      variant: AppButtonVariant.danger,
                      size: AppButtonSize.small,
                      onPressed: () => desktop.forgetDevice(device.id),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

class _LibraryStatusCard extends StatelessWidget {
  const _LibraryStatusCard({required this.desktop, required this.library});

  final DesktopController desktop;
  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: 'Library',
            actionLabel: desktop.isScanning ? null : 'Rescan',
            onAction: desktop.isScanning ? null : desktop.rescan,
          ),
          const SizedBox(height: AppSpacing.lg),
          InfoRow(
            label: 'Folder',
            value: desktop.musicFolder ?? 'Not selected',
          ),
          InfoRow(label: 'Songs', value: '${library.trackCount}'),
          InfoRow(
            label: 'Watching for changes',
            value: desktop.isWatching ? 'Yes' : 'No',
          ),
          if (desktop.lastScanAt != null)
            InfoRow(
              label: 'Last scan',
              value: formatRelativeTime(desktop.lastScanAt!),
            ),
          if (desktop.isScanning) ...[
            const SizedBox(height: AppSpacing.lg),
            AppProgressBar(value: desktop.scanProgress?.fraction),
            const SizedBox(height: AppSpacing.sm),
            Text(
              desktop.scanProgress == null
                  ? 'Scanning…'
                  : 'Scanned ${desktop.scanProgress!.processed} of '
                      '${desktop.scanProgress!.total}',
              style: AppText.caption,
            ),
          ],
          if (desktop.issues.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            _Banner(
              tone: EmptyStateTone.warning,
              message: '${pluralize(desktop.issues.length, 'file')} could not '
                  'be imported. ${desktop.issues.first.reason}',
            ),
          ],
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.tone, required this.message});

  final EmptyStateTone tone;
  final String message;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      EmptyStateTone.error => AppColors.danger,
      EmptyStateTone.warning => AppColors.warning,
      EmptyStateTone.neutral => AppColors.textSecondary,
    };

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: AppRadius.allMd,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 17, color: color),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(message, style: AppText.bodySm)),
        ],
      ),
    );
  }
}
