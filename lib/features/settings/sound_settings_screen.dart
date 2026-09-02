import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/audio/dsp_chain.dart';
import '../../core/audio/equalizer.dart';
import '../../core/audio/output_route.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import 'equalizer_panel.dart';
import 'settings_kit.dart';

/// Sound: what you're listening through, what the file really is, and the
/// chain that sits between them.
///
/// The screen is built around one principle — never claim anything that isn't
/// happening. If there's no native effect, the equaliser says so and stays
/// switched off. If the link to your headphones is re-encoding the audio, it
/// says that too, rather than printing "Lossless" over a Bluetooth connection
/// the way streaming apps do. And when nothing in the chain would move a
/// sample, the screen says that by reading the same flag the engine reads,
/// rather than by asserting it.
class SoundSettingsScreen extends StatelessWidget {
  const SoundSettingsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'Sound & Playback',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      slivers: [
        SettingsList.sliver(
          children: const [
            _OutputSection(),
            _QualitySection(),
            _EqualizerSection(),
            _ChainSection(),
            _ListeningTestSection(),
            _SignalPathSection(),
            _CrossfadeSection(),
            _NonstopSection(),
            _LaunchSection(),
          ],
        ),
      ],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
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
          subtitle:
              "Runs the hardware at the file's own sample rate, so a CD "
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
              // Not "your computer". This screen is shared with the desktop and
              // has no [MobileController] to ask for a library's name — and on
              // the phone the master may be sitting on somebody else's machine
              // anyway, so the sentence names the library rather than claiming
              // whose it is (§9).
              SettingsNote(
                'Converted to fit this device. The library it came from still '
                'has ${source.detailLine}.',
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
        if (sound.hasEngine)
          SettingsSwitchRow(
            title: 'Equaliser',
            // The engine's own account of itself, rather than a name: whether
            // it runs the whole chain and at what precision are things the
            // platform reports, and a screen that printed "64-bit" from a
            // version check in Dart would be flattering a half-finished port.
            subtitle: 'Ten bands, run by ${sound.engine.detail}.',
            value: sound.enabled,
            onChanged: sound.setEnabled,
          )
        else
          _LockedSwitchRow(
            title: 'Equaliser',
            reason:
                'There is no audio effect for ${_platformName()} in this '
                'build, so there is nothing for this to switch on.',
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
          // One number, because two stages now ask for room and adding them up
          // is not the reader's job.
          SettingsRow(
            label: 'Headroom',
            value: sound.chain.headroomDb == 0
                ? 'None needed'
                : '${sound.chain.headroomDb.toStringAsFixed(1)} dB',
            mono: sound.chain.headroomDb != 0,
          ),
          const SettingsNote(
            'Boosting a band makes peaks louder, so the level in front of the '
            'filters is lowered to match. Without it the loudest moments would '
            'clip, which is a far worse sound than the boost is a better one. '
            'A crossfeed blend asks for a little of the same room, and this is '
            'the two of them together.',
            quiet: true,
          ),
          const Divider(),
          SettingsSwitchRow(
            title: 'A setting per output',
            subtitle:
                'Keeps a separate setting for headphones, AirPods, the '
                'car and the speaker, and switches as you do.',
            value: sound.adaptive,
            onChanged: sound.setAdaptive,
          ),
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              SettingsAction(
                label: 'Reset everything',
                onPressed: sound.isProcessing ? sound.resetChain : null,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: SettingsNote(switch ((
                  sound.adaptive,
                  sound.activeSlot,
                )) {
                  (false, _) => 'One setting, used everywhere.',
                  (true, OutputKind.unknown) =>
                    'Editing the default setting, until an output is known.',
                  (true, final slot) =>
                    'Editing the ${slot.label.toLowerCase()} setting.',
                }, quiet: true),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          const SettingsNote(
            'Reset takes the whole chain back to what this output starts on, '
            'not only the bands: the crossfeed and the trim below go with them.',
            quiet: true,
          ),
        ],
      ),
    );
  }
}

/// What to call the machine this is running on, in a sentence about a missing
/// effect. Top-level rather than a method on one section, because two sections
/// now have to name it and a second copy would be a second answer.
String _platformName() =>
    defaultTargetPlatform == TargetPlatform.windows ? 'Windows' : 'this device';

