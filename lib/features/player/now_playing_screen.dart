import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayvePluginException, SwayveWebEmbed;

import '../../app/router.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_host_context.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'queue_sheet.dart';
import 'seek_hold.dart';
import 'sleep_timer_sheet.dart';
import 'video_view.dart';

/// The full-screen player, set as a poster.
///
/// The whole screen is a [PosterField] — one flat field in the record's own
/// colour, edge to edge and behind the status bar, with every mark on it drawn
/// in that field's ink. There is no wash, no blur, no scrim and no card: the
/// hierarchy is scale and space, the way it is on a printed page.
///
/// The dominant idea is **the record as an object**. A black disc with the
/// cover as its label, large enough to run off the right edge of the page, sits
/// over an oversized title. Everything else — artist, times, transport, the
/// queue and sleep marginalia — is set small and left-anchored to the same
/// column, so the disc and the title are the only two things the eye is asked
/// to look at.
///
/// Composition: **left-anchored throughout**, one column, one gutter. The disc,
/// the artist line, the title, the progress line, the transport and the footer
/// all start on the same vertical rule; the disc and the title are the two
/// elements allowed to leave the page on the right.
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  /// The widest the poster column is allowed to grow.
  ///
  /// A poster is a page, not a wall. Past this the record and the title stop
  /// being one composition and become two things at opposite ends of a desk.
  static const double _column = 640;

  /// Everything under the record — artist, title, the line, the two times, the
  /// transport, the footer and the fixed gaps between them.
  ///
  /// Mostly a measured constant rather than a fraction of the screen, because
  /// it is type and touch targets and neither of those scales with the
  /// display. 360 is what the block below actually occupies on a phone, and
  /// reserving less simply ate the negative space the layout is for.
  ///
  /// "Mostly" — see [_belowTheRecordCeiling] for the part that isn't.
  static const double _belowTheRecordFloor = 360;

  /// How far [_belowTheRecordFloor] is allowed to grow on a tall phone.
  ///
  /// Below, the disc is sized against whatever height is left once this
  /// reservation and [_air] are spent — and because both of those were flat
  /// numbers, the record alone absorbed every pixel of difference between an
  /// iPhone SE and a Pro Max. Checked on the Windows debug build resized to
  /// each phone's proportions: an SE-height window pins the disc at its
  /// [HeroArtwork.disc] floor with the two [Spacer]s already compressed, so
  /// there is no slack left to give — that composition is already as tight as
  /// it should be. A Pro Max-height window, run through the same formula,
  /// hands essentially all its extra ~150pt of headroom straight to the disc,
  /// which is "make the largest thing bigger to fill the space" — the one
  /// move the brief rules out. Letting the reservation itself grow past this
  /// floor on a tall phone claims some of that headroom back for the air
  /// between the record and the type instead, so a taller phone reads as more
  /// *breathing room*, not a bigger record. The floor is untouched below it —
  /// short and standard phones land in the same place they always have.
  static const double _belowTheRecordCeiling = 420;

  /// Kept empty between the record and the title on every page, however short.
  /// This gap is most of what makes the layout read as a poster.
  static const double _air = 72;

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  /// The embed being watched, or null when this is an ordinary player.
  ///
  /// The embed itself rather than a bare flag, because "video mode is on" and
  /// "there is a page to render" are the same fact and keeping them as two
  /// would let them disagree — a mode that is on with nothing behind it is a
  /// blank rectangle where the record used to be.
  SwayveWebEmbed? _embed;

  /// The song [_embed] belongs to.
  ///
  /// Watched so that skipping to the next song while the video is up either
  /// follows along or drops back to the record, rather than leaving one song's
  /// video playing over another song's title.
  String? _embedFor;

  bool _resolving = false;
  String? _videoError;

  @override
  void dispose() {
    _clearVideo();
    super.dispose();
  }

  /// Whether this song could be watched rather than only heard.
  ///
  /// Two questions, and both are cheap. It has to have come from a plugin —
  /// nothing in the music folder has a video — and this platform has to have
  /// somewhere to render one, which is the same answer the host gives the
  /// plugins themselves. Whether the plugin actually holds a video for this
  /// particular song is not knowable without asking it, so the button is
  /// offered and the answer arrives when it is pressed.
  bool _couldWatch(Track track) =>
      track.isPluginTrack &&
      PluginHostContext.supportedEmbedsHere().isNotEmpty;

  Future<void> _toggleVideo(Track track) async {
    if (_embed != null) {
      Haptics.toggle();
      setState(_clearVideo);
      return;
    }

    Haptics.toggle();
    setState(() {
      _resolving = true;
      _videoError = null;
    });

    try {
      final source = await context.read<PluginCatalog>().resolve(
        track,
        video: true,
      );
      final embed = source.embed;
      if (!mounted) return;
      if (embed == null) {
        setState(() {
          _resolving = false;
          _videoError = 'There is no video for this song.';
        });
        return;
      }

      // The audio stops before the page starts, never after. Two things
      // playing the same song a second apart is the one outcome nobody could
      // mistake for anything but a bug.
      await context.read<PlayerController>().pause();
      if (!mounted) return;
      setState(() {
        _resolving = false;
        _embed = embed;
        _embedFor = track.id;
      });
    } on SwayvePluginException catch (error) {
      if (!mounted) return;
      setState(() {
        _resolving = false;
        // The plugin's own sentence. `SwayvePluginException.message` is
        // written to be read, and rewriting it here would replace something
        // specific about this service with something generic about videos.
        _videoError = error.message;
      });
    }
  }

  /// Drops out of video mode.
  ///
  /// Audio is deliberately left paused rather than started again. The embed
  /// reports no position this app can read — see `video_view.dart` for why a
  /// generic host cannot drive a specific service's player — so resuming would
  /// mean starting the song from wherever the *audio* had been paused, which
  /// is almost certainly not where the video got to. Leaving it paused makes
  /// the next press of play a decision somebody made, instead of a jump
  /// backwards they did not ask for.
  void _clearVideo() {
    _embed = null;
    _embedFor = null;
    _videoError = null;
  }

  /// The video to draw for [track], or null when the record belongs there.
  ///
  /// Guarded on the song rather than trusted, because the song can change
  /// underneath this screen without anybody touching the toggle: the queue
  /// runs on, or somebody flicks the record sideways. A video left up from the
  /// previous track would be the wrong song playing over the right song's
  /// title, which is worse than dropping back to the record.
  ///
  /// Reading it rather than reacting to it keeps the check in one place. The
  /// next build after a skip finds the ids disagree and draws the record; the
  /// embed is discarded on the way past.
  SwayveWebEmbed? _embedForCurrent(Track track) {
    if (_embed == null) return null;
    if (_embedFor != track.id) return null;
    return _embed;
  }

  @override
  Widget build(BuildContext context) {
    // The controller instance never changes; only what it reports does. Reading
    // it keeps this build out of the notify path, and each piece below listens
    // for exactly the part of the state it draws.
    final player = context.read<PlayerController>();
    final track = context.select<PlayerController, Track?>((p) => p.current);

    if (track == null) {
      // No record, so no poster: this is the one state of this screen that is
      // an ordinary page, and it takes the ground's own canvas rather than a
      // field derived from artwork there isn't any of.
      return Scaffold(
        backgroundColor: context.music.canvas,
        body: const SafeArea(
          child: EmptyState(
            headline: 'NOTHING\nPLAYING.',
            message: 'Pick a song from your library to start listening.',
          ),
        ),
      );
    }

    final media = MediaQuery.sizeOf(context);
    final breakpoint = Layout.fromWidth(media.width);
    final gutter = Layout.gutter(breakpoint);

    // Wide gets a genuinely different composition below ([_WidePoster]), not
    // this one stretched, so the width math forks here too. A phone stays
    // capped at [_column], same as it always has. Past that this screen isn't
    // sitting inside a sidebar or a shell's own max-width clamp the way
    // [AlbumDetailScreen] is — [AppNavigator.openNowPlaying] raises it on the
    // root navigator, over everything — so nothing else is claiming the
    // window's width for it, and [Layout.maxContentWidth] is what stops a
    // record-and-text spread from stretching across a 4K display the way an
    // unclamped list would.
    final wide = breakpoint.isAtLeastExpanded;
    final column = wide
        ? math.min(media.width, Layout.maxContentWidth(breakpoint))
        : math.min(media.width, NowPlayingScreen._column);

    return PosterScaffold(
      artworkPath: track.artworkPath,
      seed: track.albumKey,
      body: Center(
        child: SizedBox(
          width: column,
          height: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Masthead(
                gutter: gutter,
                onClose: () => Navigator.of(context).maybePop(),
                onMore: () => _showTrackMenu(context, player, track),
                // Offered only where there is something to watch. On the
                // desktops, and for every song that came off a disk or a
                // paired computer, the running head is exactly what it was.
                onWatch: _couldWatch(track) ? () => _toggleVideo(track) : null,
                watching: _embed != null,
                resolving: _resolving,
              ),
              Expanded(
                child: wide
                    ? _WidePoster(
                        player: player,
                        track: track,
                        gutter: gutter,
                        width: media.width,
                        embed: _embedForCurrent(track),
                        videoError: _videoError,
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          // Allowed to be wider than the column, and on a tall
                          // screen it is. A record that fits neatly inside the
                          // margins is a thumbnail with ambition; one that
                          // runs off the right edge reads as an object
                          // photographed on a page, and the crop is what
                          // makes the page a poster rather than a form. The
                          // ceiling and floor come from [HeroArtwork.disc],
                          // shared with every other screen's hero image —
                          // only the `* 1.18` overflow ratio is this record's
                          // own.
                          final discCap =
                              math.min(column * 1.18, HeroArtwork.disc.ceiling);
                          final discFloor =
                              math.min(HeroArtwork.disc.floor, discCap);

                          // Half the available height, floored and ceilinged —
                          // see [_belowTheRecordCeiling]. The floor keeps a
                          // short phone exactly where it already was; only a
                          // phone with real headroom to spare reserves more
                          // than [_belowTheRecordFloor].
                          final belowTheRecord =
                              (constraints.maxHeight * 0.5).clamp(
                            NowPlayingScreen._belowTheRecordFloor,
                            NowPlayingScreen._belowTheRecordCeiling,
                          );

                          // Sized here rather than from the screen, because
                          // this is the only place that knows how much page
                          // is left once the status bar, the running head and
                          // the home indicator have taken their share.
                          final disc = math.max(
                            math.min(
                              constraints.maxHeight - belowTheRecord - NowPlayingScreen._air,
                              discCap,
                            ),
                            discFloor,
                          );

                          return SingleChildScrollView(
                            // Non-null only inside an iOS sheet, where it
                            // makes the drag-to-dismiss gesture defer to the
                            // content's own scroll.
                            controller: SheetScrollController.maybeOf(context),
                            child: ConstrainedBox(
                              // The page is at least as tall as the viewport,
                              // so the transport sits low and the gap above
                              // the title is real negative space rather than
                              // a fixed number.
                              constraints: BoxConstraints(
                                minHeight: constraints.maxHeight,
                              ),
                              child: IntrinsicHeight(
                                child: _Poster(
                                  player: player,
                                  track: track,
                                  gutter: gutter,
                                  column: column,
                                  disc: disc,
                                  width: media.width,
                                  embed: _embedForCurrent(track),
                                  videoError: _videoError,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showTrackMenu(
    BuildContext context,
    PlayerController player,
    Track track,
  ) {
    final library = context.read<LibraryStore>();
    final album = library.albumByKey(track.albumKey);
    final artist = library.artistByKey(track.artistKey);

    showAdaptiveMenu(
      context,
      title: track.title,
      message: track.artist,
      actions: [
        if (album != null)
          AdaptiveAction(
            label: 'Go to album',
            subtitle: album.name,
            icon: Icons.album_rounded,
            onPressed: () => AppNavigator.openAlbum(context, album),
          ),
        if (artist != null)
          AdaptiveAction(
            label: 'Go to artist',
            subtitle: artist.name,
            icon: Icons.person_rounded,
            onPressed: () => AppNavigator.openArtist(context, artist),
          ),
        AdaptiveAction(
          label: player.sleepAt == null
              ? 'Sleep timer'
              : 'Sleep timer — stops in '
                  '${formatDuration(player.sleepRemaining!)}',
          subtitle: player.sleepAt == null ? 'Stop playing after a while' : null,
          icon: Icons.bedtime_rounded,
          onPressed: () => showSleepTimerSheet(context, player),
        ),
      ],
    );
  }
}

/// The page itself: record, title, progress, transport, marginalia.
///
/// Split out so the flexible space between the blocks lives in one place. The
/// two [Spacer]s are the composition — they are what pushes the transport to
/// the bottom of the page and leaves the middle empty.
class _Poster extends StatelessWidget {
  const _Poster({
    required this.player,
    required this.track,
    required this.gutter,
    required this.column,
    required this.disc,
    required this.width,
    required this.embed,
    required this.videoError,
  });

  final PlayerController player;
  final Track track;
  final double gutter;
  final double column;
  final double disc;

  /// The screen width, which is what the type ramp is tuned against — not the
  /// column, or a phone in a tablet-sized window would get tablet type.
  final double width;

  /// The video, when the video is what is being shown.
  final SwayveWebEmbed? embed;

  /// Why there is no video, when one was asked for and did not arrive.
  final String? videoError;

  @override
  Widget build(BuildContext context) {
    final watching = embed != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpace.md),
        // The video takes the record's place rather than sitting somewhere
        // else on the page. It is the same thing in the composition — the one
        // large object the layout is built around — and putting it anywhere
        // else would leave a poster with two focal points and neither of them
        // dominant.
        //
        // Both gutters, unlike the record, which is deliberately cropped by
        // the right edge. A crop reads as a photographed object; a cropped
        // video reads as a video that does not fit.
        watching
            ? Padding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                child: _VideoStage(embed: embed!),
              )
            : Padding(
                padding: EdgeInsets.only(left: gutter),
                child: _Record(player: player, track: track, size: disc),
              ),
        const Spacer(flex: 4),
        Padding(
          // No right gutter: the title is allowed to reach the edge of the
          // page and be cropped by it.
          padding: EdgeInsets.only(left: gutter),
          child: _Headline(track: track, width: width),
        ),
        const Spacer(flex: 3),
        // While the video is up, the app's own transport is not what is
        // playing — the embedded player is, with its own controls, because a
        // host with no knowledge of any particular service cannot drive one.
        // See `video_view.dart`. A scrubber and a play button that moved
        // nothing would be the worst kind of interface: present, familiar,
        // and lying.
        if (watching)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: const _WatchingNote(),
          )
        else ...[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: _SeekLine(player: player, width: column - gutter * 2),
          ),
          const SizedBox(height: AppSpace.xl),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: const _Transport(),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _Marginalia(player: player, track: track),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _PlaybackError(videoError: videoError),
        ),
        const SizedBox(height: AppSpace.md),
      ],
    );
  }
}

/// The video, held at the shape a video is.
///
/// 16:9 rather than the square the record occupies. A music video letterboxed
/// into a square to keep the layout still would be showing less of the thing
/// somebody just asked to see, which is the wrong trade — the page has a
/// [Spacer] under it that absorbs the difference.
class _VideoStage extends StatelessWidget {
  const _VideoStage({required this.embed});

  final SwayveWebEmbed embed;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: PluginVideoView(embed: embed),
    );
  }
}

/// What is happening while the video is on screen.
///
/// One line where the scrubber and the transport were. It says where the
/// controls went rather than apologising for their absence: they are in the
/// player on screen, which is the service's own, and that is a fact about how
/// this works rather than a limitation to be sorry about.
class _WatchingNote extends StatelessWidget {
  const _WatchingNote();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Text(
        'Playing in the video above. Use its own controls, or switch back to '
        'the record to use the player.',
        style: AppType.metadata.copyWith(
          color: PosterSurface.inkSoftOf(context),
        ),
      ),
    );
  }
}

