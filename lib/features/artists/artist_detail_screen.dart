import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show
        SwayveAlbum,
        SwayveArtist,
        SwayveArtistSectionKind,
        SwayveCapability,
        SwayveMediaId,
        SwayvePlaylist;

import '../../app/router.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/source_grouping.dart';
import '../../core/utils/external_url.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' show showAppMessage;
import '../../core/wordmarks/artist_wordmarks.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../albums/album_detail_screen.dart'
    show PosterBackButton, PosterGlyphButton, PosterPlayDisc, PosterTextAction;
import '../explore/playlist_detail_screen.dart' show PlaylistTile;
import '../home/dig_module.dart';
import '../home/discovery.dart' show digCandidatesForArtist;
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// One artist, introduced by their own portrait.
///
/// The header takes its colour from their picture and holds it edge to edge —
/// see [PosterHeader] — and the name is set at display scale and allowed to
/// run off the right edge rather than be shrunk to fit. That crop is the
/// point: a name sized to the container reads as a field in a form, and a name
/// that leaves the page reads as a printed spread. [BleedHeadline] carries the
/// whole string in semantics, so nothing is lost by the pixels being cut. The
/// Wikipedia and photographer credits sit inside that same header field, in
/// its ink, because they are part of the terms the picture is here under.
///
/// The whole hero is laid out on [PosterRhythm], the vertical scale it shares
/// with an album's — the two pages are the same composition (artwork,
/// identity, metadata, controls, content) told about two different objects,
/// and they are meant to feel it.
///
/// Everything below the header — the records, the songs, what's coming up,
/// reposts, likes — is an ordinary page on the ordinary canvas.
/// [PosterSurface.inkOf] already resolves to the ground's own text tokens the
/// moment nothing above it provides a palette, so none of those sections
/// needed to change for the hand-off from the header's field to be correct.
/// How many picks this page asks [digCandidatesForArtist] for — see the call
/// site below for why it is not that function's own three-pick default.
const int _digWalkablePoolSize = 9;

class ArtistDetailScreen extends StatefulWidget {
  const ArtistDetailScreen({required this.artistKey, super.key});

  final String artistKey;

  @override
  State<ArtistDetailScreen> createState() => _ArtistDetailScreenState();
}

class _ArtistDetailScreenState extends State<ArtistDetailScreen> {
  // The artist's records, held between builds.
  //
  // Grouping walks every one of their songs and sorts each resulting record,
  // and it was happening on every build of this page — including every frame
  // of the album shelf being flung sideways. The grouping can only change when
  // the songs do, so it is redone when they do and not otherwise.
  List<Album>? _albums;
  List<Track>? _albumsFrom;

  List<Album> _albumsOf(Artist artist) {
    final cached = _albums;
    if (cached != null && identical(_albumsFrom, artist.tracks)) return cached;
    // A provider can expose music videos as tracks with an album-like title.
    // They are playable rows, but that title is not a record in the user's
    // library. Keep videos out of album grouping so the artist page cannot
    // manufacture a wall of fake releases from them.
    final grouped = groupIntoAlbums(
      artist.tracks.where((track) => !track.isVideo).toList(),
    );
    _albums = grouped;
    _albumsFrom = artist.tracks;
    return grouped;
  }

  /// This artist's own media id on the plugin that credits them, and that
  /// plugin's id — or null when nothing here came from a plugin, or the
  /// plugin never named its uploader.
  ///
  /// Read straight off [Track.artistMediaId]: the first plugin track that
  /// carries one settles it, since every plugin track crediting the same
  /// artist should agree on their id. Resolved once in [initState] rather
  /// than recomputed on every build — it can only change when the tracks
  /// backing this artist do, and that already invalidates this whole screen.
  ({String artistMediaId, String pluginId})? _resolvePluginArtist(
    Artist artist,
  ) {
    for (final track in artist.tracks) {
      final pluginId = track.pluginId;
      final mediaId = track.artistMediaId;
      if (pluginId != null && mediaId != null) {
        return (artistMediaId: mediaId, pluginId: pluginId);
      }
    }
    return null;
  }

  /// This artist's resolved plugin media id, once [initState] has looked it
  /// up — null for every artist who isn't a plugin's own credited uploader,
  /// which is nearly all of them.
  String? _pluginArtistMediaId;

  /// The same id, held separately for the artist's *page* rather than for
  /// their activity feeds.
  ///
  /// Two fields for one string, because the two things this page asks a plugin
  /// for are gated on entirely different answers. Reposts and likes need
  /// `SwayveCapability.artistActivity`, which essentially only SoundCloud
  /// declares; the artist's own page needs a catalogue provider, which nearly
  /// every plugin registers. Folding them into one nullable id would tie the
  /// page — the photograph, the top songs, the discography — to a capability
  /// that has nothing to do with it, which is exactly the bug that kept
  /// YouTube Music's artist data off this screen entirely.
  ///
  /// It is also what keeps a library-only artist library-only: null here means
  /// this page never reads [PluginCatalog] at all, so an artist assembled out
  /// of files on a disk costs precisely what it did before any of this
  /// existed.
  String? _pluginArtistPageId;

  @override
  void initState() {
    super.initState();
    // Read once, before the first frame — the same moment `AlbumDetailScreen`
    // asks its plugin for a release's real listing, and for the same reason:
    // nobody typed anything, this is a service's own public record, and it
    // only ever needs to be asked for once per visit to this page.
    final artist = context.read<LibraryStore>().artistByKey(widget.artistKey);
    final resolved = artist == null ? null : _resolvePluginArtist(artist);
    if (resolved == null) return;

    final catalog = context.read<PluginCatalog>();
    // The artist's own page, from whichever plugin credits their songs.
    // `canBrowse` is the catalogue-provider question — a plugin with no
    // catalogue cannot answer `artist()` and asking it would only leave a
    // spinner on screen.
    if (catalog.canBrowse(resolved.pluginId)) {
      _pluginArtistPageId = resolved.artistMediaId;
      unawaited(catalog.openArtist(resolved.artistMediaId));
    }

    // Likes and reposts are not something every plugin has — SoundCloud does,
    // most don't — so this only fires for one that actually declared it.
    if (!context.read<PluginManager>().declaresCapability(
      resolved.pluginId,
      SwayveCapability.artistActivity,
    )) {
      return;
    }
    _pluginArtistMediaId = resolved.artistMediaId;
    unawaited(catalog.openArtistActivity(resolved.artistMediaId));
  }

  /// How many rows a Reposts or Likes shelf shows before "See all" is the
  /// only way to see the rest — enough to prove the shelf is real without
  /// pushing Songs off a phone screen.
  static const _activityPreviewCount = 5;

  /// How much page this hero has to introduce, settled once per visit.
  ///
  /// The portrait is sized against it — see [_ArtistPoster] — so this is a
  /// number the *layout* depends on, and a layout input that moves under the
  /// reader is worse than one that is slightly out of date. Reposts and likes
  /// arrive from a plugin seconds after the page opens, and a liked song this
  /// artist happens to appear on would join [Artist.tracks] on the next
  /// notification: recomputed, that would resize the portrait and shove every
  /// row on screen down a few points while somebody was reading them.
  ///
  /// So it is latched on the first build that has an artist at all, and held
  /// for the life of the route. Coming back to the page is a new
  /// [State] and therefore a fresh measurement, which is the right moment for
  /// the hero to notice that the discography grew.
  int? _heroRows;

  int _heroRowsFor(Artist artist, List<Album> albums) =>
      _heroRows ??= artist.tracks.length + albums.length;

