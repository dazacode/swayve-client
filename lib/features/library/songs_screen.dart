import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import 'track_list_view.dart';
import '../player/play_actions.dart';

/// Every song in the library, sorted and playable as one long queue.
class SongsScreen extends StatefulWidget {
  const SongsScreen({super.key, this.embedded = false});

  /// True when hosted inside the phone's Library tab, which supplies its own
  /// page header.
  final bool embedded;

  @override
  State<SongsScreen> createState() => _SongsScreenState();
}

enum _SongSort { title, artist, album, dateAdded }

class _SongsScreenState extends State<SongsScreen> {
  _SongSort _sort = _SongSort.title;

  List<Track> _sorted(List<Track> tracks) {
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
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final tracks = _sorted(library.tracks);

    if (tracks.isEmpty) {
      const empty = EmptyState(
        icon: Icons.music_note_rounded,
        title: 'No songs yet',
        message: 'Songs appear here once your library has been scanned or '
            'synced.',
      );
      return widget.embedded ? empty : const AppPage(title: 'Songs', body: empty);
    }

    final body = TrackListView(tracks: tracks, queueTitle: 'All songs');

    if (widget.embedded) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _Toolbar(
              count: tracks.length,
              sort: _sort,
              onSort: (next) => setState(() => _sort = next),
              onShuffle: () => _playAll(context, tracks, shuffle: true),
            ),
          ),
          Expanded(child: body),
        ],
      );
    }

    return AppPage(
      title: 'Songs',
      subtitle: pluralize(tracks.length, 'song'),
      actions: [
        AppButton(
          label: 'Play all',
          icon: Icons.play_arrow_rounded,
          onPressed: () => _playAll(context, tracks),
        ),
        _SortMenu(sort: _sort, onSelected: (next) => setState(() => _sort = next)),
      ],
      body: body,
    );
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

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.count,
    required this.sort,
    required this.onSort,
    required this.onShuffle,
  });

  final int count;
  final _SongSort sort;
  final ValueChanged<_SongSort> onSort;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(pluralize(count, 'song'), style: AppText.bodySm)),
        AppButton(
          label: 'Shuffle',
          icon: Icons.shuffle_rounded,
          size: AppButtonSize.small,
          variant: AppButtonVariant.secondary,
          onPressed: onShuffle,
        ),
        _SortMenu(sort: sort, onSelected: onSort),
      ],
    );
  }
}

class _SortMenu extends StatelessWidget {
  const _SortMenu({required this.sort, required this.onSelected});

  final _SongSort sort;
  final ValueChanged<_SongSort> onSelected;

  static const _labels = {
    _SongSort.title: 'Title',
    _SongSort.artist: 'Artist',
    _SongSort.album: 'Album',
    _SongSort.dateAdded: 'Recently added',
  };

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_SongSort>(
      tooltip: 'Sort',
      initialValue: sort,
      color: AppColors.surfaceHigh,
      icon: const Icon(Icons.sort_rounded, size: 20),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final entry in _labels.entries)
          PopupMenuItem(
            value: entry.key,
            child: Text(entry.value, style: AppText.body),
          ),
      ],
    );
  }
}