/// Record and text side by side — the desktop composition.
///
/// [_Poster] is a page: everything on one column, the disc and the title
/// stacked with air between them because there is nowhere else on a phone for
/// that air to go. A wide window has somewhere else — this is the same cast
/// of parts (record, headline, seek line, transport, marginalia) rearranged
/// into a spread instead of a page, the way [AlbumDetailScreen]'s
/// `_AlbumPoster` turns into a row past [Breakpoint.expanded].
///
/// The record no longer overflows its column. On a phone the crop is what
/// makes the disc read as an object photographed on the page; here it has a
/// column of its own, so a record that fits inside it reads as intended
/// rather than as a crop that never arrived.
class _WidePoster extends StatelessWidget {
  const _WidePoster({
    required this.player,
    required this.track,
    required this.gutter,
    required this.width,
    required this.embed,
    required this.videoError,
  });

  final PlayerController player;
  final Track track;
  final double gutter;

  /// The screen width, which is what the type ramp is tuned against — see the
  /// same field on [_Poster].
  final double width;

  /// The video, when the video is what is being shown.
  ///
  /// Reachable on a wide window in principle and never in practice today: the
  /// only platforms with a web view to render into are the two phones, and
  /// this composition is for a window past [Breakpoint.expanded]. It is
  /// carried anyway because a tablet is both of those things at once, and a
  /// spread that quietly ignored the toggle in its own running head would be
  /// the one place the button did nothing.
  final SwayveWebEmbed? embed;

