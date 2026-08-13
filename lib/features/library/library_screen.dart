import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/services/library_store.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import '../albums/albums_screen.dart';
import '../artists/artists_screen.dart';
import '../sync/manual_download_intro.dart';
import '../sync/sync_status_chip.dart';
import 'songs_screen.dart';

/// The phone's Library tab: songs, albums and artists behind one masthead, so
/// the tab bar stays at three items.
///
/// Editorial register. The section names *are* the page's headline — set at
/// display scale with the one you are not on cut off by the right edge, which
/// is both the affordance and the composition. A pill segmented control would
/// say the same thing in a tenth of the space and read like a settings screen.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, this.pushed = false});

  /// True when the library has been pushed onto a stack rather than reached
  /// from its own tab — the one case where it needs a way back, because the tab
  /// bar is not what put you here.
  final bool pushed;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  static const _labels = ['Songs', 'Albums', 'Artists'];

  int _segment = 0;

  /// Which segments have ever been looked at.
  ///
  /// An [IndexedStack] builds every child it is given, so all three listings —
  /// a table of every song, a grid of every album, a grid of every artist —
  /// used to be constructed before the first frame of a tab showing one of
  /// them. Building them on first visit and keeping them afterwards costs one
  /// frame the first time each is opened and preserves every scroll position
  /// from then on, which is the half of [IndexedStack] worth having.
  final Set<int> _visited = {0};

  /// Whether this phone is owed the one-time explanation of how to download
  /// music by hand.
  ///
  /// Asked once, on the way in, rather than on every build: it is a fact about
  /// the database that nothing but this screen can change, and re-reading it as
  /// the library scrolls would be a query per frame for an answer that cannot
  /// have moved. It is only settled when somebody dismisses the card, so an
  /// explanation that was never actually looked at is still waiting next time.
  late bool _showIntro = ManualDownloadIntro.isOwed(context.read<AppDatabase>());

  void _dismissIntro() {
    ManualDownloadIntro.settle(context.read<AppDatabase>());
    setState(() => _showIntro = false);
  }

  void _select(int next) {
    if (next == _segment) return;
    setState(() {
      _segment = next;
      _visited.add(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Four numbers, not the store. Starting a song notifies it and none of
    // these move when it does — so the library no longer rebuilds behind the
    // player. The two collection lengths are re-derived only when the library
    // reloads, so reading them here is the same cost as reading the two counts
    // this already took.
    final (downloaded, total, albumCount, artistCount) =
        context.select<LibraryStore, (int, int, int, int)>(
      (library) => (
        library.downloadedCount,
        library.trackCount,
        library.albums.length,
        library.artists.length,
      ),
    );
    final gutter = Layout.gutter(Layout.of(context));
    final pending = total - downloaded;

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.pushed ? gutter - AppSpace.xs : gutter,
              AppSpace.xs,
              gutter - AppSpace.xs,
              0,
            ),
            child: Row(
              children: [
                if (widget.pushed) ...[
                  TransportButton(
                    icon: AppIcons.back,
                    semanticLabel: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpace.xxs),
                ],
                const Spacer(),
                const SyncStatusChip(),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
            child: const UtilityLabel('Your library'),
          ),
          const SizedBox(height: AppSpace.xs),
          Padding(
            // No right gutter, deliberately. The section you are not on is
            // meant to be cut by the edge of the screen: that crop is what says
            // "there is more this way", and closing it up would turn a masthead
            // back into a tidy little control.
            padding: EdgeInsets.only(left: gutter),
            child: PosterTabs(
              labels: _labels,
              index: _segment,
              onChanged: _select,
              // The section names are this page's headline, so they take the
              // hero ramp rather than the display one — the masthead is the
              // composition, not a control sitting above it.
              style: AppType.heroFor(MediaQuery.sizeOf(context).width),
              // Superscript figures beside each word, which is where the size
              // of a collection belongs on a page like this. It also frees the
              // line below to say only what this phone is actually holding.
              counts: [total, albumCount, artistCount],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.md,
              gutter,
              AppSpace.lg,
            ),
            child: Wrap(
              spacing: AppSpace.lg,
              runSpacing: AppSpace.xs,
              children: [
                // The section's own count now rides on the masthead as a
                // superscript, so this line is left to say only what the phone
                // is holding — which is the thing the masthead cannot.
                UtilityLabel('On device', trailing: '$downloaded'),
                if (pending > 0) UtilityLabel('To sync', trailing: '$pending'),
              ],
            ),
          ),
          if (_showIntro)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: ManualDownloadIntroCard(onDismiss: _dismissIntro),
            ),
          Expanded(
            child: IndexedStack(
              index: _segment,
              children: [
                for (var i = 0; i < _labels.length; i++)
                  _visited.contains(i)
                      ? _page(i)
                      : const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static Widget _page(int index) => switch (index) {
        0 => const SongsScreen(embedded: true),
        1 => const AlbumsScreen(embedded: true),
        _ => const ArtistsScreen(embedded: true),
      };
}
