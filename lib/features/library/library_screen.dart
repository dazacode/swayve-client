import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/models/track_availability.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../albums/albums_screen.dart';
import '../artists/artists_screen.dart';
import '../player/play_actions.dart';
import '../sync/manual_download_intro.dart';
import '../sync/sync_status_chip.dart';
import 'on_device_screen.dart';
import 'songs_screen.dart';
import 'track_list_view.dart';

/// Two screens behind one name: the phone's *saved music*, and the computer's
/// whole catalogue.
///
/// ## What Library means on the phone, and why it changed
///
/// It used to mean "every song your PC has told this phone about", set out as
/// Songs / Albums / Artists behind a segmented control. That was the right
/// screen for a product with one computer in it and no other way to reach
/// music. It is the wrong screen now: a phone can see its own downloads, a
/// machine in the next room, and somebody else's shelf, and lumping all three
/// into one alphabetical list of songs describes none of them. Browsing
/// everything within reach is what the Explore tab is for.
///
/// So Library is now what a person has *saved*, which is exactly two things:
///
/// * **On device** — audio files physically here. The only music in the product
///   that plays with everything else switched off.
/// * **Liked** — songs hearted from anywhere. A like is a fact about a song,
///   not about a file, so a liked song may live on this phone, on a computer,
///   or in a library belonging to somebody else.
///
/// Both are counted and both open, and the two are deliberately set in
/// different registers rather than as a matching pair of tiles. On device is a
/// row: it is a promise about offline playback, its songs are all in one place
/// by definition, and there is nothing about any one of them worth reading on
/// this page. Liked is a heading with the newest of its songs underneath it,
/// because it is the collection whose songs come from *everywhere* — which is
/// why each of those rows names the library it belongs to, and why one of them
/// may be somewhere you cannot reach this minute.
///
/// ### A liked song whose library is asleep stays on the page
///
/// It is drawn a step back with the word *Offline* beside its library's name,
/// and it is never removed. Quietly dropping it would mean a collection that
/// shrinks when somebody shuts a laptop — a person's own list of favourite
/// songs, editing itself according to what is plugged in. The row keeps its
/// heart and keeps its tap, which explains where the song is and offers to go
/// looking for the machine (§11: a library that is away is a fact, not a
/// fault).
///
/// ## The desktop, which is unchanged
///
/// The computer still gets the three shelves behind an editorial masthead:
/// hero type, left gutter only, the word you are not on cut by the right edge.
/// A pointer lands where it is aimed, the window is wide enough to show all
/// three words at once, and the crop is a composition rather than a promise.
/// The computer also has no "saved" to speak of — it owns every file it lists,
/// so "what have I downloaded" is not a question it can be asked.
///
/// What has gone from the phone along with the shelves is the swipe between
/// them, and the [AdaptiveSegmentedControl] that used to select them. Both
/// belonged to a screen that was three views of one list; there is one view
/// here now.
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

  /// How many liked songs the tab sets out before handing over to the
  /// collection's own screen.
  ///
  /// Enough to fill the fold under the heading and to make the shape of the
  /// list obvious — several songs, several libraries, one of them possibly
  /// away — without turning a tab that is meant to answer *what have I saved*
  /// into a scroll through nine hundred rows. The screen behind "See all" is
  /// the one built for reading the whole collection, and it has the play and
  /// shuffle controls this page has nowhere to put.
  static const _likedPreview = 8;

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
    // The one branch in this file, and it is a whole screen rather than a
    // handful of flags: the phone shows a person's saved music and the computer
    // shows its own catalogue, and those are two compositions that happen to
    // share a name rather than one composition at two sizes.
    //
    // Both halves of the test do work. [AppTouch.isPhone] is the layout
    // question — is there a thumb — and it is the one this screen has always
    // asked. The role is the *provider* question: the saved view is built on
    // `MobileController`, which only the mobile half of the app registers, and
    // `MUSICSYNC_TOUCH=true` on a desktop turns the first flag on without
    // bringing that controller with it. Asking both means the preview flag
    // still previews rather than crashing, and a desktop driven with
    // `MUSICSYNC_ROLE=mobile` keeps the desktop composition it has always had.
    final phone = AppTouch.isPhone && context.read<AppRole>().isMobile;
    return phone ? _phone(context) : _desktop(context);
  }

  // -------------------------------------------------------------------- phone

  Widget _phone(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final music = context.music;

    // Watched, not read. Everything on this screen that is about *reach* —
    // what can be played this second, how many libraries are answering, which
    // rows are drawn a step back — moves when a machine wakes or sleeps, and
    // this is the notification that says so.
    final mobile = context.watch<MobileController>();

    // Three facts, not the store. Starting a song notifies it and none of these
    // move when it does. The liked list is the store's own cached one, so it is
    // identity-stable across every notification that is not a like — which is
    // what stops a record of `(int, int, List)` comparing unequal to itself.
    final (downloaded, likedCount, liked) =
        context.select<LibraryStore, (int, int, List<Track>)>(
      (library) => (
        library.downloadedCount,
        library.likedCount,
        library.likedTracks,
      ),
    );

    final available = mobile.availableTrackCount;
    // Every library this phone can reach, itself included. Not
    // `connectedLibraryCount`, which leaves this device out: Explore's own
    // reach line counts the phone as one of the sources it is describing, and
    // with a single computer paired this page used to say "Libraries 1" while
    // the next tab said "across 2 libraries" about the same moment. Whether the
    // phone is a library is a product question with one answer — it is, and
    // that is the premise the whole tab is built on — so both screens now ask
    // the controller rather than each doing their own arithmetic.
    final reachable = mobile.reachableLibraryCount;
    // How many libraries have been put away, so the masthead can account for
    // the two figures above having been counted without them.
    //
    // Off the controller and not out of the [LibraryStore] selector above. That
    // selector's whole trick is that every term in its record is identity-
    // stable across a notification that is not a like; `hiddenLibraries`
    // composes a fresh list on every call, so a list — or a length derived from
    // one inside the selector body — would make the record compare unequal to
    // itself and rebuild this screen on every tick of a sync. Read from the
    // watched controller instead, where the rebuild is already decided and one
    // more pass over the devices table costs nothing beside the
    // whole-track-table walk `availableTrackCount` just did.
    final hiddenLibraries = mobile.hiddenLibraries.length;

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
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
          ),

          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
            sliver: SliverToBoxAdapter(
              child: _Masthead(
                onDevice: downloaded,
                available: available,
                libraries: reachable,
                hiddenLibraries: hiddenLibraries,
              ),
            ),
          ),

          if (_showIntro)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, 0),
              sliver: SliverToBoxAdapter(
                child: ManualDownloadIntroCard(onDismiss: _dismissIntro),
              ),
            ),

          // On device, as a row rather than as a tile beside a matching one.
          //
          // A pair of equal rounded cards side by side is the shape every
          // template reaches for, and it would say the wrong thing here: these
          // are not two categories of the same kind of object. One is a promise
          // about offline playback, and the other is a record of what somebody
          // liked. So they are set in two registers — this collection behind a
          // row, and the liked songs in the open underneath it.
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              AppSpace.lg,
              gutter - AppSpace.xs,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: _CollectionRow(
                icon: Icons.smartphone_rounded,
                title: Availability.onDevice,
                count: downloaded,
                // Not "0 songs". An empty download folder is not a failed one
                // — it is a phone that has been listening over Wi‑Fi and has
                // never needed anything else (§11).
                empty: 'Nothing downloaded yet',
                onTap: () => OnDeviceScreen.open(context),
              ),
            ),
          ),

          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xl, gutter, 0),
            sliver: SliverToBoxAdapter(
              // The other collection's count and way in, carried by its own
              // heading rather than by a second row above the songs it is
              // introducing. "Liked / 12 songs ›" sitting directly on top of
              // "Liked songs / 12" would be the same collection announced
              // twice in two registers.
              child: SectionHeader(
                title: 'Liked songs',
                count: liked.isEmpty ? null : likedCount,
                actionLabel: liked.isEmpty ? null : 'See all',
                onAction: liked.isEmpty
                    ? null
                    : () => AppNavigator.openLikedSongs(context),
              ),
            ),
          ),

          if (liked.isEmpty)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, AppSpace.sm, gutter, 0),
              sliver: SliverToBoxAdapter(
                // Not [EmptyState]: that is a centred page-sized composition
                // and this is one empty section on a screen with content above
                // it. A sentence in the ground's secondary ink is the whole of
                // what needs saying.
                child: Text(
                  'Heart a song anywhere in Swayve and it is kept here, '
                  'whichever library it came from.',
                  style: AppType.body.copyWith(color: music.textSecondary),
                ),
              ),
            )
          else
            SliverPadding(
              // The rows carry 8pt of their own padding, so the list is inset
              // by that much less than the headings above it and every title
              // lines up with them.
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                AppSpace.sm,
                gutter - AppSpace.xs,
                0,
              ),
              sliver: SliverList.builder(
                // The newest likes, not all of them. The order is the store's
                // — most recently hearted first — so this is a truncation and
                // never a filter: nothing is dropped for being unplayable, and
                // "See all" above leads to every one of them. A tap still
                // queues the whole collection from wherever it was pressed,
                // which is why the rows are handed [liked] rather than the
                // eight of it they draw.
                itemCount: liked.length.clamp(0, _likedPreview),
                itemBuilder: (context, index) => _SavedSongRow(
                  key: ValueKey(liked[index].id),
                  track: liked[index],
                  tracks: liked,
                  index: index,
                  mobile: mobile,
                ),
              ),
            ),

          SliverToBoxAdapter(
            child: SizedBox(height: listBottomPadding(context).bottom),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ desktop

  /// Songs, albums and artists behind one masthead — the computer's Library,
  /// exactly as it shipped.
  ///
  /// The section names *are* the page's headline, set at hero scale with the
  /// one you are not on cut by the right edge of the window. See the class
  /// comment for why that crop is right under a pointer and wrong under a
  /// thumb.
  Widget _desktop(BuildContext context) {
    // Six numbers, not the store. Starting a song notifies it and none of these
    // move when it does — so the library no longer rebuilds behind the player.
    // The two collection lengths are re-derived only when the library reloads,
    // so reading them here is the same cost as reading the two counts this
    // already took.
    final (downloaded, total, listed, albumCount, artistCount, liked) =
        context.select<LibraryStore, (int, int, int, int, int, int)>(
      (library) => (
        library.downloadedCount,
        library.trackCount,
        library.visibleCount,
        library.albums.length,
        library.artists.length,
        library.likedCount,
      ),
    );
    final gutter = Layout.gutter(Layout.of(context));
    final pending = total - downloaded;

    // What is *listed*, not what the library holds. All three count the same
    // filtered set, so a phone hiding songs it does not have shows a number
    // that agrees with the page behind it. The library's real size has its own
    // line below, as "To sync".
    final counts = [listed, albumCount, artistCount];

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
            // No right gutter, deliberately. On the desktop the section you
            // are not on is meant to be cut by the edge of the window: that
            // crop is the composition, and closing it up would turn a
            // masthead back into a tidy little control.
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
              // line below to say only what this machine is actually holding.
              counts: counts,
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
                // superscript, so this line is left to say only what the
                // device is holding — which is the thing the masthead cannot.
                UtilityLabel(Availability.onDevice, trailing: '$downloaded'),
                if (pending > 0) UtilityLabel('To sync', trailing: '$pending'),
              ],
            ),
          ),
          // Above the sections rather than beside them, and it is not a fourth
          // tab.
          //
          // Songs, Albums and Artists are three views of the same shelf: every
          // song in the library is in all three, and which one you are on
          // changes only how it has been grouped. Liked songs is not a fourth
          // grouping — it is a smaller collection made of a decision, and
          // setting it in the masthead beside the other three would say it was
          // one, as well as adding a segment that reads as selectable and leads
          // to an empty page for anybody who has never hearted anything.
          //
          // So it sits between the library's own figures and its sections: one
          // saved collection, then the shelves. It is drawn whether or not
          // there is anything in it, because a collection that appears only
          // once you have used it is a collection nobody finds — the empty
          // state behind it is what explains itself.
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter - AppSpace.xs,
              0,
              gutter - AppSpace.xs,
              AppSpace.md,
            ),
            child: _CollectionRow(
              icon: Icons.favorite_rounded,
              title: 'Liked songs',
              count: liked,
              empty: 'Nothing yet',
              onTap: () => AppNavigator.openLikedSongs(context),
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
                  _visited.contains(i) ? _page(i) : const SizedBox.shrink(),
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

/// The phone's masthead: what this library is, and how much of it there is.
///
/// Three figures, all of them counting something a person has or can reach —
/// never something they are missing (§11). "Available now" moves as machines
/// wake and sleep, and that is a property of music kept on other computers
/// rather than a fault to be reported: the number goes up when you get home.
/// What is held on this phone leads, because the songs behind that figure are
/// the only ones that survive everything being switched off.
class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.onDevice,
    required this.available,
    required this.libraries,
    required this.hiddenLibraries,
  });

  final int onDevice;
  final int available;

  /// Libraries answering right now, this phone included — the same figure
  /// Explore's "across N libraries" sentence counts.
  final int libraries;

  /// How many libraries have been hidden.
  ///
  /// Two of the three figures above are counted with hidden libraries left out,
  /// which is the right way to count them — a library somebody has deliberately
  /// taken out of their lists is not part of what they are browsing. What it
  /// costs is that both visibly fall the moment one is hidden, and a number that
  /// drops with nothing to account for it is read as a number that is wrong
  /// rather than as one that changed. So the masthead says which of its own
  /// terms it has left out.
  final int hiddenLibraries;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const UtilityLabel('Your library'),
        const SizedBox(height: AppSpace.xs),
        Text(
          // The word, not the tab's name. "Library" is written along the
          // bottom of the screen already; what this page needs to say is the
          // thing that is new about it — that these are the songs you kept,
          // and not everything a computer happens to hold.
          'Saved',
          style: AppType.heroFor(MediaQuery.sizeOf(context).width),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xs,
          children: [
            // The shared word for this figure, not this screen's own version of
            // it. It read "On Sean's iPhone" here, "On device" on Home and "On
            // Sean's iPhone" again on Explore — one number wearing three
            // labels, which reads as three different measurements. The phone's
            // name is still on Explore, where it names a *library* in a list of
            // them; here it is a count of what is held, and the count has one
            // name everywhere (§45).
            UtilityLabel(Availability.onDevice, trailing: '$onDevice'),
            UtilityLabel('Available now', trailing: '$available'),
            // Above one, because the one is always this phone and "Libraries 1"
            // on a phone with nothing paired is a figure about nothing.
            if (libraries > 1)
              UtilityLabel('Libraries', trailing: '$libraries'),
          ],
        ),
        if (hiddenLibraries > 0) ...[
          const SizedBox(height: AppSpace.xs),
          // One line, and only the reconciliation — said in the same words
          // Explore and Home say it in, because it is the same sentence about
          // the same three figures and one measurement wearing three phrasings
          // reads as three different facts (§45).
          //
          // What hiding does *not* do — the songs still play, the downloads are
          // still on this phone, the likes are still liked — is said in full on
          // Explore, where somebody hides things. Repeating it under every count
          // in the product would turn a quiet fact into a disclaimer.
          //
          // Neutral ink, and no [StatusLabel]. Hidden is a choice somebody made
          // about a library, not a state the library is in: it is never
          // `caution` and never `negative`, and drawing it as either would
          // report a connected, serving library as a fault.
          Text(
            '${pluralize(hiddenLibraries, 'library', 'libraries')} hidden, '
            'and not counted in these figures.',
            style: AppType.caption.copyWith(
              color: context.music.textDisabled,
            ),
          ),
        ],
      ],
    );
  }
}

