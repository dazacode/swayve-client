import 'package:material_ui/material_ui.dart';

import '../../core/models/intake.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';

/// Everything the choice depends on, measured rather than assumed.
///
/// Passed in as plain numbers so this screen can be driven in a test without a
/// disk, and so the thing that measures them is free to change shape without
/// dragging the copy that explains them along with it.
class IntakeFacts {
  const IntakeFacts({
    required this.songs,
    required this.bytes,
    required this.destination,
    required this.freeBytesAtDestination,
    required this.bytesOnSameVolume,
    this.alreadyKnown = 0,
    this.destinationWritable = true,
  });

  final int songs;
  final int bytes;

  /// Where the sandbox is. Shown, and changeable — it decides both how long
  /// this takes and whether it fits.
  final String destination;

  /// Null when the free space could not be established.
  ///
  /// A real state, not a rounding of zero. Windows can refuse the question —
  /// `fsutil` is not on every edition and policy can block it — and the two
  /// possible ways of reading that silence are opposite mistakes: treating
  /// unknown as "no room" hides the safe option for no reason, and treating
  /// it as "plenty" recommends filling a disk that may already be full. So it
  /// is neither, and the screen says so out loud.
  final int? freeBytesAtDestination;

  /// How much of [bytes] already lives on the sandbox's own drive.
  ///
  /// The number that makes moving free. A move within one volume is a rename:
  /// the bytes never travel, whatever the size of the file. This is the
  /// difference between "instant" and "half an hour", and it is invisible
  /// unless somebody says it out loud.
  final int bytesOnSameVolume;

  /// Files that were found but have been taken in before, and will be passed
  /// over. Stated so a count that shrinks between two screens has a reason
  /// attached to it.
  final int alreadyKnown;

  /// Whether the sandbox can be written to at all.
  ///
  /// Proven rather than assumed — a byte is written and deleted — and it is a
  /// third state, not a worse version of "no room". A disconnected drive, a
  /// read-only network share and a folder somebody else owns all land here,
  /// and none of them are fixed by choosing the other option: both move and
  /// copy write to the same place. So this blocks the screen rather than
  /// steering it, which is the difference between a button that will not work
  /// and a button that destroys something before it fails.
  final bool destinationWritable;

  /// Whether the free space is a known quantity at all.
  bool get freeSpaceKnown => freeBytesAtDestination != null;

  /// Whether taking a second copy would fit, with a little room left over.
  ///
  /// The margin is not politeness. Filling somebody's system drive to the last
  /// byte breaks Windows in ways that outlive this app, so a copy that only
  /// just fits is treated as one that does not.
  ///
  /// Unknown free space is not a refusal. Copy stays available and stays
  /// described honestly — the screen admits it could not check rather than
  /// inventing a verdict — because the alternative is steering somebody
  /// toward moving their only copies on the strength of a missing diagnostic.
  bool get copyFits =>
      destinationWritable &&
      (freeBytesAtDestination == null ||
          freeBytesAtDestination! > bytes + _headroom);

  /// Whether moving is possible. Only the destination can stop it: a move
  /// needs no free space it is not already reclaiming.
  bool get moveIsPossible => destinationWritable;

  static const _headroom = 2 * 1024 * 1024 * 1024;

  /// Whether every file would simply be renamed into place.
  bool get moveIsInstant => bytes > 0 && bytesOnSameVolume == bytes;

  double get sameVolumeFraction => bytes == 0 ? 0 : bytesOnSameVolume / bytes;

  /// What to put in front of somebody by default.
  ///
  /// Copy where it fits, because copy is the reversible one: every original
  /// stays exactly where it was, and a person who regrets this has lost
  /// nothing but disk. Move only when copying genuinely will not fit — at
  /// which point recommending it would be recommending a failure.
  IntakeMode get recommended => copyFits ? IntakeMode.copy : IntakeMode.move;
}

/// The consent screen: move or copy, and nothing happens until this is
/// answered.
///
/// This is the one screen in the app that asks permission to touch files
/// somebody else owns, and it is written accordingly. No default is
/// pre-applied in silence, both options state what they cost in that person's
/// own numbers rather than in general terms, and the recommendation is shown
/// as a recommendation instead of being smuggled in as the only sensible-
/// looking choice.
class IntakeConsentView extends StatelessWidget {
  const IntakeConsentView({
    required this.facts,
    required this.mode,
    required this.onModeChanged,
    required this.onChangeDestination,
    required this.onConfirm,
    required this.onBack,
    super.key,
  });

