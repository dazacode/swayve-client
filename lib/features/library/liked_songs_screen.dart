import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../player/play_actions.dart';
import 'track_list_view.dart';

/// Every song that has been hearted, newest first.
///
/// The one collection in the product nobody assembled from the files: albums
/// and artists are derived from tags, and this is the only shelf whose contents
/// are a record of what somebody actually did. That is the whole argument for
/// it having a screen rather than being a filter on Songs — a filter is a way of
/// looking at a library, and this is a thing *in* the library.
///
/// Deliberately not a screen of its own machinery. It is [AppPage] over
/// [TrackListView], the same pair every other list in the product is, so a
/// liked song offers exactly the same row, the same menu, the same sync marks
/// and the same play behaviour as it does on Songs. A hand-built list here would
/// be a second implementation of the one component this app is most careful
/// about, and it would be the copy that quietly falls behind.
///
/// The order is the store's — most recently hearted first, never alphabetical.
/// The interesting end of this list is always the end you just added to.
class LikedSongsScreen extends StatelessWidget {
  const LikedSongsScreen({super.key});

  /// What the queue is called once one of these rows starts playing.
  static const _queueTitle = 'Liked songs';

  @override
  Widget build(BuildContext context) {
    // The cached list, not the store. It is identity-stable across every
    // notification that is not a like — including one per song played — so this
    // screen rebuilds when its own contents change and at no other time.
    final tracks = context.select<LibraryStore, List<Track>>(
      (library) => library.likedTracks,
    );
    final gutter = Layout.gutter(Layout.of(context));

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: _queueTitle,
        // Only when there is something to count. "0 songs" under a headline
        // that already says the page is empty is the same fact twice, and the
        // empty state below says it better.
        subtitle: tracks.isEmpty
            ? null
            : '${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'}',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: tracks.isEmpty
            ? const []
            : [
                TransportButton(
                  icon: Icons.shuffle_rounded,
                  semanticLabel: 'Shuffle liked songs',
                  onPressed: () => _play(context, tracks, shuffle: true),
                ),
                // The one filled circle on the screen, exactly as on Songs.
                PlayButton(
                  isPlaying: false,
                  size: PlayButton.small,
                  onPressed: () => _play(context, tracks),
                ),
              ],
        // The list carries its own padding: rows have 8pt of their own inside
        // them, so a list padded to the gutter sets its titles 8pt in from
        // every other page's left margin.
        padBody: false,
        body: tracks.isEmpty
            ? const EmptyState(
                headline: 'Nothing\nliked yet.',
                message: 'Songs you heart are kept here, newest first.',
              )
            : TrackListView(
                tracks: tracks,
                queueTitle: _queueTitle,
                padding: EdgeInsets.fromLTRB(
                  gutter - AppSpace.xs,
                  0,
                  gutter - AppSpace.xs,
                  listBottomPadding(context).bottom,
                ),
              ),
      ),
    );
  }

  void _play(
    BuildContext context,
    List<Track> tracks, {
    bool shuffle = false,
  }) {
    playAndShow(
      context,
      tracks,
      queueTitle: _queueTitle,
      shuffle: shuffle,
    );
  }
}
