import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/audio/equalizer.dart';
import '../../core/audio/output_route.dart';
import '../../core/services/sound_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import 'equalizer_panel.dart';

/// Sound: what you're listening through, what the file really is, and the
/// equaliser that sits between them.
///
/// The screen is built around one principle — never claim anything that isn't
/// happening. If there's no native effect, the equaliser says so and stays
/// switched off. If the link to your headphones is re-encoding the audio, it
/// says that too, rather than printing "Lossless" over a Bluetooth connection
/// the way streaming apps do.
class SoundSettingsScreen extends StatelessWidget {
  const SoundSettingsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'Sound',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: const [
          _OutputCard(),
          SizedBox(height: AppSpacing.lg),
          _QualityCard(),
          SizedBox(height: AppSpacing.lg),
          _EqualizerCard(),
          SizedBox(height: AppSpacing.lg),
          _SignalPathCard(),
        ],
      ),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: AppColors.canvas, body: page);
  }
}

/// What's connected, and what that connection can carry.
class _OutputCard extends StatelessWidget {
  const _OutputCard();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final route = sound.route;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.accentWash,
                  borderRadius: AppRadius.allMd,
                ),
                child: Icon(
                  _iconFor(route.kind),
                  size: 22,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      route.name,
                      style: AppText.titleMd,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(route.kind.label, style: AppText.caption),
                  ],
                ),
              ),
              // Nothing is claimed about an output that hasn't been identified:
              // calling an unknown device "re-encoded" would be a guess dressed
              // up as a measurement.
              if (route.kind != OutputKind.unknown)
                StatusPill(
                  label: route.kind.canBeBitPerfect ? 'Clean path' : 'Re-encoded',
                  color: route.kind.canBeBitPerfect
                      ? AppColors.success
                      : AppColors.warning,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(route.kind.linkDescription, style: AppText.bodySm),
        ],
      ),
    );
  }

  IconData _iconFor(OutputKind kind) => switch (kind) {
        OutputKind.airPods => Icons.earbuds_rounded,
        OutputKind.bluetooth => Icons.bluetooth_audio_rounded,
        OutputKind.wired => Icons.headphones_rounded,
        OutputKind.usbDac => Icons.usb_rounded,
        OutputKind.wireless => Icons.cast_rounded,
        OutputKind.car => Icons.directions_car_rounded,
        OutputKind.speaker => Icons.speaker_rounded,
        OutputKind.unknown => Icons.volume_up_rounded,
      };
}

/// What the file playing right now actually is.
class _QualityCard extends StatelessWidget {
  const _QualityCard();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final spec = sound.nowPlayingSpec;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Quality',
            subtitle: 'Read from the file itself, not from its extension',
          ),
          const SizedBox(height: AppSpacing.lg),
          if (spec == null || spec.isEmpty) ...[
            Text(
              'Play something to see what it is. Files indexed before this '
              'update fill in their details on the next scan.',
              style: AppText.bodySm,
            ),
            const SizedBox(height: AppSpacing.lg),
          ] else ...[
            Row(
              children: [
                StatusPill(
                  label: spec.tier.shortLabel,
                  color: spec.tier.isLossless
                      ? AppColors.success
                      : AppColors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    spec.detailLine,
                    style: AppText.titleSm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            // Both facts, side by side. A phone showing "AAC 192" over a song
            // whose master is a 24-bit FLAC is telling the truth about itself
            // and only half the truth about the music, and the missing half is
            // the reassuring one.
            if (sound.nowPlayingSource case final source?) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Converted to fit this device. Your computer still has '
                '${source.detailLine}.',
                style: AppText.caption,
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
          ],
          AdaptiveSwitchRow(
            title: 'Match output to the recording',
            subtitle: 'Runs the hardware at the file\'s own sample rate, so a '
                'CD rip is not quietly converted to 48 kHz on the way out.',
            value: sound.matchSampleRate,
            onChanged: sound.setMatchSampleRate,
          ),
          const SizedBox(height: AppSpacing.md),
          InfoRow(
            label: 'Output running at',
            value: sound.engine.hardwareSampleRate == null
                ? 'Not reported'
                : '${(sound.engine.hardwareSampleRate! / 1000).toStringAsFixed(1)} kHz',
            trailing: sound.isRateMatched
                ? const StatusPill(
                    label: 'Matched',
                    color: AppColors.success,
                  )
                : null,
          ),
          Text(
            'A wireless device is free to refuse, so this is what really '
            'happened rather than what was asked for.',
            style: AppText.caption,
          ),
        ],
      ),
    );
  }
}