/// A switch that is off because it cannot be anything else, and the sentence
/// saying why.
///
/// [SettingsSwitchRow] takes a non-nullable `onChanged`, so the two rows on
/// this screen with nothing to change were handing it `(_) {}`. That is not a
/// disabled control — it is a live one that accepts the press, animates the
/// thumb the whole way across and then snaps it back, which reads as *the app
/// rejected my setting* rather than as *this setting is not available*. It is
/// also the only kind of disabled control the brief singles out: one that
/// never says why.
///
/// So the row is drawn at the ground's disabled ink, cannot be reached by a
/// pointer or a finger, is announced as disabled, and carries the reason where
/// its subtitle would have been — because the reason *is* what somebody wants
/// from the row at that moment.
///
/// A local widget rather than a flag on [SettingsSwitchRow] because that lives
/// in the settings kit and this screen is the only one in the product with a
/// control that can genuinely be unavailable. The day a second one appears,
/// this belongs there with a nullable `onChanged` behind it.
class _LockedSwitchRow extends StatelessWidget {
  const _LockedSwitchRow({required this.title, required this.reason});

  final String title;

  /// One sentence, in the same voice as any other subtitle on the screen.
  final String reason;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      enabled: false,
      child: IgnorePointer(
        // Both halves are needed. [IgnorePointer] is what stops the thumb
        // travelling; the opacity is what says so before anybody tries.
        child: Opacity(
          opacity: _disabledOpacity,
          child: SettingsSwitchRow(
            title: title,
            subtitle: reason,
            value: false,
            // Never called — nothing above can deliver a gesture to it.
            onChanged: (_) {},
          ),
        ),
      ),
    );
  }

  /// How far back a control that cannot be operated steps.
  ///
  /// The ground has a `textDisabled` ink for type, and no equivalent for a
  /// platform switch — a `CupertinoSwitch` and a Material `Switch` both draw
  /// their own track and thumb. Stepping the whole row back is the one
  /// treatment that reaches both halves of it, and it lands the label at very
  /// nearly the contrast `textDisabled` holds on either ground.
  static const double _disabledOpacity = 0.45;
}

/// The stages either side of the ten bands.
///
/// They sit apart from the equaliser because none of them is a tone control:
/// one sets level, one corrects for what headphones do to a stereo image, and
/// one is a seatbelt. Grouping them under "Equaliser" would suggest they shape
/// the sound the same way, and only one of them does.
class _ChainSection extends StatelessWidget {
  const _ChainSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();
    final chain = sound.chain;
    final untouched = sound.isBitPerfect;

    return SettingsSection(
      title: 'The rest of the chain',
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'A level, then the ten bands above, then crossfeed, then the '
            'limiter — in that order, and all of it worked out here rather '
            'than by each operating system, which is why the phone and the '
            'computer sound the same. The equaliser switch carries the lot: '
            'with it off, none of this is in the path either.',
          ),
          const SizedBox(height: AppSpace.md),
          _TrimControl(
            trimDb: chain.trimDb,
            // Half-decibel steps, as the bands use: fine enough to be useful,
            // coarse enough that the same setting can be found again.
            onChanged: sound.isProcessing
                ? (value) => sound.setTrim((value * 2).roundToDouble() / 2)
                : null,
          ),
          const SizedBox(height: AppSpace.md),
          const _CrossfeedControl(),
        ],
      ),
      rows: [
        if (sound.isProcessing)
          SettingsSwitchRow(
            title: 'Safety limiter',
            subtitle:
                'Last in the chain, and it should never engage. It is here '
                'for the peak the headroom did not predict — a master already '
                'mixed to the top of the scale, under a band somebody lifted.',
            value: chain.limiter,
            onChanged: sound.setLimiter,
          )
        else
          _LockedSwitchRow(
            title: 'Safety limiter',
            // Two different reasons reach this row, and they are not the same
            // problem: one is a build with no effect in it at all, the other
            // is a chain somebody has switched off. Saying "unavailable" for
            // both would leave the second one looking broken when it is one
            // switch away from working.
            reason: sound.hasEngine
                ? 'The equaliser above is off, so nothing in the chain is in '
                      'the path — including this.'
                : 'There is no audio effect for ${_platformName()} in this '
                      'build, so nothing in the chain is in the path.',
          ),
        SettingsRow(
          label: 'What reaches the hardware',
          trailing: StatusLabel(
            untouched ? 'Untouched' : 'Shaped',
            tone: untouched ? StatusTone.positive : StatusTone.active,
          ),
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'The limiter is a switch rather than a fixture because somebody '
            'chasing a path with nothing in the way has a fair reason to want '
            'one, and the answer to "is anything touching my samples?" has to '
            'be able to be no.',
            quiet: true,
          ),
          const SizedBox(height: AppSpace.xs),
          SettingsNote(
            untouched
                ? 'Nothing above would change a single sample, so the engine '
                      'hands the buffer straight back rather than multiplying it '
                      'by one. The row reads the same flag the engine does, so '
                      'this can be checked rather than believed.'
                : 'Something above is moving the samples. The row reads the '
                      'same flag the engine uses to decide whether to skip its '
                      'work, so it changes the moment the chain does.',
            quiet: true,
          ),
        ],
      ),
    );
  }
}

