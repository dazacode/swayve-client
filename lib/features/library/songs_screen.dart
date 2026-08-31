import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'track_list_view.dart';
import '../player/play_actions.dart';

/// Every song in the library, sorted and playable as one long queue.
///
/// Utility register: a toolbar, then rows. Nothing here is a hero — this is the
/// screen people come to when they already know what they want.
class SongsScreen extends StatefulWidget {
  const SongsScreen({super.key, this.embedded = false});

  /// True when hosted inside the phone's Library tab, which supplies its own
  /// page heading.
  final bool embedded;

  @override
  State<SongsScreen> createState() => _SongsScreenState();
}

enum _SongSort {
  title('Title'),
  artist('Artist'),
  album('Album'),
  dateAdded('Recently added');

  const _SongSort(this.label);
  final String label;
}

class _SongsScreenState extends State<SongsScreen> {
  _SongSort _sort = _SongSort.title;

  /// Selected genre tab, lowercased for matching. Null is "All". Kept as the
  /// genre itself rather than a tab index, so a library reload that drops a
  /// genre from the top-N ranking degrades to "All" instead of silently
  /// pointing at whatever now sits at the old index.
  String? _genre;

  /// How many distinct genres get their own tab. A library with fifty
  /// one-off tags on ripped files should not produce fifty tabs — the masthead
  /// is for the handful of genres that actually describe the collection.
  static const _maxGenreTabs = 6;

  // The genre facets, held between builds for the same reason `_sorted` is:
  // recomputing them is a pass over every track, and this screen rebuilds for
  // reasons that have nothing to do with the library changing.
  List<Track>? _genresFrom;
  List<String?> _genreKeys = const [null];
  List<String> _genreLabels = const ['All'];
  List<int> _genreCounts = const [];

  void _refreshGenres(List<Track> tracks) {
    if (identical(_genresFrom, tracks)) return;

    final counts = <String, int>{};
    final display = <String, String>{};
    for (final track in tracks) {
      final raw = track.genre?.trim();
      if (raw == null || raw.isEmpty) continue;
      final key = raw.toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
      display.putIfAbsent(key, () => raw);
    }

    final ranked = counts.keys.toList()
      ..sort((a, b) {
        final byCount = counts[b]!.compareTo(counts[a]!);
        return byCount != 0 ? byCount : display[a]!.compareTo(display[b]!);
      });
    final top = ranked.take(_maxGenreTabs).toList();

    _genresFrom = tracks;
    _genreKeys = [null, for (final key in top) key];
    _genreLabels = ['All', for (final key in top) display[key]!];
    _genreCounts = [tracks.length, for (final key in top) counts[key]!];
  }

  // The sorted (and, when a genre tab is selected, filtered) view, held
  // between builds.
  //
  // Copying and re-sorting the whole library is O(n log n) over every track the
  // device knows about, and it was happening on every build — which on a phone
  // means on every frame that anything above this screen animated. The order
  // can only change when the sort or the genre filter does, or when the
  // library is reloaded, and all of those are observable, so the work is done
  // then and not again.
  List<Track>? _sorted;
  List<Track>? _sortedFrom;
  _SongSort? _sortedBy;
  String? _sortedGenre;

  List<Track> _order(List<Track> tracks, String? genre) {
    final cached = _sorted;
    if (cached != null &&
        _sortedBy == _sort &&
        _sortedGenre == genre &&
        identical(_sortedFrom, tracks)) {
      return cached;
    }

    final filtered = genre == null
        ? tracks
        : tracks.where(
            (t) => (t.genre?.trim().toLowerCase() ?? '') == genre,
          );

    final list = [...filtered];
    switch (_sort) {
      case _SongSort.title:
        list.sort(compareTracksByTitle);
      case _SongSort.artist:
        list.sort((a, b) {
          final byArtist =
              a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
          return byArtist != 0 ? byArtist : compareTracksByTitle(a, b);
        });
      case _SongSort.album:
        list.sort((a, b) {
          final byAlbum = a.albumKey.compareTo(b.albumKey);
          return byAlbum != 0 ? byAlbum : compareTracksInAlbum(a, b);
        });
      case _SongSort.dateAdded:
        list.sort(compareTracksByDateAddedDesc);
    }

    _sorted = list;
    _sortedFrom = tracks;
    _sortedBy = _sort;
    _sortedGenre = genre;
    return list;
  }

