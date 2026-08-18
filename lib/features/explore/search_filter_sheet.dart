/// Everything a search can be narrowed by, in one place a thumb can reach.
///
/// The alternative — and it is what this screen was heading towards — is a row
/// of pills per question: one row for kinds, one for sources, one for
/// availability, one for sort. Four scrolling rows of pills above the results
/// is most of a phone screen spent on controls, and it gets worse with every
/// plugin somebody installs, because the sources row is the one row whose
/// length is not a design decision at all. So the pill row above the results
/// keeps the one question people ask constantly — *songs or albums or artists*
/// — and everything else moves in here, behind one small control, where it can
/// afford to be laid out as prose with room to explain itself.
///
/// ## Applied as they are tapped
///
/// There is no *Apply*. Every control writes through to the caller the moment
/// it is touched, so dragging the sheet away is not a way to lose work and does
/// not need to ask whether it was meant. That is also what makes the one
/// genuinely surprising control — *Clear*, which selects no sources at all —
/// safe to offer: its consequence is visible behind the sheet and undone by the
/// chip it puts under the search field.
///
/// ## Nothing in here names a service
///
/// The Sources section is generated from whatever the coordinator says is
/// installed and connected. This file has no list of providers, no icon table
/// keyed by name, and no special case for "the local one" beyond the flag the
/// source itself carries. A plugin for something nobody has thought of yet
/// appears here, in the right group, with its own name on it, without a line of
/// this file changing.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show showCupertinoModalPopup;
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../core/search/search_model.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';

/// Presents the filter sheet, in whichever shell the platform expects one in.
///
/// iOS gets a popover rising from the bottom edge with a Done in its own
/// header, which is the shape a modal that *edits* something takes there;
/// Android gets Material's bottom sheet with a grabber, dismissed by dragging
/// or tapping away. The body is the same object in both, which is the split
/// `core/widgets/adaptive.dart` already makes everywhere else in the app: the
/// interaction is the platform's, the palette and the type are the product's.
///
/// Resolves when the sheet closes. There is nothing to return — every change
/// has already been handed to [onChanged].
Future<void> showSearchFilterSheet(
  BuildContext context, {
  required SearchFilters filters,
  required List<SearchSource> sources,
  required ValueChanged<SearchFilters> onChanged,
  List<String> languages = const [],
}) {
  final body = _FilterSheet(
    initial: filters,
    sources: sources,
    languages: languages,
    onChanged: onChanged,
  );

  if (AppPlatform.isCupertino) {
    return showCupertinoModalPopup<void>(
      context: context,
      // Read from the calling context rather than the builder's, the same as
      // [showAdaptiveMenu] does and for the same reason: the ground a sheet is
      // painted on is settled when the route is created, and a sheet is
      // short-lived enough that missing a theme change made while it is open is
      // not worth restructuring this to catch.
      builder: (sheetContext) => _CupertinoShell(
        ground: context.music.surface,
        child: body,
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.music.surface,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.topLarge),
    builder: (sheetContext) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SheetGrabber(),
        Flexible(child: body),
      ],
    ),
  );
}

/// The iOS shell: a rounded panel off the bottom edge, with the Done that
/// dismisses it.
///
/// `showCupertinoModalPopup` draws no chrome of its own — it is the same route
/// an action sheet arrives on — so the panel, the ground and the header belong
/// to the caller. A grabber is deliberately not drawn here: iOS sheets that can
/// be edited carry a labelled dismiss, and a grabber *and* a Done is two ways
/// to close one sheet.
class _CupertinoShell extends StatelessWidget {
  const _CupertinoShell({required this.ground, required this.child});