  /// Why there is no video, when one was asked for and did not arrive.
  final String? videoError;

  /// The gap between the disc column and the text column.
  static const _discSpan = AppSpace.xxl;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Measured, not taken from the window, for the same reason
        // [_AlbumPoster] measures its own cover: this column can sit inside a
        // narrower window than the display it opened on, and
        // `constraints.maxWidth` is the room this composition actually has —
        // gutters already spent.
        final available = constraints.maxWidth - gutter * 2;

        // A wider fraction of the available width than [_AlbumPoster] gives
        // its cover, because here the record is doing the same job alone that
        // the cover and the title share there — it is still the dominant
        // thing on the page, just no longer the only thing on its row. The
        // ceiling is [HeroArtwork.disc], shared with the phone composition
        // above; capped again against the height on hand so a short, wide
        // window doesn't hand back a disc taller than the space around it —
        // floored at the same [HeroArtwork.disc] minimum so a very short
        // window still clamps to a legible size instead of asserting (a
        // `.clamp` call needs its floor at or below its ceiling).
        final discCeiling = math.max(
          HeroArtwork.disc.floor,
          math.min(HeroArtwork.disc.ceiling, constraints.maxHeight * 0.82),
        );
        final disc =
            (available * 0.46).clamp(HeroArtwork.disc.floor, discCeiling);
        final infoWidth = math.max(available - disc - _discSpan, 0.0);

