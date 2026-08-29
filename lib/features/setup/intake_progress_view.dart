import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/intake.dart';
import '../../core/services/library_facts.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import '../../desktop/intake/intake_service.dart';

/// Music arriving in the sandbox, and the account of it afterwards.
///
/// Unlike the sweep next door, this screen has a real denominator — every file
/// was counted and written down before anything was touched — so it gets a
/// genuine progress bar. It is measured in bytes rather than files, because a
/// library mixes 3 MB downloads with 60 MB rips and a file counter reaches
/// ninety per cent with most of the waiting still to come.
///
/// The rest of the screen exists for one failure in particular: a person
/// deciding, part way through, that the app has hung. A bar alone cannot
/// answer that — a single 60 MB file over a slow drive holds it still for
/// several seconds, and a same-volume move finishes so fast the bar is never
/// seen at all. So the bar is surrounded by things that keep moving: the file
/// in hand, a rate, a count, and a feed of what has just been dealt with.
class IntakeProgressView extends StatelessWidget {
  const IntakeProgressView({
    required this.batch,
    required this.onStop,
    required this.onDone,
    required this.onUndo,
    this.progress,
    this.destination,
    this.indexing = false,
    this.indexedFiles = 0,
    this.indexTotal = 0,
    super.key,
  });

  final IntakeBatch batch;

  /// The live run, when there is one. Null once it has finished and the screen
  /// is reading the journal's own tally instead.
  final IntakeProgress? progress;

  /// Where the files are going, shown in the details.
  final String? destination;

  /// Whether the library is being read back after the transfer.
  ///
  /// Passed in rather than inferred from [progress], because this part of the
  /// work does not belong to the intake service at all — it is the scan that
  /// turns files on a disk into songs in the app, and it is owned by the
  /// desktop controller. It is minutes on a real library, and until it was
  /// shown here the screen announced "YOUR MUSIC IS HERE" and then sat under a
  /// spinning disk for another two minutes with a button that did nothing
  /// useful.
  final bool indexing;
  final int indexedFiles;
  final int indexTotal;

  final VoidCallback onStop;
  final VoidCallback onDone;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final music = context.music;
    final transferring = batch.isRunning;
    final working = transferring || indexing;
    final phase =
        indexing ? IntakePhase.indexing : progress?.phase ?? IntakePhase.transferring;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              UtilityLabel(working ? _step(phase) : 'Done'),
              const SizedBox(height: AppSpace.xs),
              Text(_headline(batch, working, phase),
                  style: AppType.heroFor(width)),
              const SizedBox(height: AppSpace.lg),
              if (working)
                _Running(
                  batch: batch,
                  progress: progress,
                  phase: phase,
                  indexedFiles: indexedFiles,
                  indexTotal: indexTotal,
                )
              else
                _Outcome(batch: batch),
              // The feed, out in the open while the work is going on rather
              // than folded behind Details. It is the one element that answers
              // "is this thing still alive?" without anybody having to
              // interpret a number, which makes it the last place it should be
              // hidden — a bar held still by one large file looks identical to
              // a bar that has stopped, and a list of filenames appearing does
              // not. It goes back into Details once there is an outcome to
              // read, where it is a record rather than a reassurance.
              if (working && (progress?.log.isNotEmpty ?? false)) ...[
                const SizedBox(height: AppSpace.lg),
                _Activity(log: progress!.log),
              ],
              const SizedBox(height: AppSpace.lg),
              _Details(
                batch: batch,
                progress: progress,
                destination: destination,
                showActivity: !working,
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: music.divider),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            if (!working && onUndo != null)
              TextButton(
                onPressed: onUndo,
                child: const Text('Undo — put everything back'),
              ),
            const Spacer(),
            if (transferring)
              OutlinedButton(onPressed: onStop, child: const Text('Stop'))
            else if (indexing)
              // Deliberately not a Stop. The bytes are already where they were
              // asked to go; what is running now is the app reading its own
              // folder, and stopping that would leave a library that is on the
              // disk and invisible in the app — the one outcome somebody would
              // read as the transfer having failed.
              const Text('Almost done…')
            else
              FilledButton(
                onPressed: onDone,
                child: const Text('Tidy up my library'),
              ),
          ],
        ),
      ],
    );
  }

  /// The small label above the headline, which is where the phase is named.
  ///
  /// The headline stays put through all of this on purpose — it is the answer
  /// to "what is happening to my music", and that answer does not change
  /// between counting and copying. What changes is which part of it is under
  /// way, and that is a caption rather than a title.
  static String _step(IntakePhase phase) => switch (phase) {
        IntakePhase.preparing => 'Counting',
        IntakePhase.checking => 'Checking',
        IntakePhase.transferring => 'Setting up',
        IntakePhase.indexing => 'Nearly there',
      };

  static String _headline(IntakeBatch batch, bool working, IntakePhase phase) {
    if (phase == IntakePhase.indexing && working) {
      return 'SETTING UP\nYOUR LIBRARY.';
    }
    if (working) {
      return batch.mode == IntakeMode.move
          ? 'MOVING\nYOUR MUSIC.'
          : 'COPYING\nYOUR MUSIC.';
    }
    if (batch.state == IntakeState.cancelled) return 'STOPPED.';
    return 'YOUR MUSIC\nIS HERE.';
  }
}