  /// The slivers for one of [artistMediaId]'s two activity feeds, or nothing
  /// at all when it has not answered yet or genuinely has none.
  ///
  /// A method rather than a widget: what it draws is itself a run of slivers
  /// — a heading and a preview list — and a `StatelessWidget` cannot return
  /// more than one sliver from `build`. Reading [PluginCatalog] and
  /// [LibraryStore] here, in the state that already owns this build, is the
  /// same shape every other section of this page already uses.
  List<Widget> _activitySection(
    BuildContext context, {
    required String title,
    required String artistMediaId,
    required bool reposts,
    required String queueTitle,
    required EdgeInsets headingPadding,
    required double gutter,
  }) {
    final catalog = context.watch<PluginCatalog>();
    final ids = reposts
        ? catalog.repostedTrackIdsFor(artistMediaId)
        : catalog.likedTrackIdsFor(artistMediaId);
    if (ids.isEmpty) return const [];

    final library = context.watch<LibraryStore>();
    final tracks = [for (final id in ids) ?library.trackById(id)];
    if (tracks.isEmpty) return const [];

    final hasMore = catalog.hasMoreArtistActivity(
      artistMediaId,
      reposts: reposts,
    );
    final seeAll = hasMore || tracks.length > _activityPreviewCount
        ? () => _openActivityList(
            context,
            title: title,
            artistMediaId: artistMediaId,
            reposts: reposts,
            queueTitle: queueTitle,
          )
        : null;

    return [
      SliverPadding(
        padding: headingPadding,
        sliver: SliverToBoxAdapter(
          child: _PosterHeading(
            title: title,
            count: tracks.length,
            onSeeAll: seeAll,
          ),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          gutter - AppSpace.xs,
          AppSpace.md,
          gutter - AppSpace.xs,
          PosterRhythm.betweenSections,
        ),
        sliver: TrackListSliver(
          tracks: tracks.take(_activityPreviewCount).toList(),
          queueTitle: queueTitle,
        ),
      ),
    ];
  }

  void _openActivityList(
    BuildContext context, {
    required String title,
    required String artistMediaId,
    required bool reposts,
    required String queueTitle,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ArtistActivityListScreen(
          title: title,
          artistMediaId: artistMediaId,
          reposts: reposts,
          queueTitle: queueTitle,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Selected rather than watched, so starting one of their songs does not
    // rebuild — and regroup — the whole page that started it.
    final artist = context.select<LibraryStore, Artist?>(
      (s) => s.artistByKey(widget.artistKey),
    );

    if (artist == null) {
      // No picture to read a colour from, so the field is pinned to
      // [PosterPalette.neutral] rather than resolved — the same poster shell
      // as every other state of this screen, just with nothing to tint it.
      return PosterScaffold(
        artworkPath: null,
        seed: widget.artistKey,
        fallback: PosterPalette.neutral,
        body: const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PosterBackButton(),
            Expanded(
              child: EmptyState(
                headline: 'ARTIST\nGONE.',
                message: 'They were removed from your library.',
              ),
            ),
          ],
        ),
      );
    }

    // What the artist's own service says about them, or null for the ordinary
    // case — an artist assembled out of files, whom no plugin has ever named.
    // Watched rather than read, because the answer arrives a moment after this
    // page opens and every shelf below is drawn from it; scoped behind the
    // null check so a library-only artist subscribes to nothing.
    final detail = _pluginArtistPageId == null
        ? null
        : context.watch<PluginCatalog>().artistDetail(_pluginArtistPageId!);

    final albums = _albumsOf(artist);
    final songs = [
      for (final track in artist.tracks)
        if (!track.isVideo) track,
    ];
    final localVideos = [
      for (final track in artist.tracks)
        if (track.isVideo) track,
    ];
    final gutter = Layout.gutter(Layout.of(context));
    final headingPadding = EdgeInsets.symmetric(horizontal: gutter);
    // The run directly under the hero brackets [PosterHeader]'s fall-off with
    // the same clearance the hero's own foot spends above it, so the gradient
    // arrives between two equal margins rather than hard against a heading.
    // Every later run takes its air from the section that ends above it.
    //
    // The album next door needs no equivalent, because what follows its hero
    // is a track row and a row carries that clearance itself.
    final firstHeadingPadding = headingPadding.copyWith(
      top: PosterRhythm.heroToList,
    );

    // Read rather than watched, for the same reason Home reads it before
    // ranking its own shelf: this is a pass over the albums already grouped
    // above, not a value that needs to track a sync chip's every tick, and a
    // library waking up mid-visit should not silently re-sort a shelf
    // somebody is looking at.
    //
    // Only a phone has a `MobileController` to ask for `visibleLibraries` —
    // see `_ArtistInfo`'s own read further down for the same guard. Without
    // one, picks are still ranked and shown; they just have no library name
    // to label themselves with, which [digCandidatesForArtist] already
    // tolerates for a library id it does not recognise.
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.read<MobileController>() : null;
    // [_digWalkablePoolSize] rather than [digCandidatesForArtist]'s own
    // three-pick default: that default is sized for the shelf's first
    // screenful, and [DigModule]'s "Shuffle another" steps forward by its
    // window size and wraps on `picks.length` — so a pool exactly as long as
    // one window makes every step land back on `0 % picks.length`, and the
    // button redraws the same three albums forever. An artist with a thinner
    // discography than [_digWalkablePoolSize] still gets back only as many
    // as actually clear the ranking floor; this only raises the ceiling.
    final digPicks = digCandidatesForArtist(
      albums: albums,
      libraries: mobile?.visibleLibraries ?? const [],
      now: DateTime.now(),
      limit: _digWalkablePoolSize,
    );
    // The service's own shelves, resolved once each. A shelf that came back
    // empty is treated as absent throughout — see [_shelf].
    final topSongs = _shelfTracks(
      context,
      detail,
      SwayveArtistSectionKind.topSongs,
    );
    final videos = _shelfTracks(
      context,
      detail,
      SwayveArtistSectionKind.videos,
    );
    // The service shelf is authoritative when it exists, but a provider may
    // have returned video tracks without publishing a separate shelf. Merge
    // both sources and keep each video only once.
    final videoIds = {for (final track in videos) track.id};
    final musicVideos = [
      ...videos,
      for (final track in localVideos)
        if (videoIds.add(track.id)) track,
    ];
    final singles = _shelf(detail, SwayveArtistSectionKind.singles);
    final featuredOn = _shelf(detail, SwayveArtistSectionKind.playlists);
    final similar = _shelf(detail, SwayveArtistSectionKind.relatedArtists);

    // The releases the service lists that this library has not already grouped
    // for itself, under one heading with them rather than under a second one
    // of their own.
    //
    // Two "Albums" shelves is the obvious implementation and the wrong one:
    // they would overlap almost entirely, because a plugin release and the
    // library's own grouping of that release's songs share an album key
    // ([Track.albumKeyForId]) and therefore open the same page. Showing the
    // service's list *instead* was the other candidate and loses any record
    // this artist has on disk. So they are merged: what is already here first,
    // in the library's order, then the rest of the discography in the
    // service's.
    //
    // What videos did to this shelf is fixed in [_albumsOf], not here. A music
    // video carrying an album-like title used to be grouped into a release of
    // its own and inflate both the strip and the count; filtering them out of
    // the grouping is what stops that. Dropping the service's discography as
    // well was collateral — it is the only place a record this library has
    // never held can appear at all.
    final localReleaseKeys = {for (final album in albums) album.key};
    final extraReleases = [
      for (final release
          in _shelf(detail, SwayveArtistSectionKind.albums)?.albums ??
              const <SwayveAlbum>[])
        if (!localReleaseKeys.contains(Track.albumKeyForId(release.id.uri)))
          release,
    ];
    // One number for the shelf, its heading and the hero's stat. They are all
    // describing the same strip of tiles, so a count that is not the number of
    // tiles drawn is simply wrong — see [_ArtistDetails] for the same rule
    // applied to songs and music videos.
    final releaseCount = albums.length + extraReleases.length;

    // Which run gets the clearance under the hero — see [firstHeadingPadding].
    // It is whichever of these draws first, and the plugin's top songs now
    // come before the library's own shelves when there are any.
    final hasTopSongs = topSongs.isNotEmpty;
    final hasReleases = releaseCount > 0;

    // A [PosterHeader], not a [PosterScaffold]: the portrait introduces the
    // page — see that widget's own doc — and everything under it (Albums,
    // Songs, Dig, Upcoming releases and shows, Reposts, Likes) is an ordinary
    // list on the ordinary canvas. Every one of those sections already reads
    // its ink through [PosterSurface.inkOf]/[inkSoftOf], which resolve to the
    // ground's own tokens the moment nothing above them provides a palette —
    // so nothing below the header changes to make this correct; it already
    // was.
    return Scaffold(
      backgroundColor: context.music.canvas,
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: PosterHeader(
              // The service's own banner when it published one, and the
              // portrait when it did not. Before this the header re-blurred
              // the same picture the circle in front of it was already
              // showing, which is a backdrop that says nothing the foreground
              // has not already said. A banner is a different photograph shot
              // for exactly this job — and it is also what the page takes its
              // colour from, since [PosterHeader] resolves its palette from
              // whatever it is handed.
              artworkPath: detail?.bannerPath ?? artist.artworkPath,
              seed: artist.key,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Edge to edge behind the status bar, the same effect
                  // [PosterScaffold] got from a `SafeArea` wrapping a
                  // full-bleed field — see the identical note in
                  // `AlbumDetailScreen`.
                  SizedBox(height: MediaQuery.paddingOf(context).top),
                  const PosterBackButton(),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      PosterRhythm.aboveArtwork,
                      gutter,
                      PosterRhythm.heroToList,
                    ),
                    child: _ArtistPoster(
                      artist: artist,
                      detail: detail,
                      albumCount: releaseCount,
                      songCount: songs.length,
                      musicVideoCount: musicVideos.length,
                      contentRows: _heroRowsFor(artist, albums),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // The service's own ranking, and the one shelf on this page that
          // this app could never have worked out for itself: "Songs" below is
          // every song of theirs that happens to be in the library, sorted by
          // title, which is not a statement about the artist at all. This is.
          // Never re-sorted — the order *is* the ranking.
          if (hasTopSongs) ...[
            SliverPadding(
              padding: firstHeadingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: 'Top songs',
                  count: topSongs.length,
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                AppSpace.md,
                gutter - AppSpace.xs,
                PosterRhythm.betweenSections,
              ),
              sliver: TrackListSliver(
                tracks: topSongs,
                queueTitle: artist.name,
                numbered: true,
              ),
            ),
          ],

          if (hasReleases) ...[
            SliverPadding(
              padding: hasTopSongs ? headingPadding : firstHeadingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(title: 'Albums', count: releaseCount),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                // The gap to Songs belongs to the shelf that ends, not to a
                // spacer sliver of its own: an empty box in a slat of slivers
                // is a gap nothing owns, and it is how a page ends up with
                // several different distances between its sections.
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: PosterRhythm.betweenSections,
                ),
                child: _PosterAlbumStrip(
                  albums: albums,
                  releases: extraReleases,
                  padding: headingPadding,
                ),
              ),
            ),
          ],

