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
class LibraryDetailScreen extends StatelessWidget {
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
  Widget build(BuildContext context) {
    // Watched rather than selected. This page is *about* a link state, so the
    // notifications a selector would be filtering out are exactly the ones it
    // exists to show — and the song rows below watch the same controller for
    // their own sync marks regardless.
    final mobile = context.watch<MobileController>();
    final live = mobile.libraries.firstWhere(
      (candidate) => candidate.id == library.id,
      orElse: () => library,
    );

    // The lists themselves, not the store. `registerPlay` replaces a row in
    // place and leaves each list identical, so starting a song from this page
    // does not rebuild the page that started it.
    final all = context.select<LibraryStore, List<Track>>((s) => s.allTracks);
    final listedAlbums =
        context.select<LibraryStore, List<Album>>((s) => s.albums);
    final listedArtists =
        context.select<LibraryStore, List<Artist>>((s) => s.artists);

    // What "belongs to this library" means, in one place. On this phone it is
    // holding the file; anywhere else it is the stamp the sync put on the row.
    bool belongs(Track track) => live.isOnThisDevice
        ? track.isPlayableOffline
        : track.originDeviceId == live.id;

    final tracks = all.where(belongs).toList()..sort(compareTracksByTitle);
    final albums =
        listedAlbums.where((a) => a.tracks.any(belongs)).toList();
    final artists =
        listedArtists.where((a) => a.tracks.any(belongs)).toList();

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
        actions: tracks.isEmpty
            ? const []
            : [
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