  final IntakeFacts facts;

  /// Null until somebody picks, which is what keeps [onConfirm] disabled. A
  /// pre-selected radio button is an answer the app gave on their behalf.
  final IntakeMode? mode;

  final ValueChanged<IntakeMode> onModeChanged;
  final VoidCallback onChangeDestination;
  final VoidCallback? onConfirm;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              const UtilityLabel('Set up your library'),
              const SizedBox(height: AppSpace.xs),
              Text('MOVE OR\nCOPY?', style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.md),
              Text(
                '${pluralize(facts.songs, 'song')} · '
                '${formatBytes(facts.bytes)}',
                style: AppType.body.copyWith(color: music.textSecondary),
              ),
              if (facts.alreadyKnown > 0) ...[
                const SizedBox(height: AppSpace.xs),
                Text(
                  '${pluralize(facts.alreadyKnown, 'song')} already in your '
                  'library will be left alone.',
                  style: AppType.metadata.copyWith(color: music.textDisabled),
                ),
              ],
              const SizedBox(height: AppSpace.xl),
              _Destination(
                path: facts.destination,
                free: facts.freeBytesAtDestination,
                writable: facts.destinationWritable,
                onChange: onChangeDestination,
              ),
              const SizedBox(height: AppSpace.xl),
              _Option(
                mode: IntakeMode.copy,
                selected: mode == IntakeMode.copy,
                recommended: facts.recommended == IntakeMode.copy,
                enabled: facts.copyFits,
                disabledReason: facts.destinationWritable
                    ? 'Not enough room'
                    : "Can't write there",
                headline: 'Leave your files where they are',
                body: _copyBody(facts),
                cost: 'Uses ${formatBytes(facts.bytes)} more disk',
                onSelect: onModeChanged,
              ),
              const SizedBox(height: AppSpace.md),
              _Option(
                mode: IntakeMode.move,
                selected: mode == IntakeMode.move,
                recommended: facts.recommended == IntakeMode.move,
                enabled: facts.moveIsPossible,
                disabledReason: "Can't write there",
                headline: 'Bring your files into Swayve',
                body: facts.moveIsPossible
                    ? _moveBody(facts)
                    : 'Swayve cannot write to the folder above, so nothing '
                          'can be brought in until that is sorted out.',
                cost: 'Uses no extra disk · can be undone',
                onSelect: onModeChanged,
              ),
              const SizedBox(height: AppSpace.lg),
              _Promise(mode: mode),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: music.divider),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            TextButton(onPressed: onBack, child: const Text('Back')),
            const Spacer(),
            FilledButton(
              onPressed: onConfirm,
              child: Text(
                mode == null
                    ? 'Choose one'
                    : '${mode!.label} ${pluralize(facts.songs, 'song')}',
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Copying is described by what it will actually cost, or by admitting the
  /// cost could not be established.
  static String _copyBody(IntakeFacts facts) {
    if (!facts.freeSpaceKnown) {
      return 'Swayve takes its own copy and leaves everything you have now '
          'exactly where it is. This needs ${formatBytes(facts.bytes)} of '
          'free space — Swayve could not check how much there is, so make '
          'sure that much is available.';
    }
    if (!facts.copyFits) {
      return 'Not enough room. This needs ${formatBytes(facts.bytes)} free '
          'and there is ${formatBytes(facts.freeBytesAtDestination!)}. '
          'Choose somewhere with more space, or move instead.';
    }
    return 'Swayve takes its own copy. Everything you have now stays exactly '
        'where it is, so nothing you do in Swayve can affect it.';
  }

  /// Moving is described by what it will actually do on *this* machine.
  ///
  /// "Instant" is a real and surprising property worth stating plainly, and a
  /// partial figure is worth stating too — somebody with music on two drives
  /// should know that half of this is a rename and half of it is a transfer,
  /// because that is the difference between waiting and not.
  static String _moveBody(IntakeFacts facts) {
    if (facts.moveIsInstant) {
      return 'Your music is already on the same drive, so this is instant — '
          'the files are renamed into place and no data is copied. Your '
          'folders will be empty afterwards.';
    }
    if (facts.sameVolumeFraction > 0.05) {
      return '${(facts.sameVolumeFraction * 100).round()}% of this is on the '
          'same drive and moves instantly; the rest is copied across and then '
          'removed. Your folders will be empty afterwards.';
    }
    return 'Your files are copied across, checked, and then removed from '
        'where they were. Your folders will be empty afterwards.';
  }
}

class _Destination extends StatelessWidget {
  const _Destination({
    required this.path,
    required this.free,
    required this.writable,
    required this.onChange,
  });

  final String path;
  final int? free;
  final bool writable;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Swayve keeps your library here'),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: [
            Expanded(
              child: Text(
                path,
                style: AppType.monoSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            TextButton(onPressed: onChange, child: const Text('Change')),
          ],
        ),
        const SizedBox(height: AppSpace.xxs),
        if (!writable)
          const StatusLabel(
            "Swayve can't write here",
            tone: StatusTone.negative,
          )
        else
          Text(
            free == null
                ? "Couldn't check free space"
                : '${formatBytes(free!)} free',
            style: AppType.caption.copyWith(color: music.textDisabled),
          ),
      ],
    );
  }
}