          if (songs.isNotEmpty) ...[
            SliverPadding(
              padding: hasTopSongs || hasReleases
                  ? headingPadding
                  : firstHeadingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(title: 'Songs', count: songs.length),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                AppSpace.md,
                gutter - AppSpace.xs,
                // Every section on this page now ends on the same step and the
                // page's own bottom inset is carried by one trailing box at the
                // end of the list. It used to be pushed onto whichever section
                // happened to be last, which meant each new shelf added another
                // term to a growing chain of "is there anything after me"
                // conditions — and each of those is a wrong gap the first time
                // somebody adds a section and forgets one.
                PosterRhythm.betweenSections,
              ),
              sliver: TrackListSliver(tracks: songs, queueTitle: artist.name),
            ),
          ],

          if (musicVideos.isNotEmpty) ...[
            SliverPadding(
              padding: headingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: 'Music videos',
                  count: musicVideos.length,
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                AppSpace.md,
                gutter - AppSpace.xs,
                PosterRhythm.betweenSections,
              ),
              sliver: TrackListSliver(
                tracks: musicVideos,
                queueTitle: artist.name,
              ),
            ),
          ],

          // Singles and EPs, as the service counts them. A distinction this
          // app has no way to make on its own — a single is a release with one
          // song on it only if you already hold the whole release — so there
          // is no library equivalent to merge with, unlike Albums above.
          if (singles case final shelf? when shelf.albums.isNotEmpty) ...[
            SliverPadding(
              padding: headingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: shelf.title ?? 'Singles',
                  count: shelf.albums.length,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: PosterRhythm.betweenSections,
                ),
                child: _PosterAlbumStrip(
                  albums: const [],
                  releases: shelf.albums,
                  padding: headingPadding,
                ),
              ),
            ),
          ],

          // Scoped to this one artist's own records — [digCandidatesForArtist]
          // never looks past the albums grouped above — and placed here,
          // beside Albums and Songs, because it is still a fact about the
          // same catalogue those two sections just laid out. Reposts and
          // Likes below are a different kind of shelf: what this artist did
          // somewhere else. This one stays on their own field.
          //
          // Hidden outright when the discography cannot clear its own floor
          // ([minimumArtistAlbumsToDig]) rather than drawn with nothing under
          // it — the same rule Home holds its own shelf to, for the same
          // reason: a heading over a gap teaches people to scroll past it.
          // No "See all" either; there is no page at the other end of a
          // ranking computed for this visit.
          if (digPicks.isNotEmpty) ...[
            SliverPadding(
              padding: headingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: 'Dig something up',
                  count: digPicks.length,
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter,
                AppSpace.md,
                gutter,
                PosterRhythm.betweenSections,
              ),
              sliver: SliverToBoxAdapter(child: DigModule(picks: digPicks)),
            ),
          ],

          // The playlists the service has put this artist on — "Featured on",
          // in most markets. Every one of them is the plugin's own collection
          // and opens the page every other plugin playlist in this app opens.
          if (featuredOn case final shelf? when shelf.playlists.isNotEmpty) ...[
            SliverPadding(
              padding: headingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: shelf.title ?? 'Featured on',
                  count: shelf.playlists.length,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: PosterRhythm.betweenSections,
                ),
                child: _PosterPlaylistStrip(
                  playlists: shelf.playlists,
                  padding: headingPadding,
                ),
              ),
            ),
          ],

          if (similar case final shelf? when shelf.artists.isNotEmpty) ...[
            SliverPadding(
              padding: headingPadding,
              sliver: SliverToBoxAdapter(
                child: _PosterHeading(
                  title: shelf.title ?? 'Fans might also like',
                  count: shelf.artists.length,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: PosterRhythm.betweenSections,
                ),
                child: _PosterArtistStrip(
                  artists: shelf.artists,
                  padding: headingPadding,
                ),
              ),
            ),
          ],

          if (_pluginArtistMediaId case final artistMediaId?) ...[
            ..._activitySection(
              context,
              title: 'Reposts',
              artistMediaId: artistMediaId,
              reposts: true,
              queueTitle: artist.name,
              headingPadding: headingPadding,
              gutter: gutter,
            ),
            ..._activitySection(
              context,
              title: 'Likes',
              artistMediaId: artistMediaId,
              reposts: false,
              queueTitle: artist.name,
              headingPadding: headingPadding,
              gutter: gutter,
            ),
          ],

          // The page's own bottom inset, in one place. See the note on the
          // songs list above for why it is no longer pushed onto whichever
          // section happens to be last.
          SliverToBoxAdapter(
            child: SizedBox(height: listBottomPadding(context).bottom),
          ),
        ],
      ),
    );
  }

  /// The shelf of [kind] this artist's service published, or null when it
  /// published none — or one with nothing on it.
  ///
  /// An empty shelf is folded into "no shelf" here rather than at every call
  /// site, because there is exactly one thing a page can do with a titled row
  /// that has nothing in it, and that is not draw it. A heading over a gap
  /// teaches people to scroll past headings.
  PluginArtistShelf? _shelf(
    PluginArtist? detail,
    SwayveArtistSectionKind kind,
  ) {
    for (final shelf in detail?.shelves ?? const <PluginArtistShelf>[]) {
      if (shelf.kind == kind && !shelf.isEmpty) return shelf;
    }
    return null;
  }

  /// The library rows behind a shelf of songs, in the service's own order.
  ///
  /// [PluginCatalog.openArtist] files every song on the page into the ordinary
  /// track table before it publishes the shelves, so this is a lookup rather
  /// than a fetch. A row that is somehow missing is skipped rather than
  /// standing in as a placeholder: the shelf is shorter by one and everything
  /// on it is real, which is the same rule the reposts and likes shelves
  /// follow.
  List<Track> _shelfTracks(
    BuildContext context,
    PluginArtist? detail,
    SwayveArtistSectionKind kind,
  ) {
    final shelf = _shelf(detail, kind);
    if (shelf == null) return const [];
    final library = context.watch<LibraryStore>();
    return [for (final id in shelf.trackIds) ?library.trackById(id)];
  }
}

