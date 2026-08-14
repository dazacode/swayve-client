import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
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

    // Falls back to "All" the moment the selected genre drops out of the
    // top-N ranking, so the tab that reads as selected and the list that is
    // actually showing never disagree.
    final rawGenreIndex = _genreKeys.indexOf(_genre);
    final genreIndex = rawGenreIndex < 0 ? 0 : rawGenreIndex;
    final effectiveGenre = _genreKeys[genreIndex];

    final tracks = _order(source, effectiveGenre);
    final gutter = Layout.gutter(Layout.of(context));

    if (tracks.isEmpty) {
      const empty = EmptyState(
        headline: 'NO SONGS\nYET.',
        message: 'Songs appear here once your library has been scanned or '
            'synced.',
      );
      return widget.embedded ? empty : const SafeArea(child: empty);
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
            onSort: (next) => setState(() => _sort = next),
            onPlay: () => _playAll(context, tracks),
            onShuffle: () => _playAll(context, tracks, shuffle: true),
          ),
        ),
        // Hidden rather than reduced to a lone "All" tab: a library where no
        // file carries genre metadata has nothing for a genre picker to pick
        // between, and a row that always reads as selected is not a control.
        if (_genreKeys.length > 1) ...[
          Padding(
            // No right gutter, deliberately — the same crop the Library tab's
            // own masthead uses: the genre you are not on is meant to be cut
            // by the edge of the screen, which is what says "there is more
            // this way" without a chevron.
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
              listBottomPadding(context, extra: AppSizes.miniPlayerHeight)
                  .bottom,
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
    required this.onSort,
    required this.onPlay,
    required this.onShuffle,
  });

  final _SongSort sort;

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

class _SortMenu extends StatelessWidget {
  const _SortMenu({required this.sort, required this.onSelected});

  final _SongSort sort;
  final ValueChanged<_SongSort> onSelected;

  // Not `PopupMenuButton`: it always wraps its icon in a bare `Tooltip` —
  // even with no `tooltip:` given, it falls back to a localised "Show menu"
  // string — and this button lives in the `IndexedStack` every desktop
  // destination sits in, so that `Tooltip` is mounted from the moment the app
  // opens. That's the crash in HoverTip's doc comment, so this calls
  // `showMenu` itself and draws its own icon through [HoverTip] instead.
  Future<void> _open(BuildContext context) async {
    final button = context.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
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
    if (value != null) onSelected(value);
  }

  @override
  Widget build(BuildContext context) {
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
