import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/media_cards.dart';

/// Artist grid.
class ArtistsScreen extends StatelessWidget {
  const ArtistsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final artists = context.watch<LibraryStore>().artists;

    if (artists.isEmpty) {
      const empty = EmptyState(
        icon: Icons.person_rounded,
        title: 'No artists yet',
        message: 'Artists are grouped automatically from your songs\' tags.',
      );
      return embedded ? empty : const AppPage(title: 'Artists', body: empty);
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
            childAspectRatio: 0.8,
          ),
          itemCount: artists.length,
          itemBuilder: (context, index) {
            final artist = artists[index];
            return ArtistCard(
              artist: artist,
              onTap: () => AppNavigator.openArtist(context, artist),
            );
          },
        );
      },
    );

    if (embedded) return grid;

    return AppPage(
      title: 'Artists',
      subtitle: pluralize(artists.length, 'artist'),
      body: grid,
    );
  }
}
