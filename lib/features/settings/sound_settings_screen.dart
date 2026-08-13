import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/audio/equalizer.dart';
import '../../core/audio/output_route.dart';
import '../../core/services/sound_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import 'equalizer_panel.dart';
import 'settings_screen.dart';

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
      body: const SettingsList(
        children: [
          _OutputSection(),
          _QualitySection(),
          _EqualizerSection(),
          _SignalPathSection(),
        ],
      ),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: AppColors.canvas, body: page);
  }
}

/// What's connected, and what that connection can carry.
class _OutputSection extends StatelessWidget {
  const _OutputSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final route = sound.route;

    return SettingsSection(
      title: 'Output',
      rows: [
        SettingsRow(
          label: route.name,
          subtitle: route.kind.label,
          // Nothing is claimed about an output that hasn't been identified:
          // calling an unknown device "re-encoded" would be a guess dressed up
          // as a measurement.
          trailing: route.kind == OutputKind.unknown
              ? null
              : StatusLabel(
                  route.kind.canBeBitPerfect ? 'Clean path' : 'Re-encoded',
                  tone: route.kind.canBeBitPerfect
                      ? StatusTone.positive
                      : StatusTone.caution,
                ),
        ),
      ],
      footer: SettingsNote(route.kind.linkDescription),
    );
  }
}

/// What the file playing right now actually is.
class _QualitySection extends StatelessWidget {
  const _QualitySection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final spec = sound.nowPlayingSpec;
    final playing = spec != null && !spec.isEmpty;
    final hardwareRate = sound.engine.hardwareSampleRate;

    return SettingsSection(
      title: 'Quality',
      rows: [
        if (playing)
          SettingsRow(
            label: 'Playing',
            value: spec.detailLine,
            mono: true,
            // The real component, rather than a pill with the tier's short
            // label stuffed into it: this is what a measured AudioSpec looks
            // like everywhere else in the product.
            trailing: QualityBadge(spec),
          ),
        SettingsSwitchRow(
          title: 'Match output to the recording',
          subtitle: "Runs the hardware at the file's own sample rate, so a CD "
              'rip is not quietly converted to 48 kHz on the way out.',
          value: sound.matchSampleRate,
          onChanged: sound.setMatchSampleRate,
        ),
        SettingsRow(
          label: 'Output running at',
          value: hardwareRate == null
              ? 'Not reported'
              : '${(hardwareRate / 1000).toStringAsFixed(1)} kHz',
          mono: hardwareRate != null,
          trailing: sound.isRateMatched
              ? const StatusLabel('Matched', tone: StatusTone.positive)
              : null,
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!playing)
            const SettingsNote(
              'Play something to see what it is. Files indexed before this '
              'update fill in their details on the next scan.',
            )
          else ...[
            const SettingsNote(
              'Read from the file itself, not from its extension.',
            ),
            // Both facts, side by side. A phone showing "AAC 192" over a song
            // whose master is a 24-bit FLAC is telling the truth about itself
            // and only half the truth about the music, and the missing half is
            // the reassuring one.
            if (sound.nowPlayingSource case final source?) ...[
              const SizedBox(height: AppSpace.xs),
              SettingsNote(
                'Converted to fit this device. Your computer still has '
                '${source.detailLine}.',
                quiet: true,
              ),
            ],
          ],
          const SizedBox(height: AppSpace.xs),
          const SettingsNote(
            'A wireless device is free to refuse, so the rate above is what '
            'really happened rather than what was asked for.',
            quiet: true,
          ),
        ],
      ),
    );
  }
}

/// The equaliser.
class _EqualizerSection extends StatelessWidget {
  const _EqualizerSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final preset = sound.matchedPreset;