        return Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Wrapped in its own box rather than passed straight through:
                // [_Record] sizes an [OverflowBox] to run off the right edge
                // of a page, and a `Row` gives a non-flexible child unbounded
                // width to do that against. There is no page edge here — the
                // text column is where that width would go instead — so the
                // record gets a box exactly its own size and nothing to
                // overflow into.
                SizedBox(
                  width: disc,
                  child: embed == null
                      ? _Record(player: player, track: track, size: disc)
                      : _VideoStage(embed: embed!),
                ),
                const SizedBox(width: _discSpan),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _Headline(track: track, width: width),
                      const SizedBox(height: AppSpace.lg),
                      // The same substitution the page composition makes, and
                      // for the same reason: the embed is what is playing, and
                      // a scrubber beside it would be a control over nothing.
                      if (embed != null)
                        const _WatchingNote()
                      else ...[
                        _SeekLine(player: player, width: infoWidth),
                        const SizedBox(height: AppSpace.xl),
                        const _Transport(),
                      ],
                      const SizedBox(height: AppSpace.sm),
                      _Marginalia(player: player, track: track),
                      _PlaybackError(videoError: videoError),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Close, where the queue came from, and the overflow menu.
///
/// A running head rather than a toolbar: one line of small uppercase type with
/// a glyph at either end, set in the same ink as everything else on the field.
class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.gutter,
    required this.onClose,
    required this.onMore,
    required this.onWatch,
    required this.watching,
    required this.resolving,
  });

  final double gutter;
  final VoidCallback onClose;
  final VoidCallback onMore;

  /// Switches between the record and the music video. Null when this song has
  /// no video to switch to — which is every song that came off a disk or a
  /// paired computer, and every song at all on a platform with no web view.
  ///
  /// The running head is where it goes because that is the only line on this
  /// page that is *about* the page rather than about the song. The transport
  /// is for playing; the overflow is for what else can be done with this
  /// record; this is a change of view, and it belongs beside the control that
  /// closes the view entirely.
  final VoidCallback? onWatch;

  /// Whether the video is what is currently on screen.
  final bool watching;

  /// Whether the plugin is being asked for one right now.
  final bool resolving;

  @override
  Widget build(BuildContext context) {
    final queueTitle =
        context.select<PlayerController, String?>((p) => p.queueTitle);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter - AppSpace.sm),
      child: Row(
        children: [
          _Glyph(
            icon: Icons.keyboard_arrow_down_rounded,
            semanticLabel: 'Close',
            iconSize: 28,
            quiet: true,
            onPressed: onClose,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
              child: Text(
                'PLAYING FROM / ${(queueTitle ?? 'Your library').toUpperCase()}',
                style: AppType.utility
                    .copyWith(color: PosterSurface.inkSoftOf(context)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (onWatch != null)
            _Glyph(
              // Two glyphs rather than one that lights up, because unlike
              // shuffle and repeat these are two different things rather than
              // one thing on and off: a record and a screen. The dot the other
              // mode switches wear would be saying "on" about a button whose
              // picture has already changed.
              icon: watching
                  ? Icons.album_rounded
                  : Icons.smart_display_rounded,
              semanticLabel:
                  watching ? 'Show the record' : 'Watch the music video',
              iconSize: 22,
              quiet: true,
              // The glyph is replaced by a ring while the plugin is being
              // asked, exactly as the play button does while the engine
              // buffers — the answer takes a round trip and a button that
              // looked untouched for a second would read as one that missed
              // the tap.
              loading: resolving,
              toggled: watching,
              onPressed: resolving ? null : onWatch,
            ),
          _Glyph(
            icon: AppIcons.more,
            semanticLabel: 'More actions',
            iconSize: 22,
            quiet: true,
            onPressed: onMore,
          ),
        ],
      ),
    );
  }
}

