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
import '../../core/widgets/common.dart' hide SectionHeader;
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
///
/// Standalone from Explore, unlike the player's own sheets — reachable
/// straight from a tab with no other modal already open, so this is exactly
/// the shape of presentation that left the native tab bar sitting on top of
/// the "Add a plugin" action sheet before `ChromeBridge` existed. See its own
/// doc comment.
Future<void> showSearchFilterSheet(
  BuildContext context, {
  required SearchFilters filters,
  required List<SearchSource> sources,
  required ValueChanged<SearchFilters> onChanged,
  List<String> languages = const [],
}) {
  // No `ChromeBridge` call here any more: both branches below present a
  // `PopupRoute`, and `ChromeRouteObserver` recognises those on sight. See
  // `app/shell/chrome_policy.dart`.
  return _showSearchFilterSheet(
    context,
    filters: filters,
    sources: sources,
    onChanged: onChanged,
    languages: languages,
  );
}

Future<void> _showSearchFilterSheet(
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
    final music = context.music;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      // [Material], not the [Container] this used to be, and it is the one line
      // the sheet was actually missing rather than a styling preference.
      //
      // `showCupertinoModalPopup` puts a route on screen with no [Material]
      // anywhere above it — it is the same bare route an action sheet arrives
      // on. A [Text] in that position resolves its style against
      // `WidgetsApp`'s error fallback, which is red with a yellow *double
      // underline*. The product's own [AppType] styles then merge over the top
      // of that, and merging is exactly what hid the cause: they set colour,
      // size, weight and letter-spacing, so all of those looked right, but not
      // one of them sets `decoration` — so the yellow underline came through on
      // every string in the sheet, and the red showed wherever [AppType] left
      // the colour alone. It read as a stylesheet that had failed to load and
      // was a missing ancestor.
      //
      // The Android path never had this: `showModalBottomSheet` builds its
      // contents inside a [Material] of its own. That asymmetry is precisely
      // why it is worth a comment — the same body is correct in one shell and
      // broken in the other, and nothing about the widget tree says so.
      child: Material(
        color: ground,
        borderRadius: AppRadii.topLarge,
        clipBehavior: Clip.antiAlias,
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
                  AppSpace.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Filters',
                        // `copyWith(fontSize: 20)` on a token that is already
                        // 20 — the same style, written twice.
                        style: AppType.section,
                      ),
                    ),
                    Pressable(
                      onTap: () => Navigator.of(context).maybePop(),
                      borderRadius: AppRadii.allPill,
                      child: SizedBox(
                        height: AppSizes.minTouchTarget,
                        child: Center(
                          child: Text(
                            'Done',
                            style: AppType.control.copyWith(
                              color: music.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // A hairline under the header, so the title stays put visually
              // while the body scrolls under it rather than appearing to float
              // over a list that has no top.
              Divider(height: 1, thickness: 1, color: music.divider),
              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

/// A run of rows on one raised surface.
///
/// The sheet's ground is `surface`, so a group sitting on `surfaceRaised` reads
/// as a single object with several rows in it rather than as loose lines on a
/// page. That is the difference this sheet was missing most after the type was
/// fixed: seven controls with nothing but vertical space between them is a form,
/// and a form is what a filter sheet should least resemble.
///
/// The dividers are inset to the rows' own padding rather than run to the
/// card's edge — a hairline that stops short of the curve reads as deliberate,
/// one that runs into it reads as a clipping bug.
class _SheetCard extends StatelessWidget {
  const _SheetCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.surfaceRaised,
        borderRadius: AppRadii.allLarge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// The label over a group of controls, with its optional actions on the right.
class _SheetHeading extends StatelessWidget {
  const _SheetHeading({required this.label, this.trailing, this.actions});

  final String label;
  final String? trailing;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xs),
      child: Row(
        children: [
          Expanded(child: UtilityLabel(label, trailing: trailing)),
          ...?actions,
        ],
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

    // The source rows, assembled into one card rather than laid out loose.
    //
    // One card for all three groups, not one card each. The groups are a way of
    // ordering fifteen sources so they can be found, not three separate
    // questions — and three stacked cards on a phone would say they were.
    final sourceRows = <Widget>[];
    for (final group in [
      (label: 'This device', sources: thisDevice),
      (label: 'Libraries', sources: libraries),
      (label: 'Plugins', sources: plugins),
    ]) {
      // A heading for a group with nothing in it is a heading that describes
      // the absence of a feature. A phone with no plugins installed should not
      // be told it has a plugins section.
      if (group.sources.isEmpty) continue;
      if (sourceRows.isNotEmpty) sourceRows.add(const _CardRule());
      sourceRows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.md,
            AppSpace.sm,
            AppSpace.md,
            AppSpace.xxs,
          ),
          child: Text(
            group.label.toUpperCase(),
            style: AppType.utility.copyWith(color: music.textDisabled),
          ),
        ),
      );
      for (final source in group.sources) {
        sourceRows.add(
          _SourceRow(
            source: source,
            selected: ticked.contains(source.id),
            onTap: () => _toggle(source),
          ),
        );
      }
    }

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.md,
        AppSpace.md,
        AppSpace.xl,
      ),
      children: [
        _SheetHeading(
          label: 'Sources',
          trailing: widget.sources.isEmpty
              ? null
              : '${ticked.length}/${widget.sources.length}',
          actions: widget.sources.isEmpty
              ? null
              : [
                  _TextAction(
                    label: 'Select all',
                    onTap: () {
                      Haptics.toggle();
                      _select({for (final source in widget.sources) source.id});
                    },
                  ),
                  const SizedBox(width: AppSpace.md),
                  _TextAction(
                    label: 'Clear',
                    onTap: () {
                      Haptics.toggle();
                      // Deliberately not routed through [_select]: an empty set
                      // is the one selection that must survive untouched.
                      _apply(_filters.copyWith(sourceIds: const {}));
                    },
                  ),
                ],
        ),
        _SheetCard(
          children: widget.sources.isEmpty
              ? [
                  Padding(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: Text(
                      'Nothing is connected yet, so a search has only this '
                      'phone to ask.',
                      style: AppType.metadata.copyWith(
                        color: music.textSecondary,
                      ),
                    ),
                  ),
                ]
              : [...sourceRows, const SizedBox(height: AppSpace.xs)],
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
          const _SheetHeading(label: 'Language'),
          _SheetCard(
            children: [
              _MenuRow(
                value: _filters.language ?? 'Any language',
                onTap: () => showAdaptiveMenu(
                  context,
                  title: 'Language',
                  actions: [
                    AdaptiveAction(
                      label: 'Any language',
                      onPressed: () =>
                          _apply(_filters.copyWith(clearLanguage: true)),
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
          ),
        ],

        const SizedBox(height: AppSpace.lg),
        const _SheetHeading(label: 'Availability'),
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
        const _SheetHeading(label: 'Downloaded'),
        AdaptiveSegmentedControl(
          labels: const ['Any', 'Downloaded'],
          index: _filters.downloadedOnly ? 1 : 0,
          onChanged: (index) =>
              _apply(_filters.copyWith(downloadedOnly: index == 1)),
        ),

        const SizedBox(height: AppSpace.lg),
        const _SheetHeading(label: 'Explicit'),
        AdaptiveSegmentedControl(
          labels: const ['Include', 'Exclude'],
          index: _filters.includeExplicit ? 0 : 1,
          onChanged: (index) =>
              _apply(_filters.copyWith(includeExplicit: index == 0)),
        ),

        const SizedBox(height: AppSpace.lg),
        const _SheetHeading(label: 'Sort by'),
        // A menu rather than a fifth segmented control. [AdaptiveSegmentedControl]
        // says two to four in its own doc, and it is right — five segments on a
        // phone gives each of them about sixty points, which turns "Relevance"
        // into an ellipsis.
        _SheetCard(
          children: [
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
        ),
      ],
    );
  }
}

/// The hairline between two runs inside a [_SheetCard].
///
/// Inset to the rows' own padding rather than run to the card's edge, so the
/// rule never has to meet a corner radius — a hairline that stops short of the
/// curve reads as deliberate, one that runs into it reads as a clipping bug.
class _CardRule extends StatelessWidget {
  const _CardRule();

  @override
  Widget build(BuildContext context) => Divider(
        height: 1,
        thickness: 1,
        indent: AppSpace.md,
        endIndent: AppSpace.md,
        color: context.music.divider,
      );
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
      // Ticking a source on or off is a selection, so it clicks rather than
      // taps — see [Pressable].
      child: Pressable(
        onTap: live ? onTap : null,
        haptic: PressHaptic.toggle,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              // Present or absent rather than a box that fills, which is the
              // list idiom on both platforms once a row is this wide — and it
              // spends no colour, which this design keeps for playback.
              //
              // The slot is reserved whether or not the tick is drawn, so an
              // unticked row's name starts on the same left edge as a ticked
              // one. A list whose text shifts sideways as boxes are ticked is a
              // list that looks like it is being rebuilt rather than read.
              SizedBox(
                width: AppSpace.lg,
                child: selected && live
                    ? Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: music.accent,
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
      child: Pressable(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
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
      child: Pressable(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xxs,
          vertical: AppSpace.xs,
        ),
        child: Text(
          label.toUpperCase(),
          style: AppType.utility.copyWith(color: context.music.textSecondary),
        ),
      ),
    );
  }
}