/// A level of your own, on top of the headroom the equaliser took.
///
/// Next to the headroom in position and nothing else. The headroom is
/// arithmetic — the room a boosted band needs — and this is taste, and the two
/// are held apart so that re-deriving one cannot quietly discard the other.
class _TrimControl extends StatelessWidget {
  const _TrimControl({required this.trimDb, required this.onChanged});

  final double trimDb;

  /// Null when there is no engine to hear it, which greys the slider rather
  /// than letting somebody set a level that goes nowhere.
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsRow(
          label: 'Trim',
          value: trimDb == 0 ? 'None' : _formatTrim(trimDb),
          mono: trimDb != 0,
        ),
        AppSlider(
          value: trimDb,
          // The range is lopsided on purpose: there is always room to come
          // down, and only a little to go up before the limiter has work to do.
          min: -12,
          max: 6,
          onChanged: onChanged,
          semanticLabel: 'Trim',
        ),
        const SizedBox(height: AppSpace.xs),
        const SettingsNote(
          'Yours, and the only level on this screen that is. The headroom above '
          'is arithmetic, worked out from the bands; this is taste, or matching '
          'one output to the loudness of another. They are kept apart so that '
          'reworking the headroom cannot quietly throw away a level you set.',
          quiet: true,
        ),
      ],
    );
  }
}

/// How much of each channel the opposite ear hears.
///
/// Offered only where it means something. On a speaker or in a car the room
/// already sends both channels to both ears, so the control would be an option
/// that can only make things worse — and the screen says that rather than
/// quietly leaving a gap where a setting used to be.
class _CrossfeedControl extends StatelessWidget {
  const _CrossfeedControl();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();

    if (!sound.crossfeedApplicable) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsRow(label: 'Crossfeed', value: 'Not for this output'),
          SettingsNote(
            sound.route.kind == OutputKind.unknown
                ? 'Waiting until the output has been identified. Crossfeed '
                      'corrects for the wall headphones put between the '
                      'channels, so it only means anything on something worn on '
                      'the head.'
                : 'Crossfeed puts back the path around your head that '
                      'headphones remove. A room does that already, and far more '
                      'convincingly than a filter can, so offering it for a '
                      'speaker or a car could only make things worse.',
            quiet: true,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsRow(label: 'Crossfeed', value: sound.crossfeed.label),
        const SettingsNote(
          'Headphones put a hard wall between the channels that no room has, '
          'which is why hard-panned records sit inside your head rather than in '
          'front of you. This puts the missing path back: a little of each '
          'channel, low-passed and slightly late, in the other ear.',
        ),
        const SizedBox(height: AppSpace.sm),
        SizedBox(
          height: AppSizes.minTouchTarget,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: Crossfeed.values.length,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
            itemBuilder: (context, index) {
              final option = Crossfeed.values[index];
              return Center(
                child: SettingsChip(
                  label: option.label,
                  selected: sound.crossfeed == option,
                  enabled: sound.isProcessing,
                  onTap: () => sound.setCrossfeed(option),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSpace.xs),
        SettingsNote(sound.crossfeed.description, quiet: true),
      ],
    );
  }
}

/// The way back into the listening test.
///
/// It is offered once, on the first launch where there is music to play it
/// with, and never again — so this is the only place somebody who closed it, or
/// who has changed headphones since, can ask for it.
class _ListeningTestSection extends StatelessWidget {
  const _ListeningTestSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();