/// The artwork as physical media.
///
/// A disc in the field's ink with the square cover clipped into a circular
/// label at its centre, a spindle hole punched through in the field colour, and
/// two hairline grooves. Plain widgets throughout — a stack of circles is
/// exactly what a record is, and a painter would only make the same shapes
/// harder to read.
///
/// The [Hero] stays on the square cover inside the label, not on the disc: the
/// mini player's artwork is a square, so a square is what has to fly. The
/// circular crop is applied by an ancestor of the hero, which means the flight
/// itself is still cover-to-cover.
///
/// A horizontal flick is the gesture people use one-handed, and it is the
/// reason this is a gesture target at all rather than a picture.
class _Record extends StatelessWidget {
  const _Record({
    required this.player,
    required this.track,
    required this.size,
  });

  final PlayerController player;
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity.abs() < 200) return;
        if (velocity < 0) {
          if (!player.hasNext) return;
          Haptics.tap();
          player.next();
        } else {
          if (!player.hasPrevious) return;
          Haptics.tap();
          player.previous();
        }
      },
      child: SizedBox(
        height: size,
        // The disc is wider than the column it sits in on a phone, so it is
        // laid out at its own size and anchored left; the page edge crops the
        // rest.
        child: OverflowBox(
          alignment: Alignment.centerLeft,
          maxWidth: double.infinity,
          child: VinylDisc(
            size: size,
            label: track.album,
            artworkPath: track.artworkPath,
            // Turns while sound is coming out and stops dead on pause. Read
            // here rather than passed down from the screen's own build, so the
            // disc is the only thing that rebuilds when playback is toggled.
            spinning: player.isPlaying,
            heroTag: 'now-playing-artwork',
          ),
        ),
      ),
    );
  }
}

/// Artist small, title oversized, and where the audio is coming from when that
/// isn't obvious.
///
/// The title is set at hero scale and clipped rather than ellipsised. A word
/// cut off by the edge of the page reads as print; three dots read as a table
/// cell that ran out of room.
class _Headline extends StatelessWidget {
  const _Headline({required this.track, required this.width});

  final Track track;
  final double width;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          track.artist.toUpperCase(),
          style: AppType.utility.copyWith(color: ink),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xs),
        Semantics(
          header: true,
          label: track.title,
          excludeSemantics: true,
          child: Text(
            track.title,
            style: AppType.heroFor(width).copyWith(color: ink),
            maxLines: 2,
            overflow: TextOverflow.clip,
          ),
        ),
        // The one thing a streaming app never has to say: where this audio is
        // coming from. Silent when the file is on the device, because that is
        // the normal case.
        //
        // Named where the name is known. "ON PC" was true of a phone that
        // could be paired with exactly one computer and is a guess on one that
        // can reach several — the music might be on a home server or in
        // somebody else's library, and saying which is the difference between
        // a label and an answer. The controller is asked for only on the phone,
        // the same guard every shared screen uses, because the computer does
        // not register one; that branch is unreachable there anyway, since a
        // computer's own files are always playable offline.
        if (!track.isPlayableOffline) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            _sourceLabel(context, track).toUpperCase(),
            style: AppType.utility
                .copyWith(color: PosterSurface.inkSoftOf(context)),
          ),
        ],
      ],
    );
  }

  /// What to call the place this audio is coming from.
  ///
  /// The library's own name when this phone knows it, and the state word
  /// otherwise — which covers the computer, where there is no registry to ask,
  /// and a song whose library has since been forgotten.
  String _sourceLabel(BuildContext context, Track track) {
    if (!context.read<AppRole>().isMobile) return Availability.streaming;
    final from = context.watch<MobileController>().libraryFor(track);
    return from?.name ?? Availability.streaming;
  }
}

/// The progress line: two pixels of ink, and the two times under it.
///
/// Drawn rather than themed, because every stock slider brings a track colour,
/// an overlay and a shadow with it, and all three are the wrong language on a
/// flat field. Position arrives only from [PlayerController.positionStream],
/// and the [StreamBuilder] is the innermost thing that rebuilds — ten updates a
/// second cost one line and two labels rather than the screen.
class _SeekLine extends StatefulWidget {
  const _SeekLine({required this.player, required this.width});