/// Whichever part of the run is happening, drawn so it cannot be mistaken for
/// a stall.
///
/// Only one of these four has a denominator. The other three used to be drawn
/// as a bar at zero per cent, which is not a shortcut but a lie — it claims a
/// proportion of a total that has not been counted yet, and it is the reason
/// somebody watching a large library get set up concluded the app had hung.
class _Running extends StatelessWidget {
  const _Running({
    required this.batch,
    required this.progress,
    required this.phase,
    required this.indexedFiles,
    required this.indexTotal,
  });

  final IntakeBatch batch;
  final IntakeProgress? progress;
  final IntakePhase phase;
  final int indexedFiles;
  final int indexTotal;

  @override
  Widget build(BuildContext context) => switch (phase) {
        IntakePhase.preparing => _Working(
            caption: 'Looking through the folders you chose.',
            detail: progress == null || progress!.foundFiles == 0
                ? null
                : '${pluralize(progress!.foundFiles, 'song')} found so far',
            path: progress?.currentPath,
            note: 'Nothing has been moved yet. This is the app counting what '
                'is there, so it can tell you what it is about to do.',
          ),
        IntakePhase.checking => _Working(
            caption: 'Checking what your library already has.',
            detail: null,
            path: null,
            note: 'So nothing is brought in twice.',
          ),
        IntakePhase.transferring => _Transferring(
            batch: batch,
            progress: progress,
          ),
        IntakePhase.indexing => _Working(
            caption: 'Reading your library.',
            detail: indexTotal == 0
                ? null
                : '$indexedFiles of $indexTotal songs',
            fraction: indexTotal == 0 ? null : indexedFiles / indexTotal,
            path: null,
            note: 'Your music is already where it belongs. This is the app '
                'reading the tags and artwork so it can show it to you.',
          ),
      };
}

/// A phase with something to say and, usually, nothing to be a fraction of.
class _Working extends StatelessWidget {
  const _Working({
    required this.caption,
    required this.detail,
    required this.path,
    required this.note,
    this.fraction,
  });

  final String caption;

  /// The one honest number this phase has, when it has one.
  final String? detail;

  /// What it is looking at right now.
  final String? path;

  /// Why this is happening, and what has and has not been done to their files.
  final String note;

  /// Null for an indeterminate line, which is the point: a bar that has no
  /// total moves without claiming a position.
  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: Text(caption, style: AppType.section)),
            if (detail != null)
              Text(
                detail!,
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        ProgressLine(value: fraction),
        if (path != null) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            path!,
            style: AppType.monoSmall.copyWith(color: music.textDisabled),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: AppSpace.md),
        Text(
          note,
          style: AppType.metadata.copyWith(color: music.textDisabled),
        ),
      ],
    );
  }
}

/// The bar, and everything around it that proves it is moving.
class _Transferring extends StatelessWidget {
  const _Transferring({required this.batch, required this.progress});

