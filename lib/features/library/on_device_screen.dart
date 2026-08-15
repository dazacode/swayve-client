import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../player/play_actions.dart';
import 'track_list_view.dart';

/// The audio this phone is actually holding.
///
/// One of the two halves of the Library tab, and the one that carries the
/// product's only unconditional promise: everything on this page plays with
/// every computer in the house switched off, on a train, in a lift, with the
/// Wi‑Fi off. Nothing else in the app can say that — a song streaming from a
/// paired machine is playing because that machine happens to be awake.
///
/// ## Why it is a page and not a filter
///
/// "On device" used to be a figure at the top of the library — *ON DEVICE / 37*
/// — and a small tick at the end of some rows. Both of those describe the set
/// without ever letting anybody look at it, and the question people actually
/// ask before leaving the house is not *how many* but *which ones*. A number
/// answers it only if you already trust the number.
///
/// ## Why the rows do not name their library
///
/// Every other list of saved music sets the library a song came from underneath
/// it, because a saved song can come from this phone, from a computer, or from
/// somebody else's shelf, and which of those it is decides whether it will play
/// in an hour. On this page that line would be the same thirty-seven times, and
/// a subtitle that never varies is not information — it is the page's own title
/// repeated once per row. The heading says it once, and the rows are left to
/// say what the song is. That is what [TrackListView.showSource] is for: the
/// naming is the list's default, and this is one of the two pages that turns it
/// off.
///
/// That is also why this is [TrackListView] rather than a list built here.
/// Every list of songs in the product is that one component, so a downloaded
/// song offers the same row, the same swipe, the same menu and the same
/// playback as it does anywhere else; a hand-built list here would be a second
/// copy of the app's most carefully made widget, and it would be the copy that
/// quietly falls behind.
class OnDeviceScreen extends StatelessWidget {
  const OnDeviceScreen({super.key});

  /// What the queue is called once one of these rows starts playing.
  static const _queueTitle = 'On device';

  /// Pushes this page inside whichever tab asked for it.
  ///
  /// Routed here rather than through [AppNavigator] because this is a page
  /// belonging to one tab rather than a destination the whole app navigates to
  /// — the Library tab is the only thing that opens it, and the shell's own
  /// navigator is the one it should arrive in so the tab bar and the mini
  /// player stay exactly where they are.
  ///
  /// The route is chosen the way every other push in the app chooses one: a
  /// real [CupertinoPageRoute] on Apple, because the interactive back-swipe is
  /// how people leave a page on iOS and an app without it feels broken in the
  /// hand; a plain [MaterialPageRoute] elsewhere, so that Android's predictive
  /// back transition — which is configured in the theme and can only be read by
  /// a route that consults it — actually runs.
  static Future<void> open(BuildContext context) {
    Widget page(BuildContext _) => const OnDeviceScreen();

    return Navigator.of(context).push<void>(
      AppPlatform.isCupertino
          ? CupertinoPageRoute<void>(builder: page)
          : MaterialPageRoute<void>(builder: page),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The whole store rather than a selector, and deliberately.
    // `downloadedTracks` is derived on every call — a fresh list, filtered out
    // of `allTracks` — so it compares unequal to its own previous answer and a
    // `context.select` on it would rebuild on every notification while looking
    // like it did not. Watching says the same thing honestly, and the rows
    // underneath are lazy and select for themselves.
    final library = context.watch<LibraryStore>();
    final tracks = library.downloadedTracks;
    final gutter = Layout.gutter(Layout.of(context));

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: Availability.onDevice,
        // Songs first, space second. The count is what somebody came to check
        // and the size is the footnote — reversing them turns a page about
        // music into a page about storage, which is the framing §11 spends its
        // whole length arguing against.
        subtitle: tracks.isEmpty
            ? null
            : '${pluralize(tracks.length, 'song')} · '
                '${formatBytes(library.storageUsedBytes)}',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: tracks.isEmpty
            ? const []
            : [
                TransportButton(
                  icon: Icons.shuffle_rounded,
                  semanticLabel: 'Shuffle songs on this device',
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
            ? EmptyState(
                headline: 'NOTHING\nDOWNLOADED.',
                // Said as what downloading buys rather than as what is
                // missing. An empty page here is not a fault — it is a phone
                // that has been listening over Wi‑Fi and has never needed to
                // do anything else.
                message: 'Songs you download are kept here, and they play '
                    'with every library switched off.',
                actionLabel: 'Find music',
                onAction: () =>
                    ShellNavigation.goToTab(ShellNavigation.exploreTab),
              )
            : TrackListView(
                tracks: tracks,
                queueTitle: _queueTitle,
                // Every row on this page is held on this phone, so the source
                // line would be the same thirty-seven times — the page's own
                // title, repeated once per row. See the note above on why the
                // rows here do not name their library.
                showSource: false,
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
