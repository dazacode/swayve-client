import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayveCapability, SwayvePluginException;

import '../../app/router.dart';
import '../../core/audio/level_envelope.dart';
import '../../core/localization/translatable_text.dart';
import '../../core/lyrics/genius_match.dart';
import '../../core/lyrics/lyrics_service.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/plugins/plugin_host_context.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' show showAppMessage;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'lyrics_stage.dart';
import 'queue_end_dig.dart';
import 'queue_sheet.dart';
import 'seek_hold.dart';
import 'sleep_timer_sheet.dart';
import 'video_view.dart';
import 'visualizer_stage.dart';
import 'watch_stage.dart';

/// The full-screen player, set as a poster.
///
/// The whole screen is a [PosterEnvironment]: a heavily blurred pass of the
/// record's own cover, a gradient scrim deepening to one flat field in the
/// record's colour, edge to edge and behind the status bar, with every mark
/// on it drawn in that field's ink. The blur and gradient only ever occupy
/// headroom above the composition below — everything meant to be read sits
/// on the flat field the scrim settles into, which is where [PosterField]'s
/// own legibility guarantee still applies unchanged. Scale and space, not a
/// card or a wash, still carry the hierarchy once you're past that headroom.
///
/// The dominant idea is **the record as an object**. A black disc with the
/// cover as its label, large enough to run off both edges of the page, sits
/// centred above an oversized title, floating over that blurred-and-scrimmed
/// backdrop rather than a bare colour field. Everything else — artist, times,
/// transport, the queue and sleep marginalia — is set small and left-anchored
/// to the same column, so the disc and the title are the only two things the
/// eye is asked to look at.
///
/// Composition: the disc is centred; everything under it — the artist line,
/// the title, the progress line, the transport and the footer — is
/// **left-anchored**, one column, one gutter, and the title is the one
/// element among them still allowed to leave the page on the right.
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({this.openToLyrics = false, super.key});

  /// Whether this screen should open straight into the lyrics stage rather
  /// than the record.
  final bool openToLyrics;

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

  /// How short a *portrait-shaped* window has to be before the wide
  /// composition is refused.
  ///
  /// This only ever governs the non-landscape case now — a desktop window
  /// dragged short, or a tablet held in an orientation this check still
  /// treats as ambiguous. A phone actually turned sideways no longer goes
  /// through this number at all: see the landscape branch where [wide] is
  /// decided, and [_WidePoster]'s own `compact` threshold for how it stays
  /// legible once let in. That used to be one job — keep a phone in
  /// landscape out entirely, because an iPhone 15/16 Pro Max's roughly
  /// 370 usable points there is not enough room for this composition at
  /// its desktop proportions. It is now two jobs split across two places:
  /// this constant keeps the *portrait* edge case out, and [_WidePoster]
  /// compresses itself for the *landscape* one instead of refusing it.
  static const double _wideFloor = 600;

  /// Below this width, even a landscape-shaped window is too narrow to be a
  /// phone turned sideways rather than some other oddly-proportioned shape —
  /// a split-screen sliver, say. Comfortably under every phone's landscape
  /// width; this exists to catch what is left over, not to describe them.
  static const double _landscapeFloor = 480;

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

