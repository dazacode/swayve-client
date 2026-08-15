import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import 'explore_screen.dart';

/// One source of music, on its own.
///
/// Explore answers "what can I reach"; this answers "what is on *that*". The
/// two are deliberately different pages rather than one page with a filter,
/// because a library is a place: it has a name somebody chose, a size, a state,
/// and terms — and none of those are properties of a list of songs.
///
/// ## Why it lists music from a library that is asleep
///
/// The songs come from [LibraryStore.allTracks] rather than from what the phone
/// is currently willing to browse, and that is the point of opening a library
/// rather than scrolling past it. A computer in another building still has a
/// library; you can still read what is on it, still see what you have already
/// taken a copy of, and still be told — by the row itself, which draws dimmed
/// and explains itself on a tap — that it cannot be played from here right now.
/// A page that went blank the moment a laptop lid closed would be describing
/// the network instead of the collection.
///
/// The albums and artists shelves are the exception, and take the library's
/// *listed* records instead. They are ways through to an album page, and an
/// album page resolves its key against the same listings — so offering a cover
/// that leads to "ALBUM GONE" would be worse than not offering it.
class LibraryDetailScreen extends StatefulWidget {
  const LibraryDetailScreen({required this.library, super.key});

  /// The library as Explore knew it at the moment it was tapped.
  ///
  /// Kept as the fallback rather than as the truth: everything drawn below is
  /// re-resolved from the controller by [MusicLibrary.id], so a computer that
  /// wakes up while this page is open says "Connected" without anybody going
  /// back and tapping it again. The snapshot is what answers when the pairing
  /// is forgotten out from under the page.
  final MusicLibrary library;

  @override
  State<LibraryDetailScreen> createState() => _LibraryDetailScreenState();
}

/// Stateful for one reason, and it is not interaction: this page holds the
/// filtered lists between builds. See [_resolveContents].
class _LibraryDetailScreenState extends State<LibraryDetailScreen> {
  // The three lists the page draws, and what produced them.
  List<Track>? _tracksFrom;
  List<Album>? _albumsFrom;
  List<Artist>? _artistsFrom;
  String? _contentsFor;

  List<Track> _tracks = const [];
  List<Album> _albums = const [];
  List<Artist> _artists = const [];

