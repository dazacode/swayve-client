import 'package:material_ui/material_ui.dart';

import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import '../../desktop/intake/music_place.dart';
import 'music_place_row.dart';

/// "Where's your music?" — the first thing setup asks, and the one question
/// the app should never make somebody answer from memory.
///
/// The screen exists because of a real conversation: asked which folder their
/// music was in, somebody answered "I store it in many places", and asked
/// again for one folder, "yea" — there isn't one. Every music app that opens a
/// folder picker here is asking a question that has no answer, and the honest
/// response is not a better picker. It is to go and look.
///
/// Presentational on purpose: it holds no sweep, no selection and no
/// filesystem. Everything arrives as state and leaves as a callback, which is
/// what lets the whole flow be driven in a widget test without a disk.
class FindMusicView extends StatelessWidget {
  const FindMusicView({
    required this.sweeping,
    required this.hasSwept,
    required this.places,
    required this.selected,
    required this.onToggle,
    required this.onSweep,
    required this.onStop,
    required this.onAddFolder,
    required this.onContinue,
    this.currentPath,
    this.filesSoFar = 0,
    super.key,
  });

  final bool sweeping;

  /// Whether a sweep has finished at least once. Distinct from having found
  /// nothing: "no music yet" and "no music on this computer" are different
  /// sentences and only one of them is discouraging.
  final bool hasSwept;

  final List<MusicPlace> places;
  final Set<String> selected;

  final String? currentPath;
  final int filesSoFar;

  final ValueChanged<MusicPlace> onToggle;
  final VoidCallback onSweep;
  final VoidCallback onStop;
  final VoidCallback onAddFolder;

  /// Null when nothing is ticked, which disables the button rather than
  /// letting somebody walk into an empty intake.
  final VoidCallback? onContinue;

  Iterable<MusicPlace> get _selectable =>
      places.where((place) => !place.alreadyInLibrary);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.lg),
          child: _Headline(
            width: width,
            sweeping: sweeping,
            hasSwept: hasSwept,
            places: places,
            currentPath: currentPath,
            filesSoFar: filesSoFar,
          ),
        ),
        Expanded(
          child: places.isEmpty
              ? _Nothing(
                  sweeping: sweeping,
                  hasSwept: hasSwept,
                  onSweep: onSweep,
                  onAddFolder: onAddFolder,
                )
              // Lazy, per §11. A sweep of a full drive can legitimately return
              // the cap of thirty places, and this list is also being appended
              // to while it scrolls.
              : ListView.separated(
                  itemCount: places.length,
                  separatorBuilder: (context, _) => Divider(
                    height: 1,
                    thickness: 1,
                    color: context.music.divider,
                  ),
                  itemBuilder: (context, index) {
                    final place = places[index];
                    return MusicPlaceRow(
                      place: place,
                      selected: selected.contains(place.path),
                      onChanged: place.alreadyInLibrary
                          ? null
                          : (_) => onToggle(place),
                    );
                  },
                ),
        ),
        _Footer(
          sweeping: sweeping,
          hasSwept: hasSwept,
          selectedPlaces: [
            for (final place in _selectable)
              if (selected.contains(place.path)) place,
          ],
          onSweep: onSweep,
          onStop: onStop,
          onAddFolder: onAddFolder,
          onContinue: onContinue,
        ),
      ],
    );
  }
}

class _Headline extends StatelessWidget {
  const _Headline({
    required this.width,
    required this.sweeping,
    required this.hasSwept,
    required this.places,
    required this.currentPath,
    required this.filesSoFar,
  });

  final double width;
  final bool sweeping;
  final bool hasSwept;
  final List<MusicPlace> places;
  final String? currentPath;
  final int filesSoFar;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final total = places.fold<int>(0, (sum, place) => sum + place.fileCount);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Set up your library'),
        const SizedBox(height: AppSpace.xs),
        Text(
          // One headline on the page, carrying the state — the body below has
          // none of its own, so this is what has to tell somebody a sweep came
          // back with nothing.
          switch ((sweeping, hasSwept, places.isEmpty)) {
            (true, _, _) => 'LOOKING\nFOR MUSIC.',
            (false, true, true) => 'NO MUSIC\nFOUND.',
            _ => "WHERE'S\nYOUR MUSIC?",
          },
          style: AppType.heroFor(width),
        ),
        const SizedBox(height: AppSpace.md),
        if (sweeping)
          _Searching(currentPath: currentPath, filesSoFar: filesSoFar)
        else if (hasSwept && places.isNotEmpty)
          Text(
            'Found ${pluralize(total, 'song')} in '
            '${pluralize(places.length, 'place')}. Tick the ones you want.',
            style: AppType.body.copyWith(color: music.textSecondary),
          )
        else
          Text(
            "Most people's music ends up in more than one folder. Swayve can "
            'look for all of it, so you don\'t have to remember where it went.',
            style: AppType.body.copyWith(color: music.textSecondary),
          ),
      ],
    );
  }
}

