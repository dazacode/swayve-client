import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../albums/albums_screen.dart'
    show EditorialGrid, EditorialMasthead, NoMusicYet;

/// Every artist, as a spread of circles at different sizes.
///
/// The shape is the whole signal: a round image in this product means a person,
/// and it needs no other label to say so. The sizes are the composition — two
/// portraits set at different scales and offset from one another read as a page
/// somebody laid out, where a wall of identical circles reads as a directory.
///
/// Like the albums listing, this stays on the dark canvas. It shows hundreds of
/// people, so none of them gets to colour the page.
class ArtistsScreen extends StatelessWidget {
  const ArtistsScreen({super.key, this.embedded = false});

  /// True when hosted inside the phone's Library tab, which supplies its own
  /// page heading.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    // Only the derived list, so starting a song does not rebuild the grid.
    final artists = context.select<LibraryStore, List<Artist>>(
      (s) => s.artists,
    );
    final gutter = Layout.gutter(Layout.of(context));

    if (artists.isEmpty) {
      // The same first-session screen as the albums listing, and it carries
      // the same offer for the same reason — see [NoMusicYet].
      final empty = NoMusicYet(
        headline: 'NO ARTISTS\nYET.',
        message:
            'Artists group themselves out of your songs, so somebody '
            'appears here as soon as their music does. Nobody has arrived yet.',
      );
      return embedded ? empty : SafeArea(child: empty);
    }

    final view = CustomScrollView(
      slivers: [
        if (!embedded)
          SliverToBoxAdapter(
            child: EditorialMasthead(title: 'Artists', count: artists.length),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            0,
            gutter,
            listBottomPadding(context).bottom,
          ),
          sliver: EditorialGrid(
            itemCount: artists.length,
            // Centred rather than hung from the left: a circle has no edge to
            // line up with, and centring is what lets two different diameters
            // sit beside each other without looking misaligned.
            alignment: Alignment.topCenter,
            itemBuilder: (context, index, width) {
              final artist = artists[index];
              return ArtistTile(
                artist: artist,
                width: width,
                onTap: () => AppNavigator.openArtist(context, artist),
              );
            },
          ),
        ),
      ],
    );

    return embedded ? view : SafeArea(bottom: false, child: view);
  }
}