/// The way into one saved collection.
///
/// Composed as a track row is — a square at the leading edge, two lines beside
/// it, the whole thing one target — so that it reads as a piece of the library
/// rather than as a settings entry. What stands in for the artwork is a glyph
/// on a raised square: there is no cover to show, and a grid of borrowed covers
/// behind a collection is a picture of four arbitrary records rather than of
/// the collection.
///
/// The glyph is the ground's primary ink, not the accent and not red. The
/// accent means "this is the live thing" and is the playing record's own
/// colour, so a heart wearing it would change hue with the music and claim to
/// be playing; red is the product's [MusicTheme.negative], which means
/// something failed. What is left is ink, and ink is right: a like is the
/// strongest thing you have said about a song, and in a product that spends its
/// one colour on playback, strongest means full-strength ink.
class _CollectionRow extends StatelessWidget {
  const _CollectionRow({
    required this.icon,
    required this.title,
    required this.count,
    required this.empty,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final int count;

  /// What the second line says when the collection has nothing in it.
  ///
  /// Written by the caller rather than shared, because "nothing yet" is the
  /// right sentence for a collection somebody builds by hearting songs and the
  /// wrong one for a collection they build by downloading them.
  final String empty;

  final VoidCallback onTap;

  static const _tile = AppSizes.rowArtwork;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final subtitle = count == 0 ? empty : pluralize(count, 'song');

    return Semantics(
      button: true,
      label: '$title, $subtitle',
      // The node carries the tap itself: excluding the children is what makes
      // this read as one collection rather than as a glyph, a name and a count,
      // and it takes the gesture detector's own action with it.
      onTap: onTap,
      excludeSemantics: true,
      // A press is drawn as well as felt — see [Pressable]. This row is one of
      // the four things on the phone's Library screen, and it answered a finger
      // with nothing until the next screen pushed.
      child: Pressable(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs,
          vertical: AppSpace.xs,
        ),
        child: Row(
          children: [
            Container(
              width: _tile,
              height: _tile,
              decoration: BoxDecoration(
                color: music.surfaceRaised,
                borderRadius: ArtworkShape.collection.radius(_tile),
              ),
              child: Icon(icon, size: 20, color: music.textPrimary),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppType.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    subtitle,
                    style: AppType.metadata
                        .copyWith(color: music.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Icon(AppIcons.forward, size: 20, color: music.textDisabled),
          ],
        ),
      ),
    );
  }
}

/// One saved song, with the library it belongs to written under it.
///
/// A widget of its own rather than a call to [MusicTrackRow] inside the item
/// builder, and the reason is that [PlayerController] has to be *selected* per
/// row. `SliverList.builder` calls its builder with the sliver's own element,
/// so a `context.select` in there watches on behalf of the whole list: one song
/// starting would rebuild every row on screen. Here each row is its own element
/// and watches for itself.
///
/// ## The third line
///
/// Two lines is all [MusicTrackRow] has, so the artist and the library share
/// the second one — "Kanye West · Sean's PC". The alternative was to spend the
/// line on the library alone, which reads well in a mockup and badly in a
/// list: the artist is what tells one *Intro* from another, and a saved-songs
/// screen that has stopped naming artists has stopped being about music.
///
/// When the library holding the song is not answering, the word *Offline*
/// follows it and the whole row steps back to the disabled ink. Never the
/// colour alone (§50) — the word is there, it is in the row's spoken label as a
/// sentence, and the row is still a target: pressing it explains where the song
/// is and offers to go looking for the machine.
///
/// Nothing is drawn at the trailing edge — no duration, and none of the sync
/// marks the full song lists carry. This is eight rows introducing a
/// collection, not the collection itself, and the one thing worth knowing about
/// each of them at this length is already on the second line. The screen behind
/// "See all" is where the same songs appear with everything a list gives them.
class _SavedSongRow extends StatelessWidget {
  const _SavedSongRow({
    required this.track,
    required this.tracks,
    required this.index,
    required this.mobile,
    super.key,
  });

  final Track track;

  /// The whole list, which is what a tap starts playing.
  final List<Track> tracks;

  final int index;
  final MobileController mobile;

  /// What the queue is called once one of these rows starts playing. The same
  /// name the liked songs screen uses, so a queue does not change its title
  /// depending on which way in was taken.
  static const _queueTitle = 'Liked songs';

  @override
  Widget build(BuildContext context) {
    final standing = mobile.standingFor(track);
    final source = mobile.libraryFor(track);
    final unavailable = standing.isUnavailable;

    final isCurrent = context.select<PlayerController, bool>(
      (player) => player.current?.id == track.id,
    );
    final isPlaying = isCurrent &&
        context.select<PlayerController, bool>((player) => player.isPlaying);

    return MusicTrackRow(
      track: track,
      isCurrent: isCurrent,
      isPlaying: isPlaying,
      subtitle: _subtitle(track, source, standing),
      dimmed: unavailable,
      // Spoken as a sentence rather than as the row's own middot-separated
      // line: a screen reader saying "Alex's Library dot Offline" is reading
      // punctuation aloud.
      dimmedLabel: source == null
          ? 'offline'
          : '${source.name} is offline',
      // Always true, and honestly so: this list *is* the liked list, so a row
      // still in it is still liked. Unliking removes the song from the store's
      // cached list, which rebuilds the sliver — the heart does not have to
      // out-guess that.
      liked: true,
      onToggleLike: () {
        // Answered in the hand, and answered on screen, before anything is
        // sent anywhere. The store writes the like to this device first and
        // tells the computer afterwards.
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
      // A song that cannot be played answers the tap by saying why, rather than
      // starting a queue that would silently skip it — the player *would* skip
      // it, and a tap that appears to do nothing looks like a bug in the app
      // rather than a computer being asleep.
      onTap: unavailable
          ? () => showUnavailableTrack(context, track, standing)
          : () => playAndShow(
                context,
                tracks,
                startIndex: index,
                queueTitle: _queueTitle,
              ),
      onMore: () {
        Haptics.press();
        showTrackActions(
          context,
          track,
          queueTitle: _queueTitle,
          standing: standing,
        );
      },
      onContextMenu: () => showTrackActions(
        context,
        track,
        queueTitle: _queueTitle,
        standing: standing,
      ),
    );
  }

  /// The artist, the library the song belongs to, and — when that library is
  /// away — the one word for it.
  ///
  /// The phone names itself with a preposition ("On Sean's iPhone") and every
  /// other library is named plainly ("Sean's PC"). That asymmetry is the point:
  /// one of them is a place the music *is* and the rest are places it lives.
  ///
  /// A library this phone can no longer identify — a song stamped with a
  /// computer that has since been forgotten — contributes nothing rather than
  /// an invented name. The word that follows still says what matters.
  static String _subtitle(
    Track track,
    MusicLibrary? source,
    TrackStanding standing,
  ) {
    final where = source == null
        ? null
        : source.isOnThisDevice
            ? 'On ${source.name}'
            : source.name;

    return joinParts([
      track.artist,
      where,
      // [TrackStanding.label] is the product's own word for this, and it is
      // "Offline" — never "not available", which reads as an accusation
      // against the app rather than as a fact about a machine that is asleep.
      if (standing.isUnavailable) standing.label,
    ]);
  }
}
