import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPageRoute;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/platform.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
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
///
/// ## Why this is also the page for getting rid of them
///
/// A page that can only play what it lists is not a page about what this phone
/// is holding — it is a second Songs. The one question somebody brings here
/// that no other screen can answer is *what is taking up the space, and can I
/// have some of it back*, and the honest place to answer it is in front of the
/// list, not in a storage setting three taps away that talks in megabytes and
/// never names a single song.
///
/// The overflow carries two ways to do it and they are deliberately not the
/// same size. **Remove all downloads** is the blunt one and is rarely what
/// anybody actually wants; **Remove downloads from…** is the useful one,
/// because the way a phone actually fills up is that one library's worth of
/// music arrived at once and is no longer wanted at once. It appears only when
/// there is more than one library to choose between, since a picker with a
/// single row in it is Remove all wearing a longer name.
///
/// ## Why there is no swipe-to-remove on these rows
///
/// There was meant to be. [MusicTrackRow] answers a phone swipe in two
/// directions and both are already spoken for — leading for the like, trailing
/// for the actions menu — and which of them are live is decided by which
/// callbacks the row was handed, not by a direction this page could ask for.
/// Wrapping the row in a second `Dismissible` is the one arrangement its own
/// comments rule out by name: the inner one swallows every horizontal drag and
/// the gesture stops working for everybody.
///
/// Expressing it properly means a third swipe action on the shared row, which
/// is a change to the design system rather than to this page, and it is not
/// worth taking on the sly for one screen. So the trailing swipe opens the
/// menu, exactly as it does in every other list, and **Remove download** is the
/// first thing under the thumb when it does — one gesture and one tap, on a row
/// that behaves identically here and everywhere else.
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

    // Whether there is anything here that can manage downloads, asked of the
    // role rather than of the platform. `MobileController` is registered only
    // by the mobile half of the app, and reading for one on the desktop is the
    // single easiest way to bring the Windows build down (§7). Nothing else
    // this page draws depends on it, so the controller itself is fetched inside
    // the handler: watching it here would rebuild the whole list every time a
    // sync ticked, to keep one icon that never changes.
    final phone = context.read<AppRole>().isMobile;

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
                // First, so that the filled play disc keeps the trailing corner
                // it has on every other page — and so the one destructive route
                // on this screen is the furthest thing on the bar from the
                // control a thumb reaches for without looking.
                if (phone)
                  TransportButton(
                    icon: AppIcons.more,
                    semanticLabel: 'Manage downloads',
                    onPressed: () => _manage(context, library),
                  ),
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
        slivers: [
          if (tracks.isEmpty)
            // [EmptyState] centres itself inside a `SingleChildScrollView`, so
            // it needs the viewport's own height to centre against —
            // `hasScrollBody: false` is what gives it one. See [AppPage.fill],
            // which does the same thing for a page that is only an empty
            // state; this one is a list on its other branch.
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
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
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                0,
                gutter - AppSpace.xs,
                listBottomPadding(context).bottom,
              ),
              sliver: TrackListSliver(
                tracks: tracks,
                queueTitle: _queueTitle,
                // Every row on this page is held on this phone, so the source
                // line would be the same thirty-seven times — the page's own
                // title, repeated once per row. See the note above on why the
                // rows here do not name their library.
                showSource: false,
              ),
            ),
        ],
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

  /// The page's own menu: everything that acts on the whole of what is held
  /// here rather than on one song.
  ///
  /// Its message is the page's subtitle repeated, and that repetition is on
  /// purpose. This is the last screen anybody reads before agreeing to delete
  /// something, and "37 songs · 1.2 GB" is both halves of what they are
  /// weighing — with the songs first, because storage is the footnote on this
  /// page and not the headline (§11).
  ///
  /// ## Why the "frees" figure is not the page's own
  ///
  /// The subtitle under **Remove all downloads** is a promise about a deletion,
  /// and a promise about a deletion has to be measured the way the deletion
  /// measures itself. [LibraryStore.storageUsedBytes] is not that measurement:
  /// it counts rows that are `downloaded` *and* carry a `localPath`, while
  /// [Track.isPlayableOffline] falls back to `sourcePath`, so a song can
  /// legitimately be held on this phone, play with everything switched off, and
  /// contribute nothing to that sum. [MobileController.heldBytes] counts every
  /// downloaded row, and it is what `confirmRemoveDownloads` quotes one tap
  /// later. Two figures for one tap is how somebody comes to believe the app
  /// cannot count: the menu says it will free 1.2 GB and the confirmation says
  /// 1.4 GB about the same songs.
  ///
  /// The message above it deliberately keeps the page's own figure. It is not a
  /// forecast — it is the page's subtitle restated, a statement about what this
  /// phone is holding, and the two lines being the *same* sentence in the same
  /// two places is worth more than making the header agree with the row.
  Future<void> _manage(BuildContext context, LibraryStore library) async {
    // Answered in the hand before the sheet arrives, exactly as a row's own
    // overflow does.
    Haptics.press();

    final mobile = context.read<MobileController>();
    final tracks = library.downloadedTracks;
    // What deleting these would actually give back, counted the way the
    // confirmation behind this row counts it — see the note above.
    final frees = formatBytes(mobile.heldBytes(tracks));
    final sources = _sourcesWithDownloads(mobile);

    await showAdaptiveMenu(
      context,
      title: Availability.onDevice,
      message: '${pluralize(tracks.length, 'song')} · '
          '${formatBytes(library.storageUsedBytes)}',
      actions: [
        // Above Remove all, because it is the one people want and because the
        // blunt instrument belongs at the bottom of a list rather than under
        // the first thumb that arrives.
        if (sources.length > 1)
          AdaptiveAction(
            label: 'Remove downloads from…',
            subtitle: 'Clear one library at a time.',
            // The same glyph the app already uses wherever it means "your
            // libraries", rather than a second drawing of the same idea.
            icon: Icons.devices_rounded,
            onPressed: () => _pickLibrary(context, mobile, sources),
          ),
        AdaptiveAction(
          label: 'Remove all downloads',
          subtitle: 'Frees $frees. Every song stays in your library.',
          icon: Icons.delete_outline_rounded,
          isDestructive: true,
          onPressed: () => confirmRemoveDownloads(
            context,
            mobile: mobile,
            tracks: tracks,
            title: 'Remove all downloads?',
            confirmLabel: 'Remove all',
            // The controller's own one-line version of the same operation,
            // rather than handing it back the list it would have built itself.
            remove: mobile.removeAllDownloads,
          ),
        ),
      ],
    );
  }

  /// Which library's worth of music to let go of.
  ///
  /// The actual use case, stated plainly: somebody was sent two hundred songs,
  /// listened to them, and would like their phone back. Doing that one song at
  /// a time is not a feature, and doing it by removing everything takes the
  /// music they downloaded on purpose with it.
  Future<void> _pickLibrary(
    BuildContext context,
    MobileController mobile,
    List<MusicLibrary> sources,
  ) {
    return showAdaptiveMenu(
      context,
      title: 'Remove downloads from…',
      message: 'Only the copies on this phone go. The songs stay in your '
          'library.',
      actions: [
        for (final source in sources) _librarySweep(context, mobile, source),
      ],
    );
  }

  /// One library, as something to clear.
  ///
  /// The size and the state are in the *label* rather than in the subtitle, and
  /// that is not a layout preference. Apple's action sheet draws a row's label
  /// and throws its subtitle away, so anything a person needs in order to pick
  /// the right row has to be in the label or it does not exist on the platform
  /// this app mostly ships to. Two of the three facts here qualify: how much
  /// space this library is worth, which is the whole reason for choosing one
  /// over another, and whether it is [Availability.offline], which decides
  /// whether this is a second's inconvenience or the thing the confirmation is
  /// about to spend a paragraph on. The song count keeps the subtitle, because
  /// it is the one that only makes the row longer.
  AdaptiveAction _librarySweep(
    BuildContext context,
    MobileController mobile,
    MusicLibrary source,
  ) {
    final tracks = mobile.downloadsFrom(source.id);
    final size = formatBytes(mobile.heldBytes(tracks));

    return AdaptiveAction(
      // The state carries a word and never a colour alone (§6); here it is the
      // product's own word for it rather than a phrasing invented on the spot.
      label: source.isReachable
          ? '${source.name} · $size'
          : '${source.name} · $size · ${Availability.offline}',
      subtitle: '${pluralize(tracks.length, 'song')} downloaded from here.',
      icon: Icons.delete_outline_rounded,
      isDestructive: true,
      onPressed: () => confirmRemoveDownloads(
        context,
        mobile: mobile,
        tracks: tracks,
        title: 'Remove downloads from ${source.name}?',
        confirmLabel: 'Remove downloads',
      ),
    );
  }

  /// The libraries some of this phone's music came from.
  ///
  /// This phone is excluded, and it has to be: [MobileController.downloadsFrom]
  /// answers `thisDeviceId` with *everything* downloaded, because from the
  /// phone's point of view every downloaded song is held here. As a row in a
  /// picker that would be Remove all under a second name, sitting beside the
  /// libraries it already contains.
  ///
  /// Songs whose library this phone no longer knows fall out of every row here
  /// and are reachable only through Remove all. That is the right way round: a
  /// forgotten pairing has no name to put on a button, and those are exactly
  /// the songs a bulk sweep should not quietly take.
  List<MusicLibrary> _sourcesWithDownloads(MobileController mobile) => [
        for (final source in mobile.libraries)
          if (source.id != MusicLibrary.thisDeviceId &&
              mobile.downloadsFrom(source.id).isNotEmpty)
            source,
      ];
}
