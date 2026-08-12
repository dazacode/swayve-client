import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/media_cards.dart';

/// Album grid. Column count follows the available width rather than a fixed
/// phone/desktop split, so a resized window reflows sensibly.
class AlbumsScreen extends StatelessWidget {
  const AlbumsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final albums = library.albums;

    if (albums.isEmpty) {
      const empty = EmptyState(
        icon: Icons.album_rounded,
        title: 'No albums yet',
        message: 'Albums are grouped automatically from your songs\' tags.',
      );
      return embedded ? empty : const AppPage(title: 'Albums', body: empty);
    }

    final grid = LayoutBuilder(
      builder: (context, constraints) {
        final columns = Responsive.gridColumns(constraints.maxWidth);
        return GridView.builder(
          padding: listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: AppSpacing.lg,
            mainAxisSpacing: AppSpacing.xl,
            childAspectRatio: 0.76,
          ),
          itemCount: albums.length,
          itemBuilder: (context, index) {
            final album = albums[index];
            return AlbumCard(
              album: album,
              onTap: () => AppNavigator.openAlbum(context, album),
              onPlay: () => context
                  .read<PlayerController>()
                  .playAll(album.tracks, queueTitle: album.name),
            );
          },
        );
      },
    );

    if (embedded) return grid;

    return AppPage(
      title: 'Albums',
      subtitle: pluralize(albums.length, 'album'),
      body: grid,
    );
  }
}
