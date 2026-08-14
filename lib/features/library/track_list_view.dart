import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../player/play_actions.dart';

/// Songs, as a sliver.
///
/// Every list of songs in the product is this one. It exists as a sliver rather
/// than as a scroll view because most of the screens that show songs show
/// something above them — an album hero, an artist's records, a run of search
/// results — and a nested scrollable inside a scrollable is how a list stops
/// being lazy and starts building every row it owns on the first frame.
///
/// [TrackListView] wraps it for the screens that are nothing but a list.
class TrackListSliver extends StatelessWidget {
  const TrackListSliver({
    required this.tracks,
    this.queueTitle,
    this.showArtwork = true,
    this.numbered = false,
    super.key,
  });

  final List<Track> tracks;

  /// What the queue is called once playback starts.
  final String? queueTitle;

  /// False inside one album, where every row would carry the same cover.
  final bool showArtwork;

  /// Numbers the rows from the track's own position on the record, falling
  /// back to its place in this list for anything untagged.
  final bool numbered;

  @override
  Widget build(BuildContext context) {
    // Two fields rather than the whole controller: the position ticks several
    // times a second while a song plays, and rebuilding a library list at that
    // rate is a list that stutters for no visible reason.
    final currentId =
        context.select<PlayerController, String?>((p) => p.current?.id);
    final isPlaying = context.select<PlayerController, bool>((p) => p.isPlaying);

    // Sync state lives on the track, and the track only changes when the
    // controller says so — so the phone watches, and the computer, which has
    // nothing to sync, does not.
    final mobile = context.read<AppRole>().isMobile
        ? context.watch<MobileController>()
        : null;

    return SliverList.builder(
      itemCount: tracks.length,
      itemBuilder: (context, index) {
        final track = tracks[index];
        final isCurrent = currentId == track.id;

        return _Row(
          key: ValueKey(track.id),
          track: track,
          tracks: tracks,
          index: index,
          isCurrent: isCurrent,
          isPlaying: isCurrent && isPlaying,
          showArtwork: showArtwork,
          numbered: numbered,
          queueTitle: queueTitle,
          mobile: mobile,
        );
      },
    );
  }
}

/// One row, and the one thing about it this list cannot answer from the track
/// it was handed.
///
/// A widget of its own rather than a call to [MusicTrackRow] inside the item
/// builder, because the like has to be *selected* and a selector registered in
/// an item builder is not registered per row. `SliverChildBuilderDelegate` calls
/// its builder with the sliver's own element, so a `context.select` in there
/// watches on behalf of the whole list: one heart tapped would rebuild every
/// row on screen, which is the cost this list already went to some trouble to
/// avoid for playback. Here each row is its own element and watches for itself.
///
/// It watches [LibraryStore.likedTracks] rather than asking `isLiked` per row,
/// and that is deliberate on both counts. The list is identity-stable across
/// unrelated notifications — a play does not replace it — so the selector
/// short-circuits without touching the library, where `isLiked` would walk
/// every track in it once per visible row on every play. And the membership
/// test is by hash rather than by id because that is what a like is keyed by:
/// the same recording filed twice under different names is one like, and both
/// copies of it wear a filled heart.
class _Row extends StatelessWidget {
  const _Row({
    required this.track,
    required this.tracks,
    required this.index,
    required this.isCurrent,
    required this.isPlaying,
    required this.showArtwork,
    required this.numbered,
    required this.queueTitle,
    required this.mobile,
    super.key,
  });

  final Track track;

  /// The whole list, which is what a tap starts playing.
  final List<Track> tracks;

  final int index;
  final bool isCurrent;
  final bool isPlaying;
  final bool showArtwork;
  final bool numbered;
  final String? queueTitle;
  final MobileController? mobile;