  @override
  Widget build(BuildContext context) {
    // The track list itself, not the store. `registerPlay` mutates a row in
    // place and notifies, which leaves this list identical — so starting a song
    // no longer rebuilds and re-sorts the whole library behind the player.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);
    _refreshGenres(source);

    // What this device is keeping back, and whether it is currently keeping it.
    // Both selected rather than watched: the phone's controller notifies on
    // every byte of a running sync, and this list must not rebuild at that rate.
    final onPhone = context.read<AppRole>().isMobile;
    final hidden = onPhone
        ? context.select<LibraryStore, int>((s) => s.hiddenCount)
        : 0;
    final showingHidden = onPhone &&
        context.select<MobileController, bool>((m) => m.showHiddenTracks);

    void toggleHidden() =>
        context.read<MobileController>().setShowHiddenTracks(!showingHidden);

    // Falls back to "All" the moment the selected genre drops out of the
    // top-N ranking, so the tab that reads as selected and the list that is
    // actually showing never disagree.
    final rawGenreIndex = _genreKeys.indexOf(_genre);
    final genreIndex = rawGenreIndex < 0 ? 0 : rawGenreIndex;
    final effectiveGenre = _genreKeys[genreIndex];

    final tracks = _order(source, effectiveGenre);
    final gutter = Layout.gutter(Layout.of(context));

    if (tracks.isEmpty) {
      // A library that is empty *because it is being filtered* is a different
      // situation from one with no music in it, and saying "no songs yet" over
      // a hundred songs sitting on a computer would be the app lying about its
      // own state. The way out is offered here rather than left in Settings.
      final empty = hidden > 0 && !showingHidden
          ? EmptyState(
              // Not "nothing in range", which reads like a radio failing to
              // find a station. The music exists, this phone knows exactly what
              // and where it is, and none of it is currently within reach —
              // which is a sentence about geography rather than about a fault
              // (§11).
              headline: 'YOUR MUSIC\nIS ELSEWHERE.',
              message: '${pluralize(hidden, 'song')} '
                  '${hidden == 1 ? 'lives' : 'live'} in libraries that are not '
                  'connected right now. Connect one to listen, or list them '
                  'here to see what is where.',
              actionLabel: 'Show everything',
              onAction: toggleHidden,
            )
          : const EmptyState(
              headline: 'NO SONGS\nYET.',
              message: 'Songs appear here once your library has been scanned '
                  'or synced.',
            );
      return widget.embedded ? empty : SafeArea(child: empty);
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            widget.embedded ? 0 : AppSpace.xl,
            gutter,
            AppSpace.md,
          ),
          child: _Toolbar(
            sort: _sort,
            showTitle: !widget.embedded,
            // The control appears only where there is something for it to do:
            // on the phone, and only once music exists that this device is not
            // holding. On the computer, and on a phone whose whole library is
            // downloaded, it would be a switch with nothing on either side of
            // it.
            hiddenControl: onPhone && (hidden > 0 || showingHidden),
            showingHidden: showingHidden,
            onToggleHidden: toggleHidden,
            onSort: (next) => setState(() => _sort = next),
            onPlay: () => _playAll(context, tracks),
            onShuffle: () => _playAll(context, tracks, shuffle: true),
          ),
        ),
        // Said out loud rather than left to be noticed. A list quietly missing
        // four songs in five is indistinguishable from a sync that went wrong,
        // and the fix for that is one sentence and one word to tap — not a trip
        // to Settings to find out whether the app is broken.
        if (onPhone && hidden > 0 && !showingHidden)
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.sm),
            child: _ElsewhereNote(count: hidden, onShow: toggleHidden),
          ),
        // Hidden rather than reduced to a lone "All" tab: a library where no
        // file carries genre metadata has nothing for a genre picker to pick
        // between, and a row that always reads as selected is not a control.
        if (_genreKeys.length > 1) ...[
          if (AppTouch.isPhone)
            _GenreChips(
              labels: _genreLabels,
              index: genreIndex,
              gutter: gutter,
              onChanged: (i) {
                Haptics.toggle();
                setState(() => _genre = _genreKeys[i]);
              },
            )
          else
            Padding(
              // No right gutter, deliberately — the same crop the desktop
              // Library's own masthead uses: the genre you are not on is meant
              // to be cut by the edge of the window, which is what says "there
              // is more this way" without a chevron.
              padding: EdgeInsets.only(left: gutter),
              child: PosterTabs(
                labels: _genreLabels,
                index: genreIndex,
                counts: _genreCounts,
                onChanged: (i) => setState(() => _genre = _genreKeys[i]),
              ),
            ),
          const SizedBox(height: AppSpace.md),
        ],
        Expanded(
          child: TrackListView(
            tracks: tracks,
            queueTitle: 'All songs',
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              0,
              gutter - AppSpace.xs,
              listBottomPadding(context).bottom,
            ),
          ),
        ),
      ],
    );

    return widget.embedded
        ? content
        : SafeArea(bottom: false, child: content);
  }

  void _playAll(
    BuildContext context,
    List<Track> tracks, {
    bool shuffle = false,
  }) {
    playAndShow(
      context,
      tracks,
      queueTitle: 'All songs',
      shuffle: shuffle,
    );
  }
}

