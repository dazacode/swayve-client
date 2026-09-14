import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/models/track_availability.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/sync/remote_library_connections.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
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
    this.showSource = true,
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

  /// Whether each row names the library its song belongs to.
  ///
  /// On by default, because the ordinary list in this product mixes sources: a
  /// liked collection, an album, an artist, a genre and a set of search results
  /// can each hold songs from this phone, from a computer in the next room and
  /// from somebody else's shelf, and which of those it is decides whether the
  /// song will still play in an hour. §5 asks for that to be *drawn* and not
  /// only spoken.
  ///
  /// Turned off where the answer is the same on every row — the On device page,
  /// one library's own page, the source-grouped runs of search results — because
  /// a subtitle that never varies is the page's own heading repeated once per
  /// row rather than information.
  ///
  /// It withholds the library's *name* only. A song that cannot be played still
  /// carries the word for that, on every screen, because that is a fact about
  /// the song and not about the page it is being read on.
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    // Two fields rather than the whole controller: the position ticks several
    // times a second while a song plays, and rebuilding a library list at that
    // rate is a list that stutters for no visible reason.
    final currentId = context.select<PlayerController, String?>(
      (p) => p.current?.id,
    );
    final isPlaying = context.select<PlayerController, bool>(
      (p) => p.isPlaying,
    );

    // Whether there is a phone's worth of state to ask about at all. A read
    // rather than a watch: the role a build is running under does not change.
    //
    // ## Why this stopped watching the controller
    //
    // It used to be `context.watch<MobileController>()`, on the reasoning that
    // sync state changes and the rows have to follow it. Both halves are true
    // and the conclusion was still wrong, because of where the watch sat: at
    // the top of the *list*. One notification therefore rebuilt the builder,
    // and the builder rebuilt every row on screen — fifteen rows of artwork,
    // two lines of type and a trailing affordance each — and the controller
    // notifies several times a second for the length of a sync.
    //
    // Almost none of those rebuilds changed a pixel. A sync moves one song at a
    // time; the other fourteen rows are redrawn identically. So the watch moved
    // down into the row, where it can be a `select` on the two facts a row
    // actually draws, and where a value that did not change costs nothing.
    // Sixty rebuilds a second across a list became one rebuild for the one row
    // whose state moved.
    final isMobile = context.read<AppRole>().isMobile;

    // The phone's own name for itself, when a row is going to say it. Read once
    // for the list rather than once per row: it is the same string for every
    // row, and it changes when somebody renames their phone.
    final thisDevice = isMobile && showSource
        ? context.select<MobileController, String>(
            (m) => m.thisDeviceLibrary.name,
          )
        : null;

    return SliverList.builder(
      itemCount: tracks.length,
      itemBuilder: (context, index) {
        final track = tracks[index];
        final isCurrent = currentId == track.id;

        // SliverChildBuilderDelegate builds the viewport plus Flutter's small
        // cache extent, which is exactly the right lazy-artwork boundary. Do
        // not ask the catalogue for local tracks; plugin rows only have a
        // registered thumbnail URL after their plugin result was filed.
        if (track.isPluginTrack) {
          unawaited(context.read<PluginCatalog>().ensureArtwork(track));
        }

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
          showSource: showSource,
          isMobile: isMobile,
          thisDevice: thisDevice,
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
/// It asks [LibraryStore.isLikedHash] rather than scanning `likedTracks`, and
/// the difference is one hash lookup against a walk of the liked list, per
/// visible row, on every notification the store makes — which includes one per
/// song played. By hash rather than by id because that is what a like is keyed
/// by: the same recording filed twice under different names is one like, and
/// both copies of it wear a filled heart.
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
    required this.showSource,
    required this.isMobile,
    required this.thisDevice,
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
  final bool showSource;

  /// Whether there is a phone's sync state to ask about. False on the computer,
  /// which owns every file it lists.
  final bool isMobile;

  /// What this phone calls itself, when a row is going to name it. Null on the
  /// computer and on any list that has turned its source line off.
  final String? thisDevice;

  @override
  Widget build(BuildContext context) {
    final liked = context.select<LibraryStore, bool>(
      (s) => s.isLikedHash(track.hash),
    );

    // Where the audio is, and whether this device can reach it. Everything on
    // the computer is here by definition, so it asks nothing.
    //
    // Selected on the value rather than watched for the notification: this is
    // the fact the row draws, `TrackStanding` compares by what it says, and a
    // sync moving some other song leaves this identical and rebuilds nothing.
    final standing = isMobile
        ? context.select<MobileController, TrackStanding>(
            (m) => m.standingFor(track),
          )
        : TrackStanding.here;

    return MusicTrackRow(
      track: track,
      isCurrent: isCurrent,
      isPlaying: isPlaying,
      subtitle: _subtitle(standing),
      dimmed: standing.isUnavailable,
      // Said as a place, not as a failure (§11). A row that announces "not
      // available" reads as a song the app has mislaid; one that announces
      // where the song is has told the listener both the state and the way out
      // of it in the same breath, and it is the truth: the music is on a
      // machine that happens to be asleep.
      dimmedLabel: standing.deviceName == null
          ? 'in a library that is not connected'
          : 'on ${standing.deviceName}, offline',
      showArtwork: showArtwork,
      index: numbered ? (track.trackNumber ?? index + 1) : null,
      trailing: _TrackTrailing(
        track: track,
        isMobile: isMobile,
        standing: standing,
      ),
      liked: liked,
      onToggleLike: () {
        // Answered in the hand, and answered on screen, before anything is
        // sent anywhere. The store writes the like to this device first and
        // tells the computer afterwards — see `LibraryStore.setLiked` — so
        // there is nothing here to wait for and nothing to fail.
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
      // A song that cannot be played answers the tap by saying why, rather than
      // starting a queue that would silently skip it. The player *would* skip
      // it — `PlayerController.playAll` filters unplayable tracks — and a tap
      // that appears to do nothing is the worst version of this: it looks like
      // a bug in the app rather than a computer being asleep.
      onTap: standing.isUnavailable
          ? () => showUnavailableTrack(context, track, standing)
          : () => playAndShow(
              context,
              tracks,
              startIndex: index,
              queueTitle: queueTitle,
            ),
      onMore: () {
        // The press is answered in the hand before the sheet arrives.
        Haptics.press();
        showTrackActions(
          context,
          track,
          queueTitle: queueTitle,
          standing: standing,
        );
      },
      onContextMenu: () => showTrackActions(
        context,
        track,
        queueTitle: queueTitle,
        standing: standing,
      ),
      onArtworkTap: () => _openAlbum(context, track),
      onArtistTap: () => _openArtist(context, track),
    );
  }

  /// The artist, the library the song belongs to, and — when that library is
  /// away — the one word for it.
  ///
  /// The visible half of §5. A saved song from a library that is asleep stays
  /// listed, and it has to be *marked* as well as spoken: grey type and a
  /// crossed-out cloud are a colour and a shape, and neither of them names the
  /// machine to go back to. This is the line that does — "Kanye West · Alex's
  /// Library · Offline" — and it is composed exactly as the Library tab's own
  /// liked preview composes it, so a song does not describe itself one way
  /// there and another way here.
  ///
  /// The artist keeps the line rather than losing it to the source.
  /// [MusicTrackRow] has two lines and this is the second of them, so naming
  /// the library means sharing it: the artist is what tells one *Intro* from
  /// another, and a list of songs that has stopped naming artists has stopped
  /// being about music.
  ///
  /// [TrackListSliver.showSource] withholds the *name* and never the state.
  /// The name is what a page can already have said in its own heading; the word
  /// *Offline* is a fact about this song at this moment, and dropping it would
  /// leave the row saying "unplayable" in grey type and a crossed-out cloud and
  /// in nothing else — which is the colour-only signal §50 forbids.
  ///
  /// Null when there is nothing to add, and null is what keeps
  /// [MusicTrackRow]'s artist line a link to the artist:
  ///
  /// * on the computer, which owns every file it lists and has no
  ///   `MobileController` to ask;
  /// * on a page that has turned the source off, for every song it can play;
  /// * for a song whose library this phone has forgotten but can still play.
  ///   An invented name would be worse than none, and the row is otherwise
  ///   ordinary.
  ///
  /// Resolved from the standing rather than by asking the controller which
  /// library a song belongs to, which is the same answer for less work: that
  /// call composes a `MusicLibrary` per row, and for a library that has not yet
  /// said how big it is the composition counts the whole track table. The two
  /// agree by construction — a song held here belongs to this phone, and every
  /// other song belongs to the device [TrackStanding] has already named.
  String? _subtitle(TrackStanding standing) {
    if (!isMobile) return null;

    // The phone names itself with a preposition ("On Sean's iPhone") and every
    // other library is named plainly ("Alex's Library"). That asymmetry is the
    // point: one of them is a place the music *is* and the rest are places it
    // lives.
    //
    // [thisDevice] is null exactly when [showSource] is off, which is why the
    // first branch does not have to test it again.
    final where = !showSource
        ? null
        : track.isPlayableOffline
        ? 'On $thisDevice'
        : standing.deviceName;

    if (where == null && !standing.isUnavailable) return null;

    final subtitle = joinParts([
      track.artist,
      where,
      // [TrackStanding.label] is the product's own word for this, and it is
      // "Offline" — never "not available", which reads as an accusation
      // against the app rather than as a fact about a machine that is asleep.
      if (standing.isUnavailable) standing.label,
    ]);

    return subtitle.isEmpty ? null : subtitle;
  }
}

/// A scrollable list of songs, for a screen that is only a list.
class TrackListView extends StatelessWidget {
  const TrackListView({
    required this.tracks,
    this.queueTitle,
    this.showArtwork = true,
    this.numbered = false,
    this.showSource = true,
    this.padding,
    super.key,
  });

  final List<Track> tracks;
  final String? queueTitle;
  final bool showArtwork;
  final bool numbered;

  /// See [TrackListSliver.showSource].
  final bool showSource;

  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverPadding(
          // No `extra` for the mini player. It used to reserve the player's
          // height here because the phone's chrome was translucent and lists
          // scrolled under it; the player and the tab bar are now opaque and
          // sit in the `Scaffold`'s `bottomNavigationBar`, so the body is
          // already inset above them and this was 74 points of dead space at
          // the foot of every list of songs. See [listBottomPadding].
          padding: padding ?? listBottomPadding(context),
          sliver: TrackListSliver(
            tracks: tracks,
            queueTitle: queueTitle,
            showArtwork: showArtwork,
            numbered: numbered,
            showSource: showSource,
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
  const _TrackTrailing({
    required this.track,
    required this.isMobile,
    required this.standing,
  });

  final Track track;

  /// False on the computer, which owns the files and has nothing to sync.
  final bool isMobile;

  /// Where the audio is. Always [TrackStanding.here] on the computer.
  final TrackStanding standing;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isMobile) ...[
          _SyncAffordance(track: track, standing: standing),
          const SizedBox(width: AppSpace.xxs),
        ],
        // Drawn, not spoken. Now that this slot is outside the row's
        // `excludeSemantics` node its children each get a node of their own,
        // and a running time is the one thing here that would be pure
        // verbosity: it says nothing about what can be done with the song, and
        // announcing it would put a second stop between every row and the next
        // for a reader who is scanning a list of two hundred. The affordance
        // beside it keeps its voice, because that one carries a state and
        // sometimes a button.
        ExcludeSemantics(
          child: Text(
            formatDuration(track.duration),
            // Resolved rather than read off the poster and left null when there
            // isn't one. This used to pass `maybeOf(context)?.inkSoft` straight
            // in, on the reasoning that a null colour would leave `monoSmall`'s
            // own baked-in `textSecondary` in place — which was true right up
            // until the type tokens stopped carrying a colour. Now a null there
            // means "inherit", and what gets inherited is the ground's
            // *primary* ink, so every duration in the product would have
            // quietly come out at the weight of the song title beside it.
            // [PosterSurface.inkSoftOf] says the same thing honestly: the
            // poster's soft ink inside one, and the ground's secondary text
            // colour on an ordinary page.
            style: AppType.monoSmall.copyWith(
              color: PosterSurface.inkSoftOf(context),
            ),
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
  const _SyncAffordance({required this.track, required this.standing});

  /// The square every state occupies.
  ///
  /// 34 under a pointer, which is what the desktop was drawn to and is more
  /// than a cursor needs to be aimed at. On a phone it is [AppTouch.minTarget]
  /// — 44 or 48 — because the 34 was justified by a row this dense not being
  /// able to spend the full width on something that is not the row's main
  /// action, and that is an argument about pixels made without asking what a
  /// thumb needs. Downloading a song is the one thing on this row that a list
  /// offers and no other screen does, so it is the last control that should be
  /// hard to hit.
  ///
  /// The glyphs inside are untouched at 14 and 19: the square grows, the mark
  /// does not, so a column of these still reads as the quiet marginal notation
  /// it was drawn as.
  static double get _target => AppTouch.isPhone ? AppTouch.minTarget : 34;

  final Track track;
  final TrackStanding standing;

  @override
  Widget build(BuildContext context) {
    // On an album page the row sits on the record's own colour, where the
    // page's own greys are invisible and amber and Signal Blue are two more
    // hues arguing with the field. Inside a poster every state is drawn in the
    // field's ink at a different weight; the word in the semantics label is
    // what carries the meaning either way (§50), so nothing is lost.
    final poster = PosterSurface.maybeOf(context);
    final music = context.music;

    // Answered before the sync state, because it outranks it. A row can be
    // `remote` — the ordinary "not fetched yet" — and still be either one tap
    // from arriving or completely out of reach, and those are not the same
    // offer. Drawing the download arrow on a song whose computer is asleep
    // would be a button that cannot do the thing it depicts.
    if (standing.isUnavailable && track.syncState != SyncState.downloading) {
      return _mark(
        Icon(
          Icons.cloud_off_rounded,
          size: 14,
          color: poster?.ink.withValues(alpha: 0.4) ?? music.textDisabled,
        ),
        standing.deviceName == null
            ? 'Offline. The library holding this song is not connected'
            : 'Offline. Reconnect to ${standing.deviceName} to play it',
      );
    }

    // Whether a copy may be taken at all, asked once and used by every branch
    // below. It is not the same question as "is this song here yet": a shared
    // library can be perfectly reachable, stream everything it has, and still
    // refuse to hand over files. Drawing a download arrow on one of its songs
    // would be a button whose only possible outcome is a failure, so the arrow
    // appears only where the answer is yes (§C).
    // Selected rather than read off a watched controller, for the same reason
    // the standing above is: it is one boolean, it changes when a library's
    // grant or reachability does, and it is identical across every notification
    // a sync makes while moving some other song.
    final mayDownload = context.select<MobileController, bool>(
      (m) => m.canDownload(track),
    );

    // Held in a library that *is* answering. Not a download button and not a
    // tick: the song plays right now, over the network, and it is not on this
    // phone. Its own mark, so a library shown with offline music listed can be
    // read at a glance for which songs survive walking out of the door.
    if (standing.isStreamable && track.syncState == SyncState.remote) {
      return _streamable(
        context,
        poster: poster,
        music: music,
        mayDownload: mayDownload,
      );
    }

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
      SyncState.downloading => _mark(
        const AdaptiveSpinner(size: 14),
        Availability.syncing,
      ),
      // Recoverable, so `caution` rather than `negative` — and only offered as
      // a retry while the library will still take the request.
      SyncState.failed =>
        mayDownload
            ? _button(
                context,
                icon: Icons.error_outline_rounded,
                color: poster?.ink ?? music.caution,
                label: 'Download did not finish. Try again',
              )
            : _mark(
                Icon(
                  Icons.error_outline_rounded,
                  size: 14,
                  color: poster?.ink.withValues(alpha: 0.4) ?? music.caution,
                ),
                'Download did not finish',
              ),
      SyncState.remote =>
        mayDownload
            ? _button(
                context,
                icon: Icons.arrow_circle_down_rounded,
                color: poster?.ink ?? music.accent,
                label: 'Download to this device',
              )
            : _mark(
                Icon(
                  Icons.cloud_outlined,
                  size: 14,
                  color:
                      poster?.ink.withValues(alpha: 0.4) ?? music.textDisabled,
                ),
                _listenOnlyLabel,
              ),
    };
  }

  /// A song that is playable from its library but not held here.
  ///
  /// Both marks in one square: the streaming glyph, and the download control
  /// beside nothing — the square is the download button, and the glyph sits
  /// inside it. Tapping still fetches the song, because "I can hear this now
  /// but I want it for the train" is exactly the thought this row provokes.
  ///
  /// Unless the library says no. A shared library that grants listening and
  /// withholds copies gets the same glyph without the button behind it, and a
  /// label that says so — the row reads as streamable, which is exactly what it
  /// is, rather than as a download that keeps failing.
  Widget _streamable(
    BuildContext context, {
    required PosterPalette? poster,
    required MusicTheme music,
    required bool mayDownload,
  }) {
    if (!mayDownload) {
      return _mark(
        Icon(
          Icons.cloud_outlined,
          size: 14,
          color: poster?.ink.withValues(alpha: 0.45) ?? music.textSecondary,
        ),
        _listenOnlyLabel,
      );
    }

    return _button(
      context,
      icon: Icons.cloud_download_outlined,
      color: poster?.ink ?? music.accent,
      label: standing.deviceName == null
          ? 'Streaming from your library. Download to this device'
          : 'Streaming from ${standing.deviceName}. Download to this device',
    );
  }

  /// What a stream-only library's songs say out loud.
  ///
  /// The permission is stated rather than the absence of a button, because a
  /// control that is simply missing is indistinguishable from one that has not
  /// loaded yet — and a screen reader would otherwise be told nothing at all
  /// about a row everybody else can see is different (§50).
  String get _listenOnlyLabel => standing.deviceName == null
      ? 'Streaming. This library allows listening but not downloading'
      : 'Streaming from ${standing.deviceName}. This library allows listening '
            'but not downloading';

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
          // Read at the moment of the tap. Nothing here draws the controller,
          // so subscribing to it would be this button rebuilding for every
          // notification in order to be pressed the same way each time.
          context.read<MobileController>().downloadTracks([track]);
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
  if (track.isPluginTrack && track.albumId == null) {
    final catalog = context.read<PluginCatalog>();
    unawaited(() async {
      final resolved = await catalog.resolveTrackRelease(track);
      if (!context.mounted) return;
      final current = resolved ?? track;
      final album = context.read<LibraryStore>().albumByKey(current.albumKey);
      if (album != null) AppNavigator.openAlbum(context, album);
    }());
    return;
  }

  final album = context.read<LibraryStore>().albumByKey(track.albumKey);
  if (album != null) AppNavigator.openAlbum(context, album);
}

/// Sends the row to this track's artist, if the library has one.
void _openArtist(BuildContext context, Track track) {
  final artist = context.read<LibraryStore>().artistByKey(track.artistKey);
  if (artist != null) AppNavigator.openArtist(context, artist);
}

/// Says where a song is, and offers the one thing that brings it within reach.
///
/// What tapping a greyed-out row does. It is deliberately a sheet rather than a
/// snackbar: the message is two sentences and it comes with an action, and a
/// toast that vanishes after four seconds is the wrong container for either.
///
/// The action is *reconnect*, always. There is no "download it then" to offer —
/// a library that cannot be reached cannot send a file either — and no way for
/// the phone to fix this by itself, so the sheet's job is to name the library
/// and go looking for it on the network when asked.
///
/// Nothing here is phrased as an error, because nothing has gone wrong. A
/// library that is away is the ordinary condition of music kept on somebody
/// else's machine, and the sheet reads as a location and a way back rather than
/// as a report of a fault (§11).
Future<void> showUnavailableTrack(
  BuildContext context,
  Track track,
  TrackStanding standing,
) {
  final mobile = context.read<AppRole>().isMobile
      ? context.read<MobileController>()
      : null;
  final device = mobile?.deviceForTrack(track);

  return showAdaptiveMenu(
    context,
    title: track.title,
    message: standing.reason,
    actions: [
      if (device != null && mobile != null)
        AdaptiveAction(
          label: 'Reconnect to ${device.name}',
          subtitle: 'Both need to be awake and on the same Wi‑Fi.',
          icon: Icons.refresh_rounded,
          onPressed: () async {
            showAppMessage(context, 'Looking for ${device.name}…');
            await mobile.connectTo(device);
            if (!context.mounted) return;
            showAppMessage(
              context,
              mobile.isReachable(device.id)
                  ? '${device.name} is connected. This song plays now.'
                  : '${device.name} is still away.',
            );
          },
        ),
      AdaptiveAction(
        label: device == null ? LibraryWords.connect : 'Your libraries',
        subtitle: device == null
            ? 'Connect the library this music is kept in.'
            : null,
        icon: Icons.devices_rounded,
        onPressed: () => AppNavigator.openSync(context),
      ),
    ],
  );
}

// --------------------------------------------------------- removing downloads
//
// Everything below is the reverse of downloading, and it lives here rather than
// on the page that mostly uses it because three screens perform it — the whole
// of On device, one library's worth of it from that page's overflow, and one
// album — and the sentence that matters is the one about songs whose library is
// away. A warning written three times is a warning that ends up saying three
// different things, and the third one is always the one somebody reads.
//
// None of it is reachable from the desktop. Every caller sits inside a branch
// that has already established there is a `MobileController` to hand, which is
// the arrangement that keeps this out of the Windows build's way (§7).

/// The plain fact about the songs that will have nowhere left to play.
///
/// Deleting a download is ordinarily reversible in about a second: the library
/// is in the next room, the row never went anywhere, and the audio comes back
/// on a tap. The exception is the whole reason this feature needs a
/// confirmation at all — for a song whose library is asleep, out of range or no
/// longer paired, the copy on this phone is the only one within reach, and
/// pressing remove is the moment that stops being true.
///
/// Said as a fact rather than as an alarm. Availability is the ordinary
/// condition of music kept on other people's machines (§11), so this names the
/// library, states what stays, and states what it will take to hear the song
/// again — and stops there. Nothing here is phrased as a loss or an error.
///
/// The library is named when exactly one of them is responsible, which is the
/// usual case and by far the most useful: "Alex's Library, which is not
/// connected" tells somebody what to go and switch on, and "libraries that are
/// not connected" tells them to go looking. A song whose pairing this phone has
/// forgotten has no name to give, so it falls into the general phrasing rather
/// than inventing one.
String _strandingNote(
  RemoteLibraryConnections remote,
  List<Track> held,
  int stranded,
) {
  final library = _loneStrandedLibrary(remote, held);

  // "All 12 are", "12 of them are", "It is" — which of the three depends on
  // whether the stranded songs are the whole of what is being removed. A
  // confirmation that says "12 of them" when 12 is all of them reads as though
  // some were spared.
  final subject = stranded == held.length
      ? (stranded == 1 ? 'It is' : 'All $stranded are')
      : (stranded == 1 ? 'One of them is' : '$stranded of them are');

  // Said as "cannot be downloaded again right now" rather than "is not
  // connected", because being asleep is only one of the three ways a library
  // answers no — see [MobileController.isStranded]. A library whose access has
  // lapsed is sitting on the same Wi‑Fi and would still refuse, and naming the
  // reason as a connection would send somebody to check their router over a
  // grant that ran out.
  final source = library == null
      ? 'from libraries that cannot send them again right now'
      : 'from $library, which cannot send ${stranded == 1 ? 'it' : 'them'} '
            'again right now';

  final them = stranded == 1 ? 'it' : 'them';
  final back = library == null
      ? 'those libraries can send again'
      : '$library can send again';

  // That these songs stay in the library is the sentence above this one, and
  // saying it twice in four lines is how a dialog stops being read. This half
  // is only the part that is different: what it will take to get them back.
  return '$subject $source. Getting $them onto this phone again means waiting '
      'until $back.';
}

/// The one library every stranded song came from, or null if there are several.
///
/// Asked of [MobileController.deviceForTrack] rather than
/// [MobileController.libraryFor], and the difference is not cosmetic: every
/// song here is downloaded, so `libraryFor` correctly answers *this phone* for
/// all of them and would name the wrong thing every time. What is wanted is
/// where the song would have to come back from.
///
/// A song whose pairing has been forgotten answers null and takes the whole
/// note with it, because "Alex's Library and one other place" is not a sentence
/// worth writing to save a reader two words.
String? _loneStrandedLibrary(
  RemoteLibraryConnections remote,
  List<Track> held,
) {
  String? only;
  for (final track in held) {
    // One track, one question. This used to ask `strandedBy([track])`, which
    // built a single-element list and a `where` chain for every downloaded song
    // on the phone — thousands of allocations to answer a question that is
    // three comparisons.
    if (!remote.isStranded(track)) continue;
    final name = remote.deviceForTrack(track)?.name;
    if (name == null) return null;
    if (only == null) {
      only = name;
    } else if (only != name) {
      return null;
    }
  }
  return only;
}

/// What a confirmation says, in the two registers this action has.
///
/// The asymmetry is the point. When every song is from a library that is right
/// here, removing the downloads costs seconds and the dialog says so in one
/// sentence; when some of them are not, the dialog spends a paragraph on it.
/// Using the heavy wording for both would train people to press through it,
/// which is exactly how the sentence that matters stops being read.
String _removalMessage(
  RemoteLibraryConnections remote,
  List<Track> held,
  int stranded,
) {
  final freed = 'Frees ${formatBytes(remote.heldBytes(held))}.';
  final stays = held.length == 1 ? 'The song stays' : 'Every song stays';

  if (stranded == 0) {
    return held.length == 1
        ? '$freed $stays in your library, and the library it came from can '
              'send it again — downloading it back takes seconds.'
        : '$freed $stays in your library, and every library they came from can '
              'send them again — downloading them back takes seconds.';
  }

  return '$freed $stays in your library.\n\n'
      '${_strandingNote(remote, held, stranded)}';
}

/// Asks before deleting downloaded audio, deletes it, and says what came back.
///
/// What is being confirmed is not a deletion in the ordinary sense, and the
/// wording works hard not to imply that it is: the row survives, the like
/// survives, the library that owns the song is untouched. What goes is the copy
/// of the audio held on this phone. That is what makes the space figure the
/// honest headline — it is the entire reason anybody is here — and what makes
/// [_strandingNote] the only genuinely irreversible-feeling part.
///
/// [remove] exists for the one caller that has a better route than
/// [MobileController.removeDownloads]: clearing the whole phone goes through
/// `removeAllDownloads`, which is the same operation stated once instead of
/// handed a list of everything. It answers with bytes either way, which is what
/// the message afterwards is made of.
///
/// The message afterwards is not optional. A destructive action that reports
/// nothing looks like an action that did nothing, and the next thing somebody
/// does is press it again.
Future<void> confirmRemoveDownloads(
  BuildContext context, {
  required RemoteLibraryConnections remote,
  required List<Track> tracks,
  required String title,
  required String confirmLabel,
  Future<int> Function()? remove,
}) async {
  // Filtered here as well as inside the controller, because the count, the
  // size and the stranded figure all have to describe the same set of songs
  // that is about to be deleted — an album half of which is downloaded would
  // otherwise offer to free the space of the half that is not here.
  final held = tracks
      .where((t) => t.syncState == SyncState.downloaded)
      .toList();
  if (held.isEmpty) return;

  final stranded = remote.strandedBy(held);

  final confirmed = await showAdaptiveConfirm(
    context,
    title: title,
    message: _removalMessage(remote, held, stranded),
    confirmLabel: confirmLabel,
    isDestructive: true,
  );
  if (!confirmed || !context.mounted) return;

  final freed = await (remove?.call() ?? remote.removeDownloads(held));
  if (!context.mounted) return;
  showAppMessage(context, 'Freed ${formatBytes(freed)}.');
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
  TrackStanding? standing,
}) {
  final player = context.read<PlayerController>();
  final library = context.read<LibraryStore>();
  final mobile = context.read<AppRole>().isMobile
      ? context.read<MobileController>()
      : null;

  // Read once, as the menu is built. It is a menu: it opens, it is answered and
  // it closes, and nothing else can change this answer while it is on screen.
  final liked = library.isLiked(track.id);

  // Resolved here for the callers that do not already hold one — the queue
  // sheet, search, the now-playing screen — so the menu says the same thing
  // about a song wherever it was opened from.
  final where = standing ?? mobile?.standingFor(track) ?? TrackStanding.here;
  final reachable = where.isPlayable;

  // Whether a copy may be taken, asked of the library rather than inferred
  // from the sync state. False for a song already here, false for a library
  // that is away, and false for a shared library that lends its music without
  // giving copies of it away — and the menu must not offer a download in any
  // of those three cases (§C).
  final mayDownload = mobile != null && mobile.canDownload(track);

  // The one case worth explaining rather than silently omitting: the song
  // plays, right now, and there is still no download button on it. Said once,
  // in the sheet's own message, instead of as a dead menu row.
  final listenOnly =
      mobile != null &&
      where.isStreamable &&
      !mayDownload &&
      track.syncState != SyncState.downloaded;

  showAdaptiveMenu(
    context,
    title: track.title,
    message: listenOnly
        ? '${track.artist}\n${where.deviceName ?? 'This library'} allows '
              'listening but not downloading.'
        : track.artist,
    actions: [
      // The two playback actions are replaced rather than removed when the
      // song cannot be played. A menu that silently loses its first two items
      // makes the reader wonder what else is missing; one that says why, in a
      // sentence, has answered the question they opened it with.
      if (reachable) ...[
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
      ] else
        AdaptiveAction(
          label: where.deviceName == null
              ? 'Find its library'
              : 'Reconnect to ${where.deviceName}',
          subtitle: where.reason,
          icon: Icons.cloud_off_rounded,
          onPressed: () => showUnavailableTrack(context, track, where),
        ),
      // Between playback and the file, because that is what it is: not
      // something the player does and not something the sync does. It is here
      // as well as on the row because a row that has run out of width still has
      // its menu, and because this menu is opened from places that are not a
      // list at all — the now-playing screen, the queue sheet, a search result.
      // It used to say the row only shows a hollow heart under a pointer, so
      // this was how a song got liked on a phone; that stopped being true when
      // the heart became permanent, and it is now the third way in behind the
      // heart itself and a swipe.
      //
      // Offered on an unreachable song too: a like is a fact about the song,
      // not about whether this phone can currently hear it, and it is written
      // to this device and queued for the computer either way.
      AdaptiveAction(
        label: liked ? 'Remove like' : 'Like',
        icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        onPressed: () => library.toggleLiked(track.id),
      ),
      // "Download", never "sync this song" (§12). Syncing is what the whole
      // library does in the background; this is one song being made to exist
      // on this device, which is a different promise and deserves its own word.
      if (mayDownload)
        AdaptiveAction(
          label: 'Download to this device',
          subtitle: where.isStreamable && where.deviceName != null
              ? 'Keeps playing when ${where.deviceName} is not around.'
              : null,
          icon: Icons.download_rounded,
          onPressed: () {
            mobile.downloadTracks([track]);
            showAppMessage(context, 'Downloading "${track.title}"…');
          },
        ),
      // The reverse of the item above it, and it has to tell the same truth the
      // bulk paths tell. A song being removed from a library that is right here
      // comes back on one tap and the menu says so in a clause; a song whose
      // library is away is about to stop being playable, and that is worth the
      // sentence and the second press.
      //
      // The second press is not decoration. An iOS action sheet draws the
      // label and throws the subtitle away — see [showAdaptiveMenu] — so on the
      // platform this app mostly ships to, a warning written only into the
      // subtitle is a warning nobody ever sees. The confirmation carries it on
      // every platform, and it is raised *only* for the stranded case so that
      // the ordinary one stays the single tap it has always been.
      if (mobile != null && track.syncState == SyncState.downloaded)
        _removeDownloadAction(context, mobile, track),
      // Only on the computer. It owns the library and the files, so it is the
      // only place a correction can be made — and the only place the change
      // has anywhere to travel from.
      //
      // And only for a song the computer actually owns. A plugin's row is the
      // service's record of it, not ours: correcting it here would leave the
      // screen disagreeing with the catalogue the plugin still uses to fetch
      // the audio and open the album.
      if (mobile == null && !track.isPluginTrack)
        AdaptiveAction(
          label: 'Edit details',
          subtitle: 'Fix the title, artist or year for this song alone.',
          icon: Icons.edit_outlined,
          onPressed: () => AppNavigator.openTrackEditor(context, track),
        ),
    ],
  );
}

/// **Remove download**, for one song.
///
/// The per-song end of the same idea the page-wide and album-wide actions
/// carry, and it says the same thing in one line that they say in a paragraph:
/// the song is not being deleted, the file is. What differs is only how much
/// warning the case deserves.
///
/// The size is named rather than described. "Frees space" is the sentence
/// somebody reads when they are looking for a reason to keep going and learns
/// nothing from; "Frees 4.2 MB" is the answer to the question that brought them
/// into this menu, and it is the same figure the confirmation and the message
/// afterwards will quote, so the three cannot disagree.
AdaptiveAction _removeDownloadAction(
  BuildContext context,
  MobileController mobile,
  Track track,
) {
  final stranded = mobile.isStranded(track);
  final freed = formatBytes(mobile.heldBytes([track]));
  final library = mobile.deviceForTrack(track)?.name;

  return AdaptiveAction(
    label: 'Remove download',
    // Drawn on Material and dropped by Apple's action sheet, which is why the
    // stranded case does not rely on it alone.
    //
    // "Cannot send it again right now" rather than "is not connected", for the
    // reason spelled out in [_strandingNote]: asleep is only one of the ways a
    // library refuses, and naming the wrong one sends somebody to check a
    // network that is working.
    subtitle: stranded
        ? 'Frees $freed. It stays in your library, and '
              '${library ?? 'its library'} cannot send it again right now — '
              'getting it back means waiting until it can.'
        : 'Frees $freed. It stays in your library and can be downloaded again.',
    icon: Icons.delete_outline_rounded,
    isDestructive: true,
    onPressed: () async {
      if (stranded) {
        // The heavy path, and the only one that asks twice. Routed through the
        // shared confirmation rather than a second wording of the same warning
        // — one song's worth of it is still the same fact.
        await confirmRemoveDownloads(
          context,
          remote: mobile.remote,
          tracks: [track],
          title: 'Remove download of "${track.title}"?',
          confirmLabel: 'Remove download',
        );
        return;
      }

      // The light path: the library is right here, the audio is a tap away
      // again, and a dialog in front of that would be a dialog people learn to
      // dismiss. It still reports, because an action that says nothing looks
      // like an action that did nothing.
      final bytes = await mobile.removeDownloads([track]);
      if (!context.mounted) return;
      showAppMessage(context, 'Freed ${formatBytes(bytes)}.');
    },
  );
}