    return SettingsSection(
      title: 'Listening test',
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(
            sound.isTuned
                ? 'A few short comparisons, played through whatever is '
                      'connected now, ending in a setting for this output. Worth '
                      'taking again when the headphones change: the answer is as '
                      'much about them as about you.'
                : 'A few short comparisons, played through whatever is '
                      'connected now, ending in a setting for this output. It '
                      'has not been taken on this device yet.',
          ),
          const SizedBox(height: AppSpace.xs),
          const SettingsNote(
            'Nothing is kept until the end, so stopping half way leaves your '
            'current setting exactly where it is.',
            quiet: true,
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: sound.isTuned ? 'Take it again' : 'Take the test',
              onPressed: sound.hasEngine
                  ? () => AppNavigator.openSoundTuner(context)
                  : null,
            ),
          ]),
          if (!sound.hasEngine) ...[
            const SizedBox(height: AppSpace.xs),
            const SettingsNote(
              'The test compares one setting against another, and with no '
              'audio effect here there would be nothing to compare.',
              quiet: true,
            ),
          ],
        ],
      ),
    );
  }
}

/// A trim in the technical voice: `+1.5 dB`, `-3.0 dB`.
String _formatTrim(double db) {
  final rounded = (db * 2).roundToDouble() / 2;
  final text = rounded.toStringAsFixed(1);
  return rounded > 0 ? '+$text dB' : '$text dB';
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

/// Only appears where [PlayerController.crossfadeSupported] is true.
///
/// A switch that would move nothing on the other two platforms is worse than
/// no switch at all — it reads as a bug report waiting to happen rather than
/// as a feature that hasn't reached this device yet.
class _CrossfadeSection extends StatelessWidget {
  const _CrossfadeSection();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    if (!player.crossfadeSupported) return const SizedBox.shrink();

    final seconds = PlayerController.crossfadeLength.inSeconds;

    return SettingsSection(
      title: 'Crossfade',
      rows: [
        // One switch, and no length beneath it. The seconds are named in the
        // sentence rather than left to a slider: it is worth knowing how long
        // the overlap is, and it is not worth choosing — the range that was
        // offered went well past what a streamed source can actually carry,
        // and the far end of it produced fades that gave up and cut. See
        // [PlayerController.crossfadeLength].
        SettingsSwitchRow(
          title: 'Crossfade between songs',
          subtitle:
              'Overlaps the end of one song with the start of the next '
              'by $seconds seconds, rather than cutting between them.',
          value: player.crossfadeEnabled,
          onChanged: (value) => player.setCrossfadeEnabled(value),
        ),
      ],
    );
  }
}

/// Whether the queue keeps itself going once it runs out.
class _NonstopSection extends StatelessWidget {
  const _NonstopSection();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();

    return SettingsSection(
      title: 'Nonstop listening',
      rows: [
        SettingsSwitchRow(
          title: 'Keep playing after the queue ends',
          subtitle:
              'Pulls more music from what you already have, instead of '
              'stopping cold. Off, the queue plays out and stops the way it '
              'always has.',
          value: player.nonstopEnabled,
          onChanged: (value) => player.setNonstopEnabled(value),
        ),
      ],
    );
  }
}

/// The one sound in this app that nobody asked to hear.
///
/// Last on the screen deliberately. It is the least consequential switch here
/// and the one somebody is most likely to come looking for, and putting it
/// above the equaliser would imply the app thought it mattered more than the
/// equaliser does.
class _LaunchSection extends StatelessWidget {
  const _LaunchSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();

    return SettingsSection(
      title: 'Launch',
      rows: [
        SettingsSwitchRow(
          title: 'Sound when the app opens',
          // Says what it does and when the change lands. The sting is decoded
          // before the first frame draws, so a switch flipped here is a
          // statement about the next launch — and a switch that appeared to do
          // nothing would be reported as broken by somebody who turned it off
          // and then never launched the app again to find out.
          subtitle:
              'Plays the Swayve mark as it draws itself, from the next '
              'time you open the app. Never over music that is already '
              'playing, and never louder than the silent switch allows.',
          value: sound.launchSound,
          onChanged: sound.setLaunchSound,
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
    final music = context.music;

    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: highlight
                ? AppType.body
                : AppType.body.copyWith(color: music.textSecondary),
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
                        ? (highlight ? music.caution : music.textDisabled)
                        : music.surfaceRaised,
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
              color: stages == 0 ? music.positive : music.textDisabled,
            ),
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }
}