/// One of the two choices.
class _Option extends StatelessWidget {
  const _Option({
    required this.mode,
    required this.selected,
    required this.recommended,
    required this.enabled,
    required this.headline,
    required this.body,
    required this.cost,
    required this.onSelect,
    this.disabledReason = 'Not possible',
  });

  /// Why this option is off, in the words of the actual obstacle. A folder
  /// that cannot be written to is not short of room, and saying so would send
  /// somebody off to clear disk space that was never the problem.
  final String disabledReason;

  final IntakeMode mode;
  final bool selected;
  final bool recommended;
  final bool enabled;
  final String headline;
  final String body;
  final String cost;
  final ValueChanged<IntakeMode> onSelect;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      checked: selected,
      enabled: enabled,
      label: '${mode.label}. $headline',
      value: body,
      excludeSemantics: true,
      child: InkWell(
        onTap: enabled ? () => onSelect(mode) : null,
        borderRadius: AppRadii.allMedium,
        hoverColor: music.hoverOverlay,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.instant),
          padding: const EdgeInsets.all(AppSpace.md),
          decoration: BoxDecoration(
            borderRadius: AppRadii.allMedium,
            // The selected option is marked by its edge rather than by a fill:
            // a filled panel here would be a second field competing with the
            // one control on the screen that is allowed to be accent.
            border: Border.all(
              color: selected ? music.accentField : music.divider,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    mode.label,
                    style: AppType.section.copyWith(
                      color: enabled ? null : music.textDisabled,
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  if (recommended && enabled)
                    const StatusLabel('Recommended', tone: StatusTone.positive),
                  if (!enabled)
                    StatusLabel(disabledReason, tone: StatusTone.negative),
                  const Spacer(),
                  if (selected)
                    Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: music.accentField,
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                headline,
                style: AppType.title.copyWith(
                  color: enabled ? null : music.textDisabled,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                body,
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                cost,
                style: AppType.caption.copyWith(color: music.textDisabled),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is true whichever they pick.
///
/// Stated once, at the bottom, rather than repeated inside both options. These
/// are the promises that make the question answerable at all, and somebody who
/// is nervous about this screen is looking for exactly them.
class _Promise extends StatelessWidget {
  const _Promise({required this.mode});

  final IntakeMode? mode;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Either way',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xs),
        ...[
          'Nothing is ever deleted. A song already in your library is left '
              'where it is rather than thrown away.',
          'Every file is written down as it moves, so this can be stopped '
              'part-way and picked up again later.',
          if (mode == IntakeMode.move)
            'Undo puts everything back exactly where it came from.',
        ].map(
          (line) => Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '·',
                  style: AppType.metadata.copyWith(color: music.textDisabled),
                ),
                const SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Text(
                    line,
                    style: AppType.metadata.copyWith(color: music.textDisabled),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
