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

  // The sorted view, held between builds.
  //
  // Copying and re-sorting the whole library is O(n log n) over every track the
  // device knows about, and it was happening on every build — which on a phone
  // means on every frame that anything above this screen animated. The order
  // can only change when the sort does or when the library is reloaded, and
  // both of those are observable, so the work is done then and not again.
  List<Track>? _sorted;
  List<Track>? _sortedFrom;
  _SongSort? _sortedBy;

  List<Track> _order(List<Track> tracks) {
    final cached = _sorted;
    if (cached != null &&
        _sortedBy == _sort &&
        identical(_sortedFrom, tracks) &&
        cached.length == tracks.length) {
      return cached;
    }

    final list = [...tracks];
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
    return list;
  }

  @override
  Widget build(BuildContext context) {
    // The track list itself, not the store. `registerPlay` mutates a row in
    // place and notifies, which leaves this list identical — so starting a song
    // no longer rebuilds and re-sorts the whole library behind the player.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);
    final tracks = _order(source);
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
            count: tracks.length,
            sort: _sort,
            showTitle: !widget.embedded,
            onSort: (next) => setState(() => _sort = next),
            onPlay: () => _playAll(context, tracks),
            onShuffle: () => _playAll(context, tracks, shuffle: true),
          ),
        ),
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

/// The one row of controls above the list: how many, play, shuffle, sort.
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.count,
    required this.sort,
    required this.showTitle,
    required this.onSort,
    required this.onPlay,
    required this.onShuffle,
  });

  final int count;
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
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              UtilityLabel('Songs', trailing: '$count'),
              if (showTitle) ...[
                const SizedBox(height: AppSpace.xxs),
                Text('All songs', style: AppType.heading),
              ],
            ],
          ),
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

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_SongSort>(
      tooltip: 'Sort',
      initialValue: sort,
      icon: const Icon(
        Icons.sort_rounded,
        size: 20,
        color: AppColors.textSecondary,
      ),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final value in _SongSort.values)
          PopupMenuItem(
            value: value,
            child: Text(value.label, style: AppType.body),
          ),
      ],
    );
  }
}