/// The genre facets, on a phone: a row of pills, not a second masthead.
///
/// This used to be [PosterTabs] at [AppType.displayFor] — 32px at weight 900 —
/// sitting directly under the Library's own 44px masthead. Two mastheads
/// stacked is one masthead too many: the page had a headline saying "SONGS"
/// and, an inch below it, another headline of the same family saying "ALL",
/// and the eye cannot tell which of the two is the page. The genre picker was
/// always the smaller decision of the two, and it now looks like the smaller
/// decision.
///
/// The visual is the one the search filters already use — a pill, an outline,
/// the raised surface when selected, [AppType.control] for the label. That is
/// deliberate rather than convenient: a genre and a result-type filter are the
/// same kind of object (a narrowing of what is listed, restated as a row above
/// the list), and giving them two different chip shapes would be inventing a
/// third idiom for the second copy of one idea. Selection is a surface step
/// and not the accent, for the reason §8 gives: the accent means "this is the
/// live thing", and a filter is neither live nor a thing.
///
/// The counts the masthead carried as superscripts are dropped here. A
/// superscript figure is a piece of editorial setting and it belongs on a
/// headline; inside a 14px pill it is just a number crowding a word, and the
/// list directly underneath is the count.
class _GenreChips extends StatelessWidget {
  const _GenreChips({
    required this.labels,
    required this.index,
    required this.gutter,
    required this.onChanged,
  });

  final List<String> labels;
  final int index;

  /// Applied as the list's own padding rather than as a `Padding` around it,
  /// so the first and last chip scroll past the gutter instead of stopping
  /// short of it.
  final double gutter;

  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      // The full touch minimum rather than the `AppSpace.xl` the desktop
      // filter row uses. This row only exists on a phone, and a 32pt pill is
      // the exact size of target this pass exists to stop shipping.
      height: AppTouch.minTarget,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: gutter),
        itemCount: labels.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
        itemBuilder: (context, i) {
          final active = i == index;
          final music = context.music;

          return Semantics(
            button: true,
            selected: active,
            label: labels[i],
            excludeSemantics: true,
            // Compression and a selection click, as every other chip row in
            // the product now takes — see [Pressable].
            child: Pressable(
              onTap: () => onChanged(i),
              overlay: false,
              pressedScale: Pressable.cardScale,
              haptic: PressHaptic.toggle,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.fast),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                decoration: BoxDecoration(
                  color: active ? music.surfaceRaised : Colors.transparent,
                  borderRadius: AppRadii.allPill,
                  border: Border.all(
                    color: active ? music.dividerStrong : music.divider,
                  ),
                ),
                child: Text(
                  labels[i],
                  style: AppType.control.copyWith(
                    color: active ? music.textPrimary : music.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The one row of controls above the list: play, shuffle, sort.
///
/// This used to open with `UtilityLabel('Songs', trailing: count)` — the
/// count restated a few dozen pixels below wherever it had already been set:
/// the phone's Library masthead carries it as a superscript on the "Songs"
/// tab, and the desktop sidebar's `_LibraryStats` keeps it in view on every
/// screen. Neither reader needed a third copy, so the row now opens with
/// whatever heading it has (desktop's page title, or nothing on the phone)
/// and lets the controls stand on their own.
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.sort,
    required this.showTitle,
    required this.hiddenControl,
    required this.showingHidden,
    required this.onToggleHidden,
    required this.onSort,
    required this.onPlay,
    required this.onShuffle,
  });

  final _SongSort sort;

  /// Whether this device has anything to hide, and therefore anything to show.
  final bool hiddenControl;

  /// Whether songs not stored on this device are currently listed.
  final bool showingHidden;
  final VoidCallback onToggleHidden;

  /// The desktop reaches this screen from the sidebar and needs to be told
  /// where it is. The phone arrives under the Library heading and does not.
  final bool showTitle;

  final ValueChanged<_SongSort> onSort;
  final VoidCallback onPlay;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Expanded even with nothing in it on the phone: it is what pushes
        // shuffle, sort and play to the trailing edge instead of leaving them
        // stranded against the left gutter.
        Expanded(
          child: showTitle
              ? Text('All songs', style: AppType.heading)
              : const SizedBox.shrink(),
        ),
        const SizedBox(width: AppSpace.sm),
        // Leading the utility group, before shuffle and sort, because it
        // changes *what is in the list* while those two only change its order.
        if (hiddenControl)
          HoverTip(
            // The two states are named for what the *list* contains, not for
            // what the app is withholding. "Hidden tracks" made the quieter
            // half of somebody's library sound like something being kept from
            // them; it is simply music whose library is away (§11).
            message: showingHidden
                ? 'List only what plays right now'
                : 'List music from libraries that are away',
            child: TransportButton(
              icon: showingHidden
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_rounded,
              // The label states the state as well as the action, because the
              // two glyphs are a single shape apart and a reader gets no
              // benefit at all from "toggle".
              semanticLabel: showingHidden
                  ? 'Listing every library. Show only what plays right now'
                  : 'Listing what plays right now. Show music from libraries '
                      'that are away',
              onPressed: onToggleHidden,
            ),
          ),
        TransportButton(
          icon: Icons.shuffle_rounded,
          semanticLabel: 'Shuffle all songs',
          onPressed: onShuffle,
        ),
        _SortMenu(sort: sort, onSelected: onSort),
        const SizedBox(width: AppSpace.xs),
        // The one filled circle on the screen. Nothing else in the product is
        // one, which is what makes it findable without being read.
        PlayButton(
          isPlaying: false,
          size: PlayButton.small,
          onPressed: onPlay,
        ),
      ],
    );
  }
}

