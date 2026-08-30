/// The row that says, in words, why the results are the results.
///
/// A search that has been narrowed looks exactly like a search that has not:
/// fewer rows, and no explanation. Before this the only way to find out why a
/// song was missing was to reopen the filter sheet and read it — which is
/// asking somebody to audit an interface in order to trust it, and the reason
/// filter sheets get opened, changed, forgotten and then blamed for a library
/// that "lost" something.
///
/// So every active narrowing is drawn as a small removable chip under the
/// field. Not as a summary sentence, and not as a count of active filters: a
/// sentence cannot be undone by tapping it, and "3 filters" is the thing being
/// explained rather than the explanation.
///
/// ## Derived, never mirrored
///
/// [describeFilters] diffs a [SearchFilters] against [SearchFilters.none] and
/// hands back one entry per difference, each carrying the filters *with that
/// difference removed*. Nothing in this file holds a second copy of the filter
/// state, which is what stops the row and the sheet drifting apart — the bug
/// this shape exists to make impossible is a chip that says `Japanese ×` after
/// the language has already been cleared somewhere else.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/search/search_model.dart';
import '../../design/design.dart';

/// One thing that is currently narrowing the search, and the way to stop it.
class ActiveFilter {
  const ActiveFilter({required this.label, required this.without});

  /// How this reads on the chip. Short enough to sit beside three others.
  final String label;

  /// The same filters with this one narrowing lifted, ready to be applied.
  final SearchFilters without;
}

/// Every narrowing currently in force, in the order they are drawn.
///
/// [sources] is needed only to put a name on a source id — the ids are
/// meaningless to a reader, and a chip reading `dev-4f21 ×` would be worse than
/// no chip at all. A selected id with no matching source is dropped rather than
/// guessed at, on the same principle: a source that has gone away has stopped
/// narrowing anything the reader can act on.
List<ActiveFilter> describeFilters(
  SearchFilters filters,
  List<SearchSource> sources,
) {
  final active = <ActiveFilter>[];

  for (final type in SearchContentType.values) {
    if (!filters.contentTypes.contains(type)) continue;
    active.add(
      ActiveFilter(
        label: type.label,
        without: filters.copyWith(
          contentTypes: {...filters.contentTypes}..remove(type),
        ),
      ),
    );
  }

  final language = filters.language;
  if (language != null) {
    active.add(
      ActiveFilter(
        label: language,
        without: filters.copyWith(clearLanguage: true),
      ),
    );
  }

  // Sources are the one narrowing with three states rather than two, and all
  // three have to be sayable.
  //
  // Null is "every source" and draws nothing, because nothing is being
  // narrowed. The empty set is "no source", which is a deliberate act with a
  // very visible consequence and therefore gets a chip of its own — somebody
  // who hit Clear and then forgot is otherwise looking at a permanently empty
  // search with no clue on screen. Anything in between draws one chip per
  // selected source, named.
  final selected = filters.sourceIds;
  if (selected != null) {
    if (selected.isEmpty) {
      active.add(
        ActiveFilter(
          label: 'No sources',
          without: filters.copyWith(clearSourceIds: true),
        ),
      );
    } else {
      for (final source in sources) {
        if (!selected.contains(source.id)) continue;
        final rest = {...selected}..remove(source.id);
        active.add(
          ActiveFilter(
            label: source.name,
            // Removing the last source chip means "stop narrowing by source",
            // which is every source and not none. A × on a chip is always an
            // undo of the narrowing it names; making the last one land on the
            // empty set would turn the row's own affordance into the one action
            // nobody wants, and would do it silently.
            without: rest.isEmpty
                ? filters.copyWith(clearSourceIds: true)
                : filters.copyWith(sourceIds: rest),
          ),
        );
      }
    }
  }

  if (filters.availability != AvailabilityFilter.any) {
    active.add(
      ActiveFilter(
        label: filters.availability.label,
        without: filters.copyWith(availability: AvailabilityFilter.any),
      ),
    );
  }

  if (filters.downloadedOnly) {
    active.add(
      ActiveFilter(
        label: 'Downloaded',
        without: filters.copyWith(downloadedOnly: false),
      ),
    );
  }

  if (!filters.includeExplicit) {
    active.add(
      ActiveFilter(
        label: 'No explicit',
        without: filters.copyWith(includeExplicit: true),
      ),
    );
  }

  if (filters.sort != SearchSort.relevance) {
    active.add(
      ActiveFilter(
        // Prefixed, unlike every other chip, because the sort labels are nouns
        // that read as filters without it — a bare `Artist ×` beside
        // `SoundCloud ×` looks like a narrowing to one artist.
        label: 'Sorted by ${filters.sort.label.toLowerCase()}',
        without: filters.copyWith(sort: SearchSort.relevance),
      ),
    );
  }

  return active;
}