/// The portrait, the name, and what can be done with the artist.
///
/// On a phone the circle sits on the page's centre line and the name stays
/// anchored left beneath it. The circle used to be pushed to the right of the
/// column so that the two crossed rather than stacked, which is a composition
/// that works on paper and reads as a misalignment on a phone — a circle is
/// the shape an off-centre position is least forgiving of, since there is no
/// edge anywhere on it to line the page up against.
///
/// Wide layouts keep the portrait beside the details rather than above them,
/// and are untouched.
///
/// ## Why the hero measures the page underneath it
///
/// A hero earns its height by introducing something. An artist with one
/// record and one song has a page that is almost entirely hero — a portrait,
/// a name, two counts, two buttons — and then it stops; giving that page the
/// same portrait a forty-song discography gets makes it read as a poster
/// somebody forgot to hang a record under, and puts the one song there is
/// below the fold. So the circle is sized against [contentRows], over a short
/// ramp between two states worth naming.
///
/// Only the stacked layout ramps. In wide mode the portrait is one column of
/// a row and its height is set by the details beside it rather than by the
/// page below, so shrinking it there would open a gap in the middle of the
/// composition without buying a single point of scroll back.
class _ArtistPoster extends StatelessWidget {
  const _ArtistPoster({
    required this.artist,
    required this.detail,
    required this.albumCount,
    required this.songCount,
    required this.musicVideoCount,
    required this.contentRows,
  });

  final Artist artist;

  /// What the artist's own service says about them, or null when no plugin
  /// credits their songs. Nothing in this hero requires it.
  final PluginArtist? detail;

  final int albumCount;
  final int songCount;
  final int musicVideoCount;

  /// How many records and songs follow this hero — see the class doc, and
  /// `_ArtistDetailScreenState._heroRowsFor` for why it is measured once.
  final int contentRows;

  /// The point below which a page cannot fill a phone screen on its own, and
  /// the point above which it certainly will.
  ///
  /// Four is a single record and a handful of songs: everything this page has
  /// fits under the hero with room to spare, so the hero is what is taking the
  /// screen. Sixteen rows is already longer than a phone viewport at
  /// [MusicTrackRow]'s height, which means the list is carrying the page and
  /// the portrait can have its full size back. Between them the share moves
  /// smoothly, so nothing lands on a cliff edge one song either side of a
  /// threshold.
  static const _sparseRows = 4;
  static const _denseRows = 16;

  /// How much of the column the circle takes at each end of that ramp.
  ///
  /// [_denseShare] is the size this portrait has always been, so a real
  /// discography sees no change at all; [_sparseShare] is as far down as it
  /// goes, tuned to sit clear of [HeroArtwork.portrait]'s own floor on a
  /// 390-point phone rather than being quietly swallowed by it.
  static const _sparseShare = 0.46;
  static const _denseShare = 0.62;

  double get _portraitShare {
    final t = ((contentRows - _sparseRows) / (_denseRows - _sparseRows)).clamp(
      0.0,
      1.0,
    );
    return _sparseShare + (_denseShare - _sparseShare) * t;
  }

  @override
  Widget build(BuildContext context) {
    final wide = Layout.of(context).isAtLeastExpanded;

    return LayoutBuilder(
      builder: (context, constraints) {
        // Measured rather than taken from the window: on the desktop this
        // column sits inside a sidebar and a max-width clamp. The ceiling —
        // past which the circle stops being a portrait and becomes a moon —
        // comes from [HeroArtwork.portrait], shared with every other screen's
        // hero image.
        final available = constraints.maxWidth;
        final portrait = wide
            ? (available * 0.3).clamp(180.0, HeroArtwork.portrait.ceiling)
            : (available * _portraitShare).clamp(
                HeroArtwork.portrait.floor,
                HeroArtwork.portrait.ceiling,
              );

        // Circular, always, at every size (§5).
        //
        // [Artist.artworkPath] falls back to the first song's *album cover*
        // when nobody has filled in a photograph, so an artist page has always
        // been able to show a record sleeve in the circle where a face
        // belongs — silently, with nothing on screen to say so.
        // [Artist.hasPhoto] is what tells the two apart, and the service's own
        // portrait is a better answer than a sleeve wherever it exists. A
        // photograph somebody put there by hand still wins over both: it was
        // chosen for this library, and the plugin's is only a default.
        final art = MusicArtwork(
          size: portrait,
          shape: ArtworkShape.artist,
          path: artist.hasPhoto
              ? artist.artworkPath
              : detail?.imagePath ?? artist.artworkPath,
          label: artist.name,
        );

        final details = _ArtistDetails(
          artist: artist,
          detail: detail,
          albumCount: albumCount,
          songCount: songCount,
          musicVideoCount: musicVideoCount,
        );

        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              art,
              const SizedBox(width: AppSpace.xl),
              Expanded(child: details),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // The same structural centring the album cover gets: a box as wide
            // as the column, with the circle centred inside it, so the
            // portrait's centre is the page's centre at every screen width and
            // in either orientation rather than at one particular one.
            SizedBox(
              width: double.infinity,
              child: Center(child: art),
            ),
            const SizedBox(height: PosterRhythm.artworkToTitle),
            details,
          ],
        );
      },
    );
  }
}

class _ArtistDetails extends StatelessWidget {
  const _ArtistDetails({
    required this.artist,
    required this.detail,
    required this.albumCount,
    required this.songCount,
    required this.musicVideoCount,
  });

  final Artist artist;

  /// What the artist's own service says about them, or null. Every line below
  /// that reads it is additive: the counts, the buttons and the biography are
  /// all drawn without it.
  final PluginArtist? detail;

  final int albumCount;
  final int songCount;
  final int musicVideoCount;

  /// Plays this artist the way their own service would.
  ///
  /// `SwayveArtist.playAll` is the collection behind the play button on the
  /// artist's own page — their whole catalogue in the order the service would
  /// play it — and it is deliberately not the top-songs shelf, which is the
  /// ten songs a page had room for. It is handed to the plugin's playlist
  /// reader exactly as a playlist id from anywhere else would be.
  ///
  /// Falls back to the library on every path that does not produce songs: no
  /// collection published, a plugin with no playlist reader, a service that
  /// answered with nothing. What was here before this method existed is the
  /// fallback, so the button cannot end up doing less than it used to.
  Future<void> _play(BuildContext context, {required bool shuffle}) async {
    final collection = detail?.artist.playAll?.uri;
    if (collection != null) {
      final catalog = context.read<PluginCatalog>();
      final library = context.read<LibraryStore>();
      await catalog.openPlaylist(collection);
      if (!context.mounted) return;
      final tracks = [
        for (final id in catalog.playlistTrackIds(collection))
          ?library.trackById(id),
      ];
      if (tracks.isNotEmpty) {
        await playAndShow(
          context,
          tracks,
          queueTitle: artist.name,
          shuffle: shuffle,
        );
        return;
      }
      if (!context.mounted) return;
    }
    await playAndShow(
      context,
      artist.tracks,
      queueTitle: artist.name,
      shuffle: shuffle,
    );
  }

