import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/media_cards.dart';
import '../library/track_list_view.dart';

/// One artist: their albums first, then every song.
class ArtistDetailScreen extends StatelessWidget {
  const ArtistDetailScreen({required this.artistKey, super.key});

  final String artistKey;

  @override
  Widget build(BuildContext context) {
    final artist = context.watch<LibraryStore>().artistByKey(artistKey);

    if (artist == null) {
      return const Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyState(
          icon: Icons.person_outline_rounded,
          title: 'Artist unavailable',
          message: 'They were removed from your library.',
        ),
      );
    }

    final albums = groupIntoAlbums(artist.tracks);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.alphaBlend(
                      artworkSeedColor(artist.key).withValues(alpha: 0.45),
                      AppColors.canvas,
                    ),
                    AppColors.canvas,
                  ],
                  stops: const [0, 0.4],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: Row(
                    children: [
                      AppIconButton(
                        icon: Icons.arrow_back_rounded,
                        onPressed: () => Navigator.of(context).maybePop(),
                        tooltip: 'Back',
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          artist.name,
                          style: AppText.titleSm,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: TrackListView(
                    tracks: artist.tracks,
                    queueTitle: artist.name,
                    header: _ArtistHeader(artist: artist, albums: albums),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ArtistHeader extends StatelessWidget {
  const _ArtistHeader({required this.artist, required this.albums});

  final Artist artist;
  final List<Album> albums;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerController>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Column(
            children: [
              Artwork(
                size: 150,
                path: artist.artworkPath,
                seed: artist.key,
                radius: BorderRadius.circular(150),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                artist.name,
                style: AppText.headline,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '${pluralize(artist.albumCount, 'album')} · '
                '${pluralize(artist.tracks.length, 'song')}',
                style: AppText.caption,
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppButton(
                    label: 'Play',
                    icon: Icons.play_arrow_rounded,
                    onPressed: () =>
                        player.playAll(artist.tracks, queueTitle: artist.name),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  AppButton(
                    label: 'Shuffle',
                    icon: Icons.shuffle_rounded,
                    variant: AppButtonVariant.secondary,
                    onPressed: () => player.playAll(
                      [...artist.tracks]..shuffle(),
                      queueTitle: artist.name,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xxl),
        if (albums.length > 1) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: SectionHeader(title: 'Albums'),
          ),
          const SizedBox(height: AppSpacing.lg),
          MediaShelf(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            itemCount: albums.length,
            itemBuilder: (context, index) {
              final album = albums[index];
              return AlbumCard(
                album: album,
                onTap: () => AppNavigator.openAlbum(context, album),
                onPlay: () =>
                    player.playAll(album.tracks, queueTitle: album.name),
              );
            },
          ),
          const SizedBox(height: AppSpacing.xxl),
        ],
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: SectionHeader(title: 'Songs'),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }
}