  final PlayerController player;

  /// Passed in rather than measured. A `LayoutBuilder` cannot answer an
  /// intrinsic-height question, and the page is measured for one.
  final double width;

  @override
  State<_SeekLine> createState() => _SeekLineState();
}

class _SeekLineState extends State<_SeekLine> {
  /// Non-null while a drag is in flight. The line follows the finger instead of
  /// the stream for as long as it is set, so it never fights the gesture it is
  /// being given.
  double? _dragFraction;

  /// Where a released drag is held until the stream agrees, in milliseconds.
  ///
  /// Milliseconds rather than the fraction this line otherwise works in, so the
  /// tolerance means the same thing here as it does on the other two scrubbers
  /// — a fraction's tolerance would be a different amount of time on every
  /// song. See [SeekHold] for the frame this exists to remove.
  final _held = SeekHold();

  double _fractionAt(double dx) =>
      widget.width <= 0 ? 0 : (dx / widget.width).clamp(0.0, 1.0);

  void _seekTo(double fraction, Duration duration) {
    final target = Duration(
      milliseconds: (duration.inMilliseconds * fraction).round(),
    );
    _held.hold(target.inMilliseconds.toDouble());
    widget.player.seek(target);
  }

  void _nudge(Duration by, Duration position, Duration duration) {
    var target = position + by;
    if (target < Duration.zero) target = Duration.zero;
    if (target > duration) target = duration;
    widget.player.seek(target);
  }

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    // The unplayed half of the line. It used to be `ink` at 0.24 alpha, which
    // composites to roughly 1.3:1 on a mid-value field — a seek bar whose
    // remaining time you could not see. `inkFaint` is walked to the 3:1 floor
    // WCAG sets for something that is not text, against this record's own
    // field.
    final inkFaint = PosterSurface.inkFaintOf(context);