  final Color ground;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      decoration: BoxDecoration(
        color: ground,
        borderRadius: AppRadii.topLarge,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.md,
                AppSpace.md,
                AppSpace.md,
                AppSpace.xs,
              ),
              child: Row(
                children: [
                  const Expanded(child: Text('Filters', style: AppType.title)),
                  GestureDetector(
                    onTap: () => Navigator.of(context).maybePop(),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      height: AppSizes.minTouchTarget,
                      child: Center(
                        child: Text(
                          'Done',
                          style: AppType.control.copyWith(
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({
    required this.initial,
    required this.sources,
    required this.languages,
    required this.onChanged,
  });

  final SearchFilters initial;
  final List<SearchSource> sources;
  final List<String> languages;
  final ValueChanged<SearchFilters> onChanged;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late SearchFilters _filters = widget.initial;

  void _apply(SearchFilters next) {
    setState(() => _filters = next);
    widget.onChanged(next);
  }

  /// Which source rows are ticked.
  ///
  /// Null in [SearchFilters.sourceIds] means every source, so it draws as every
  /// box ticked — which is both true and the state somebody expects to find
  /// before they have narrowed anything. The distinction the field exists to
  /// carry is on the way *out* of this widget, not the way in.
  Set<String> get _ticked =>
      _filters.sourceIds ?? {for (final source in widget.sources) source.id};

  /// Writes a source selection back, collapsing "all of them" to null.
  ///
  /// This is the one line the whole nullable-versus-empty design turns on, and
  /// it goes both ways. Ticking the last box by hand is indistinguishable from
  /// never having narrowed at all *today*, and would stop being so the moment a
  /// plugin is installed — a saved set of five ids would silently exclude the
  /// sixth source, forever, with nothing on screen saying why. So a full
  /// selection is stored as null, which means "every source, including ones
  /// that arrive later", and the chip row correctly shows nothing.
  ///
  /// The empty set is stored as the empty set and is never collapsed to
  /// anything. Somebody who hits Clear has said *no sources*, and answering
  /// that with every source would be the app overruling the only unambiguous
  /// instruction on this sheet.
  void _select(Set<String> next) {
    final everything = widget.sources.isNotEmpty &&
        widget.sources.every((source) => next.contains(source.id));
    _apply(
      everything
          ? _filters.copyWith(clearSourceIds: true)
          : _filters.copyWith(sourceIds: next),
    );
  }

  void _toggle(SearchSource source) {
    Haptics.toggle();
    final next = {..._ticked};
    if (!next.remove(source.id)) next.add(source.id);
    _select(next);
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final ticked = _ticked;

    // Three groups, in the order somebody would think of them: the phone in
    // their hand, the machines they have paired, then the services they have
    // installed. Composed by walking the list the coordinator handed over
    // rather than by asking for three lists, so a source that fits none of the
    // three — and there will be one eventually — still lands somewhere rather
    // than vanishing.
    final thisDevice = <SearchSource>[];
    final libraries = <SearchSource>[];
    final plugins = <SearchSource>[];
    for (final source in widget.sources) {
      if (source.isThisDevice) {
        thisDevice.add(source);
      } else if (source.isPlugin) {
        plugins.add(source);
      } else {
        libraries.add(source);
      }
    }

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.xs,
        AppSpace.md,
        AppSpace.xl,
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: UtilityLabel(
                'Sources',
                trailing: '${ticked.length}/${widget.sources.length}',
              ),
            ),
            _TextAction(
              label: 'Select all',
              onTap: () {
                Haptics.toggle();
                _select({for (final source in widget.sources) source.id});
              },
            ),
            const SizedBox(width: AppSpace.sm),
            _TextAction(
              label: 'Clear',
              onTap: () {
                Haptics.toggle();
                // Deliberately not routed through [_select]: an empty set is
                // the one selection that must survive untouched.
                _apply(_filters.copyWith(sourceIds: const {}));
              },
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        for (final group in [
          (label: 'This device', sources: thisDevice),
          (label: 'Libraries', sources: libraries),
          (label: 'Plugins', sources: plugins),
        ])
          // A heading for a group with nothing in it is a heading that
          // describes the absence of a feature. A phone with no plugins
          // installed should not be told it has a plugins section.
          if (group.sources.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpace.sm,
                bottom: AppSpace.xxs,
              ),
              child: Text(
                group.label,
                style: AppType.caption.copyWith(color: music.textDisabled),
              ),
            ),
            for (final source in group.sources)
              _SourceRow(
                source: source,
                selected: ticked.contains(source.id),
                onTap: () => _toggle(source),
              ),
          ],
        if (widget.sources.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Text(
              'Nothing is connected yet, so a search has only this phone to '
              'ask.',
              style: AppType.metadata.copyWith(color: music.textSecondary),
            ),
          ),

        // Language sits here in the design and appears the moment anything can
        // name one.
        //
        // It is drawn from a list handed in rather than from a fixed set of
        // languages, because baking one in is exactly what §5 asks this product
        // not to do — a hard-coded dozen is a statement about whose music is
        // expected. Until a source publishes the tags on what it returned there
        // is nothing to choose between, and a picker with one option is a
        // control that cannot change anything.
        if (widget.languages.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          const UtilityLabel('Language'),
          _MenuRow(
            value: _filters.language ?? 'Any language',
            onTap: () => showAdaptiveMenu(
              context,
              title: 'Language',
              actions: [
                AdaptiveAction(
                  label: 'Any language',
                  onPressed: () => _apply(_filters.copyWith(clearLanguage: true)),
                ),
                for (final language in widget.languages)
                  AdaptiveAction(
                    label: language,
                    onPressed: () =>
                        _apply(_filters.copyWith(language: language)),
                  ),
              ],
            ),
          ),
        ],

        const SizedBox(height: AppSpace.lg),
        const UtilityLabel('Availability'),
        const SizedBox(height: AppSpace.xs),
        AdaptiveSegmentedControl(
          labels: [
            for (final value in AvailabilityFilter.values) value.label,
          ],
          index: AvailabilityFilter.values.indexOf(_filters.availability),
          onChanged: (index) => _apply(
            _filters.copyWith(availability: AvailabilityFilter.values[index]),
          ),
        ),

        const SizedBox(height: AppSpace.lg),
        const UtilityLabel('Downloaded'),
        const SizedBox(height: AppSpace.xs),
        AdaptiveSegmentedControl(
          labels: const ['Any', 'Downloaded'],
          index: _filters.downloadedOnly ? 1 : 0,
          onChanged: (index) =>
              _apply(_filters.copyWith(downloadedOnly: index == 1)),
        ),

        const SizedBox(height: AppSpace.lg),
        const UtilityLabel('Explicit'),
        const SizedBox(height: AppSpace.xs),
        AdaptiveSegmentedControl(
          labels: const ['Include', 'Exclude'],
          index: _filters.includeExplicit ? 0 : 1,
          onChanged: (index) =>
              _apply(_filters.copyWith(includeExplicit: index == 0)),
        ),

        const SizedBox(height: AppSpace.lg),
        const UtilityLabel('Sort by'),
        // A menu rather than a fifth segmented control. [AdaptiveSegmentedControl]
        // says two to four in its own doc, and it is right — five segments on a
        // phone gives each of them about sixty points, which turns "Relevance"
        // into an ellipsis.
        _MenuRow(
          value: _filters.sort.label,
          onTap: () => showAdaptiveMenu(
            context,
            title: 'Sort by',
            actions: [
              for (final sort in SearchSort.values)
                AdaptiveAction(
                  label: sort.label,
                  onPressed: () => _apply(_filters.copyWith(sort: sort)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One source, ticked or not.
///
/// The state under the name is the whole reason this is a row rather than a
/// pill: a source that is asleep, needs re-authorising or has been switched off
/// returns nothing, and a person who cannot see *which* of those it is has no
/// way to tell an empty answer from a broken one. [SourceAvailability] keeps
/// those three apart on purpose, and this is where that pays for itself.
class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.source,
    required this.selected,
    required this.onTap,
  });

  final SearchSource source;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    // A source that publishes a catalogue but cannot be queried is listed and
    // not offered. Leaving it out entirely would leave somebody who installed it
    // for search looking for a row that is never going to appear; a tick beside
    // it would promise an answer it has already said it cannot give.
    final note = !source.canSearch
        ? 'Cannot be searched'
        : source.availability.canAnswer
            ? null
            : source.availability.label;
    final live = source.canSearch;

    return Semantics(
      button: live,
      selected: selected,
      label: note == null ? source.name : '${source.name}, $note',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: live ? onTap : null,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              // Present or absent rather than a box that fills, which is the
              // list idiom on both platforms once a row is this wide — and it
              // spends no colour, which this design keeps for playback.
              SizedBox(
                width: AppSpace.lg,
                child: selected && live
                    ? Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: music.textPrimary,
                      )
                    : null,
              ),
              Expanded(
                child: Text(
                  source.name,
                  style: AppType.body.copyWith(
                    color: live ? music.textPrimary : music.textDisabled,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (note != null) ...[
                const SizedBox(width: AppSpace.sm),
                Text(
                  note,
                  style: AppType.caption.copyWith(color: music.textDisabled),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A row whose value opens a menu — the shape a long list of choices takes on a
/// sheet that is already several controls tall.
class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.value, required this.onTap});

  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: value,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              Expanded(child: Text(value, style: AppType.body)),
              Icon(
                Icons.expand_more_rounded,
                size: 20,
                color: music.textDisabled,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// *Select all* and *Clear*, set in the same quiet register a section header's
/// trailing action is.
class _TextAction extends StatelessWidget {
  const _TextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
          child: Text(
            label.toUpperCase(),
            style: AppType.utility.copyWith(color: context.music.textSecondary),
          ),
        ),
      ),
    );
  }
}