  final IntakeBatch batch;
  final IntakeProgress? progress;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final fraction = batch.fraction ?? 0;
    final now = DateTime.now();
    final rate = progress?.rateBytesPerSecond(now);
    final left = progress?.remaining(now);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('${(fraction * 100).round()}%', style: AppType.section),
            const Spacer(),
            Text(
              // Two ways of saying the same thing, because they fail at
              // different moments: the byte figure is what the bar is drawn
              // from, and the song count is what somebody actually came here
              // with. A same-volume move flies through the first and makes
              // sense of the second.
              '${formatBytes(batch.doneBytes)} of '
              '${formatBytes(batch.totalBytes)}',
              style: AppType.metadata.copyWith(color: music.textSecondary),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        ProgressLine(value: fraction),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: Text(
                '${batch.doneFiles} of ${batch.totalFiles} songs',
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
            ),
            if (rate != null)
              Text(
                left == null
                    ? '${formatBytes(rate.round())}/s'
                    : '${formatBytes(rate.round())}/s · '
                        '${_roughly(left)} left',
                style: AppType.caption.copyWith(color: music.textDisabled),
              ),
          ],
        ),
        if (progress?.currentPath != null) ...[
          const SizedBox(height: AppSpace.xs),
          Row(
            children: [
              Expanded(
                child: Text(
                  progress!.currentPath!,
                  style: AppType.monoSmall.copyWith(color: music.textDisabled),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // How far into *this* file. The main bar is drawn from the whole
              // library, so a single 60 MB track moves it by a hair and holds
              // it there for several seconds — which is exactly the moment the
              // screen looks stuck. This number is the one that is visibly
              // climbing while that happens.
              if (progress!.currentTotalBytes > 0 &&
                  progress!.currentBytes > 0) ...[
                const SizedBox(width: AppSpace.sm),
                Text(
                  '${formatBytes(progress!.currentBytes)} of '
                  '${formatBytes(progress!.currentTotalBytes)}',
                  style: AppType.caption.copyWith(color: music.textDisabled),
                ),
              ],
            ],
          ),
        ],
        if (batch.failedFiles > 0) ...[
          const SizedBox(height: AppSpace.md),
          // Surfaced while it is happening rather than saved for the summary.
          // A run that is quietly failing every file should not look identical
          // to one that is working, for the twenty minutes it takes to finish.
          StatusLabel(
            '${pluralize(batch.failedFiles, 'song')} could not be brought in',
            tone: StatusTone.negative,
          ),
        ],
        const SizedBox(height: AppSpace.md),
        Text(
          batch.mode == IntakeMode.move
              ? 'You can stop this at any time. Everything already moved stays '
                  'moved, and the rest is left where it is.'
              : 'You can stop this at any time. Your original files are not '
                  'being changed.',
          style: AppType.metadata.copyWith(color: music.textDisabled),
        ),
      ],
    );
  }

  /// A duration somebody can read, rounded to what it is worth claiming.
  ///
  /// "About 4 minutes" rather than "4:07 remaining". The estimate is an
  /// average over a run whose files differ by twenty times in size, and
  /// printing it to the second would be claiming a precision it does not have
  /// — and inviting somebody to notice it was wrong.
  static String _roughly(Duration left) {
    if (left.inSeconds < 45) return 'under a minute';
    if (left.inMinutes < 60) return 'about ${left.inMinutes + 1} min';
    final hours = (left.inMinutes / 60).round();
    return 'about $hours ${hours == 1 ? 'hour' : 'hours'}';
  }
}

/// The tally, including the parts a progress bar is happy to forget.
///
/// Library-wide first, this-run second — the same ordering the phone's own
/// "music already on this phone" flow uses (`import_music_screen.dart`'s
/// `_Done`) and for the same reason: the sentence this whole flow exists to
/// be able to end on is how big the library is now, not how many files this
/// particular run happened to move.
class _Outcome extends StatelessWidget {
  const _Outcome({required this.batch});