  /// Starts the station the service keeps on this artist's own page.
  ///
  /// Seeded by `SwayveArtist.startRadio` rather than by one of their songs,
  /// and the difference is real: a station seeded on a track is that
  /// recording's neighbourhood, while this is the one the service itself
  /// built for the artist. There is no [Track] anywhere in the gesture, which
  /// is why [PluginCatalog.startRadioFrom] exists.
  Future<void> _startRadio(BuildContext context, SwayveMediaId seed) async {
    final catalog = context.read<PluginCatalog>();
    final library = context.read<LibraryStore>();
    final outcome = await catalog.startRadioFrom(seed);
    if (!context.mounted) return;
    final radio = outcome.radio;
    if (radio == null) {
      showAppMessage(context, 'Radio is unavailable.');
      return;
    }
    final page = await catalog.radioTracks(radio);
    if (!context.mounted) return;
    final tracks = [for (final id in page.trackIds) ?library.trackById(id)];
    if (tracks.isEmpty) {
      showAppMessage(context, 'Radio could not find any playable songs.');
      return;
    }
    await playAndShow(
      context,
      tracks,
      queueTitle: radio.title ?? '${artist.name} Radio',
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final ink = PosterSurface.inkOf(context);
    final isMobile = context.read<AppRole>().isMobile;
    final mobile = isMobile ? context.watch<MobileController>() : null;
    final sources = mobile == null
        ? const <SourceGroup>[]
        : groupTracksBySource(artist.tracks, mobile, mobile.libraries);

    // How the service says this artist is doing, in the service's own words.
    //
    // Printed verbatim, including the noun. Both of these arrive as display
    // text — `1.2M monthly listeners`, `1,2 M d'abonnés` — already abbreviated
    // and already localized to the market the request went out from, and the
    // exact number is not in the payload at all. Splitting the figure off the
    // word to set it as a [UtilityLabel] trailing count would mean parsing an
    // abbreviation back into digits the service never stated. See
    // `SwayveArtist.subscriberLabel`.
    final counts = [
      ?detail?.artist.monthlyListenerLabel,
      ?detail?.artist.subscriberLabel,
    ];

    final radio = detail?.artist.startRadio;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Set to the composition rather than to the column: a long name runs
        // off the right edge instead of dropping two type sizes to fit.
        //
        // At [AppType.displayFor] rather than [BleedHeadline]'s own hero
        // default, which is the scale reserved for a page whose *sections*
        // are its headline — Home, the library, an empty state. A name is one
        // line of identity with a portrait above it and counts, controls and a
        // biography under it, and at hero scale it outweighed all of them and
        // pushed the music another forty points down the page. This is the
        // same size the album next door sets its title in, which is the point:
        // the two screens are one composition told twice.
        _ArtistTitle(
          artist: artist,
          style: AppType.displayFor(width).copyWith(color: ink),
        ),
        // Only when this artist's songs actually come from more than one
        // place — the overwhelmingly common single-source case gets no
        // clutter. What tells "Kanye West, on SoundCloud" apart from
        // "Kanye West, in your library" is exactly this line.
        if (sources.length > 1) ...[
          const SizedBox(height: PosterRhythm.titleToSubtitle),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xxs,
            children: [
              for (final source in sources)
                UtilityLabel(
                  source.label,
                  trailing: '${source.tracks.length}',
                  color: ink,
                ),
            ],
          ),
        ],
        const SizedBox(height: PosterRhythm.subtitleToMetadata),
        Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.xs,
          children: [
            UtilityLabel('Albums', trailing: '$albumCount', color: ink),
            UtilityLabel('Songs', trailing: '$songCount', color: ink),
            if (musicVideoCount > 0)
              UtilityLabel(
                'Music videos',
                trailing: '$musicVideoCount',
                color: ink,
              ),
          ],
        ),
        // On a line of their own rather than in the wrap above, because they
        // are a different kind of fact: the two counts above are about this
        // library — what is on this device — and these are about the world.
        if (counts.isNotEmpty) ...[
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.lg,
            runSpacing: AppSpace.xs,
            children: [
              for (final count in counts) UtilityLabel(count, color: ink),
            ],
          ),
        ],
        const SizedBox(height: PosterRhythm.metadataToControls),
        _BrandAccent(
          artistKey: artist.key,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PosterPlayDisc(
                label: 'Play this artist',
                onPressed: () => unawaited(_play(context, shuffle: false)),
              ),
              const SizedBox(width: AppSpace.sm),
              PosterGlyphButton(
                icon: Icons.shuffle_rounded,
                label: 'Shuffle this artist',
                onPressed: () => unawaited(_play(context, shuffle: true)),
              ),
              // Only when the service named a station on this artist's own
              // page. A radio button that has to guess a seed is a button that
              // starts somebody else's station.
              if (radio != null) ...[
                const SizedBox(width: AppSpace.xxs),
                PosterGlyphButton(
                  icon: Icons.radio_rounded,
                  label: 'Start ${artist.name} radio',
                  onPressed: () => unawaited(_startRadio(context, radio)),
                ),
              ],
            ],
          ),
        ),
        // The computer owns the library, so it is the only side that can write
        // to it. A phone showing this would be offering to edit something it
        // only holds a copy of.
        if (!isMobile) ...[
          const SizedBox(height: PosterRhythm.controlsToActions),
          PosterTextAction(
            icon: Icons.edit_outlined,
            label: 'Edit artist',
            onPressed: () => AppNavigator.openArtistEditor(context, artist),
          ),
        ],
        if (_hasDetails(artist.profile)) ...[
          // A section step rather than a step inside the identity block: what
          // follows is prose about the artist, not another line naming them.
          const SizedBox(height: PosterRhythm.betweenSections),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppSizes.maxProseWidth),
            child: _ProfileDetails(profile: artist.profile!),
          ),
        ],
      ],
    );
  }
}

/// The artist's name at the head of the page — in their own lettering when
/// there is any, and in type when there is not.
///
/// A wordmark is the name as the artist's own designer drew it, and putting
/// it where the title goes is the difference between a page *about* an artist
/// and a page that looks like it came from them. It is also, unavoidably, an
/// asset that most artists do not have: see `ArtistWordmarks`, where the
/// two-hop lookup and its cache live.
///
/// So the text path is the load-bearing one and stays exactly as it was — the
/// same [BleedHeadline], the same [AppType.displayFor] scale, the same crop
/// off the right edge. It is what shows while a lookup is in flight, what
/// shows when there is no logo, what shows when the network is not there, and
/// what shows if the cached file has gone missing under us. The wordmark is
/// an upgrade applied to a header that is already correct without it.
///
/// **Why a scrim.** These logos are overwhelmingly white on transparent —
/// they are drawn to sit on a photograph, not on a page — and the field
/// behind this header is whatever colour the artist's portrait resolved to,
/// which is as likely to be pale yellow as it is to be near-black. So the
/// mark gets a darkened plate under it, deepened by how bright that field is,
/// and taken from the palette the photograph produced rather than from the
/// asset: sampling the PNG would mean reading a file to decide the colour of
/// the thing the file is drawn on, and a transparent PNG has no colour to
/// sample anyway.
class _ArtistTitle extends StatefulWidget {
  const _ArtistTitle({required this.artist, required this.style});

  final Artist artist;

  /// The type the name is set in when there is no wordmark — passed in rather
  /// than resolved here so the text path is byte-for-byte what it was before
  /// this widget existed.
  final TextStyle style;

  /// The tallest a wordmark may stand.
  ///
  /// Roughly two lines of the display scale it replaces. Wordmarks arrive at
  /// wildly different proportions — a stacked logo is nearly square, a
  /// signature is a ribbon ten times as wide as it is tall — and without a
  /// ceiling the square ones would push the portrait's whole composition down
  /// the page.
  static const double _maxHeight = 84;

  /// And the most of the column it may take.
  ///
  /// A fraction rather than a fixed width, because this column is a phone's
  /// full bleed in one layout and a third of a desktop window in the other.
  /// The remainder is deliberate air: a wordmark that reached the right edge
  /// would read as a banner rather than as a signature.
  static const double _maxWidthShare = 0.78;

  @override
  State<_ArtistTitle> createState() => _ArtistTitleState();
}

class _ArtistTitleState extends State<_ArtistTitle> {
  /// The wordmark on this device, or null for the text path.
  String? _logoPath;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(_ArtistTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The route is per artist, so this only fires if a rename moved the key
    // under an open page. Cheap to honour and wrong to ignore.
    if (oldWidget.artist.key != widget.artist.key) {
      _logoPath = null;
      _look();
    }
  }

  void _look() {
    final wordmarks = context.read<ArtistWordmarks>();
    final artist = widget.artist;

    // Seeded synchronously from what is already on disk, the same way
    // [PosterField] seeds its palette: coming back to an artist whose mark
    // has been resolved before paints it on the first frame rather than
    // showing the text title for one frame and swapping it.
    _logoPath = wordmarks.cachedWordmarkFor(artist.key);
    if (_logoPath != null) return;

    unawaited(
      wordmarks.wordmarkFor(artistKey: artist.key, name: artist.name).then((
        path,
      ) {
        if (!mounted || path == null) return;
        if (artist.key != widget.artist.key) return;
        setState(() => _logoPath = path);
      }),
    );
  }

  /// The name in type — the header this page has always had.
  Widget _asText() =>
      BleedHeadline(widget.artist.name, maxLines: 1, style: widget.style);