/// The equaliser.
class _EqualizerCard extends StatelessWidget {
  const _EqualizerCard();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final preset = sound.matchedPreset;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AdaptiveSwitchRow(
            title: 'Equaliser',
            subtitle: sound.hasEngine
                ? 'Ten bands, applied by ${sound.engine.name}.'
                : null,
            value: sound.enabled && sound.hasEngine,
            onChanged: sound.hasEngine ? sound.setEnabled : (_) {},
          ),
          if (!sound.hasEngine) ...[
            const SizedBox(height: AppSpacing.md),
            _Notice(
              icon: Icons.info_outline_rounded,
              message: 'This build has no audio effect for ${_platformName()}, '
                  'so the equaliser would move nothing. The controls stay off '
                  'rather than pretending otherwise.',
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: kEqPresets.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
              itemBuilder: (context, index) {
                final option = kEqPresets[index];
                return _PresetChip(
                  label: option.name,
                  selected: preset?.id == option.id,
                  enabled: sound.isProcessing,
                  onTap: () => sound.selectPreset(option.id),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            height: 32,
            child: Text(
              preset?.description ??
                  'Adjusted by hand. Double-tap a band to zero it.',
              style: AppText.caption,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          EqualizerPanel(
            curve: sound.curve,
            sampleRate: sound.outputSampleRate,
            enabled: sound.isProcessing,
            onChanged: sound.setBandGain,
          ),
          const SizedBox(height: AppSpacing.lg),
          InfoRow(
            label: 'Headroom',
            value: sound.curve.preampDb == 0
                ? 'None needed'
                : '${sound.curve.preampDb.toStringAsFixed(1)} dB',
          ),
          Text(
            'Boosting a band makes peaks louder, so the level in front of the '
            'filters is lowered to match. Without it the loudest moments would '
            'clip, which is a far worse sound than the boost is a better one.',
            style: AppText.caption,
          ),
          const SizedBox(height: AppSpacing.lg),
          AdaptiveSwitchRow(
            title: 'A setting per output',
            subtitle: 'Keeps a separate curve for headphones, AirPods, the car '
                'and the speaker, and switches as you do.',
            value: sound.adaptive,
            onChanged: sound.setAdaptive,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              AppButton(
                label: 'Reset',
                icon: Icons.restart_alt_rounded,
                variant: AppButtonVariant.secondary,
                size: AppButtonSize.small,
                onPressed: sound.isProcessing ? sound.resetCurve : null,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  switch ((sound.adaptive, sound.activeSlot)) {
                    (false, _) => 'One curve, used everywhere.',
                    (true, OutputKind.unknown) =>
                      'Editing the default curve, until an output is known.',
                    (true, final slot) =>
                      'Editing the ${slot.label.toLowerCase()} curve.',
                  },
                  style: AppText.caption,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _platformName() =>
      defaultTargetPlatform == TargetPlatform.windows ? 'Windows' : 'this device';
}

/// The argument, laid out where it can be checked.
class _SignalPathCard extends StatelessWidget {
  const _SignalPathCard();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final path = sound.signalPath;
    final spec = sound.nowPlayingSpec;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(title: 'The path to your ears'),
          const SizedBox(height: AppSpacing.md),
          if (spec == null || spec.isEmpty)
            Text(
              'Nothing playing. This is where the number of times your music '
              'gets compressed on the way out is shown.',
              style: AppText.bodySm,
            )
          else ...[
            _PathRow(
              label: 'Here',
              stages: path.generations,
              highlight: true,
            ),
            const SizedBox(height: AppSpacing.sm),
            _PathRow(
              label: 'A streaming app, same headphones',
              stages: path.streamingGenerations,
              highlight: false,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(path.summary, style: AppText.bodySm),
          ],
          const SizedBox(height: AppSpacing.lg),
          AdaptiveSwitchRow(
            title: 'Pause when headphones disconnect',
            subtitle: 'Stops the album continuing out of the speaker.',
            value: sound.pauseOnUnplug,
            onChanged: sound.setPauseOnUnplug,
          ),
        ],
      ),
    );
  }
}

/// One row of the comparison: how many lossy stages, drawn as pips.
class _PathRow extends StatelessWidget {
  const _PathRow({
    required this.label,
    required this.stages,
    required this.highlight,
  });

  final String label;
  final int stages;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: highlight ? AppText.titleSm : AppText.bodySm,
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Row(
          children: [
            // Three, not two: a phone can hold a file that was compressed when
            // it was made, again when it was converted to fit, and once more
            // by a wireless link. Rare, and the row has to be able to say it.
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(left: AppSpacing.xs),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < stages
                        ? (highlight ? AppColors.warning : AppColors.textTertiary)
                        : AppColors.surfaceHigh,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(width: AppSpacing.md),
        SizedBox(
          width: 92,
          child: Text(
            switch (stages) {
              0 => 'Untouched',
              1 => '1 compression',
              _ => '$stages compressions',
            },
            style: AppText.caption.copyWith(
              color: stages == 0 ? AppColors.success : AppColors.textTertiary,
            ),
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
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
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.surfaceHigh,
        borderRadius: AppRadius.allMd,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: AppColors.textTertiary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(message, style: AppText.caption)),
        ],
      ),
    );
  }
}