    return StreamBuilder<Duration>(
      stream: widget.player.positionStream,
      builder: (context, snapshot) {
        // Read fresh on every tick: a track's real duration arrives from the
        // engine after the source loads, and the tagged value stands in
        // meanwhile.
        final duration = widget.player.duration;
        final totalMs = duration.inMilliseconds;
        final streamed = snapshot.data ?? Duration.zero;

        // Held after the finger lifts, so the line does not paint one frame
        // back at the old position before the controller's own held target
        // arrives on the next tick.
        final settledMs = _held.resolve(streamed.inMilliseconds.toDouble());
        final fraction = _dragFraction ??
            (totalMs <= 0 ? 0.0 : (settledMs / totalMs).clamp(0.0, 1.0));
        final position = _dragFraction == null
            ? Duration(milliseconds: settledMs.round())
            : Duration(milliseconds: (totalMs * fraction).round());
        final remaining = duration - position;

        final elapsed = formatDuration(position);
        final left = remaining.isNegative
            ? formatDuration(duration)
            : '-${formatDuration(remaining)}';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              slider: true,
              label: 'Playback position',
              value: '$elapsed of ${formatDuration(duration)}',
              excludeSemantics: true,
              onIncrease: totalMs <= 0
                  ? null
                  : () => _nudge(
                        const Duration(seconds: 10),
                        position,
                        duration,
                      ),
              onDecrease: totalMs <= 0
                  ? null
                  : () => _nudge(
                        const Duration(seconds: -10),
                        position,
                        duration,
                      ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: totalMs <= 0
                    ? null
                    : (details) => _seekTo(
                          _fractionAt(details.localPosition.dx),
                          duration,
                        ),
                onHorizontalDragStart: totalMs <= 0
                    ? null
                    : (details) => setState(
                          () =>
                              _dragFraction = _fractionAt(details.localPosition.dx),
                        ),
                onHorizontalDragUpdate: totalMs <= 0
                    ? null
                    : (details) => setState(
                          () =>
                              _dragFraction = _fractionAt(details.localPosition.dx),
                        ),
                onHorizontalDragEnd: totalMs <= 0
                    ? null
                    : (_) {
                        // Seek first, so the hold is armed before the drag
                        // value is dropped — the other order leaves one frame
                        // with neither.
                        _seekTo(_dragFraction ?? fraction, duration);
                        setState(() => _dragFraction = null);
                      },
                child: SizedBox(
                  // The line is two pixels; the target is a thumb.
                  height: AppSizes.minTouchTarget,
                  child: Center(
                    child: SizedBox(
                      height: 2,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: inkFaint),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: fraction,
                            child: ColoredBox(color: ink),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpace.xs),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(elapsed, style: AppType.monoSmall.copyWith(color: ink)),
                Text(left, style: AppType.monoSmall.copyWith(color: ink)),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Shuffle · previous · play · next · repeat, as flat ink glyphs.
///
/// No filled circle. The accent circle is the right answer on an ordinary page,
/// whichever of the two grounds that page is standing on, and the wrong one
/// here: an accent dropped onto a saturated field is either invisible against a
/// blue record or a second, competing hue against a red one, and either way it
/// turns the one confident colour on the page into two arguing ones. Scale
/// carries the play button instead — it is roughly three times the glyph beside
/// it, which is a larger difference than fill ever gave it, and it stays part
/// of the poster rather than sitting on its own little surface.
///
/// Shuffle and repeat still say "on" twice: full ink instead of the stepped-back
/// ink, and the dot underneath.
class _Transport extends StatelessWidget {
  const _Transport();

  @override
  Widget build(BuildContext context) {
    // The whole row genuinely depends on player state — playing, buffering,
    // both modes and whether there is a next song — so it watches, and it is
    // the only part of the screen that does.
    final player = context.watch<PlayerController>();

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _Glyph(
          icon: Icons.shuffle_rounded,
          semanticLabel: player.shuffle ? 'Shuffle on' : 'Shuffle off',
          iconSize: 24,
          quiet: true,
          active: player.shuffle,
          badge: true,
          onPressed: () {
            Haptics.toggle();
            player.toggleShuffle();
          },
        ),
        _Glyph(
          icon: Icons.skip_previous_rounded,
          semanticLabel: 'Previous',
          iconSize: 44,
          onPressed: () {
            Haptics.tap();
            player.previous();
          },
        ),
        _Glyph(
          icon: player.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
          semanticLabel: player.isPlaying ? 'Pause' : 'Play',
          iconSize: 76,
          loading: player.isBuffering,
          onPressed: () {
            Haptics.tap();
            player.togglePlayPause();
          },
        ),
        _Glyph(
          icon: Icons.skip_next_rounded,
          semanticLabel: 'Next',
          iconSize: 44,
          onPressed: player.hasNext
              ? () {
                  Haptics.tap();
                  player.next();
                }
              : null,
        ),
        _Glyph(
          icon: player.repeat == PlayerRepeat.one
              ? Icons.repeat_one_rounded
              : Icons.repeat_rounded,
          semanticLabel: switch (player.repeat) {
            PlayerRepeat.off => 'Repeat off',
            PlayerRepeat.all => 'Repeating queue',
            PlayerRepeat.one => 'Repeating song',
          },
          iconSize: 24,
          quiet: true,
          active: player.repeat != PlayerRepeat.off,
          badge: true,
          onPressed: () {
            Haptics.toggle();
            player.cycleRepeat();
          },
        ),
      ],
    );
  }
}

/// A control on the field: a flat glyph in the ink, and nothing else.
///
/// The design system's [TransportButton] draws itself from the ground, which is
/// correct on either ordinary page and unreadable on a saturated field — a grey
/// glyph on a yellow poster is a smudge, and it stays a smudge now that the
/// grey follows the theme, because the field is not the ground. This is the
/// same control with its colour taken from the ink instead. See the note in the
/// handover: the shared component wants a colour parameter, and then this can
/// go.
class _Glyph extends StatefulWidget {
  const _Glyph({
    required this.icon,
    required this.onPressed,
    required this.semanticLabel,
    required this.iconSize,
    this.quiet = false,
    this.active = false,
    this.badge = false,
    this.loading = false,
    this.toggled,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  /// Required rather than optional: a transport row is nothing but icons, so an
  /// unlabelled one is invisible to a screen reader.
  final String semanticLabel;

  final double iconSize;

  /// Marginalia and mode switches, set in the stepped-back ink until they are
  /// on. The primary transport is never quiet.
  final bool quiet;

  /// True when the mode this button controls is switched on.
  final bool active;

  /// Draws a dot under the glyph. This is what stops "on" being communicated by
  /// colour alone, which matters for repeat and shuffle specifically: they are
  /// the same icon in both states.
  final bool badge;

  /// Shows a ring in place of the glyph while the engine buffers, so the button
  /// doesn't claim to be playing before any sound arrives.
  final bool loading;

  /// On/off, as announced to a screen reader.
  ///
  /// Defaulted from [badge] rather than required, because until the heart
  /// arrived the two were the same question: the buttons that had a state were
  /// exactly the ones that drew a dot to say so. The heart has a state and no
  /// dot — a filled heart and a hollow one are already two different glyphs, so
  /// a dot underneath would be the same fact stated twice — and it still has to
  /// tell a reader which one it is.
  final bool? toggled;

  @override
  State<_Glyph> createState() => _GlyphState();
}

class _GlyphState extends State<_Glyph> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final ink = PosterSurface.inkOf(context);
    final color = !enabled
        ? ink.withValues(alpha: 0.26)
        : widget.quiet && !widget.active
            ? PosterSurface.inkSoftOf(context)
            : ink;

    final target = math.max(widget.iconSize, AppSizes.minTouchTarget);

    return Semantics(
      button: true,
      enabled: enabled,
      toggled: widget.toggled ?? (widget.badge ? widget.active : null),
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: widget.onPressed,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        behavior: HitTestBehavior.opaque,
        child: AnimatedScale(
          // A small, quick compression on press. This is the single most
          // important piece of feedback in the product — it is what makes
          // playback feel like it responds to the finger rather than to the
          // audio engine, which may take a moment longer.
          scale: _pressed ? 0.9 : 1.0,
          duration: AppMotion.of(context, AppMotion.instant),
          curve: AppMotion.curve,
          child: SizedBox(
            width: target,
            height: target,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (widget.loading)
                  SizedBox(
                    width: widget.iconSize * 0.6,
                    height: widget.iconSize * 0.6,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(color),
                    ),
                  )
                else
                  AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.fast),
                    child: Icon(
                      widget.icon,
                      // Keyed so the switcher actually cross-fades rather than
                      // treating the two glyphs as one unchanged icon.
                      key: ValueKey(widget.icon),
                      size: widget.iconSize,
                      color: color,
                    ),
                  ),
                if (widget.active && widget.badge)
                  Positioned(
                    bottom: 2,
                    child: Container(
                      width: 3,
                      height: 3,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: ink,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The footer: the like and the queue on the left, the sleep timer on the right
/// — and, once one is running, how long is left on it.
///
/// Set at the foot of the page as marginalia, small enough that the transport
/// above it is unambiguously the thing you reach for.
///
/// The heart is here rather than in [_Transport], and that is a composition
/// decision rather than a shortage of room. That row is five glyphs arranged
/// symmetrically about a play button three times their size, and the symmetry
/// is what makes scale legible as hierarchy on a page with no fills and no
/// boxes; a sixth glyph in it would break the arrangement *and* put a control
/// that has nothing to do with playback inside the playback cluster. The
/// marginalia is where the things that are true of this song rather than of the
/// transport already live, and the like leads it.
class _Marginalia extends StatelessWidget {
  const _Marginalia({required this.player, required this.track});

  final PlayerController player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final sleeping =
        context.select<PlayerController, bool>((p) => p.sleepAt != null);

    // By hash rather than by id: a like belongs to the recording, so the copy
    // of this song that happens to be in the queue and the one filed elsewhere
    // in the library are the same like. Answered from the store's own index,
    // which is one lookup rather than a walk of the liked list.
    final liked =
        context.select<LibraryStore, bool>((s) => s.isLikedHash(track.hash));

    return Row(
      children: [
        _Glyph(
          // Filled or hollow, never a colour change alone — which is also what
          // lets the "on" state be the field's own ink. The accent is not
          // available on a poster at all (see [_Transport]) and would be the
          // wrong answer if it were: it means "this is the live thing", and a
          // like is true of a song whether or not it is playing.
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          semanticLabel: 'Like',
          iconSize: 22,
          quiet: true,
          active: liked,
          toggled: liked,
          onPressed: () {
            Haptics.toggle();
            context.read<LibraryStore>().toggleLiked(track.id);
          },
        ),
        _Glyph(
          icon: Icons.queue_music_rounded,
          semanticLabel: 'Up next',
          iconSize: 22,
          quiet: true,
          onPressed: () => showQueueSheet(context, player),
        ),
        const Spacer(),
        if (sleeping)
          _SleepCountdown(player: player)
        else
          _Glyph(
            icon: Icons.bedtime_rounded,
            semanticLabel: 'Sleep timer',
            iconSize: 22,
            quiet: true,
            onPressed: () => showSleepTimerSheet(context, player),
          ),
      ],
    );
  }
}

/// Counts a running sleep timer down.
///
/// Coarse while there is a while to go — "Sleeps in 44 min", refreshed every
/// twenty seconds — and second-by-second only in the last minute, when the
/// number is actually worth watching. A per-second tick for three quarters of
/// an hour would rebuild this subtree, and republish it to assistive
/// technology, far more often than anyone needs.
class _SleepCountdown extends StatefulWidget {
  const _SleepCountdown({required this.player});

  final PlayerController player;

  @override
  State<_SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<_SleepCountdown> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _schedule() {
    _ticker?.cancel();
    final remaining = widget.player.sleepRemaining;
    if (remaining == null) return;

    _ticker = Timer(
      remaining.inMinutes >= 1
          ? const Duration(seconds: 20)
          : const Duration(seconds: 1),
      () {
        if (!mounted) return;
        setState(_schedule);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.player.sleepRemaining;
    if (remaining == null) return const SizedBox.shrink();

    final ink = PosterSurface.inkOf(context);
    final label = remaining.inMinutes >= 1
        ? formatDurationLong(remaining)
        : formatDuration(remaining);

    return Semantics(
      button: true,
      label: 'Sleep timer, stops in $label',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showSleepTimerSheet(context, widget.player),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bedtime_rounded, size: 18, color: ink),
              const SizedBox(width: AppSpace.xs),
              Text(
                'SLEEPS IN ${label.toUpperCase()}',
                style: AppType.utility.copyWith(color: ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Whatever the audio engine last refused to do, in words.
///
/// A rule and two lines of type rather than a panel: a card here would be a
/// surface floating on a poster, which is the one thing the register does not
/// allow.
class _PlaybackError extends StatelessWidget {
  const _PlaybackError({this.videoError});

  /// Why the music video did not open, when one was asked for.
  ///
  /// Reported through the same block as a playback failure because it is the
  /// same kind of news — something was asked for and did not happen — and a
  /// second differently-shaped notice on a page this spare would read as two
  /// unrelated faults. It takes precedence over the engine's own error while
  /// it is set: it is the more recent thing somebody did.
  final String? videoError;

  @override
  Widget build(BuildContext context) {
    final playback =
        context.select<PlayerController, String?>((p) => p.lastError);
    final message = videoError ?? playback;
    if (message == null) return const SizedBox.shrink();

    final ink = PosterSurface.inkOf(context);

    return Container(
      margin: const EdgeInsets.only(top: AppSpace.lg),
      padding: const EdgeInsets.only(top: AppSpace.sm),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: ink.withValues(alpha: 0.4))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            videoError == null ? 'PLAYBACK FAILED' : 'NO VIDEO',
            style: AppType.utility.copyWith(color: ink),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            message,
            style: AppType.metadata.copyWith(color: ink),
          ),
        ],
      ),
    );
  }
}