  @override
  Widget build(BuildContext context) {
    final path = _logoPath;
    if (path == null) return _asText();

    // Taken from the portrait's own palette. `field` is the colour the
    // photograph resolved to; a bright one needs a much deeper plate under a
    // white mark than a dark one does, and lerping towards black rather than
    // painting flat black keeps the plate a member of this page's own colour
    // family instead of a rectangle cut out of it.
    final field = PosterSurface.maybeOf(context)?.field ?? context.music.canvas;
    final bright = field.computeLuminance() > 0.35;
    final scrim = Color.lerp(
      field,
      const Color(0xFF000000),
      0.72,
    )!.withValues(alpha: bright ? 0.62 : 0.38);

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;

        return Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            header: true,
            image: true,
            label: widget.artist.name,
            excludeSemantics: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scrim,
                borderRadius: AppRadii.allMedium,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.sm,
                  vertical: AppSpace.xs,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: _ArtistTitle._maxHeight,
                    maxWidth: available * _ArtistTitle._maxWidthShare,
                  ),
                  child: Image.file(
                    File(path),
                    fit: BoxFit.contain,
                    alignment: Alignment.centerLeft,
                    filterQuality: FilterQuality.medium,
                    gaplessPlayback: true,
                    // The file was there when the lookup finished and may not
                    // be now — storage cleared, a container re-minted between
                    // frames. Falling back rather than showing a broken box
                    // is the same promise the class doc makes.
                    errorBuilder: (context, error, stack) => _asText(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Puts the artist's own brand colour into whatever controls it wraps.
///
/// Apple publishes a background colour alongside every wordmark it serves —
/// the colour the mark was drawn to sit on, which in practice is the colour
/// the artist's design says they are. `ArtistWordmarks` already stores it
/// beside the logo, and this is what spends it: the play disc becomes a plate
/// of that colour with the glyph punched through it, and shuffle and radio
/// take it as their ink. It is the same gesture SimpMusic makes with its
/// radio, shuffle and follow controls, and it is the difference between a page
/// *about* an artist and a page that looks like it came from them.
///
/// ## Two ways this refuses
///
/// **No colour, no change.** The lookup is synchronous and cache-only by
/// design — see [ArtistWordmarks.cachedBackgroundColorFor] — so this answers
/// null for every artist whose wordmark has not been resolved on this device,
/// which is most of them and always the first visit. Read once at build rather
/// than watched for the same reason the mark itself is seeded synchronously: a
/// control that changes colour a second after somebody has looked at it is
/// worse than one that was never tinted, and the *next* visit paints it on the
/// first frame.
///
/// **A colour that cannot be seen is not used.** The field behind this header
/// is whatever the artist's banner or portrait resolved to, and a brand colour
/// is under no obligation to be legible on it — a black wordmark plate on a
/// near-black field is a play button that has disappeared. So it has to clear
/// 3:1 against the field, the same floor [PosterPalette.inkFaint] holds
/// non-text marks to, and falls back to the poster's own ink when it does not.
/// Walking the colour until it cleared was the alternative and is worse here
/// than it is for a field: a brand colour that has been lightened three steps
/// is no longer the brand's colour, and the honest answer is then to use the
/// ink that was already correct.
class _BrandAccent extends StatelessWidget {
  const _BrandAccent({required this.artistKey, required this.child});

  final String artistKey;
  final Widget child;

  /// The contrast a mark that is not text has to clear on its own ground.
  static const double _minContrast = 3;

  @override
  Widget build(BuildContext context) {
    final palette = PosterSurface.maybeOf(context);
    if (palette == null) return child;

    final hex = context.read<ArtistWordmarks>().cachedBackgroundColorFor(
      artistKey,
    );
    final value = hex == null || hex.length != 6
        ? null
        : int.tryParse(hex, radix: 16);
    if (value == null) return child;

    final brand = Color(0xFF000000 | value);
    if (contrastRatio(brand, palette.field) < _minContrast) return child;

    // Deliberately inverted against the enclosing poster, because the objects
    // these colours name are inverted here. [PosterPlayDisc] fills itself with
    // `ink` and cuts its glyph out in `field` — the disc *is* the ink and the
    // hole shows the ground through — so the brand colour is the ink, and what
    // shows through it is whichever of black or white can be read on the brand
    // colour rather than on the page.
    final glyph =
        contrastRatio(const Color(0xFF000000), brand) >=
            contrastRatio(const Color(0xFFFFFFFF), brand)
        ? const Color(0xFF000000)
        : const Color(0xFFFFFFFF);

    return PosterSurface(
      palette: PosterPalette(
        field: glyph,
        ink: brand,
        // The disabled and secondary steps stay the page's own. Nothing inside
        // this wrapper draws text, and a disabled control has no business
        // wearing the brand.
        inkSoft: palette.inkSoft,
        inkFaint: palette.inkFaint,
        highContrast: palette.highContrast,
      ),
      child: child,
    );
  }
}

/// A section on the field: the run's name, with its size set beside it as a
/// small superscript rather than on a line of its own.
///
/// [SectionHeader] would be the component for this, but it sets its title in
/// the ground's primary text colour — and the ground is not what this heading
/// is standing on. On the dark theme that colour is near-white and disappears
/// into a pale sleeve; on the light theme it is near-black and disappears into
/// a dark one. Either way it is answering the wrong question: the field here
/// came out of a photograph, and only the poster's ink was chosen against it.
class _PosterHeading extends StatelessWidget {
  const _PosterHeading({
    required this.title,
    required this.count,
    this.onSeeAll,
  });

  final String title;
  final int count;

  /// Offered when there is more of this run than fits here — the Reposts and
  /// Likes shelves show a preview, and this is how somebody reaches the rest
  /// of it. Null everywhere else, which is every section that already shows
  /// everything it has.
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);

    return Semantics(
      header: true,
      label: '$title, $count',
      excludeSemantics: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              title,
              style: AppType.section.copyWith(color: ink),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpace.xs),
          // Raised to the cap line of the heading, which is what makes it read
          // as a superscript count rather than as a second word.
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xxs),
            child: UtilityLabel('$count', color: ink),
          ),
          if (onSeeAll != null) ...[
            const Spacer(),
            PosterTextAction(label: 'See all', onPressed: onSeeAll!),
          ],
        ],
      ),
    );
  }
}

/// The artist's records, along the field.
///
/// [MediaShelf] does the layout — lazy, with the trailing tile deliberately
/// cut to say the row scrolls — exactly as it does everywhere else; only the
/// tile itself differs, because [AlbumTile] sets its caption in the canvas
/// text colours and this needs the poster's ink instead.
/// [releases] are the ones only the service has — see the merge in `build` —
/// and they follow the library's own, which come first because they are the
/// records somebody actually has.
class _PosterAlbumStrip extends StatelessWidget {
  const _PosterAlbumStrip({
    required this.albums,
    required this.padding,
    this.releases = const [],
  });

  final List<Album> albums;
  final List<SwayveAlbum> releases;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return MediaShelf(
      itemCount: albums.length + releases.length,
      padding: padding,
      itemBuilder: (context, index, width) => index < albums.length
          ? _PosterAlbumTile(album: albums[index], size: width)
          : _PosterReleaseTile(
              release: releases[index - albums.length],
              size: width,
            ),
    );
  }
}

/// A record the service lists that this library has never held.
///
/// Deliberately not [_PosterAlbumTile] with nullable fields. That tile carries
/// a heart and a hover play button, and both of them act on an [Album] — a
/// group of rows in the track table — which is precisely what a release nobody
/// has played does not have. A tile drawn with two controls that cannot work
/// is worse than one drawn without them.
///
/// Its cover comes off the network rather than off the artwork cache, for the
/// same reason `PlaylistTile`'s does: caching one would mean writing files for
/// every release on every artist page anybody scrolls past, to draw a
/// hundred-point thumbnail once.
class _PosterReleaseTile extends StatelessWidget {
  const _PosterReleaseTile({required this.release, required this.size});

  final SwayveAlbum release;
  final double size;