/// What a running sweep says about itself.
///
/// No progress bar, deliberately. There is no denominator — the sweep does not
/// know how many folders a computer has until it has walked them — and a bar
/// that fills at an invented rate is a lie told at exactly the moment somebody
/// is deciding whether to trust this thing with their files. A live path and a
/// rising count prove it is working without claiming to know when it will stop.
class _Searching extends StatelessWidget {
  const _Searching({required this.currentPath, required this.filesSoFar});

  final String? currentPath;
  final int filesSoFar;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Row(
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            valueColor: AlwaysStoppedAnimation(music.accent),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            currentPath == null
                ? 'Starting…'
                : '$currentPath · ${pluralize(filesSoFar, 'song')} so far',
            style: AppType.monoSmall.copyWith(color: music.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Before the sweep, and after one that came back empty.
class _Nothing extends StatelessWidget {
  const _Nothing({
    required this.sweeping,
    required this.hasSwept,
    required this.onSweep,
    required this.onAddFolder,
  });

  final bool sweeping;
  final bool hasSwept;
  final VoidCallback onSweep;
  final VoidCallback onAddFolder;

  @override
  Widget build(BuildContext context) {
    if (sweeping) {
      // The headline is already saying so, and a second spinner underneath it
      // would be the same sentence twice.
      return const SizedBox.shrink();
    }

    // Deliberately not an `EmptyState`. That component brings its own
    // display-scale headline, and the page already has one directly above —
    // two hero headlines stacked is the one composition §"every screen earns
    // its own composition" forbids outright. Worse, before a sweep has run the
    // second one read "NOTHING FOUND YET", which describes a search that
    // failed rather than one nobody has started, on the first screen somebody
    // ever sees.
    final music = context.music;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSizes.maxProseWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hasSwept
                  ? 'Swayve looked through this computer and found nothing it '
                      'can play. If your music is on a drive that was '
                      'unplugged, connect it and look again — or point Swayve '
                      'straight at the folder.'
                  : 'This takes a minute or two, and nothing is moved or '
                      'changed by looking.',
              style: AppType.body.copyWith(color: music.textSecondary),
            ),
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              onPressed: hasSwept ? onAddFolder : onSweep,
              child: Text(
                hasSwept ? 'Choose a folder' : 'Look for my music',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The running total, and the way out.
///
/// The total is the point: somebody ticking boxes is deciding about an amount
/// of music and an amount of disk, and having to add four rows up in their
/// head is how they end up surprised later.
class _Footer extends StatelessWidget {
  const _Footer({
    required this.sweeping,
    required this.hasSwept,
    required this.selectedPlaces,
    required this.onSweep,
    required this.onStop,
    required this.onAddFolder,
    required this.onContinue,
  });

  final bool sweeping;
  final bool hasSwept;
  final List<MusicPlace> selectedPlaces;
  final VoidCallback onSweep;
  final VoidCallback onStop;
  final VoidCallback onAddFolder;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final songs = selectedPlaces.fold<int>(0, (sum, p) => sum + p.fileCount);
    final bytes = selectedPlaces.fold<int>(0, (sum, p) => sum + p.totalBytes);

    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(height: 1, thickness: 1, color: music.divider),
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              Expanded(
                child: Text(
                  selectedPlaces.isEmpty
                      ? 'Nothing chosen yet'
                      : '${pluralize(selectedPlaces.length, 'place')} · '
                          '${pluralize(songs, 'song')} · ${formatBytes(bytes)}',
                  style: AppType.metadata.copyWith(
                    color: selectedPlaces.isEmpty
                        ? music.textDisabled
                        : music.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpace.md),
              TextButton(
                onPressed: onAddFolder,
                child: const Text('Add a folder'),
              ),
              const SizedBox(width: AppSpace.xs),
              if (sweeping)
                OutlinedButton(onPressed: onStop, child: const Text('Stop'))
              else if (hasSwept)
                OutlinedButton(
                  onPressed: onSweep,
                  child: const Text('Look again'),
                ),
              const SizedBox(width: AppSpace.xs),
              FilledButton(
                onPressed: onContinue,
                child: Text(
                  selectedPlaces.isEmpty
                      ? 'Continue'
                      : 'Use ${pluralize(selectedPlaces.length, 'place')}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