  @override
  Widget build(BuildContext context) {
    // Watched rather than selected. This page is *about* a link state, so the
    // notifications a selector would be filtering out are exactly the ones it
    // exists to show — and the song rows below watch the same controller for
    // their own sync marks regardless.
    //
    // What that costs is paid for below rather than avoided: a sync notifies
    // several times a second, so everything derived here has to be either cheap
    // or held.
    final mobile = context.watch<MobileController>();
    final live = mobile.libraries.firstWhere(
      (candidate) => candidate.id == widget.library.id,
      orElse: () => widget.library,
    );

    // The lists themselves, not the store. `registerPlay` replaces a row in
    // place and leaves each list identical, so starting a song from this page
    // does not rebuild the page that started it.
    final all = context.select<LibraryStore, List<Track>>((s) => s.allTracks);
    final listedAlbums =
        context.select<LibraryStore, List<Album>>((s) => s.albums);
    final listedArtists =
        context.select<LibraryStore, List<Artist>>((s) => s.artists);

    _resolveContents(live, all, listedAlbums, listedArtists);
    final tracks = _tracks;
    final albums = _albums;
    final artists = _artists;

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        // The name at display scale, and nothing above it. A library is the
        // page, so it takes the page's own headline rather than being
        // introduced by a label saying "library".
        title: live.name,
        // The library's own size, which is the cached one — so this reads
        // truthfully for a computer that is asleep. The list below may well be
        // shorter, because a phone can know of a library before it has mirrored
        // all of it.
        subtitle: pluralize(live.trackCount, 'song'),
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          // The overflow comes first, and stays whether or not there is
          // anything to play. What it holds is about the library rather than
          // about its songs — a library whose mirror is still empty can be
          // hidden, and one that is asleep is exactly when somebody goes
          // looking for the downloads it left behind.
          //
          // This phone's own page is the one that can run out of items, and it
          // is asked with a number rather than with a list: [MusicLibrary]'s
          // count for this device *is* the downloaded count, so `> 0` is the
          // same answer as `downloadsFrom(...).isNotEmpty` without building the
          // list on every notification the sync makes.
          if (!live.isOnThisDevice || live.trackCount > 0)
            TransportButton(
              icon: AppIcons.more,
              semanticLabel: 'More for ${live.name}',
              onPressed: () => _menu(context, mobile, live),
            ),
          if (tracks.isNotEmpty) ...[
            TransportButton(
              icon: Icons.shuffle_rounded,
              semanticLabel: 'Shuffle ${live.name}',
              onPressed: () => playAndShow(
                context,
                tracks,
                queueTitle: live.name,
                shuffle: true,
              ),
            ),
            // The one filled circle on the screen, exactly as everywhere
            // else a collection can be started.
            PlayButton(
              isPlaying: false,
              size: PlayButton.small,
              onPressed: () =>
                  playAndShow(context, tracks, queueTitle: live.name),
            ),
          ],
        ],
        padBody: false,
        body: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.lg),
              sliver: SliverToBoxAdapter(
                child: _Standing(library: live, mobile: mobile),
              ),
            ),
            if (albums.isNotEmpty) ...[
              SliverPadding(
                padding: headerPadding,
                sliver: SliverToBoxAdapter(
                  child: SectionHeader(
                    title: 'Albums',
                    count: albums.length,
                    expressive: false,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: MediaShelf(
                  itemCount: albums.length,
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  itemBuilder: (context, index, width) {
                    final album = albums[index];
                    return AlbumTile(
                      album: album,
                      width: width,
                      onTap: () => AppNavigator.openAlbum(context, album),
                      like: AlbumLikeButton(album: album),
                    );
                  },
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
            ],
            if (artists.isNotEmpty) ...[
              SliverPadding(
                padding: headerPadding,
                sliver: SliverToBoxAdapter(
                  child: SectionHeader(
                    title: 'Artists',
                    count: artists.length,
                    expressive: false,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: MediaShelf(
                  itemCount: artists.length,
                  padding: EdgeInsets.symmetric(horizontal: gutter),
                  centeredLabels: true,
                  itemBuilder: (context, index, width) => ArtistTile(
                    artist: artists[index],
                    width: width,
                    onTap: () =>
                        AppNavigator.openArtist(context, artists[index]),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
            ],
            if (tracks.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  headline: 'NOTHING\nMIRRORED YET.',
                  message: live.isOnThisDevice
                      ? 'Songs you download are kept here, and play with every '
                          'library switched off.'
                      : 'This library has not sent its songs to this phone '
                          'yet. Connect to ${live.name} and they will appear.',
                ),
              )
            else ...[
              SliverPadding(
                padding: headerPadding,
                sliver: SliverToBoxAdapter(
                  child: SectionHeader(
                    title: 'Songs',
                    count: tracks.length,
                    expressive: false,
                  ),
                ),
              ),
              SliverPadding(
                padding: rowPadding,
                sliver: TrackListSliver(
                  tracks: tracks,
                  queueTitle: live.name,
                  // Every song on this page belongs to the library the page is
                  // named after, so a line under each of them repeating that
                  // name is the title said once per row rather than
                  // information. Only the name is withheld: a song that cannot
                  // be played still says so on its own row, which is what keeps
                  // a page of dimmed songs from being dimmed and nothing else.
                  showSource: false,
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: SizedBox(height: listBottomPadding(context).bottom),
            ),
          ],
        ),
      ),
    );
  }

  /// Everything that can be done to this library rather than to its music.
  ///
  /// A sheet rather than two buttons in the bar, because these are the two
  /// least frequent things anybody does on this page and the bar's other seats
  /// belong to shuffle and play. Both are also the kind of act that wants a
  /// sentence beside it — one to promise what it will not touch, the other to
  /// warn about what it will — and a sheet has room for the sentence where an
  /// icon does not.
  Future<void> _menu(
    BuildContext context,
    MobileController mobile,
    MusicLibrary live,
  ) async {
    // Asked when the sheet opens, not when the page draws. Both of the items
    // below are about what this phone is holding from here, and neither of them
    // exists until somebody has pressed the overflow — where `build` runs
    // several times a second during a sync and was walking the downloaded list
    // each time to answer a question nobody had asked yet.
    final downloads = mobile.downloadsFrom(live.id);

    await showAdaptiveMenu(
      context,
      title: live.name,
      message: [
        if (live.hidden) 'Hidden',
        live.statusLabel,
        pluralize(live.trackCount, 'song'),
      ].join(' · '),
      actions: [
        // Never for this phone: the one library that cannot be taken out of
        // the lists, because it is the lists.
        if (!live.isOnThisDevice)
          AdaptiveAction(
            label: live.hidden
                ? 'Show ${live.name}'
                : 'Hide ${live.name}',
            subtitle: live.hidden
                ? 'Puts its songs back into the lists you browse.'
                : 'Takes its songs out of the lists you browse. It stays '
                    'connected, and anything you downloaded or liked from it '
                    'stays on this phone.',
            icon: live.hidden
                ? Icons.visibility_rounded
                : Icons.visibility_off_rounded,
            onPressed: () => live.hidden
                ? showLibrary(context, mobile, live)
                : hideLibrary(context, mobile, live),
          ),
        // Absent rather than disabled when there is nothing here. "Remove 0
        // songs" is not an offer, and a greyed row invites a tap that answers
        // nothing.
        if (downloads.isNotEmpty)
          AdaptiveAction(
            label: 'Remove downloads from ${live.name}',
            subtitle: '${pluralize(downloads.length, 'song')} · '
                '${formatBytes(mobile.heldBytes(downloads))}',
            icon: Icons.delete_outline_rounded,
            isDestructive: true,
            // The app's one removal confirmation, not a fourth wording of it.
            // This page used to write its own, which is how it ended up saying
            // "None of them can be got back" over a single song and describing
            // every stranded library as "not connected" — a library whose grant
            // has lapsed is awake, on the same Wi‑Fi, and would still refuse.
            // [confirmRemoveDownloads] counts the bytes, counts what would be
            // stranded, picks the light or the heavy register, and reports what
            // came back.
            //
            // Named rather than described, on this phone's own page as much as
            // on anybody else's (§9). "Remove downloads from Sean's iPhone?"
            // names the place these files are being taken off, which is the
            // question being asked; a generic title would be the one screen in
            // the app that knew a name and did not use it.
            onPressed: () => confirmRemoveDownloads(
              context,
              mobile: mobile,
              tracks: downloads,
              title: 'Remove downloads from ${live.name}?',
              confirmLabel: 'Remove downloads',
            ),
          ),
      ],
    );
  }

  /// The three lists this page draws, filtered to one library and held between
  /// builds.
  ///
  /// The page watches the controller on purpose — it is *about* a link state —
  /// and a sync notifies several times a second. Everything here used to run at
  /// that rate: a `where` and a `sort` over the whole track table, and behind
  /// each of the two shelves a scan of every listed album and artist that walks
  /// their tracks again.
  ///
  /// None of the three can change without [LibraryStore] re-deriving its lists,
  /// and a re-derive replaces them — so the identity of what came in is the
  /// whole cache key. It is the memoisation `_ExploreScreenState` uses for its
  /// search results and its genre facets, for the same reason: `registerPlay`
  /// leaves these lists identical, so starting a song from this page does not
  /// re-filter the library that offered it.
  ///
  /// The library's id is in the key as well. It cannot move for a given page
  /// today, but a state reused for a different library with the same three
  /// source lists would otherwise draw the previous one's songs, and that is a
  /// bug worth one string comparison per build to make impossible.
  void _resolveContents(
    MusicLibrary live,
    List<Track> all,
    List<Album> listedAlbums,
    List<Artist> listedArtists,
  ) {
    if (_contentsFor == live.id &&
        identical(_tracksFrom, all) &&
        identical(_albumsFrom, listedAlbums) &&
        identical(_artistsFrom, listedArtists)) {
      return;
    }

    // What "belongs to this library" means, in one place. On this phone it is
    // holding the file; anywhere else it is the stamp the sync put on the row.
    bool belongs(Track track) => live.isOnThisDevice
        ? track.isPlayableOffline
        : track.originDeviceId == live.id;

    _tracks = all.where(belongs).toList()..sort(compareTracksByTitle);
    _albums = listedAlbums.where((a) => a.tracks.any(belongs)).toList();
    _artists = listedArtists.where((a) => a.tracks.any(belongs)).toList();

    _tracksFrom = all;
    _albumsFrom = listedAlbums;
    _artistsFrom = listedArtists;
    _contentsFor = live.id;
  }
}

/// Where this library stands: the word for its state, what it permits, and —
/// when it is not around — the one thing that can be done about that.
///
/// Type on the canvas rather than a panel. Nothing here has gone wrong: a
/// computer that is asleep is the ordinary condition of a machine you are not
/// standing next to, and a bordered warning block would make that read as a
/// fault every time somebody left the house (§11).
class _Standing extends StatelessWidget {
  const _Standing({required this.library, required this.mobile});

  final MusicLibrary library;
  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final seen = library.lastConnectedAt;
    final device = mobile.registeredDevice(library.id);
    final terms = _terms;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            // Said first and said as a word, because it is the thing about
            // this page that would otherwise be invisible: a hidden library
            // looks identical to any other one when you have opened it
            // directly, which is exactly how somebody ends up wondering why
            // its music is not turning up anywhere else.
            //
            // Neutral, and never [StatusTone.caution]. Hidden is a choice
            // somebody made rather than a condition the library is in, and the
            // word immediately after it is still the library's real state —
            // Connected, Offline, Access ended — so neither one is standing in
            // for the other.
            //
            // Flexible for the same reason the two beside it are: this row can
            // hold three phrases at once on a narrow phone, and the one that
            // cannot shrink is the one that pushes the rest off the edge.
            if (library.hidden) ...[
              const Flexible(
                child: StatusLabel(
                  'Hidden',
                  tone: StatusTone.neutral,
                  showDot: false,
                ),
              ),
              const SizedBox(width: AppSpace.xs),
              Text(
                '·',
                style: AppType.caption.copyWith(color: music.textDisabled),
              ),
              const SizedBox(width: AppSpace.xs),
            ],
            Flexible(
              child: StatusLabel(
                library.statusLabel,
                // The same mapping Explore's own rows use, read from the row
                // rather than restated here — one library must not wear two
                // different tones on two screens.
                tone: LibraryRow.toneFor(library),
              ),
            ),
            if (!library.isReachable && seen != null) ...[
              const SizedBox(width: AppSpace.xs),
              Flexible(
                child: Text(
                  '· Last connected ${formatRelativeTime(seen).toLowerCase()}',
                  style: AppType.caption.copyWith(color: music.textDisabled),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ],
        ),
        if (terms != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            terms,
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
        ],
        // What hiding did, and what it left alone, on the page most likely to
        // be reached by somebody looking for music that has gone quiet
        // everywhere else. The way back is a button rather than a line of
        // text, because this is the page a hidden library is easiest to find
        // from and the fix should not need a second journey.
        if (library.hidden) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            'Its songs are kept out of the lists you browse. Nothing was '
            'disconnected: everything you downloaded or liked from here '
            'stayed on this phone, and its songs still play when you reach '
            'one.',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
          const SizedBox(height: AppSpace.md),
          AppButton(
            label: 'Show ${library.name}',
            variant: AppButtonVariant.secondary,
            icon: Icons.visibility_rounded,
            onPressed: () => showLibrary(context, mobile, library),
          ),
        ],
        // Offered only when there is a machine to go looking for. This phone's
        // own library is never away, and a library whose pairing has been
        // forgotten has no address left to try.
        if (device != null && !library.isReachable) ...[
          const SizedBox(height: AppSpace.md),
          AppButton(
            label: 'Look for ${library.name}',
            variant: AppButtonVariant.secondary,
            icon: Icons.refresh_rounded,
            onPressed: () async {
              showAppMessage(context, 'Looking for ${library.name}…');
              await mobile.connectTo(device);
              if (!context.mounted) return;
              showAppMessage(
                context,
                mobile.isReachable(device.id)
                    ? '${library.name} is connected.'
                    : "${library.name} still isn't answering.",
              );
            },
          ),
        ],
      ],
    );
  }

  /// What this library allows, when that is worth saying out loud.
  ///
  /// Silent for the ordinary case — a computer of your own, permanently, with
  /// everything allowed — because a page that announces "you may download from
  /// your own PC" is describing plumbing. It speaks only where the terms
  /// genuinely limit what the interface can offer, so that a missing download
  /// button always has a sentence explaining it.
  String? get _terms {
    if (library.isOnThisDevice) return null;
    final grant = library.grant;
    if (grant.hasExpired()) {
      return 'Access to this library has ended. Ask for it again to keep '
          'listening.';
    }
    final ends = grant.expiresAt;
    if (!grant.allowDownload) {
      return ends == null
          ? 'Streaming only — songs from here play while it is connected, and '
              'cannot be kept on this phone.'
          : 'Streaming only, and access ends ${_remaining(ends)}.';
    }
    if (ends != null) return 'Access ends ${_remaining(ends)}.';
    return null;
  }

  /// How long is left, in the words somebody would use.
  ///
  /// Not [formatRelativeTime], which measures backwards from now and answers
  /// "Just now" for every moment in the future — the one thing an expiry never
  /// is.
  static String _remaining(DateTime ends) {
    final left = ends.difference(DateTime.now());
    if (left.isNegative) return 'now';
    if (left.inHours < 1) return 'within the hour';
    if (left.inHours < 24) return 'in ${pluralize(left.inHours, 'hour')}';
    return 'in ${pluralize(left.inDays, 'day')}';
  }
}