  @override
  Widget build(BuildContext context) {
    final liked = context
        .select<LibraryStore, List<Track>>((s) => s.likedTracks)
        .any((t) => t.hash == track.hash);

    return MusicTrackRow(
      track: track,
      isCurrent: isCurrent,
      isPlaying: isPlaying,
      showArtwork: showArtwork,
      index: numbered ? (track.trackNumber ?? index + 1) : null,
      trailing: _TrackTrailing(track: track, mobile: mobile),
      liked: liked,
      onToggleLike: () {
        // Answered in the hand, and answered on screen, before anything is
        // sent anywhere. The store writes the like to this device first and
        // tells the computer afterwards — see `LibraryStore.setLiked` — so
        // there is nothing here to wait for and nothing to fail.
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
      onTap: () => playAndShow(
        context,
        tracks,
        startIndex: index,
        queueTitle: queueTitle,
      ),
      onMore: () {
        // The press is answered in the hand before the sheet arrives.
        Haptics.press();
        showTrackActions(context, track, queueTitle: queueTitle);
      },
      onContextMenu: () =>
          showTrackActions(context, track, queueTitle: queueTitle),
      onArtworkTap: () => _openAlbum(context, track),
      onArtistTap: () => _openArtist(context, track),
    );
  }
}

/// A scrollable list of songs, for a screen that is only a list.
class TrackListView extends StatelessWidget {
  const TrackListView({
    required this.tracks,
    this.queueTitle,
    this.showArtwork = true,
    this.numbered = false,
    this.padding,
    super.key,
  });

  final List<Track> tracks;
  final String? queueTitle;
  final bool showArtwork;
  final bool numbered;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: padding ??
              listBottomPadding(context, extra: AppSizes.miniPlayerHeight),
          sliver: TrackListSliver(
            tracks: tracks,
            queueTitle: queueTitle,
            showArtwork: showArtwork,
            numbered: numbered,
          ),
        ),
      ],
    );
  }
}

/// The end of a song row: where it lives, and how long it is.
///
/// The duration is set in the mono voice because it is a number rather than a
/// name, and it is the only technical thing a row is allowed to carry (§44).
/// Everything else — codec, size, sample rate — is behind [showTrackActions].
class _TrackTrailing extends StatelessWidget {
  const _TrackTrailing({required this.track, required this.mobile});

  final Track track;

  /// Null on the computer, which owns the files and has nothing to sync.
  final MobileController? mobile;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (mobile != null) ...[
          _SyncAffordance(track: track, mobile: mobile!),
          const SizedBox(width: AppSpace.xxs),
        ],
        Text(
          formatDuration(track.duration),
          // Resolved rather than read off the poster and left null when there
          // isn't one. This used to pass `maybeOf(context)?.inkSoft` straight
          // in, on the reasoning that a null colour would leave `monoSmall`'s
          // own baked-in `textSecondary` in place — which was true right up
          // until the type tokens stopped carrying a colour. Now a null there
          // means "inherit", and what gets inherited is the ground's *primary*
          // ink, so every duration in the product would have quietly come out
          // at the weight of the song title beside it. [PosterSurface.inkSoftOf]
          // says the same thing honestly: the poster's soft ink inside one, and
          // the ground's secondary text colour on an ordinary page.
          style: AppType.monoSmall.copyWith(
            color: PosterSurface.inkSoftOf(context),
          ),
        ),
      ],
    );
  }
}

/// Whether this song is on the phone, and — when it isn't — the control that
/// brings it here.
///
/// Every state occupies the same square so that rows line up whether or not
/// there is anything to press, and every state carries a word for a screen
/// reader: the glyph is a shape and a colour, but neither is ever the only
/// thing saying what the state is (§50).
class _SyncAffordance extends StatelessWidget {
  const _SyncAffordance({required this.track, required this.mobile});

  /// Not the full 44: a row this dense cannot spend that much width on
  /// something which is not the row's main action.
  static const double _target = 34;

  final Track track;
  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    // On an album page the row sits on the record's own colour, where the
    // page's own greys are invisible and amber and Signal Blue are two more
    // hues arguing with the field. Inside a poster every state is drawn in the
    // field's ink at a different weight; the word in the semantics label is
    // what carries the meaning either way (§50), so nothing is lost.
    final poster = PosterSurface.maybeOf(context);
    final music = context.music;