  /// The library key this release would group under if its songs were here.
  ///
  /// The same key `Track.albumKey` mints for a plugin row that names its
  /// album, which is what lets the album page ask the plugin for the listing
  /// before it holds a single one of the songs — see `AlbumDetailScreen`.
  String get _albumKey => Track.albumKeyForId(release.id.uri);

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);
    final subtitle = release.year?.toString() ?? release.artistsLabel;
    final artwork = release.artwork?.uri;

    return Semantics(
      button: true,
      label: '${release.title}, ${release.artistsLabel}',
      excludeSemantics: true,
      child: Pressable(
        onTap: () => AppNavigator.openAlbumKey(context, _albumKey),
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: size,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: ArtworkShape.album.radius(size),
                child: artwork == null
                    ? MusicArtwork(
                        size: size,
                        shape: ArtworkShape.album,
                        label: release.title,
                      )
                    : Image.network(
                        artwork.toString(),
                        width: size,
                        height: size,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => MusicArtwork(
                          size: size,
                          shape: ArtworkShape.album,
                          label: release.title,
                        ),
                      ),
              ),
              const SizedBox(height: AppSpace.xs),
              // Not [MediaTileLabel]: on the artist's own field a caption has
              // to be set in the poster's ink, and that component sets its two
              // lines in the canvas text tokens — the same reason
              // [_PosterAlbumTile] writes its own.
              Text(
                release.title,
                style: AppType.title.copyWith(color: ink),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                subtitle,
                style: AppType.metadata.copyWith(color: inkSoft),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The playlists a service has put this artist on, along the field.
class _PosterPlaylistStrip extends StatelessWidget {
  const _PosterPlaylistStrip({required this.playlists, required this.padding});

  final List<SwayvePlaylist> playlists;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return MediaShelf(
      itemCount: playlists.length,
      padding: padding,
      itemBuilder: (context, index, width) => PlaylistTile(
        playlist: playlists[index],
        width: width,
        onTap: () => AppNavigator.openPlaylist(context, playlists[index]),
      ),
    );
  }
}

/// Other artists the service associates with this one.
///
/// ## Why some of these tiles do not open anything
///
/// This page is keyed by an [Artist], and an [Artist] in this app is a group
/// of rows in the track table — so there is a page to open for a related
/// artist whose music is already here, and none at all for one whose isn't,
/// which is most of them. Three ways out were considered:
///
/// * Push the page anyway. It resolves to "ARTIST GONE", which is a lie: they
///   are not gone, they were never here.
/// * Teach this screen to draw an artist who has no library rows behind them.
///   That is a real feature and a large one — every section of this page is
///   built from [Artist] — and it is not what this shelf is for.
/// * Draw the shelf and let the tiles that lead somewhere lead there.
///
/// The third is what this does. The shelf's job is to say who else the service
/// files beside this artist, and it does that whether or not each name is also
/// a door. A tile with nowhere to go is drawn without a pointer cursor and
/// without a button role, so it does not claim to be one.
class _PosterArtistStrip extends StatelessWidget {
  const _PosterArtistStrip({required this.artists, required this.padding});

  final List<SwayveArtist> artists;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    // Read rather than watched: this shelf is a set of names off a browse
    // response, and it does not change when the library does.
    final library = context.read<LibraryStore>();

    return MediaShelf(
      itemCount: artists.length,
      padding: padding,
      centeredLabels: true,
      itemBuilder: (context, index, width) {
        final artist = artists[index];
        // The same normalisation `groupIntoArtists` files a library under.
        final known = library.artistByKey(artist.name.trim().toLowerCase());
        return _PosterArtistTile(
          artist: artist,
          size: width,
          onTap: known == null
              ? null
              : () => AppNavigator.openArtist(context, known),
        );
      },
    );
  }
}

class _PosterArtistTile extends StatelessWidget {
  const _PosterArtistTile({
    required this.artist,
    required this.size,
    required this.onTap,
  });

  final SwayveArtist artist;
  final double size;

  /// Null when this library has never heard of them — see the strip's doc.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final artwork = artist.image?.uri;

    final tile = SizedBox(
      width: size,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: ArtworkShape.artist.radius(size),
            child: artwork == null
                ? MusicArtwork(
                    size: size,
                    shape: ArtworkShape.artist,
                    label: artist.name,
                  )
                : Image.network(
                    artwork.toString(),
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => MusicArtwork(
                      size: size,
                      shape: ArtworkShape.artist,
                      label: artist.name,
                    ),
                  ),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            artist.name,
            style: AppType.title.copyWith(color: ink),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );

    if (onTap == null) {
      return Semantics(label: artist.name, excludeSemantics: true, child: tile);
    }
    return Semantics(
      button: true,
      label: artist.name,
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: tile,
      ),
    );
  }
}

class _PosterAlbumTile extends StatefulWidget {
  const _PosterAlbumTile({required this.album, required this.size});

  final Album album;
  final double size;

  @override
  State<_PosterAlbumTile> createState() => _PosterAlbumTileState();
}

class _PosterAlbumTileState extends State<_PosterAlbumTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    // One node for the record, and the heart beside it as a second — the same
    // arrangement, for the same reason, as [AlbumTile] on the canvas: an
    // excluded node swallows its children's actions, and a heart nobody can
    // reach without seeing it is not a control.
    final tile = Semantics(
      button: true,
      label: '${album.displayName}, ${album.artist}',
      onTap: () => AppNavigator.openAlbum(context, album),
      excludeSemantics: true,
      child: Stack(
        children: [
          MusicArtwork(
            size: widget.size,
            shape: ArtworkShape.album,
            path: album.artworkPath,
            label: album.displayName,
          ),
          // The pointer-only shortcut into playback, exactly as the canvas
          // tile has it. On touch the tap already opens the record, and there
          // is no hover to reveal this.
          Positioned(
            right: AppSpace.xs,
            bottom: AppSpace.xs,
            child: AnimatedOpacity(
              opacity: _hovered ? 1 : 0,
              duration: AppMotion.of(context, AppMotion.fast),
              child: IgnorePointer(
                ignoring: !_hovered,
                child: PosterPlayDisc(
                  size: PlayButton.small,
                  label: 'Play ${album.displayName}',
                  onPressed: () => playAndShow(
                    context,
                    album.tracks,
                    queueTitle: album.displayName,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    final caption = ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            album.displayName,
            style: AppType.title.copyWith(color: ink),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            album.artist,
            style: AppType.metadata.copyWith(color: inkSoft),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: () => AppNavigator.openAlbum(context, album),
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        child: SizedBox(
          width: widget.size,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              tile,
              const SizedBox(height: AppSpace.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: caption),
                  // On the artist's own field, so the heart takes the record's
                  // ink rather than the ground's greys, which are invisible on
                  // a saturated poster.
                  AlbumLikeButton(
                    album: album,
                    color: ink,
                    dimColor: inkSoft,
                    iconSize: 16,
                    target: 28,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// True when there is anything below the buttons worth making room for.
///
/// A credit counts on its own. A photograph from Commons carries an obligation
/// to name whoever took it whether or not there is a biography beside it, so
/// this block appears for the credit alone rather than only as a footnote to
/// prose that may not exist.
bool _hasDetails(ArtistProfile? profile) =>
    profile != null &&
    (profile.hasBiography ||
        profile.textAttribution != null ||
        profile.imageAttribution != null);

/// The biography, folded down to a few lines until it is asked for, and the
/// credits that have to accompany what is shown.
///
/// Collapsed by default because it sits between the artist's name and their
/// records: four lines is enough to know whether it is worth reading, and a
/// wall of encyclopaedia prose above the album shelf would push the music off
/// the screen on a phone.
///
/// The attribution lines are not decoration and are not optional. Wikipedia's
/// text is CC BY-SA and a Commons picture carries whatever its photographer
/// asked for; both are here on the condition that the source is named and
/// reachable. They stay visible collapsed and expanded, they stay visible on
/// the phone, which fetched nothing and is only showing what it was sent — and
/// on a poster they are recoloured into the ink rather than left in an accent
/// that a saturated field would swallow.
class _ProfileDetails extends StatefulWidget {
  const _ProfileDetails({required this.profile});

  final ArtistProfile profile;

  @override
  State<_ProfileDetails> createState() => _ProfileDetailsState();
}

class _ProfileDetailsState extends State<_ProfileDetails> {
  static const _collapsedLines = 4;

  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final text = profile.biography?.trim() ?? '';
    final style = AppType.body.copyWith(
      color: PosterSurface.inkSoftOf(context),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (text.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              // Whether the button is offered at all is measured rather than
              // assumed. Two sentences about a local band fit inside the
              // collapsed height, and a "Read more" that expands to exactly
              // what is already on screen is a control that lies.
              final long = _exceedsLines(
                text: text,
                style: style,
                maxWidth: constraints.maxWidth,
                maxLines: _collapsedLines,
                context: context,
              );

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedSize(
                    duration: AppMotion.of(context, AppMotion.fast),
                    curve: AppMotion.curve,
                    alignment: Alignment.topCenter,
                    child: Text(
                      text,
                      style: style,
                      maxLines: _expanded || !long ? null : _collapsedLines,
                      overflow: _expanded || !long
                          ? null
                          : TextOverflow.ellipsis,
                    ),
                  ),
                  if (long)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: PosterTextAction(
                        label: _expanded ? 'Show less' : 'Read more',
                        onPressed: () => setState(() => _expanded = !_expanded),
                      ),
                    ),
                ],
              );
            },
          ),
        if (profile.textAttribution != null) ...[
          const SizedBox(height: AppSpace.xs),
          _Credit(label: profile.textAttribution!, url: profile.sourceUrl),
        ],
        if (profile.imageAttribution != null) ...[
          const SizedBox(height: AppSpace.xxs),
          _Credit(
            label: profile.imageAttribution!,
            url: profile.imageSourceUrl,
          ),
        ],
      ],
    );
  }
}

/// True when [text] would not fit in [maxLines] at this width.
bool _exceedsLines({
  required String text,
  required TextStyle style,
  required double maxWidth,
  required int maxLines,
  required BuildContext context,
}) {
  if (!maxWidth.isFinite) return true;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: maxLines,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: maxWidth);
  final exceeded = painter.didExceedMaxLines;
  painter.dispose();
  return exceeded;
}

/// A credit that opens the page it credits.
///
/// Naming a source without saying where it is credits nobody, so the line is
/// the link. It degrades to plain text rather than disappearing when there is
/// no address to open — a credit that cannot be followed is still a credit.
///
/// On the canvas a link is Signal Blue; on a poster there is no colour left to
/// spend, so the underline is what marks it as one. That is a stronger signal
/// than the accent was in any case, and it does not depend on being able to
/// tell blue from black.
class _Credit extends StatelessWidget {
  const _Credit({required this.label, required this.url});

  final String label;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final target = url == null ? null : Uri.tryParse(url!);
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    if (target == null) {
      return Text(label, style: AppType.caption.copyWith(color: inkSoft));
    }

    final style = AppType.caption.copyWith(
      color: ink,
      decoration: TextDecoration.underline,
      decorationColor: ink,
    );

    return Semantics(
      link: true,
      label: label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          // With a context, so Android reads the biography and its licence
          // inside the app rather than handing the reader to Chrome.
          onTap: () => openExternalUrl(target, context: context),
          child: Text(label, style: style),
        ),
      ),
    );
  }
}