/// Which of the three exclusive views this screen is showing.
///
/// A person should not be able to have the video and the lyrics on at once —
/// "record vs video vs lyrics" is one choice, not two independent toggles —
/// so this is a single mode rather than two booleans that could disagree.
enum _Stage { record, video, lyrics, visualizer }

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  /// Which of [_Stage]'s three views is on screen.
  ///
  /// A mode rather than "an embed is loaded" or "lyrics have arrived", and the
  /// distinction is what makes skipping work. Somebody who asked to watch or
  /// to read along has asked to *keep* doing that: the queue running on to
  /// the next song should bring up that song's video or lyrics, not drop them
  /// back onto a record they did not ask for. Holding the mode separately
  /// from the embed and the lyrics fetch is what lets the next song's be
  /// resolved while the mode stays put.
  late _Stage _stage;

  /// The embed being watched, and the only way to drive it.
  PluginVideoController? _video;

  /// Which song [_video] holds, so a skip is noticed.
  String? _videoFor;

  bool _resolving = false;
  String? _videoError;

  /// What the last completed lyrics lookup answered.
  LyricsOutcome? _lyrics;

  /// Which song [_lyrics] holds, so a skip is noticed — the same guard
  /// [_videoFor] gives [_video].
  String? _lyricsFor;

  bool _loadingLyrics = false;

  /// Whether this screen currently holds a [LevelEnvelope] activation — see
  /// [_syncLevelEnvelope]. Tracked so a toggle in Settings or a stage switch
  /// only calls `activate`/`deactivate` on an actual transition, the same
  /// discipline [VinylDisc]'s own `_sync` keeps for its spin.
  bool _levelsActive = false;

  /// The envelope this screen activated, held rather than looked up again.
  ///
  /// [dispose] has to hand the activation back, and it cannot ask the tree for
  /// the object to hand it back to: `Element.deactivate` clears the element's
  /// inherited-widget map *before* `unmount` calls this, so a `context.read`
  /// in here is a lookup against a context that has already been detached —
  /// which throws, inside `dispose`, inside `BuildOwner.finalizeTree`, and
  /// arrives in the log as a `FATAL` "while finalizing the widget tree" rather
  /// than as anything naming this screen. Worse, it only fires when
  /// [_levelsActive] is true, so it is a crash on closing Now Playing that
  /// happens *only* for people who had the visualiser or the ambient reaction
  /// switched on.
  ///
  /// Captured in [_syncLevelEnvelope] instead, which is the one place that is
  /// already holding the object and is always running with a live context.
  LevelEnvelope? _envelope;

  @override
  void initState() {
    super.initState();
    _stage = widget.openToLyrics ? _Stage.lyrics : _Stage.record;
  }

  @override
  void dispose() {
    _releaseLevelEnvelope();
    _video?.dispose();
    super.dispose();
  }

  /// Keeps the native level tap running for exactly as long as this screen
  /// has something on it that reads it — the full-screen visualiser, or the
  /// record's own ambient reaction when that's switched on in Settings.
  /// Neither the mini player nor Now Playing's other stages want it, so
  /// nothing outside this window ever pays for the native metering.
  ///
  /// Called from `build`, which is why the two directions are not symmetric.
  void _syncLevelEnvelope(bool wants) {
    if (wants == _levelsActive) return;
    final envelope = _envelope ??= context.read<LevelEnvelope>();
    _levelsActive = wants;
    // Nothing to defer on the way up: `activate` opens a subscription and
    // says nothing to anybody. Only [_release] has an audience.
    if (wants) {
      envelope.activate();
      return;
    }
    _release(envelope);
  }

  /// Hands the activation back, always after the current frame.
  ///
  /// [LevelEnvelope.deactivate] ends by calling `notifyListeners` — it has to,
  /// because dropping to silence is a change every meter on screen has to
  /// draw — and the listeners it reaches are the ones this screen put there:
  /// every page [_RecordCarousel] built selects `overall` off that notifier,
  /// and the visualiser stage watches the whole of it. Both moments this is
  /// called from are moments when notifying synchronously is not allowed:
  ///
  /// * From `build`, by way of [_syncLevelEnvelope], when the stage moves off
  ///   the record onto lyrics or a video. A notification raised there reaches
  ///   the provider element *above* this screen and marks it dirty in the
  ///   middle of the build it is an ancestor of, which the framework refuses
  ///   as "setState() or markNeedsBuild() called during build".
  /// * From [dispose], which runs inside `BuildOwner.finalizeTree`, where the
  ///   notification is delivered to elements part way through their own
  ///   teardown. A `ChangeNotifier` catches whatever a listener throws and
  ///   reports it rather than rethrowing, which is how a fault in one arrives
  ///   in the log as a bare "while finalizing the widget tree" naming nothing
  ///   on this screen.
  ///
  /// Both have the same signature as the crash [_envelope] already exists to
  /// prevent, and it is the same bug one call further along: not a *lookup*
  /// against a context that has been detached, but a *broadcast* into a tree
  /// that is not in a state to hear one. Both also reach only the people who
  /// had the visualiser or the ambient reaction switched on, which is what
  /// makes this kind of fault so hard to place from a report.
  ///
  /// A post-frame callback is the answer [_RecordCarouselState._retire]
  /// already gives to the same question on this screen: hand the thing back at
  /// the first moment nothing is in the way. Holding the envelope across that
  /// gap is safe because it belongs to the app rather than to this route, and
  /// the count stays balanced whatever happens in between — a stage that comes
  /// straight back, or the player reopening, activates first and the pending
  /// call then takes the count to one rather than to zero.
  void _release(LevelEnvelope envelope) {
    WidgetsBinding.instance.addPostFrameCallback((_) => envelope.deactivate());
  }

  /// The teardown half of [_syncLevelEnvelope], with the same asymmetry: there
  /// is nothing to hand back unless this screen is actually holding one.
  void _releaseLevelEnvelope() {
    if (!_levelsActive) return;
    final envelope = _envelope;
    if (envelope == null) return;
    _levelsActive = false;
    _release(envelope);
  }

  /// Whether this song could be watched rather than only heard.
  ///
  /// Three questions, and all are cheap. It has to have come from a plugin —
  /// nothing in the music folder has a video. This platform has to have
  /// somewhere to render one, which is the same answer the host gives the
  /// plugins themselves. And the plugin that owns it has to have declared the
  /// `webview` capability — the SDK's own signal that this service can hand
  /// back something to *render* rather than only something to *play*.
  ///
  /// That third question is the one this used to skip, on the reasoning that
  /// whether a plugin holds a video for this particular song is not knowable
  /// without asking it. True, but it proves too much: a plugin that declares
  /// no `webview` capability at all — SoundCloud's public API has no notion
  /// of video, and its plugin declares exactly what it can do — was never
  /// going to answer anything but "no video" no matter which song was asked
  /// about, so offering the button was offering a question with one answer,
  /// forever, for every song from that source. `webview` is a fact about the
  /// *plugin*, known the moment it is installed, so it is checked before
  /// asking rather than after — no request made, no button shown, nothing to
  /// explain when it always says no.
  bool _couldWatch(Track track) {
    final pluginId = track.pluginId;
    if (pluginId == null) return false;
    return PluginHostContext.supportedEmbedsHere().isNotEmpty &&
        context.read<PluginManager>().declaresCapability(
              pluginId,
              SwayveCapability.webview,
            );
  }

  /// Switches between the record, the video and the lyrics.
  ///
  /// [_Stage.record] is the only one of the three that can be reached
  /// directly — a way back to it is what every other stage's own chrome
  /// offers, mirroring how [_couldWatch] and the lyrics glyph are only ever
  /// drawn from the record composition in the first place.
  Future<void> _setStage(_Stage stage, Track track) async {
    Haptics.toggle();
    if (stage == _Stage.record) {
      setState(() {
        _stage = _Stage.record;
        _videoError = null;
      });
      _dropVideo();
      return;
    }

    setState(() => _stage = stage);
    switch (stage) {
      case _Stage.video:
        await _ensureVideo(track);
      case _Stage.lyrics:
        unawaited(_ensureLyrics(track));
      case _Stage.visualizer:
      case _Stage.record:
        break;
    }
  }

  /// Resolves the video for [track] and points the stage at it.
  ///
  /// Called on entering the mode and again whenever the queue moves while it is
  /// on. Cheap to call twice: it returns immediately when the embed it already
  /// holds belongs to the song being asked about.
  Future<void> _ensureVideo(Track track) async {
    if (_videoFor == track.id && _video != null) return;
    if (_resolving) return;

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

      // The audio stops before the page starts, never after. Two things playing
      // the same song a second apart is the one outcome nobody could mistake
      // for anything but a bug.
      await context.read<PlayerController>().pause();
      if (!mounted) return;

      setState(() {
        _resolving = false;
        _videoFor = track.id;
        // Retargeted rather than rebuilt where there is already a stage up. A
        // fresh controller means a fresh platform view, and tearing a web view
        // down and standing another one up between two songs is a black flash
        // and a second of nothing.
        final held = _video;
        if (held == null) {
          _video = PluginVideoController(embed: embed);
        } else {
          held.retarget(embed);
        }
      });
    } on SwayvePluginException catch (error) {
      if (!mounted) return;
      setState(() {
        _resolving = false;
        // The plugin's own sentence. `SwayvePluginException.message` is written
        // to be read, and rewriting it here would replace something specific
        // about this service with something generic about videos.
        _videoError = error.message;
      });
    }
  }

  void _dropVideo() {
    _video?.dispose();
    _video = null;
    _videoFor = null;
  }

  /// Resolves lyrics for [track] and points the stage at them.
  ///
  /// Shaped exactly like [_ensureVideo]: called on entering the mode and
  /// again whenever the queue moves while it is on, and cheap to call twice —
  /// it returns immediately when what it already holds belongs to the song
  /// being asked about.
  Future<void> _ensureLyrics(Track track) async {
    if (_lyricsFor == track.id && _lyrics != null) return;
    if (_loadingLyrics) return;

    setState(() => _loadingLyrics = true);

    final outcome = await context.read<LyricsService>().lyricsFor(track);
    if (!mounted) return;

    setState(() {
      _loadingLyrics = false;
      _lyricsFor = track.id;
      _lyrics = outcome;
    });
  }

  /// The "not this song? pick another" override: searches Genius fresh and
  /// lets the person choose which candidate the annotations should come from.
  Future<void> _findDifferentLyricsMatch(
    BuildContext context,
    Track track,
  ) async {
    final matches = await context.read<LyricsService>().searchGeniusMatches(track);
    if (!context.mounted) return;

    if (matches.isEmpty) {
      showAppMessage(context, 'No other matches found on Genius.');
      return;
    }

    await showAdaptiveMenu(
      context,
      title: 'Choose the right song',
      message: 'Ranked by how well each one matches the song playing.',
      actions: [
        for (final match in matches)
          AdaptiveAction(
            label: match.hit.title,
            subtitle: match.hit.primaryArtistName,
            onPressed: () => _useGeniusMatch(track, match),
          ),
      ],
    );
  }

  Future<void> _useGeniusMatch(Track track, GeniusMatch match) async {
    final outcome =
        await context.read<LyricsService>().useGeniusMatch(track, match);
    if (!mounted) return;
    setState(() {
      _lyrics = outcome;
      _lyricsFor = track.id;
    });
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

    // The queue moved while the video or the lyrics were up. Asked for here
    // rather than from a listener because this is where the current song is
    // already known, and the call is a no-op unless it actually changed.
    if (_stage == _Stage.video && _videoFor != track.id) {
      unawaited(_ensureVideo(track));
    }
    if (_stage == _Stage.lyrics && _lyricsFor != track.id) {
      unawaited(_ensureLyrics(track));
    }

    // Selected rather than watched: this screen otherwise has no reason to
    // rebuild over an equaliser edit or any other `SoundController` change,
    // only over these two specific facts.
    final levelsSupported =
        context.select<SoundController, bool>((s) => s.levelsSupported);
    final ambientEnabled = context.select<SoundController, bool>(
      (s) => s.ambientVisualizerEnabled,
    );
    _syncLevelEnvelope(
      levelsSupported &&
          (_stage == _Stage.visualizer ||
              (_stage == _Stage.record && ambientEnabled)),
    );

    if (_stage == _Stage.visualizer) {
      return VisualizerStage(
        track: track,
        onBackToRecord: () => _setStage(_Stage.record, track),
        onClose: () => Navigator.of(context).maybePop(),
      );
    }

    // Watching is its own composition rather than this one with the record
    // swapped out. See `watch_stage.dart` — a video is the only thing on screen
    // worth looking at, and every mark drawn beside it competes with it.
    final watching = _video;
    if (_stage == _Stage.video && watching != null) {
      return WatchStage(
        controller: watching,
        track: track,
        resolving: _resolving,
        error: _videoError,
        onBackToRecord: () => _setStage(_Stage.record, track),
        onClose: () => Navigator.of(context).maybePop(),
        onNext: player.next,
        onPrevious: player.previous,
      );
    }

    // Reading along is the same full takeover as watching, for the same
    // reason — see `lyrics_stage.dart`. Shown immediately rather than only
    // once the lookup lands, because [LyricsStage] owns its own loading state.
    if (_stage == _Stage.lyrics) {
      return LyricsStage(
        track: track,
        outcome: _lyricsFor == track.id ? _lyrics : null,
        loading: _loadingLyrics || _lyricsFor != track.id,
        player: player,
        onBackToRecord: () => _setStage(_Stage.record, track),
        onClose: () => Navigator.of(context).maybePop(),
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
    // Two different questions depending on the window's shape. A
    // portrait-or-square window earns the spread by being wide *and* tall
    // enough — [_wideFloor]'s job, unchanged. A landscape one earns it just
    // by being landscape and not absurdly narrow: [Breakpoint.medium] is
    // documented as starting exactly where "a large phone in landscape"
    // does, and every real phone turned sideways clears [_landscapeFloor]
    // comfortably. [_WidePoster] is what actually keeps the result legible
    // at a phone's tighter landscape height — see its own `compact` switch.
    final landscape = media.width > media.height;
    final wide = landscape
        ? breakpoint.isAtLeastMedium && media.width >= NowPlayingScreen._landscapeFloor
        : breakpoint.isAtLeastExpanded && media.height >= NowPlayingScreen._wideFloor;
    final column = wide
        ? math.min(media.width, Layout.maxContentWidth(breakpoint))
        : math.min(media.width, NowPlayingScreen._column);

    return PosterScaffold(
      artworkPath: track.artworkPath,
      seed: track.albumKey,
      background: PosterBackground.environment,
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
                onWatch: _couldWatch(track)
                    ? () => _setStage(_Stage.video, track)
                    : null,
                watching: _stage == _Stage.video,
                resolving: _resolving,
                // Unlike watching, lyrics carry their own consent prompt —
                // see `lyrics_stage.dart` — so the glyph is offered for every
                // song rather than only where a plugin has already said yes.
                onLyrics: () => _setStage(_Stage.lyrics, track),
                // Null wherever the native level tap hasn't been ported —
                // see `SoundController.levelsSupported`'s doc comment — same
                // "no button that would only ever say no" reasoning as
                // [_couldWatch].
                onVisualizer: levelsSupported
                    ? () => _setStage(_Stage.visualizer, track)
                    : null,
              ),
              Expanded(
                child: wide
                    ? _WidePoster(
                        player: player,
                        track: track,
                        gutter: gutter,
                        width: media.width,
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
            subtitle: album.displayName,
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
        if (track.sourceUrl case final String url)
          AdaptiveAction(
            label: 'Copy link',
            subtitle: 'Copies the song\'s page on the service it came from',
            icon: Icons.link_rounded,
            onPressed: () => _copyLink(context, url),
          ),
        // Only offered once a lookup has actually happened — before that
        // there is nothing yet to override.
        if (_lyrics != null)
          AdaptiveAction(
            label: 'Find different lyrics match',
            subtitle: 'Choose a different song\'s annotations on Genius',
            icon: Icons.lyrics_outlined,
            onPressed: () => _findDifferentLyricsMatch(context, track),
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

  Future<void> _copyLink(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    showAppMessage(context, 'Copied.');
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
  });

  final PlayerController player;
  final Track track;
  final double gutter;
  final double column;
  final double disc;

  /// The screen width, which is what the type ramp is tuned against — not the
  /// column, or a phone in a tablet-sized window would get tablet type.
  final double width;

  /// How tall the system volume slider is drawn.
  ///
  /// Stated here rather than left to [VolumeSlider]'s own default because the
  /// [Frontmost] wrapper around it has to reserve the same number, and two
  /// places quietly agreeing on 32 is how a hole opens in the page the first
  /// time one of them changes.
  static const double _volume = 32;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpace.md),
        _RecordCarousel(player: player, size: disc),
        const Spacer(flex: 4),
        Padding(
          // No right gutter: the title is allowed to reach the edge of the
          // page and be cropped by it.
          padding: EdgeInsets.only(left: gutter),
          child: _Headline(track: track, width: width),
        ),
        const Spacer(flex: 3),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _SeekLine(player: player, width: column - gutter * 2),
        ),
        const SizedBox(height: AppSpace.xl),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const _Transport(),
        ),
        // The distance from the transport to the footer, which is one span
        // whether or not there is a system volume control to spend it on.
        //
        // iOS puts the slider inside that span; everywhere else the span is
        // simply empty. Stated this way round because the alternative — a
        // fixed gap under the transport plus a fixed gap under the slider —
        // is what left the marginalia sitting [AppSpace.sm] under 76 points
        // of play button on every platform [VolumeSlider] draws nothing on,
        // which reads as the footer having fallen into the transport rather
        // than as a step down from it.
        if (Platform.isIOS) ...[
          const SizedBox(height: AppSpace.md),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            // Wrapped, and this is the fix for the one bug on this screen that
            // no amount of Flutter-side ordering could have reached:
            // [VolumeSlider] is an `MPVolumeView` behind a `UiKitView`, so it
            // is a real UIKit view rather than something Flutter paints, and
            // an action sheet raised from the masthead's overflow was landing
            // *under* it — a tinted track and a white thumb sitting across the
            // sheet's own rows. See [Frontmost] for why that happens and why
            // unmounting is the only thing that answers it. The overflow menu,
            // the queue sheet, the sleep timer and every dialog all present a
            // route above this one, so all of them are covered by the one
            // wrapper rather than each needing to say so.
            child: Frontmost(
              height: _volume,
              child: VolumeSlider(
                color: PosterSurface.inkOf(context),
                height: _volume,
              ),
            ),
          ),
          const SizedBox(height: AppSpace.md),
        ] else
          const SizedBox(height: AppSpace.lg),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _Marginalia(player: player, track: track),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const _PlaybackError(),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const QueueEndDig(),
        ),
        const SizedBox(height: AppSpace.md),
      ],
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
  });

  final PlayerController player;
  final Track track;
  final double gutter;

  /// The screen width, which is what the type ramp is tuned against — see the
  /// same field on [_Poster].
  final double width;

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

        // Below this the column on the right stops being asked to fit a
        // two-line title, a full-size gap between every element and the
        // marginalia all at once — the same roughly-370-usable-points an
        // iPhone 15/16 Pro Max in landscape actually has, per [_wideFloor]'s
        // history with this exact number. A tighter title, tighter gaps,
        // still every element present. Not a second composition — the same
        // one, compressed, the way [AppType.heroFor] already compresses type
        // for a narrow phone rather than switching to a different face.
        final compact = constraints.maxHeight < 480;
        final headlineGap = compact ? AppSpace.sm : AppSpace.lg;
        final transportGap = compact ? AppSpace.md : AppSpace.xl;

        // The same scroll treatment the compact composition has, and for the
        // same reason: the parts of this spread that can grow — type scaled
        // to 1.3×, the failure line appearing — grow downward, and a window
        // that was tall enough for the composition without them is not tall
        // enough with them. Unlike a page of text this will not usually
        // scroll at all; the minimum height keeps the spread vertically
        // centred exactly as it was whenever it fits, and the scroll exists
        // only for when it does not — landscape's own tight fit included,
        // now that [compact] is what keeps that the exception rather than
        // the rule.
        return SingleChildScrollView(
          // Non-null only inside an iOS sheet, where it makes the
          // drag-to-dismiss gesture defer to the content's own scroll.
          controller: SheetScrollController.maybeOf(context),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // Wrapped in its own box rather than passed straight
                    // through: [_Record] sizes an [OverflowBox] to run off the
                    // right edge of a page, and a `Row` gives a non-flexible
                    // child unbounded width to do that against. There is no
                    // page edge here — the text column is where that width
                    // would go instead — so the record gets a box exactly its
                    // own size and nothing to overflow into.
                    SizedBox(
                      width: disc,
                      // No carousel here, on a phone in landscape same as on
                      // a desktop: the record sits in a fixed-size box with
                      // nothing to overflow into, which is what a page view
                      // needs to bleed a neighbouring disc into — see
                      // [_RecordCarousel]'s own `OverflowBox`. The transport's
                      // skip buttons are still the shorter route to the next
                      // song here either way.
                      child: _Record(
                        track: track,
                        size: disc,
                        spinning: player.isPlaying,
                        hero: true,
                        ambient: true,
                      ),
                    ),
                    const SizedBox(width: _discSpan),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Headline(track: track, width: width, compact: compact),
                          SizedBox(height: headlineGap),
                          _SeekLine(player: player, width: infoWidth),
                          SizedBox(height: transportGap),
                          const _Transport(),
                          const SizedBox(height: AppSpace.sm),
                          _Marginalia(player: player, track: track),
                          const _PlaybackError(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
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
    required this.onLyrics,
    required this.onVisualizer,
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

  /// Switches to the lyrics view. Unlike [onWatch] this is never null while a
  /// song is playing — the consent prompt for the Genius half lives inside
  /// the stage itself, so there is no fact about the plugin to check before
  /// offering it, and LRCLIB alone is always worth a look.
  final VoidCallback onLyrics;

  /// Switches to the visualiser stage. Null on a platform whose native level
  /// tap hasn't been ported yet — see [onWatch]'s doc comment for the same
  /// reasoning applied to a different capability.
  final VoidCallback? onVisualizer;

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
            icon: Icons.lyrics_rounded,
            semanticLabel: 'Show lyrics',
            iconSize: 22,
            quiet: true,
            onPressed: onLyrics,
          ),
          if (onVisualizer != null)
            _Glyph(
              icon: Icons.graphic_eq_rounded,
              semanticLabel: 'Show visualizer',
              iconSize: 22,
              quiet: true,
              onPressed: onVisualizer,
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
/// Centred rather than left-anchored-and-bleeding, which is how this used to
/// sit before the poster's background gained an environment of its own: a
/// disc big enough to overflow the page read as an object photographed on
/// blank paper, and blank paper is exactly what the flat field behind it no
/// longer is. Centred is also just what "the largest thing on the screen" asks
/// for once there is real depth behind it instead of a wall to crop against.
///
/// The [Hero] stays on the square cover inside the label, not on the disc: the
/// mini player's artwork is a square, so a square is what has to fly. The
/// circular crop is applied by an ancestor of the hero, which means the flight
/// itself is still cover-to-cover.
///
/// One record, drawn.
class _Record extends StatelessWidget {
  const _Record({
    required this.track,
    required this.size,
    required this.spinning,
    required this.hero,
    this.ambient = false,
  });

  final Track track;
  final double size;
  final bool spinning;

  /// Whether this is the copy the mini player flies to and from. Only the song
  /// actually playing may claim it: two widgets sharing one hero tag is an
  /// error, and the pages either side of the current one are the same kind of
  /// object drawn for a different song.
  final bool hero;

  /// Whether this is the record actually playing, and so the one allowed to
  /// read live levels. The carousel builds every page in the queue, current
  /// or not, and only one of them should ever be subscribed to
  /// [LevelEnvelope] — the others are motionless stand-ins a thumb is
  /// dragging past.
  final bool ambient;

  /// Live loudness for this record, or a constant zero for every page that
  /// isn't [ambient] — see [VinylDisc.level].
  ///
  /// Selected twice rather than watched once: a listener with the ambient
  /// setting off should not pay for a `LevelEnvelope` subscription this
  /// widget would then ignore, so [SoundController.ambientVisualizerEnabled]
  /// is read first and [LevelEnvelope] only reached when it says yes.
  double _level(BuildContext context) {
    if (!ambient) return 0;
    final enabled = context.select<SoundController, bool>(
      (s) => s.ambientVisualizerEnabled,
    );
    if (!enabled) return 0;
    return context.select<LevelEnvelope, double>((e) => e.overall);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: size,
      // The disc is wider than the column it sits in on a phone, so it is laid
      // out at its own size and centred; whatever doesn't fit is cropped
      // evenly at the page edge on either side rather than only on the right.
      child: OverflowBox(
        alignment: Alignment.center,
        maxWidth: double.infinity,
        child: VinylDisc(
          size: size,
          label: track.album,
          artworkPath: track.artworkPath,
          spinning: spinning,
          heroTag: hero ? 'now-playing-artwork' : null,
          level: _level(context),
        ),
      ),
    );
  }
}

/// The queue, as records you can push along with a thumb.
///
/// ## Why this replaced a flick
///
/// There was a gesture here before and it was the right idea drawn the wrong
/// way: a horizontal fling, measured at the moment it ended, that cut straight
/// to the next song. Nothing moved under the finger, so there was no way to
/// tell whether the app had noticed until it was over, no way to change your
/// mind halfway, and no relationship between how far you pushed and what
/// happened. A gesture with no feedback is a shortcut somebody has to be told
/// about rather than a control they can find.
///
/// A record now follows the thumb, and letting go is what decides. Pull it a
/// little and it settles back; pull it past halfway, or throw it, and the next
/// one arrives. That also answers "which direction is which" without anybody
/// having to be told: you get the record you dragged towards, because you can
/// see it coming.
///
/// The same movement is what the queue advancing on its own uses, so a song
/// ending slides to the next rather than replacing it — one behaviour, whether
/// a thumb or the end of a song caused it.
class _RecordCarousel extends StatefulWidget {
  const _RecordCarousel({
    required this.player,
    required this.size,
  });

  final PlayerController player;
  final double size;

  @override
  State<_RecordCarousel> createState() => _RecordCarouselState();
}

class _RecordCarouselState extends State<_RecordCarousel> {
  PageController? _pages;

  /// The queue these pages were built for, so a new one rebuilds the controller
  /// rather than leaving it pointing at a position in a list that is gone.
  List<Track>? _pagesFor;

  /// True while this is the thing that moved the queue, so the correction below
  /// does not fight the animation it just asked for.
  bool _drivingPlayer = false;

  @override
  void dispose() {
    _pages?.dispose();
    super.dispose();
  }

  /// Hands a superseded controller back once the frame that replaced it has
  /// been laid out. See the call site in [build] for why it cannot be
  /// immediate.
  ///
  /// Unconditional: by the time the callback runs the controller has no
  /// viewport left to be attached to whether or not this state is still
  /// mounted, and skipping it on an unmounted state would leak the one case —
  /// a queue changing in the same frame the screen closes — that has two
  /// controllers to give back rather than one.
  static void _retire(PageController? controller) {
    if (controller == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  }

  /// Brings the pages back to whatever the player is playing.
  ///
  /// Called from `build`, which is what makes an advance the queue made on its
  /// own — a song ending, the mini player's next button, a phone's lock screen
  /// — arrive as the same slide a thumb would have produced.
  void _followPlayer(int index) {
    final pages = _pages;
    if (pages == null || !pages.hasClients) return;
    if (_drivingPlayer) return;
    final showing = (pages.page ?? pages.initialPage.toDouble()).round();
    if (showing == index) return;

    // Only ever animated one step. A jump from the queue sheet to the fortieth
    // song is not a movement anybody's eye can follow, and racing forty pages
    // past somebody is worse than arriving.
    if ((showing - index).abs() > 1) {
      pages.jumpToPage(index);
      return;
    }

    // Under reduce motion [AppMotion.of] collapses to zero, and a zero-length
    // `animateToPage` is not the cut it looks like: `DrivenScrollActivity`
    // requires a positive duration and asserts on anything else, so the one
    // setting that is meant to make this quieter is the one that breaks it.
    // The jump is what "no animation" means for a scroll position anyway —
    // the same answer `lyrics_line_list.dart` already gives for its own
    // auto-follow.
    final duration = AppMotion.of(context, AppMotion.standard);
    if (duration == Duration.zero) {
      pages.jumpToPage(index);
      return;
    }
    unawaited(
      pages.animateToPage(index, duration: duration, curve: AppMotion.curve),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Watched rather than read: this widget is *about* which song is playing,
    // so the two facts it draws are the two it subscribes to.
    final queue = context.select<PlayerController, List<Track>>(
      (p) => p.queue,
    );
    final index = context.select<PlayerController, int>((p) => p.index);
    final playing = context.select<PlayerController, bool>((p) => p.isPlaying);

    if (queue.isEmpty) return SizedBox(height: widget.size);

    if (!identical(_pagesFor, queue)) {
      _pagesFor = queue;
      // Retired after this frame rather than during it. The `PageView` below
      // is still the one built last time until this build is mounted, and it
      // is still attached to the outgoing controller — so disposing it here
      // leaves a live `ScrollPosition` holding a `ChangeNotifier` that has
      // already been torn down, and the next scroll notification it sends
      // raises "A ScrollController was used after being disposed" from inside
      // the framework. A post-frame callback hands it back at the first moment
      // nothing is attached to it any more.
      _retire(_pages);
      _pages = PageController(initialPage: index.clamp(0, queue.length - 1));
    } else {
      // After this frame, not during it: `animateToPage` drives the controller,
      // and a controller cannot be driven from inside the build it is being
      // laid out by.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _followPlayer(index.clamp(0, queue.length - 1));
      });
    }

    return SizedBox(
      height: widget.size,
      child: PageView.builder(
        controller: _pages,
        itemCount: queue.length,
        // Clipped, which is the default and is deliberate. The record runs off
        // both edges of the column it sits in, and the page view's own
        // viewport is the same box the composition has always cropped
        // against, so keeping the clip keeps it identical at rest. Turning it
        // off would let a *neighbouring* page's overflow reach into view from
        // either side, which is a record hanging in the margin of the one
        // being played.
        onPageChanged: (page) async {
          if (page == widget.player.index) return;
          Haptics.tap();
          _drivingPlayer = true;
          try {
            await widget.player.jumpTo(page);
          } finally {
            _drivingPlayer = false;
          }
        },
        itemBuilder: (context, page) => _Record(
          track: queue[page],
          size: widget.size,
          // Only the record actually making sound turns. The two either side
          // are built by the page view before they are reached, and a stack
          // of spinning discs off screen is three tickers for one song.
          spinning: playing && page == index,
          hero: page == index,
          ambient: page == index,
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
  const _Headline({required this.track, required this.width, this.compact = false});

  final Track track;
  final double width;

  /// True only inside [_WidePoster]'s own short-landscape squeeze. One line
  /// instead of two recovers real height in the one place that's short on
  /// it; the phone composition's own page has room to spare and never sets
  /// this.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The line and the gap under it together, or neither. An untagged file
        // has no artist, and an empty string is not nothing on a page: it is a
        // full line of utility type plus [AppSpace.xs], holding the title down
        // and opening a band of blank above it that reads as a missing element
        // rather than as air. Most of a person's own music is untagged, so this
        // is the common case rather than the edge one.
        if (track.artist.isNotEmpty) ...[
          Text(
            track.artist.toUpperCase(),
            style: AppType.utility.copyWith(color: ink),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        // Not wrapped in a `Semantics(header: true)` any more, and that is a
        // real trade rather than an oversight. [TranslatableText] carries its
        // own node — it is a button when the title is in a script this device
        // can offer to translate — and a header annotation around a button
        // would either swallow the action (an excluded parent takes its
        // children's actions with it, as `_ShelfTitle` on Home explains at
        // length) or leave a reader with two nodes for one line. Being able to
        // read the name won out over its being announced as a heading; the
        // artist above it and the transport below are unchanged.
        TranslatableText(
          track.title,
          translation: track.alternates.translatedTitle,
          style: AppType.heroFor(width).copyWith(color: ink),
          maxLines: compact ? 1 : 2,
          overflow: TextOverflow.clip,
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
  /// Selected on the name rather than watched for the controller, and the
  /// difference is the whole poster. A `watch` here subscribed everything this
  /// label is drawn inside to every notification the controller makes — a sync
  /// makes several a second — to re-derive one string that is the same string
  /// each time. Worse than the rebuild is what produced it: `libraryFor`
  /// composes a whole `MusicLibrary`, and for a library that has not yet said
  /// how big it is that composition counts the entire track table.
  ///
  /// Selecting the string keeps the one cheap fact and drops the rest: the
  /// composition still runs when the controller notifies, and nothing above it
  /// redraws unless the name it produced actually changed.
  String _sourceLabel(BuildContext context, Track track) {
    if (!context.read<AppRole>().isMobile) return Availability.streaming;
    return context.select<MobileController, String>(
      (mobile) => mobile.libraryFor(track)?.name ?? Availability.streaming,
    );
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

  /// The line at rest, and the line with a finger on it.
  ///
  /// There is no thumb to grab here and nothing under the touch to compress,
  /// so without this a scrub begins with nothing on screen acknowledging it:
  /// the fill only starts moving once the finger does, which means the first
  /// thing that confirms the gesture was recognised is the song already
  /// having moved. Thickening under the touch is the confirmation, and it
  /// arrives on contact rather than on travel.
  ///
  /// Six is as far as it goes deliberately. It is a line being held, not a
  /// slider track appearing — a trough with a thumb in it is the stock
  /// component this whole control exists instead of, and the poster has no
  /// register for one.
  static const double _line = 2;
  static const double _lineHeld = 6;

  double _fractionAt(double dx) =>
      widget.width <= 0 ? 0 : (dx / widget.width).clamp(0.0, 1.0);

  void _seekTo(double fraction, Duration duration) {
    final target = Duration(
      milliseconds: (duration.inMilliseconds * fraction).round(),
    );
    _held.hold(target.inMilliseconds.toDouble());
    Haptics.tap();
    widget.player.seek(target);
  }

  void _nudge(Duration by, Duration position, Duration duration) {
    widget.player.seek(_nudged(by, position, duration));
  }

  /// Where a ten-second step from [position] would land, clamped to the song.
  Duration _nudged(Duration by, Duration position, Duration duration) {
    final target = position + by;
    if (target < Duration.zero) return Duration.zero;
    if (target > duration) return duration;
    return target;
  }

  /// The same, spoken the way the current position is.
  String _nudgedLabel(Duration by, Duration position, Duration duration) =>
      '${formatDuration(_nudged(by, position, duration))} '
      'of ${formatDuration(duration)}';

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
        final held = _dragFraction != null;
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
              // Where the two actions below would land, which the framework
              // requires of anything offering them: a node that can be
              // increased and states a value has to state the value it would
              // increase *to*, or neither. Without these it asserts the moment
              // semantics are built — under a screen reader, or in any test
              // that pumps this screen — which is exactly the audience the
              // node exists for.
              increasedValue: totalMs <= 0
                  ? null
                  : _nudgedLabel(const Duration(seconds: 10), position, duration),
              decreasedValue: totalMs <= 0
                  ? null
                  : _nudgedLabel(const Duration(seconds: -10), position, duration),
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
                // On the way *up*, not on the way down. A drag that begins
                // anywhere on this line starts with a touch, and seeking on
                // that touch meant the song jumped to wherever the finger
                // happened to land before it had moved a pixel — so a scrub
                // could not be started from anywhere except the position the
                // song was already at. The gesture arena settles this for
                // free: a horizontal drag that wins rejects the tap, so
                // `onTapUp` fires only for a touch that never became a drag,
                // which is exactly the gesture that means "go here".
                onTapUp: totalMs <= 0
                    ? null
                    : (details) => _seekTo(
                          _fractionAt(details.localPosition.dx),
                          duration,
                        ),
                onHorizontalDragStart: totalMs <= 0
                    ? null
                    : (details) {
                        // The one confirmation available at the moment the
                        // gesture is recognised — the line thickens on the
                        // same frame, and neither of those waits for the
                        // audio engine to answer.
                        Haptics.tap();
                        setState(
                          () => _dragFraction =
                              _fractionAt(details.localPosition.dx),
                        );
                      },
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
                    child: AnimatedContainer(
                      // [AppMotion.instant]: the growth is press feedback, and
                      // feedback that can be watched arriving is feedback that
                      // arrived late. Reduce motion collapses it to a cut,
                      // which is the right behaviour rather than a special
                      // case — the line is still thick while held, it simply
                      // gets there without the ramp.
                      duration: AppMotion.of(context, AppMotion.instant),
                      curve: AppMotion.curve,
                      height: held ? _lineHeld : _line,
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
                // Two figures, two jobs. The elapsed one is the answer to
                // "where am I", and while a drag is in flight it is the
                // number being changed; the one on the right is context for
                // it. Setting them both at full ink made a pair, and a pair
                // is read as two equal facts — [PosterPalette.inkSoft] is
                // measured against the body-text floor on this record's own
                // field, so stepping the second one back costs nothing in
                // legibility and buys the first one an emphasis it was doing
                // without.
                Text(elapsed, style: AppType.monoSmall.copyWith(color: ink)),
                Text(
                  left,
                  style: AppType.monoSmall
                      .copyWith(color: PosterSurface.inkSoftOf(context)),
                ),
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

/// The footer: the like, the queue and the system output route on the left,
/// the sleep timer on the right — and, once one is running, how long is left
/// on it.
///
/// Set at the foot of the page as marginalia, small enough that the transport
/// above it is unambiguously the thing you reach for.
///
/// ## Why these are bare glyphs and not capsules
///
/// Both clusters used to sit inside a [GlassSurface] chip, tinted a few
/// percent off the field so that a translucent capsule would be visible
/// against an opaque background at all. That tint is the tell. Glass is a
/// material for letting something show through, and on a poster there is
/// nothing behind these controls but one flat colour — so the capsule was a
/// shape drawn to look like a material rather than a material doing a job,
/// and the tint was the cost of admitting it. [_Transport] states the rule
/// this footer had quietly stopped keeping: the page has no fills and no
/// boxes, and a control on it "stays part of the poster rather than sitting
/// on its own little surface".
///
/// Nothing is lost by taking them off. The two clusters are still two
/// clusters — one at each end of a row, in the stepped-back ink, under a
/// transport set at three times their scale — because that is what was
/// grouping them in the first place. The capsules were drawing a boundary
/// round a group the composition had already made.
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

  /// How big the system output-route glyph is drawn — the same number twice,
  /// for the same reason [_Poster._volume] is stated rather than defaulted:
  /// the [Frontmost] around it reserves this, and the two must not drift.
  static const double _routeGlyph = 22;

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
        // The second native view on this page, wrapped for the same reason as
        // the volume slider above it: `AVRoutePickerView` is a `UiKitView`
        // too, and it sits in the footer — which is the band of the screen an
        // action sheet's own rows land on.
        //
        // Behind a platform check as well as inside [Frontmost], which reads
        // as one guard too many and is not. [Frontmost] passes its child
        // straight through off iOS, and off iOS that child is
        // [OutputRouteButton]'s own empty box — so the row was reserving a gap
        // beside a control that renders nothing on every platform but one.
        // Centred in a target of its own, because the glyphs either side of it
        // are 22 points inside 44 and a bare 22-point native view set against
        // them is a control half the size of its neighbours.
        if (Platform.isIOS)
          const SizedBox(
            width: AppSizes.minTouchTarget,
            height: AppSizes.minTouchTarget,
            child: Center(
              child: Frontmost(
                width: _routeGlyph,
                height: _routeGlyph,
                child: OutputRouteButton(size: _routeGlyph),
              ),
            ),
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
///
/// The headline is chosen from [PlayerController.lastFailure] rather than being
/// a constant, because the constant was telling one of the two cases something
/// untrue. "None of this is on this device, and the libraries holding it are
/// not connected" is not a failure — nothing broke, nothing is corrupt, and the
/// thing to do about it is obvious once it is named correctly — and printing
/// PLAYBACK FAILED over it turns a solvable situation into an alarm. The two
/// headlines are the whole distinction the person needs: we could not *get* it,
/// or we could not *play* it.
class _PlaybackError extends StatelessWidget {
  const _PlaybackError();

  @override
  Widget build(BuildContext context) {
    // The engine's own failures only. A video that would not open is reported
    // on the stage that was asked for it — see `watch_stage.dart` — rather than
    // here, because by the time somebody is back on the record they have
    // already left the thing that failed.
    final message =
        context.select<PlayerController, String?>((p) => p.lastError);
    if (message == null) return const SizedBox.shrink();

    final kind = context
        .select<PlayerController, PlaybackFailure?>((p) => p.lastFailure);
    final headline = switch (kind) {
      PlaybackFailure.unreachable => 'COULD NOT REACH IT',
      _ => 'PLAYBACK FAILED',
    };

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
            headline,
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