/// The chips themselves.
class ActiveFilterChips extends StatelessWidget {
  const ActiveFilterChips({
    required this.filters,
    required this.sources,
    required this.onChanged,
    super.key,
  });

  final SearchFilters filters;
  final List<SearchSource> sources;

  /// Applied straight away. There is no confirming a chip — the whole point of
  /// it is that the narrowing it names is one tap from being gone.
  final ValueChanged<SearchFilters> onChanged;

  @override
  Widget build(BuildContext context) {
    final active = describeFilters(filters, sources);
    if (active.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      // The full touch minimum. A 28pt chip with a 12pt × inside it is exactly
      // the size of target a thumb misses, and missing this one re-runs a
      // search instead of clearing a filter.
      height: AppSizes.minTouchTarget,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        // One past the chips for *Clear all*, and only when there is more than
        // one thing to clear. Offering it beside a single chip would be two
        // controls doing the same job eight pixels apart.
        itemCount: active.length + (active.length > 1 ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
        itemBuilder: (context, index) {
          if (index == active.length) {
            return _ClearAll(
              onTap: () {
                onChanged(
                  // Everything the sheet and the pill row own, back to nothing
                  // — which for sources is null and never the empty set.
                  filters.copyWith(
                    clearSourceIds: true,
                    clearLanguage: true,
                    contentTypes: const {},
                    availability: AvailabilityFilter.any,
                    downloadedOnly: false,
                    includeExplicit: true,
                    sort: SearchSort.relevance,
                  ),
                );
              },
            );
          }

          final filter = active[index];
          return _Chip(
            label: filter.label,
            onRemove: () => onChanged(filter.without),
          );
        },
      ),
    );
  }
}

/// One narrowing, with its own undo attached.
///
/// The same pill the browse row is drawn as, plus a ×. It is deliberately not
/// the *selected* pill: these are not choices among alternatives, they are
/// statements of what is currently true, and giving them the raised surface a
/// selector reserves for "this one is lit" would make the two rows look like
/// one row that had lost track of itself.
///
/// The press is [Pressable]'s compression rather than its wash, on the same
/// argument every other chip in the product makes: a pill has a border and a
/// shape of its own, so a rectangle of overlay drawn behind one reads as a
/// second object appearing rather than as the chip giving under a finger. What
/// it replaces is a bare `GestureDetector`, which answered a thumb with nothing
/// at all until the search behind it re-ran — on the one control in the row
/// whose entire purpose is to be tapped once and be gone.
class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onRemove});

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: 'Remove filter $label',
      excludeSemantics: true,
      child: Pressable(
        onTap: onRemove,
        overlay: false,
        pressedScale: Pressable.cardScale,
        haptic: PressHaptic.toggle,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
          decoration: BoxDecoration(
            borderRadius: AppRadii.allPill,
            border: Border.all(color: music.divider),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: AppType.control.copyWith(color: music.textSecondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(width: AppSpace.xxs),
              Icon(Icons.close_rounded, size: 14, color: music.textDisabled),
            ],
          ),
        ),
      ),
    );
  }
}

/// The one control that is not a chip, and does not look like one.
///
/// Bare type on the canvas rather than a pill, so it takes the wash the chips
/// beside it cannot: there is no border here for an overlay to argue with, and
/// a word with nothing drawn round it is the one thing in this row that needs
/// the press to be visible somewhere.
class _ClearAll extends StatelessWidget {
  const _ClearAll({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Clear all filters',
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        borderRadius: AppRadii.allPill,
        haptic: PressHaptic.toggle,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
        child: Center(
          child: Text(
            'Clear all',
            style: AppType.control.copyWith(color: context.music.textPrimary),
          ),
        ),
      ),
    );
  }
}
