import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/track_tile.dart';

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
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final results = library.search(_query);
    final player = context.watch<PlayerController>();

    return AppPage(
      title: 'Search',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSearchField(
            controller: _controller,
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: _query.trim().isEmpty
                ? const EmptyState(
                    icon: Icons.search_rounded,
                    title: 'Find anything',
                    message: 'Search your songs, albums and artists. Works '
                        'without an internet connection.',
                  )
                : results.isEmpty
                    ? EmptyState(
                        icon: Icons.search_off_rounded,
                        title: 'No matches',
                        message: 'Nothing in your library matches "$_query".',
                      )
                    : ListView(
                        padding: listBottomPadding(
                          context,
                          extra: AppSizes.miniPlayerHeight,
                        ),
                        children: [
                          if (results.artists.isNotEmpty) ...[
                            const SectionHeader(title: 'Artists'),
                            const SizedBox(height: AppSpacing.sm),
                            for (final artist in results.artists)
                              _ResultRow(
                                title: artist.name,
                                subtitle:
                                    pluralize(artist.tracks.length, 'song'),
                                artworkPath: artist.artworkPath,
                                seed: artist.key,
                                circular: true,
                                onTap: () =>
                                    AppNavigator.openArtist(context, artist),
                              ),
                            const SizedBox(height: AppSpacing.xl),
                          ],
                          if (results.albums.isNotEmpty) ...[
                            const SectionHeader(title: 'Albums'),
                            const SizedBox(height: AppSpacing.sm),
                            for (final album in results.albums)
                              _ResultRow(
                                title: album.name,
                                subtitle: album.artist,
                                artworkPath: album.artworkPath,
                                seed: album.key,
                                onTap: () =>
                                    AppNavigator.openAlbum(context, album),
                              ),
                            const SizedBox(height: AppSpacing.xl),
                          ],
                          if (results.tracks.isNotEmpty) ...[
                            const SectionHeader(title: 'Songs'),
                            const SizedBox(height: AppSpacing.sm),
                            for (var i = 0; i < results.tracks.length; i++)
                              TrackTile(
                                track: results.tracks[i],
                                isActive:
                                    player.current?.id == results.tracks[i].id,
                                isPlaying:
                                    player.current?.id == results.tracks[i].id &&
                                        player.isPlaying,
                                onTap: () => player.playAll(
                                  results.tracks,
                                  startIndex: i,
                                  queueTitle: 'Search results',
                                ),
                              ),
                          ],
                        ],
                      ),
          ),
        ],
      ),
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