/// The rest of a Reposts or Likes shelf, once "See all" is tapped.
///
/// An ordinary canvas page — [AppPage] over a scrolling list, the same pair
/// [LikedSongsScreen] is — rather than a second poster. What the shelf up on
/// the artist's own field already established (whose plugin, whose feed) has
/// nothing more to say here; this is a list to read, not a portrait to stand
/// in front of.
///
/// ## Why the empty page is two pages
///
/// This screen used to hand whatever it had straight to [TrackListSliver], and
/// a list of nothing draws as nothing: a back arrow over blank canvas, with a
/// **Load more** button underneath it offering to fetch a second page of a
/// first page that was never there. Worse, it drew that same nothing whether
/// the service had answered "they have not reposted anything" or had not
/// answered at all — two facts a person would act on very differently, rendered
/// identically.
///
/// So the two are told apart. A failure is the service's own sentence, from
/// [PluginCatalog.artistActivityFailure], with the offer to ask again; an empty
/// feed is an ordinary, uninteresting fact about the artist and says so. And
/// **Load more** is drawn only over something loaded — there is no more of
/// nothing.
class _ArtistActivityListScreen extends StatelessWidget {
  const _ArtistActivityListScreen({
    required this.title,
    required this.artistMediaId,
    required this.reposts,
    required this.queueTitle,
  });

  final String title;
  final String artistMediaId;
  final bool reposts;
  final String queueTitle;

  @override
  Widget build(BuildContext context) {
    final catalog = context.watch<PluginCatalog>();
    final ids = reposts
        ? catalog.repostedTrackIdsFor(artistMediaId)
        : catalog.likedTrackIdsFor(artistMediaId);
    final library = context.watch<LibraryStore>();
    final tracks = [for (final id in ids) ?library.trackById(id)];
    final failure = catalog.artistActivityFailure(artistMediaId);
    final hasMore = catalog.hasMoreArtistActivity(
      artistMediaId,
      reposts: reposts,
    );
    final loading = catalog.isOpeningArtistActivity(artistMediaId);
    final gutter = Layout.gutter(Layout.of(context));
    final rowGutter = gutter - AppSpace.xs;

    // Returned before the list is built at all, which is also what takes
    // "Load more" off an empty page: a cursor can outlive the rows it was
    // handed with, and an offer to fetch the second page of a first page that
    // never arrived is the interface promising something it cannot do.
    if (tracks.isEmpty) {
      return Scaffold(
        backgroundColor: context.music.canvas,
        body: AppPage.fill(
          title: title,
          leading: AppIconButton(
            icon: AppIcons.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          body: _ActivityNothing(
            reposts: reposts,
            failure: failure,
            // No guard against a second tap: [PluginCatalog] already refuses
            // one while a fetch is in flight, and a button that disappears
            // under a thumb is worse than one that is pressed twice.
            onRetry: () => unawaited(catalog.openArtistActivity(artistMediaId)),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: title,
        // Always a count now: the empty page is returned above, so the branch
        // that used to suppress "0 songs" can no longer be reached.
        subtitle: '${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'}',
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        padBody: false,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              rowGutter,
              AppSpace.xs,
              rowGutter,
              hasMore ? AppSpace.md : listBottomPadding(context).bottom,
            ),
            sliver: TrackListSliver(tracks: tracks, queueTitle: queueTitle),
          ),
          if (hasMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  0,
                  gutter,
                  listBottomPadding(context).bottom,
                ),
                child: Center(
                  child: AppButton(
                    label: 'Load more',
                    variant: AppButtonVariant.ghost,
                    busy: loading,
                    onPressed: loading
                        ? null
                        : () => catalog.loadMoreArtistActivity(
                            artistMediaId,
                            reposts: reposts,
                          ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A Reposts or Likes page with nothing on it, which is two different things.
///
/// The distinction is the whole reason this exists. "This artist has not
/// reposted anything" is a fact about a person and needs no repair; "the
/// service did not answer" is a fact about a connection and has an obvious next
/// move. Drawing one page for both taught somebody that an empty feed and a
/// broken one look the same, which makes every empty feed slightly suspicious
/// and every broken one invisible.
///
/// The failure's own sentence is used as written. [PluginFailure.message] is
/// already copy for a person — the host writes it from a stable code, and the
/// developer's version of the same failure goes to the log rather than here —
/// so restating it in this screen's words would only be a second, vaguer
/// account of something already said well.
class _ActivityNothing extends StatelessWidget {
  const _ActivityNothing({
    required this.reposts,
    required this.failure,
    required this.onRetry,
  });

  /// Which of the two feeds this page is, so the copy can name the gesture the
  /// artist did not make rather than say "activity".
  final bool reposts;

  /// Why the service could not be read, when that is what happened.
  final PluginFailure? failure;

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final problem = failure;
    if (problem != null) {
      return EmptyState(
        headline: '${problem.pluginName.toUpperCase()}\nDIDN\'T ANSWER.',
        message: problem.message,
        tone: EmptyTone.warning,
        actionLabel: 'Try again',
        onAction: onRetry,
      );
    }

    // No action. The way out of a page that is simply empty is the back arrow
    // already at the top of it, and a button repeating a control on screen is
    // the interface talking for the sake of it (§11).
    return EmptyState(
      headline: reposts ? 'NOTHING\nREPOSTED.' : 'NOTHING\nLIKED.',
      message: reposts
          ? 'Reposts are the songs an artist has passed on to their own '
                'listeners. This one has not passed anything on that this app '
                'can play, so their own music is all there is to hear.'
          : 'Likes are the songs an artist has hearted on the service they '
                'publish through. This one has hearted nothing that this app can '
                'play, so their own music is all there is to hear.',
    );
  }
}