  final IntakeBatch batch;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final verb = batch.mode == IntakeMode.move ? 'moved' : 'copied';
    final facts = LibraryFacts.of(context.watch<LibraryStore>());
    final sentence = facts.sentence;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${formatCount(facts.songs)} '
          '${facts.songs == 1 ? 'song' : 'songs'} · '
          '${formatCount(facts.albums)} '
          '${facts.albums == 1 ? 'album' : 'albums'} · '
          '${formatCount(facts.artists)} '
          '${facts.artists == 1 ? 'artist' : 'artists'}',
          style: AppType.section,
        ),
        if (sentence != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            sentence,
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
        const SizedBox(height: AppSpace.xs),
        Text(
          '${pluralize(batch.doneFiles, 'song')} $verb · '
          '${formatBytes(batch.doneBytes)}',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        if (batch.roots.isNotEmpty) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            'From ${batch.roots.join(', ')}',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        if (batch.duplicateFiles > 0)
          _Note(
            tone: StatusTone.neutral,
            label: 'Already had it',
            body: '${pluralize(batch.duplicateFiles, 'song')} was already in '
                'your library, so it was left where it was rather than '
                'brought in twice. Nothing was deleted.',
          ),
        if (batch.failedFiles > 0)
          _Note(
            tone: StatusTone.negative,
            label: "Couldn't bring in",
            body: '${pluralize(batch.failedFiles, 'song')} could not be '
                'brought in — usually because another program had the file '
                'open. They are untouched where they were. There is a list '
                'under Details.',
          ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.tone, required this.label, required this.body});

  final StatusTone tone;
  final String label;
  final String body;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StatusLabel(label, tone: tone),
          const SizedBox(height: AppSpace.xs),
          Text(
            body,
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// Everything a person does not need, one tap away.
///
/// §10 says technical detail is opt-in, and this is the shape it takes: shut
/// by default, and holding the two things somebody asks for when they suspect
/// something is wrong — which files failed and why, and what the run is
/// actually doing right now.
class _Details extends StatelessWidget {
  const _Details({
    required this.batch,
    required this.progress,
    required this.destination,
    required this.showActivity,
  });

  final IntakeBatch batch;
  final IntakeProgress? progress;
  final String? destination;

  /// Whether the feed belongs in here.
  ///
  /// False while the run is going, because it is up on the screen itself then —
  /// showing it in both places would be the same list twice on one page.
  final bool showActivity;

  @override
  Widget build(BuildContext context) {
    final problems = progress?.problems ?? const <IntakeEvent>[];
    final log = showActivity ? progress?.log ?? const <IntakeEvent>[] : const <IntakeEvent>[];

    return AdvancedDisclosure(
      label: 'Details',
      children: [
        _Facts(batch: batch, destination: destination),
        if (problems.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          _Problems(
            problems: problems,
            dropped: progress?.problemsDropped ?? 0,
          ),
        ],
        if (log.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          _Activity(log: log),
        ],
      ],
    );
  }
}

class _Facts extends StatelessWidget {
  const _Facts({required this.batch, required this.destination});

  final IntakeBatch batch;
  final String? destination;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    final rows = <(String, String)>[
      ('Mode', batch.mode.label),
      if (destination != null) ('Going to', destination!),
      ('Songs', '${batch.totalFiles}'),
      ('Brought in', '${batch.doneFiles}'),
      if (batch.duplicateFiles > 0) ('Already had', '${batch.duplicateFiles}'),
      if (batch.failedFiles > 0) ('Failed', '${batch.failedFiles}'),
      ('Total size', formatBytes(batch.totalBytes)),
      ('Run', batch.id),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (label, value) in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 110,
                  child: Text(
                    label,
                    style:
                        AppType.caption.copyWith(color: music.textDisabled),
                  ),
                ),
                Expanded(
                  child: SelectableText(
                    value,
                    style: AppType.monoSmall
                        .copyWith(color: music.textSecondary),
                    maxLines: 2,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The files that did not make it, and why.
///
/// Selectable, because the only useful thing to do with a path and an OS error
/// is paste them somewhere — into an explorer window, or into a message asking
/// somebody what it means.
class _Problems extends StatelessWidget {
  const _Problems({required this.problems, required this.dropped});

  final List<IntakeEvent> problems;
  final int dropped;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UtilityLabel('Problems', trailing: '${problems.length + dropped}'),
        const SizedBox(height: AppSpace.xs),
        for (final problem in problems)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  problem.sourcePath,
                  style: AppType.monoSmall
                      .copyWith(color: music.textSecondary),
                  maxLines: 2,
                ),
                if (problem.detail != null)
                  SelectableText(
                    problem.detail!,
                    style:
                        AppType.caption.copyWith(color: music.negative),
                    maxLines: 3,
                  ),
              ],
            ),
          ),
        if (dropped > 0)
          Text(
            'and $dropped more',
            style: AppType.caption.copyWith(color: music.textDisabled),
          ),
      ],
    );
  }
}

/// What has just happened, newest first.
///
/// The part that answers "is this thing still working?" without anybody having
/// to interpret a number. Lines appear as files settle, so a run that is alive
/// looks alive even while the bar is held still by one large file.
class _Activity extends StatelessWidget {
  const _Activity({required this.log});

  final List<IntakeEvent> log;

  /// Enough to see movement, few enough that the section stays a detail.
  static const _shown = 12;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final recent = log.take(_shown).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Recent activity'),
        const SizedBox(height: AppSpace.xs),
        for (final event in recent)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xxs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 74,
                  child: Text(
                    _word(event.outcome),
                    style: AppType.caption.copyWith(color: _tone(event, music)),
                  ),
                ),
                Expanded(
                  child: Text(
                    event.sourcePath,
                    style: AppType.monoSmall
                        .copyWith(color: music.textDisabled),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// A word per outcome, never a colour alone — §9, and it matters more here
  /// than usual because this list is read at a glance while waiting.
  static String _word(IntakeOutcome outcome) => switch (outcome) {
        IntakeOutcome.done => 'brought in',
        IntakeOutcome.duplicate => 'already had',
        IntakeOutcome.failed => 'failed',
        IntakeOutcome.skipped => 'skipped',
        IntakeOutcome.pending => 'waiting',
      };

  static Color _tone(IntakeEvent event, MusicTheme music) =>
      switch (event.outcome) {
        IntakeOutcome.failed => music.negative,
        IntakeOutcome.done => music.textSecondary,
        _ => music.textDisabled,
      };
}