    return switch (track.syncState) {
      // On device is the normal case, so it is the quietest mark in the row.
      SyncState.downloaded => _mark(
          Icon(
            Icons.check_rounded,
            size: 14,
            color: poster?.ink.withValues(alpha: 0.45) ?? music.textDisabled,
          ),
          Availability.onDevice,
        ),
      SyncState.downloading =>
        _mark(const AdaptiveSpinner(size: 14), Availability.syncing),
      SyncState.failed => _button(
          context,
          icon: Icons.error_outline_rounded,
          color: poster?.ink ?? music.caution,
          label: 'Transfer failed. Retry download',
        ),
      SyncState.remote => _button(
          context,
          icon: Icons.arrow_circle_down_rounded,
          color: poster?.ink ?? music.accent,
          label: 'Download to this device',
        ),
    };
  }

  Widget _mark(Widget child, String label) => Semantics(
        label: label,
        excludeSemantics: true,
        child: SizedBox(
          width: _target,
          height: _target,
          child: Center(child: child),
        ),
      );

  Widget _button(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String label,
  }) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        // The whole square, not just the glyph inside it.
        behavior: HitTestBehavior.opaque,
        onTap: () {
          // Nothing visible happens for a moment — the request goes to the
          // computer before the row can change — so the phone answers first.
          Haptics.tap();
          mobile.downloadTracks([track]);
          showAppMessage(context, 'Downloading "${track.title}"…');
        },
        child: SizedBox(
          width: _target,
          height: _target,
          child: Center(child: Icon(icon, size: 19, color: color)),
        ),
      ),
    );
  }
}

/// Sends the row to the album this track is from, if the library has one.
///
/// A track played off a queue built from a wire payload the library hasn't
/// caught up to yet resolves to nothing, and the tap is quietly a no-op
/// rather than opening a page with no songs on it.
void _openAlbum(BuildContext context, Track track) {
  final album = context.read<LibraryStore>().albumByKey(track.albumKey);
  if (album != null) AppNavigator.openAlbum(context, album);
}

/// Sends the row to this track's artist, if the library has one.
void _openArtist(BuildContext context, Track track) {
  final artist = context.read<LibraryStore>().artistByKey(track.artistKey);
  if (artist != null) AppNavigator.openArtist(context, artist);
}

/// Everything that can be done to one song.
///
/// Shared by every list so that a song behaves the same whether it was reached
/// from Songs, an album, an artist or a search. Presented as the platform's own
/// menu — an action sheet on iOS, a bottom sheet elsewhere.
void showTrackActions(
  BuildContext context,
  Track track, {
  String? queueTitle,
}) {
  final player = context.read<PlayerController>();
  final library = context.read<LibraryStore>();
  final mobile = context.read<AppRole>().isMobile
      ? context.read<MobileController>()
      : null;

  // Read once, as the menu is built. It is a menu: it opens, it is answered and
  // it closes, and nothing else can change this answer while it is on screen.
  final liked = library.isLiked(track.id);

  showAdaptiveMenu(
    context,
    title: track.title,
    message: track.artist,
    actions: [
      AdaptiveAction(
        label: 'Play',
        icon: Icons.play_arrow_rounded,
        onPressed: () =>
            playTrackAndShow(context, track, queueTitle: queueTitle),
      ),
      AdaptiveAction(
        label: 'Play next',
        icon: Icons.queue_play_next_rounded,
        onPressed: () => player.playNext(track),
      ),
      // Between playback and the file, because that is what it is: not
      // something the player does and not something the sync does. It is here
      // as well as on the row because the row only shows a hollow heart under a
      // pointer — on a phone this is how a song gets liked from a list at all —
      // and because a row that has run out of width still has its menu.
      AdaptiveAction(
        label: liked ? 'Remove like' : 'Like',
        icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        onPressed: () => library.toggleLiked(track.id),
      ),
      if (mobile != null && track.syncState != SyncState.downloaded)
        AdaptiveAction(
          label: 'Download to phone',
          icon: Icons.download_rounded,
          onPressed: () {
            mobile.downloadTracks([track]);
            showAppMessage(context, 'Downloading "${track.title}"…');
          },
        ),
      if (mobile != null && track.syncState == SyncState.downloaded)
        AdaptiveAction(
          label: 'Remove download',
          subtitle: 'Frees space. It stays in your library and can be '
              'synced again.',
          icon: Icons.delete_outline_rounded,
          isDestructive: true,
          onPressed: () => mobile.removeDownload(track),
        ),
      // Only on the computer. It owns the library and the files, so it is the
      // only place a correction can be made — and the only place the change
      // has anywhere to travel from.
      if (mobile == null)
        AdaptiveAction(
          label: 'Edit details',
          subtitle: 'Fix the title, artist or year for this song alone.',
          icon: Icons.edit_outlined,
          onPressed: () => AppNavigator.openTrackEditor(context, track),
        ),
    ],
  );
}