    return SettingsSection(
      title: 'Equaliser',
      rows: [
        SettingsSwitchRow(
          title: 'Equaliser',
          subtitle: sound.hasEngine
              ? 'Ten bands, applied by ${sound.engine.name}.'
              : null,
          value: sound.enabled && sound.hasEngine,
          onChanged: sound.hasEngine ? sound.setEnabled : (_) {},
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!sound.hasEngine) ...[
            SettingsNote(
              'This build has no audio effect for ${_platformName()}, so the '
              'equaliser would move nothing. The controls stay off rather than '
              'pretending otherwise.',
            ),
            const SizedBox(height: AppSpace.md),
          ],
          SizedBox(
            height: AppSizes.minTouchTarget,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: kEqPresets.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
              itemBuilder: (context, index) {
                final option = kEqPresets[index];
                return Center(
                  child: SettingsChip(
                    label: option.name,
                    selected: preset?.id == option.id,
                    enabled: sound.isProcessing,
                    onTap: () => sound.selectPreset(option.id),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          SizedBox(
            // Fixed, so switching between a preset's sentence and the
            // hand-adjusted one doesn't move the bands underneath.
            height: AppSpace.xl,
            child: SettingsNote(
              preset?.description ??
                  'Adjusted by hand. Double-tap a band to zero it.',
              quiet: true,
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          EqualizerPanel(
            curve: sound.curve,
            sampleRate: sound.outputSampleRate,
            enabled: sound.isProcessing,
            onChanged: sound.setBandGain,
          ),
          const SizedBox(height: AppSpace.md),
          const Divider(),
          SettingsRow(
            label: 'Headroom',
            value: sound.curve.preampDb == 0
                ? 'None needed'
                : '${sound.curve.preampDb.toStringAsFixed(1)} dB',
            mono: sound.curve.preampDb != 0,
          ),
          const SettingsNote(
            'Boosting a band makes peaks louder, so the level in front of the '
            'filters is lowered to match. Without it the loudest moments would '
            'clip, which is a far worse sound than the boost is a better one.',
            quiet: true,
          ),
          const Divider(),
          SettingsSwitchRow(
            title: 'A setting per output',
            subtitle: 'Keeps a separate curve for headphones, AirPods, the car '
                'and the speaker, and switches as you do.',
            value: sound.adaptive,
            onChanged: sound.setAdaptive,
          ),
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              SettingsAction(
                label: 'Reset',
                onPressed: sound.isProcessing ? sound.resetCurve : null,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: SettingsNote(
                  switch ((sound.adaptive, sound.activeSlot)) {
                    (false, _) => 'One curve, used everywhere.',
                    (true, OutputKind.unknown) =>
                      'Editing the default curve, until an output is known.',
                    (true, final slot) =>
                      'Editing the ${slot.label.toLowerCase()} curve.',
                  },
                  quiet: true,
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
class _SignalPathSection extends StatelessWidget {
  const _SignalPathSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final path = sound.signalPath;
    final spec = sound.nowPlayingSpec;
    final playing = spec != null && !spec.isEmpty;

    return SettingsSection(
      title: 'The path to your ears',
      header: playing
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PathRow(
                  label: 'Here',
                  stages: path.generations,
                  highlight: true,
                ),
                const SizedBox(height: AppSpace.xs),
                _PathRow(
                  label: 'A streaming app, same headphones',
                  stages: path.streamingGenerations,
                  highlight: false,
                ),
                const SizedBox(height: AppSpace.md),
                SettingsNote(path.summary),
              ],
            )
          : const SettingsNote(
              'Nothing playing. This is where the number of times your music '
              'gets compressed on the way out is shown.',
            ),
      rows: [
        SettingsSwitchRow(
          title: 'Pause when headphones disconnect',
          subtitle: 'Stops the album continuing out of the speaker.',
          value: sound.pauseOnUnplug,
          onChanged: sound.setPauseOnUnplug,
        ),
      ],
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
            style: highlight
                ? AppType.body
                : AppType.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
        const SizedBox(width: AppSpace.md),
        Row(
          children: [
            // Three, not two: a phone can hold a file that was compressed when
            // it was made, again when it was converted to fit, and once more
            // by a wireless link. Rare, and the row has to be able to say it.
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(left: AppSpace.xs),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < stages
                        ? (highlight
                            ? AppColors.caution
                            : AppColors.textDisabled)
                        : AppColors.surfaceRaised,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(width: AppSpace.md),
        SizedBox(
          width: 92,
          child: Text(
            switch (stages) {
              0 => 'Untouched',
              1 => '1 compression',
              _ => '$stages compressions',
            },
            style: AppType.caption.copyWith(
              color: stages == 0 ? AppColors.positive : AppColors.textDisabled,
            ),
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}
