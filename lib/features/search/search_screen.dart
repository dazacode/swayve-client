import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/database/app_database.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/track_tile.dart';
import '../player/play_actions.dart';

/// Which kind of result the user wants to see.
enum _Filter {
  all('All'),
  songs('Songs'),
  albums('Albums'),
  artists('Artists');

  const _Filter(this.label);
  final String label;
}

/// Offline search across songs, albums and artists.
///
/// Everything it searches is already on the device, so results appear as you
/// type with no network involved.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  static const _maxRecents = 8;

  final _controller = TextEditingController();
  String _query = '';
  _Filter _filter = _Filter.all;
  List<String> _recents = const [];

  @override
  void initState() {
    super.initState();
    _recents = _loadRecents();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  AppDatabase get _db => context.read<AppDatabase>();

  List<String> _loadRecents() {
    final raw = _db.getSetting(SettingKeys.recentSearches) ?? '';
    return raw.split('\n').where((line) => line.trim().isNotEmpty).toList();
  }

  /// Remembers a search once it has actually been used, so the list is of
  /// things the user looked for — not of every prefix they typed on the way.
  void _remember(String query) {
    final term = query.trim();
    if (term.isEmpty) return;

    final updated = [
      term,
      ..._recents.where((r) => r.toLowerCase() != term.toLowerCase()),
    ].take(_maxRecents).toList();

    setState(() => _recents = updated);
    _db.setSetting(SettingKeys.recentSearches, updated.join('\n'));
  }

  void _clearRecents() {
    setState(() => _recents = const []);
    _db.deleteSetting(SettingKeys.recentSearches);
  }

  void _runSearch(String term) {
    _controller.text = term;
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
    setState(() => _query = term);
    _remember(term);
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final results = library.search(_query);
    final hasQuery = _query.trim().isNotEmpty;

    return AppPage(
      title: 'Search',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSearchField(
            controller: _controller,
            onChanged: (value) => setState(() => _query = value),
            onSubmitted: _remember,
          ),
          if (hasQuery && !results.isEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            _FilterBar(
              selected: _filter,
              onSelect: (next) => setState(() => _filter = next),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: !hasQuery
                ? _RecentSearches(
                    recents: _recents,
                    onSelect: _runSearch,
                    onClear: _clearRecents,
                  )
                : results.isEmpty
                    ? EmptyState(
                        icon: Icons.search_off_rounded,
                        title: 'No matches',
                        message: 'Nothing in your library matches "$_query".',
                      )
                    : _Results(results: results, filter: _filter),
          ),
        ],
      ),
    );
  }
}

/// Segmented filter over the result types, the way music apps narrow a search.
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.selected, required this.onSelect});

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _Filter.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (context, index) {
          final filter = _Filter.values[index];
          final active = filter == selected;

          return GestureDetector(
            onTap: () => onSelect(filter),
            child: AnimatedContainer(
              duration: AppMotion.fast,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              decoration: BoxDecoration(
                color: active ? AppColors.accentWash : AppColors.surfaceHigh,
                borderRadius: AppRadius.allPill,
                border: Border.all(
                  color: active ? AppColors.accent : AppColors.border,
                ),
              ),
              child: Text(
                filter.label,
                style: AppText.caption.copyWith(
                  color:
                      active ? AppColors.accent : AppColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({required this.results, required this.filter});

  final SearchResults results;
  final _Filter filter;

  bool _shows(_Filter section) =>
      filter == _Filter.all || filter == section;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();

    final showArtists = _shows(_Filter.artists) && results.artists.isNotEmpty;
    final showAlbums = _shows(_Filter.albums) && results.albums.isNotEmpty;
    final showTracks = _shows(_Filter.songs) && results.tracks.isNotEmpty;

    if (!showArtists && !showAlbums && !showTracks) {
      return const EmptyState(
        icon: Icons.filter_list_off_rounded,
        title: 'Nothing of that kind',
        message: 'There are matches, but not in this category. Try "All".',
      );
    }

    return ListView(
      padding: listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
      children: [
        if (showArtists) ...[
          const SectionHeader(title: 'Artists'),
          const SizedBox(height: AppSpacing.sm),
          for (final artist in results.artists)
            _ResultRow(
              title: artist.name,
              subtitle: pluralize(artist.tracks.length, 'song'),
              artworkPath: artist.artworkPath,
              seed: artist.key,
              circular: true,
              onTap: () => AppNavigator.openArtist(context, artist),
            ),
          const SizedBox(height: AppSpacing.xl),
        ],
        if (showAlbums) ...[
          const SectionHeader(title: 'Albums'),
          const SizedBox(height: AppSpacing.sm),
          for (final album in results.albums)
            _ResultRow(
              title: album.name,
              subtitle: album.artist,
              artworkPath: album.artworkPath,
              seed: album.key,
              onTap: () => AppNavigator.openAlbum(context, album),
            ),
          const SizedBox(height: AppSpacing.xl),
        ],
        if (showTracks) ...[
          const SectionHeader(title: 'Songs'),
          const SizedBox(height: AppSpacing.sm),
          for (var i = 0; i < results.tracks.length; i++)
            TrackTile(
              track: results.tracks[i],
              isActive: player.current?.id == results.tracks[i].id,
              isPlaying: player.current?.id == results.tracks[i].id &&
                  player.isPlaying,
              onTap: () => playAndShow(
                context,
                results.tracks,
                startIndex: i,
                queueTitle: 'Search results',
              ),
            ),
        ],
      ],
    );
  }
}

/// What the screen shows before anything has been typed.
class _RecentSearches extends StatelessWidget {
  const _RecentSearches({
    required this.recents,
    required this.onSelect,
    required this.onClear,
  });

  final List<String> recents;
  final ValueChanged<String> onSelect;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (recents.isEmpty) {
      return const EmptyState(
        icon: Icons.search_rounded,
        title: 'Find anything',
        message: 'Search your songs, albums and artists. Works without an '
            'internet connection.',
      );
    }

    return ListView(
      padding: listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
      children: [
        SectionHeader(
          title: 'Recent searches',
          actionLabel: 'Clear',
          onAction: onClear,
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final term in recents)
          InkWell(
            onTap: () => onSelect(term),
            borderRadius: AppRadius.allMd,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  const Icon(Icons.history_rounded,
                      size: 19, color: AppColors.textTertiary),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: Text(term, style: AppText.body)),
                  const Icon(Icons.north_west_rounded,
                      size: 16, color: AppColors.textTertiary),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({
    required this.title,
    required this.subtitle,
    required this.seed,
    required this.onTap,
    this.artworkPath,
    this.circular = false,
  });

  final String title;
  final String subtitle;
  final String seed;
  final String? artworkPath;
  final bool circular;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.allMd,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Artwork(
              size: AppSizes.listArtwork,
              path: artworkPath,
              seed: seed,
              radius: circular
                  ? BorderRadius.circular(AppSizes.listArtwork)
                  : null,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppText.titleSm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: AppText.bodySm,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded,
                size: 20, color: AppColors.textTertiary),
          ],
        ),
      ),
    );
  }
}