/// One line under the toolbar naming what is not on screen.
///
/// Type on the canvas, not a card and not a coloured banner. Nothing has gone
/// wrong — the phone is doing exactly what it was asked to — and a warning
/// panel would make an ordinary state read as a fault. It is set at caption
/// weight for the same reason: it is a footnote about the list, and it must not
/// compete with the songs underneath it.
///
/// This line used to read "687 songs not available right now", and that
/// sentence is the reason §11 exists. It described a working app in the
/// vocabulary of a broken one: nothing is *unavailable*, the music is simply
/// kept somewhere this phone cannot see from here, and it comes back the moment
/// that machine is around. What the line names now is a place — songs in
/// libraries that are away — which is both the truth and an explanation.
///
/// [count] is what the library is holding back rather than a count of
/// everything out of reach, and the wording is careful to claim only that.
/// A liked song from a sleeping library stays listed however this switch is
/// set (see `LibraryStore`), so it is drawn dimmed in the list *and* is not
/// part of this number — which is exactly right for a line whose subject is
/// "what you are not seeing".
class _ElsewhereNote extends StatelessWidget {
  const _ElsewhereNote({required this.count, required this.onShow});

  final int count;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '${pluralize(count, 'song')} in libraries that are not connected '
          'right now, so they are not listed. Show them',
      excludeSemantics: true,
      // The whole line is the control, and it was about twenty-one points tall
      // — a strip of caption type with four points of padding round it, holding
      // the only way back to several hundred songs. It is grown to the platform
      // floor here rather than at the "Show" word, because a target that is only
      // the last word of a sentence is a target nobody aims at.
      child: Pressable(
        onTap: onShow,
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: AppTouch.minTarget),
          child: Row(
            children: [
              Icon(
                Icons.visibility_off_rounded,
                size: 14,
                color: context.music.textDisabled,
              ),
              const SizedBox(width: AppSpace.xs),
              Expanded(
                child: Text(
                  '${pluralize(count, 'song')} in libraries that are away',
                  style: AppType.caption.copyWith(
                    color: context.music.textDisabled,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Text(
                'Show',
                style: AppType.caption.copyWith(color: context.music.accent),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How the list is ordered, and the control that changes it.
///
/// Two presentations, and they are not two styles of the same menu — they are
/// the platform's own two answers to "offer me a short exclusive choice".
///
/// **On a phone** it is the adaptive sheet every other menu in the product
/// opens: an action sheet on iOS, a bottom sheet elsewhere. What stood here
/// before was Material's `showMenu` — a small panel that materialises next to
/// the glyph it was opened from — presented on iOS as well, which is one of the
/// clearest tells that an app was built somewhere else, and it is the tell that
/// made this screen read as a web page rather than as a music app. The glyph
/// itself is now a [TransportButton] rather than an [InkWell] with 8pt of
/// padding round a 20pt icon: at 36 points that was the smallest target in a
/// toolbar of 40s, sitting between two of them and visibly a shade too small.
///
/// The order in force is stated in words rather than by a tick beside the row.
/// An iOS action sheet draws a label and nothing else — no icon, no subtitle —
/// so a check glyph is a mark that exists on one platform and vanishes on the
/// one this app mostly ships to. The sheet's own message says which order is
/// running, which is legible on both and is also the sentence a screen reader
/// gets.
///
/// **On the desktop** it is unchanged, including the `showMenu` call, because a
/// popup anchored to the control that opened it is what a pointer expects and
/// the desktop build is finished.
class _SortMenu extends StatelessWidget {
  const _SortMenu({required this.sort, required this.onSelected});

  final _SongSort sort;
  final ValueChanged<_SongSort> onSelected;

  /// Chooses an order, and confirms the choice in the hand.
  ///
  /// The selection click rather than an impact, and only when the order
  /// actually moves: re-picking the order already running is a sheet being
  /// dismissed, and buzzing for it would say something changed when nothing
  /// did — the same rule [_GenreChips] follows for the same reason.
  void _choose(_SongSort next) {
    if (next == sort) return;
    Haptics.toggle();
    onSelected(next);
  }

  Future<void> _openSheet(BuildContext context) {
    return showAdaptiveMenu(
      context,
      title: 'Sort songs',
      message: 'Sorted by ${sort.label.toLowerCase()}.',
      actions: [
        for (final value in _SongSort.values)
          AdaptiveAction(
            label: value.label,
            onPressed: () => _choose(value),
          ),
      ],
    );
  }

  // Not `PopupMenuButton`: it always wraps its icon in a bare `Tooltip` —
  // even with no `tooltip:` given, it falls back to a localised "Show menu"
  // string — and this button lives in the `IndexedStack` every desktop
  // destination sits in, so that `Tooltip` is mounted from the moment the app
  // opens. That's the crash in HoverTip's doc comment, so this calls
  // `showMenu` itself and draws its own icon through [HoverTip] instead.
  /// Three of the four lookups below can answer null, and every one of them
  /// used to be asserted away with a `!`.
  ///
  /// That reads as safe and is not. `findRenderObject` answers null for an
  /// element that is not currently laid out, and `Navigator.overlay` answers
  /// null while a navigator is being torn down or has not built its overlay
  /// yet — and this button lives inside the `IndexedStack` every desktop
  /// destination sits in, so it is mounted the whole time the app is open and
  /// can be tapped while its own destination is swapping out from underneath
  /// it. In a debug build the `!` would at least name itself; in a release
  /// build all three collapse into `Null check operator used on a null value`
  /// with a stack that names the framework rather than this method.
  ///
  /// A menu that cannot be positioned is not worth a crash. Returning leaves
  /// the sort order exactly as it was, which is the same outcome as the menu
  /// opening and being dismissed.
  Future<void> _open(BuildContext context) async {
    final button = context.findRenderObject();
    final overlay =
        Navigator.of(context).overlay?.context.findRenderObject();
    if (button is! RenderBox || overlay is! RenderBox) return;

    final position = RelativeRect.fromRect(
      Rect.fromPoints(
        button.localToGlobal(Offset.zero, ancestor: overlay),
        button.localToGlobal(
          button.size.bottomRight(Offset.zero),
          ancestor: overlay,
        ),
      ),
      Offset.zero & overlay.size,
    );
    final value = await showMenu<_SongSort>(
      context: context,
      position: position,
      initialValue: sort,
      items: [
        for (final value in _SongSort.values)
          PopupMenuItem(
            value: value,
            child: Text(value.label, style: AppType.body),
          ),
      ],
    );
    if (value != null) _choose(value);
  }

  @override
  Widget build(BuildContext context) {
    if (AppTouch.isPhone) {
      return TransportButton(
        icon: Icons.sort_rounded,
        // The state as well as the action, because the glyph says neither. A
        // reader who is told only "sort" has to open the sheet to find out what
        // order the four hundred rows underneath are already in.
        semanticLabel: 'Sorted by ${sort.label.toLowerCase()}. Change the order',
        onPressed: () => unawaited(_openSheet(context)),
      );
    }

    return HoverTip(
      message: 'Sort',
      child: InkWell(
        borderRadius: AppRadii.allPill,
        onTap: () => _open(context),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xs),
          child: Icon(
            Icons.sort_rounded,
            size: 20,
            color: context.music.textSecondary,
          ),
        ),
      ),
    );
  }
}
