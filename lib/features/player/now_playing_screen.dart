import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show
        SwayveCapability,
        SwayvePlayableSource,
        SwayvePluginException,
        SwayveVisual,
        SwayveVisualKind;

import '../../app/router.dart';
import '../../core/audio/level_envelope.dart';
import '../../core/database/app_database.dart';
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
import 'motion_backdrop.dart';
import 'queue_end_dig.dart';
import 'queue_sheet.dart';
import 'seek_hold.dart';
import 'sleep_timer_sheet.dart';
import 'video_view.dart';
import 'visualizer_stage.dart';
import 'visual_stage.dart';
import 'watch_stage.dart';

/// The full-screen player, set as a poster.
///
/// The whole screen is a [PosterEnvironment]: a heavily blurred pass of the
/// record's own cover, a gradient scrim deepening to one flat field in the
/// record's colour, edge to edge and behind the status bar, with every mark
/// on it drawn in that field's ink. The blur and gradient only ever occupy
/// headroom above the composition below — everything meant to be read sits
/// on the flat field the scrim settles into, which is where [PosterField]'s
/// own legibility guarantee still applies unchanged.
///
/// ## One composition, not a gallery of controls
///
/// The dominant idea is **this song owns the screen**. Six bands, stacked, at
/// one rhythm ([PlayerRhythm]): a grabber, the cover, the identity, the
/// progress line, the transport, the volume, the three secondary actions.
/// Everything that is not one of those is reached from the `•••` on the
/// identity band.
///
/// That is a subtraction from what stood here, and the subtractions are the
/// design. There was a running head across the top carrying five controls —
/// close, video, lyrics, visualiser, overflow — a five-button transport, and a
/// four-button footer, which is thirteen affordances arranged in three rows
/// that each looked like the primary one. The page read as an inventory of
/// what the player could do rather than as a page about a song. What went:
///
/// * **The running head, entirely.** The grabber is the only page-level
///   control, and it closes on a tap — see [_Grabber] for why that is the
///   accessible answer as well as the quiet one. Video and the visualiser
///   moved into the overflow, which is where a change of view belongs once
///   there is no toolbar for it to live on.
/// * **The vinyl disc.** The cover is a square, drawn once, in one plane. The
///   record-as-an-object idea was a second shape competing with the artwork it
///   was carrying, and the environment behind it already does that expressive
///   work — a disc read as an object photographed on blank paper, and there
///   has been no blank paper here since the environment arrived.
/// * **Shuffle and repeat, out of the transport.** They were two glyphs about
///   the *queue* sitting inside the cluster that plays *this song*, and the
///   queue sheet has carried both for as long as it has existed. Three
///   controls left: previous, play, next.
/// * **The sleep timer, out of the footer.** Into the overflow, where the row
///   already states how long is left. A running timer still says so on the
///   page — in the slot between the two figures under the progress line, which
///   is the one place on this screen for a fact that is true right now.
///
/// What did not go is the voice. The title is still set in editorial weight at
/// a size no ordinary page would use, the field is still the record's own
/// colour, and every mark on it is still flat ink with no fills and no boxes.
/// Everything around the title simply stopped competing with it: the artist
/// steps down to row weight, the source line and the figures step down again to
/// the small uppercase and mono voices, and no control below the transport is
/// drawn in anything but the stepped-back ink.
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

  /// Everything under the cover — the identity band, the progress line and its
  /// figures, the transport, the volume slider, the row of actions, and the
  /// [PlayerRhythm] steps between them.
  ///
  /// A measured constant rather than a fraction of the screen, because it is
  /// type and touch targets and neither of those scales with the display. It
  /// adds up, on a phone at ordinary text scale, as:
  ///
  /// ```text
  ///  32  artworkToIdentity
  ///  60  title, titleToArtist, artist
  ///  24  identityToProgress
  ///  65  the line's touch target, lineToFigures, the figures
  ///  24  progressToTransport
  ///  56  the play button
  ///  24  transportToVolume
  ///  32  the system volume slider          (iOS only — see [_Poster.volumeBand])
  ///  24  volumeToActions
  ///  44  the three secondary actions
  ///  16  belowActions
  /// ```
  ///
  /// It is a reservation and not a promise. Two things below it can grow —
  /// type at 1.3× scale, and the failure line appearing — and both grow
  /// downward into the scroll view the composition already sits in, rather
  /// than squeezing anything above them.
  ///
  /// This replaced a floor/ceiling pair, and the pair is worth recording
  /// because it was a symptom rather than a design. Under the old stack the
  /// distance from the title to the progress line was two [Flexible] spans, so
  /// every pixel of difference between an iPhone SE and a Pro Max landed in a
  /// void between two bands — and the ceiling existed to stop the *record*
  /// absorbing that difference instead, which would have been "make the
  /// largest thing bigger to fill the space". With the spans gone there is
  /// nothing left to tune: the bands are fixed, the cover takes whatever
  /// height is left between this reservation and [HeroArtwork.disc]'s own
  /// clamp, and a taller phone reads as a larger cover up to that ceiling and
  /// as air above and below the composition after it.
  static const double _belowTheArtwork = 400;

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
enum _Stage { record, video, visual, lyrics, visualizer }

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

  PluginVideoController? _visual;
  String? _visualFor;
  bool _resolvingVisual = false;
  String? _visualError;

  /// The moving cover playing behind the record, when this song has one.
  ///
  /// Not a stage, which is the whole point of it. [_Stage] is a set of pages
  /// somebody chooses between; this is a layer that arrives on its own and is
  /// composed *into* the record page, so it does not appear in that enum and
  /// cannot be reached by [_setStage]. See `motion_backdrop.dart` for why a
  /// [SwayveVisualKind.motionArtwork] belongs here and a
  /// [SwayveVisualKind.video] belongs on the full-screen stage.
  SwayveVisual? _ambient;

  /// Which song [_ambient] is for — the same guard [_videoFor] gives [_video],
  /// and it does the same job here: the queue running on must not leave one
  /// record's scenery playing behind another's cover.
  ///
  /// Also set *before* a lookup rather than after it, which is what stops a
  /// build from starting a second lookup for a song a first one is already
  /// out asking about. A track with no visual at all therefore costs exactly
  /// one round trip per skip rather than one per frame.
  String? _ambientFor;

  /// The song somebody explicitly asked to see a moving cover for from the
  /// overflow menu, when the setting that would have fetched one is off.
  ///
  /// A row that resolves a canvas and then declines to draw it because a
  /// preference says not to is a row that does nothing, and a preference is
  /// not a refusal — the switch says "fetch these on your own", and reaching
  /// past it by name is a different act. So a tap wins for the song it was
  /// made on, and the next song goes back to whatever the setting says.
  String? _ambientAskedFor;

  /// What the last completed lyrics lookup answered.
  LyricsOutcome? _lyrics;

  /// Which song [_lyrics] holds, so a skip is noticed — the same guard
  /// [_videoFor] gives [_video].
  String? _lyricsFor;

  bool _loadingLyrics = false;

  /// Whether this screen currently holds a [LevelEnvelope] activation — see
  /// [_syncLevelEnvelope]. Tracked so a stage switch only calls
  /// `activate`/`deactivate` on an actual transition rather than once per
  /// build.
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
  /// happens *only* for people who had been in the visualiser.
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
    _visual?.dispose();
    super.dispose();
  }

  /// Keeps the native level tap running for exactly as long as this screen has
  /// something on it that reads it, which is now the full-screen visualiser
  /// and nothing else.
  ///
  /// It used to be two things. The record stage held an activation too,
  /// because the vinyl disc breathed with the music when the ambient setting
  /// was on — and that disc was the entire audience for it. Taking the disc
  /// out took the audience with it, and metering that nobody reads is a native
  /// tap, a stream and a smoothing pass per frame producing a number thrown
  /// away: the sort of cost that shows up as heat and battery rather than as
  /// anything on screen. The alternative considered was to give the reaction a
  /// new home in the environment behind the composition, and it was declined
  /// on cost — [PosterEnvironment] is a heavy blur of the cover, and driving
  /// its scrim off a level reading means re-rasterising that blur every frame
  /// for a background whose whole job is to be looked *through*.
  ///
  /// So the record stage asks for nothing, and reaching the visualiser is its
  /// own opt-in.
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
  /// the visualiser stage watches the whole of it. Both moments this is called
  /// from are moments when notifying synchronously is not allowed:
  ///
  /// * From `build`, by way of [_syncLevelEnvelope], when the stage moves off
  ///   the visualiser back onto the record. A notification raised there
  ///   reaches the provider element *above* this screen and marks it dirty in
  ///   the middle of the build it is an ancestor of, which the framework
  ///   refuses as "setState() or markNeedsBuild() called during build".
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
  /// had been in the visualiser, which is what makes this kind of fault so
  /// hard to place from a report.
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

  /// Switches between the record, the lyrics and the visualiser.
  ///
  /// [_Stage.record] is the only one that can be reached directly — a way back
  /// to it is what every other stage's own chrome offers, mirroring how the
  /// overflow menu that leads to the others is only ever drawn from the record
  /// composition in the first place.
  ///
  /// [_Stage.video] is not reached through here; see [_watch] for why the video
  /// is the one stage that has to resolve before it is entered.
  Future<void> _setStage(_Stage stage, Track track) async {
    Haptics.toggle();
    if (stage == _Stage.record) {
      setState(() {
        _stage = _Stage.record;
        _videoError = null;
      });
      _dropVideo();
      _dropVisual();
      return;
    }

    if (stage != _Stage.visual) _dropVisual();
    setState(() => _stage = stage);
    switch (stage) {
      case _Stage.lyrics:
        unawaited(_ensureLyrics(track));
      case _Stage.video:
      case _Stage.visual:
      case _Stage.visualizer:
      case _Stage.record:
        break;
    }
  }

  bool _couldShowVisuals() =>
      PluginHostContext.supportedEmbedsHere().isNotEmpty &&
      context.read<PluginCatalog>().canFetchVisuals;

  /// Whether a moving cover should be fetched for whatever is playing, without
  /// anybody having asked for this one in particular.
  ///
  /// Four questions, cheapest first, and each of them is a fact about the
  /// device or the install rather than about the song:
  ///
  /// * **Can this platform play one.** `video_player` covers Android and iOS,
  ///   which is the same answer `PluginHostContext.supportedEmbedsHere()`
  ///   already gives for plugin embeds — see [MotionBackdrop.supportedHere].
  ///   The desktops keep the blurred still.
  /// * **Has this person asked for less motion.** A moving cover is exactly
  ///   the kind of unrequested movement `disableAnimations` is about, and it
  ///   is the one thing on this screen that moves continuously for three
  ///   minutes. It is checked here, on the automatic path, and deliberately
  ///   *not* inside [MotionBackdrop] — somebody who reaches into the overflow
  ///   menu and asks for the visual by name has asked for it, and a system
  ///   preference about incidental animation should not overrule a direct
  ///   request.
  /// * **Is there anything that could answer.** No visuals plugin installed
  ///   means no round trip and no question — the same reasoning [_couldWatch]
  ///   sets out at length for the video row.
  /// * **Is the switch on.** Last because it is the only one of the four that
  ///   touches the settings table. Absent means on; see
  ///   [SettingKeys.movingVisuals] for why this is the rare default-on setting
  ///   in a file full of default-off ones.
  bool _wantsAmbient() {
    if (!MotionBackdrop.supportedHere) return false;
    if (MediaQuery.disableAnimationsOf(context)) return false;
    if (!context.read<PluginCatalog>().canFetchVisuals) return false;
    return context.read<AppDatabase>().getBoolSetting(
      SettingKeys.movingVisuals,
      fallback: true,
    );
  }

  /// Asks for [track]'s moving cover and, if what comes back is one, hangs it
  /// behind the record.
  ///
  /// Called from `build` and never awaited, which is why the bookkeeping
  /// before the first `await` matters more than the code after it. [_ambientFor]
  /// is claimed immediately so the build that started this — and every build
  /// until the answer lands — sees the request as already made; [_ambient] is
  /// cleared in the same breath so the previous record's scenery leaves with
  /// the previous record rather than lingering under a new cover for the
  /// length of a round trip. Both are written without `setState` on purpose:
  /// this runs *inside* a build that is about to read them, which is the same
  /// idiom [_dropVisual] is called with a few lines above.
  ///
  /// `PluginCatalog.visualFor` caches per session, so this is very rarely a
  /// network call at all — a song played twice, or a screen reopened, answers
  /// from memory.
  ///
  /// A [SwayveVisualKind.video] that comes back here is dropped rather than
  /// drawn. A music video is content: it has a beginning, it is worth
  /// watching, and starting one silently behind a record nobody asked to watch
  /// would be both a waste of a stream and the wrong reading of what the
  /// plugin said it had.
  Future<void> _resolveAmbient(Track track) async {
    _ambientFor = track.id;
    _ambient = null;
    final SwayveVisual? visual = await context.read<PluginCatalog>().visualFor(
      track,
    );
    // The queue moved while this was in flight, or the screen closed. Whatever
    // is on screen now owns the layer.
    if (!mounted || _ambientFor != track.id) return;
    if (visual == null || visual.kind != SwayveVisualKind.motionArtwork) return;
    setState(() => _ambient = visual);
  }

  /// Takes the moving cover down and forgets the song it was for, so the next
  /// build asks again from a clean slate.
  void _dropAmbient() {
    _ambient = null;
    _ambientFor = null;
    _ambientAskedFor = null;
  }

  /// The overflow menu's "Show moving visual" row.
  ///
  /// It resolves and then reads `kind`, which is the branch this whole feature
  /// turned on: a music video takes the screen over, a moving cover goes
  /// behind the record. The row cannot know which it is about to get — that is
  /// a fact about the song and the plugin, not about the tap — so it asks for
  /// "the moving visual" and lets the answer decide where it lands.
  Future<void> _showVisual(Track track) async {
    if (_resolvingVisual) return;
    setState(() {
      _resolvingVisual = true;
      _visualError = null;
    });
    final SwayveVisual? visual = await context.read<PluginCatalog>().visualFor(
      track,
    );
    if (!mounted) return;
    if (visual == null) {
      setState(() {
        _resolvingVisual = false;
        _visualError = 'There is no moving visual for this song.';
      });
      showAppMessage(context, _visualError!);
      return;
    }
    if (visual.kind == SwayveVisualKind.motionArtwork) {
      // No message and no navigation. The record page is already on screen and
      // the backdrop fades up behind it, so the tap explains itself — a
      // snackbar saying a thing happened, over the thing visibly happening, is
      // an interruption charged for nothing.
      setState(() {
        _resolvingVisual = false;
        _ambient = visual;
        _ambientFor = track.id;
        _ambientAskedFor = track.id;
      });
      return;
    }
    final controller = PluginVideoController(embed: visualAsEmbed(visual));
    setState(() {
      _resolvingVisual = false;
      _visual = controller;
      _visualFor = track.id;
      _stage = _Stage.visual;
    });
  }

  void _dropVisual() {
    _visual?.dispose();
    _visual = null;
    _visualFor = null;
  }

  /// Asks the plugin for a video and, only if it answers with one, hands the
  /// screen over to [WatchStage].
  ///
  /// ## Why the stage is set last
  ///
  /// It used to be set first, and the two facts that made that safe were never
  /// true together. `build` renders [WatchStage] only when `_video` is
  /// non-null, so a stage set before the round trip left the record
  /// composition on screen with the mode already switched — and the head of
  /// `build` reads exactly that combination as "the queue moved while the
  /// video was up" and asks again. On the happy path the request in flight
  /// short-circuits it. On a failure it did not: neither `_videoFor` nor
  /// `_video` was set, `_resolving` had already gone back to false, and the
  /// `setState` that recorded the error scheduled the build that started the
  /// next request. A song with no video, or a service having a bad minute,
  /// span that loop against the plugin for as long as the player was open,
  /// and the error it was collecting was never drawn — because the stage it
  /// would have been drawn on is the one that never came up.
  ///
  /// Resolving first removes the state that made the loop expressible. The
  /// mode changes at the moment there is something to show, or it does not
  /// change at all and the failure is a message over the page that is still
  /// there. The round trip is not silent meanwhile: the overflow glyph this
  /// was reached from carries the spinner, the same way the play button does
  /// while the engine buffers.
  Future<void> _watch(Track track) async {
    if (_resolving) return;
    setState(() {
      _resolving = true;
      _videoError = null;
    });

    final SwayvePlayableSource source;
    try {
      source = await context.read<PluginCatalog>().resolve(track, video: true);
    } on SwayvePluginException catch (error) {
      if (!mounted) return;
      setState(() => _resolving = false);
      // The plugin's own sentence. `SwayvePluginException.message` is written
      // to be read, and rewriting it here would replace something specific
      // about this service with something generic about videos.
      showAppMessage(context, error.message);
      return;
    }
    if (!mounted) return;

    final embed = source.embed;
    if (embed == null) {
      setState(() => _resolving = false);
      showAppMessage(context, 'There is no video for this song.');
      return;
    }

    // The audio stops before the page starts, never after. Two things playing
    // the same song a second apart is the one outcome nobody could mistake for
    // anything but a bug.
    await context.read<PlayerController>().pause();
    if (!mounted) return;

    Haptics.toggle();
    setState(() {
      _resolving = false;
      _stage = _Stage.video;
      _videoFor = track.id;
      _video = PluginVideoController(embed: embed);
    });
  }

  /// Follows the queue while the video stage is already up.
  ///
  /// The narrower half of [_watch]: somebody who asked to watch has asked to
  /// *keep* watching, so a song ending should bring up the next song's video
  /// rather than drop them back onto a record they did not ask for. Cheap to
  /// call from `build`, which is where it is called from — it returns
  /// immediately unless the song has actually moved on.
  Future<void> _ensureVideo(Track track) async {
    if (_videoFor == track.id) return;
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
      if (!mounted) return;
      final embed = source.embed;
      setState(() {
        _resolving = false;
        // Recorded whatever the answer was, and that is the whole loop guard:
        // "we asked about this song and it has no video" is an answer, and
        // asking again on the next frame would only get it again.
        _videoFor = track.id;
        if (embed == null) {
          _videoError = 'There is no video for this song.';
          return;
        }
        _videoError = null;
        // Retargeted rather than rebuilt. A fresh controller means a fresh
        // platform view, and tearing a web view down and standing another one
        // up between two songs is a black flash and a second of nothing.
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
        _videoFor = track.id;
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
    final matches = await context.read<LyricsService>().searchGeniusMatches(
      track,
    );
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
    final outcome = await context.read<LyricsService>().useGeniusMatch(
      track,
      match,
    );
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
    if (_stage == _Stage.visual && _visualFor != track.id) {
      _dropVisual();
      unawaited(_showVisual(track));
    }
    if (_stage == _Stage.lyrics && _lyricsFor != track.id) {
      unawaited(_ensureLyrics(track));
    }

    // The moving cover, which is the one thing on this screen that resolves
    // without being asked for. Everything above waits for a stage to have been
    // entered, because a video or a lyric sheet is a page somebody navigated
    // to; scenery is not navigated to at all, so "when does it appear" has to
    // be answered by the queue rather than by a tap. That was the whole of
    // what was wrong before: a canvas existed, and the only way to see it was
    // to know it was there and go looking in a menu for it.
    //
    // Written as the same shape as the three guards above — a condition that
    // is true for at most one build per song, because the call claims the
    // song id before its first `await`.
    final wantsAmbient = _wantsAmbient() || _ambientAskedFor == track.id;
    if (!wantsAmbient) {
      _dropAmbient();
    } else if (_ambientFor != track.id) {
      unawaited(_resolveAmbient(track));
    }

    // Selected rather than watched: this screen otherwise has no reason to
    // rebuild over an equaliser edit or any other `SoundController` change,
    // only over this one fact.
    final levelsSupported = context.select<SoundController, bool>(
      (s) => s.levelsSupported,
    );
    _syncLevelEnvelope(levelsSupported && _stage == _Stage.visualizer);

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

    final moving = _visual;
    if (_stage == _Stage.visual && moving != null && _visualFor == track.id) {
      return VisualStage(
        controller: moving,
        track: track,
        onBackToRecord: () {
          setState(() => _stage = _Stage.record);
          _dropVisual();
        },
        onClose: () => Navigator.of(context).maybePop(),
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
        ? breakpoint.isAtLeastMedium &&
              media.width >= NowPlayingScreen._landscapeFloor
        : breakpoint.isAtLeastExpanded &&
              media.height >= NowPlayingScreen._wideFloor;
    final column = wide
        ? math.min(media.width, Layout.maxContentWidth(breakpoint))
        : math.min(media.width, NowPlayingScreen._column);

    final ambient = _ambientFor == track.id ? _ambient : null;

    return PosterScaffold(
      artworkPath: track.artworkPath,
      seed: track.albumKey,
      background: PosterBackground.environment,
      // The record's own cover is still handed to the scaffold above,
      // unchanged, and that is load-bearing rather than incidental. Every
      // colour on this page — the field the type is set in, the ink it is set
      // with, the accent — is derived from that path by `PosterPalette
      // .resolve` decoding the bitmap, not from anything that reaches the
      // screen. Swapping the artwork out for the video, or passing null while
      // one is playing, would take the whole page's palette with it and leave
      // a record-coloured composition sitting on grey. The still is not
      // removed from the composition either, only occluded by an opaque layer
      // drawn over it — see [PosterEnvironment.backdrop], which is also where
      // the reasoning for that lives.
      backdrop: ambient == null ? null : MotionBackdrop(visual: ambient),
      body: Center(
        child: SizedBox(
          width: column,
          height: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The only page-level control left, and the whole of what used
              // to be a five-glyph running head. See [_Grabber].
              _Grabber(onClose: () => Navigator.of(context).maybePop()),
              const SizedBox(height: PlayerRhythm.grabberToArtwork),
              Expanded(
                child: wide
                    ? _WidePoster(
                        player: player,
                        track: track,
                        gutter: gutter,
                        width: media.width,
                        resolving: _resolving,
                        onMore: () => _showTrackMenu(context, player, track),
                        onLyrics: () => _setStage(_Stage.lyrics, track),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          // Inside the gutters on both sides, and that is the
                          // decision the rest of this composition follows
                          // from. The cover used to be laid out at 1.18× the
                          // column and cropped by the page edges, which reads
                          // as an object photographed on blank paper — a good
                          // idea for a disc and the wrong one for a square,
                          // because a cropped square is not a cropped record,
                          // it is a picture somebody framed badly. One plane,
                          // whole, with a margin.
                          final coverCap = math.min(
                            column - gutter * 2,
                            HeroArtwork.disc.ceiling,
                          );
                          final coverFloor = math.min(
                            HeroArtwork.disc.floor,
                            coverCap,
                          );

                          // Sized here rather than from the screen, because
                          // this is the only place that knows how much page is
                          // left once the status bar, the grabber and the home
                          // indicator have taken their share. Everything under
                          // it is fixed — see [NowPlayingScreen._belowTheArtwork]
                          // — so the cover is the one element that answers a
                          // taller phone, up to its own ceiling.
                          final cover = math.max(
                            math.min(
                              constraints.maxHeight -
                                  _Poster.belowTheArtwork -
                                  PlayerRhythm.artworkToIdentity,
                              coverCap,
                            ),
                            coverFloor,
                          );

                          return SingleChildScrollView(
                            // Non-null only inside an iOS sheet, where it
                            // makes the drag-to-dismiss gesture defer to the
                            // content's own scroll.
                            controller: SheetScrollController.maybeOf(context),
                            child: ConstrainedBox(
                              // At least as tall as the viewport, so that a
                              // page which does fit is centred in it rather
                              // than piled against the top. Whatever is left
                              // over is split evenly above and below the
                              // composition by the [Center] inside, which is
                              // the one place on this screen where space is
                              // allowed to be nothing but space — outside the
                              // composition rather than between two of its
                              // bands.
                              //
                              // No [IntrinsicHeight] any more. It was here to
                              // give two [Spacer]s a bounded height to divide,
                              // and both of those spans were the defect: the
                              // dead zone under the title and the second one
                              // under the seek bar were a single [Flexible]
                              // each, so the page's rhythm changed character
                              // with the height of the phone it was on.
                              constraints: BoxConstraints(
                                minHeight: constraints.maxHeight,
                              ),
                              child: Center(
                                child: _Poster(
                                  player: player,
                                  track: track,
                                  gutter: gutter,
                                  column: column,
                                  cover: cover,
                                  width: media.width,
                                  resolving: _resolving,
                                  onMore: () =>
                                      _showTrackMenu(context, player, track),
                                  onLyrics: () =>
                                      _setStage(_Stage.lyrics, track),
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

  /// Everything this song can be done with that is not playing it.
  ///
  /// ## What this row now carries, and why
  ///
  /// This used to be one glyph among five in a running head, holding the three
  /// actions nobody reaches for often — go to album, go to artist, copy link —
  /// while a change of view (the video, the visualiser) and a timer each had a
  /// permanent button of their own at the top of the page. That is backwards:
  /// the overflow is exactly where a thing belongs when it is real
  /// functionality somebody asks for by name rather than reaches for mid-song.
  /// Three of the four glyphs that stood beside it are rows in here now, and
  /// the page above lost a whole band because of it.
  ///
  /// The order is by how often a hand actually arrives at it: where this song
  /// came from, then the two other ways of experiencing it, then the timer,
  /// then the two housekeeping actions.
  void _showTrackMenu(
    BuildContext context,
    PlayerController player,
    Track track,
  ) {
    final library = context.read<LibraryStore>();
    final album = library.albumByKey(track.albumKey);
    final artist = library.artistByKey(track.artistKey);
    // Read at the moment the sheet is raised rather than passed in, so the
    // rows describe what the plugins can do right now.
    final couldWatch = _couldWatch(track);
    final couldShowVisuals = _couldShowVisuals();
    final showingAmbient = _ambient != null && _ambientFor == track.id;
    final levelsSupported = context.read<SoundController>().levelsSupported;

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
        // Absent where there is nothing to watch — every song that came off a
        // disk or a paired computer, every song from a service with no video
        // to give, and every song at all on a platform with no web view. A row
        // that could only ever answer "no" is not an offer; see [_couldWatch].
        if (couldWatch)
          AdaptiveAction(
            label: 'Watch the music video',
            subtitle: 'Plays the video instead of the audio',
            icon: Icons.smart_display_rounded,
            onPressed: () => unawaited(_watch(track)),
          ),
        // Absent once the moving cover is already up for this song, which is
        // the same "no row that could only ever be a no-op" rule the two rows
        // above follow. The row's whole promise is that something visible
        // happens when it is pressed, and behind a canvas that is already
        // playing there is nothing left for it to do.
        if (couldShowVisuals && !showingAmbient)
          AdaptiveAction(
            label: 'Show moving visual',
            subtitle: 'Play the official visual behind the song',
            icon: Icons.movie_filter_rounded,
            onPressed: () => unawaited(_showVisual(track)),
          ),
        if (track.canSeedRadio && context.read<PluginCatalog>().canStartRadio)
          AdaptiveAction(
            label: 'Start radio',
            subtitle: 'Keep playing songs like this one',
            icon: Icons.radio_rounded,
            onPressed: () => unawaited(_startRadio(context, track)),
          ),
        // Absent wherever the native level tap hasn't been ported — see
        // `SoundController.levelsSupported` — the same "no row that would only
        // ever say no" reasoning as the video above.
        if (levelsSupported)
          AdaptiveAction(
            label: 'Show visualiser',
            subtitle: 'Full screen, driven by what is playing',
            icon: Icons.graphic_eq_rounded,
            onPressed: () => unawaited(_setStage(_Stage.visualizer, track)),
          ),
        AdaptiveAction(
          // The remaining time is stated on the row itself, which is what
          // makes moving the timer off the page an honest trade rather than a
          // hidden one: the answer to "how long is left" arrives together with
          // the control that sets it. A running timer also still says so on
          // the page — see [_NowLabel].
          label: player.sleepAt == null
              ? 'Sleep timer'
              : 'Sleep timer — stops in '
                    '${formatDuration(player.sleepRemaining!)}',
          subtitle: player.sleepAt == null
              ? 'Stop playing after a while'
              : null,
          icon: Icons.bedtime_rounded,
          onPressed: () => showSleepTimerSheet(context, player),
        ),
        if (track.sourceUrl case final String url)
          AdaptiveAction(
            label: 'Copy link',
            subtitle: 'Copies the song\'s page on the service it came from',
            icon: Icons.link_rounded,
            onPressed: () => _copyLink(context, url),
          ),
        // Only offered once a lookup has actually happened — before that there
        // is nothing yet to override.
        if (_lyrics != null)
          AdaptiveAction(
            label: 'Find different lyrics match',
            subtitle: 'Choose a different song\'s annotations on Genius',
            icon: Icons.lyrics_outlined,
            onPressed: () => _findDifferentLyricsMatch(context, track),
          ),
      ],
    );
  }

  Future<void> _startRadio(BuildContext context, Track seed) async {
    final catalog = context.read<PluginCatalog>();
    final library = context.read<LibraryStore>();
    final outcome = await catalog.startRadio(seed, context: seed.albumId);
    final radio = outcome.radio;
    if (radio == null || !context.mounted) {
      if (context.mounted) showAppMessage(context, 'Radio is unavailable.');
      return;
    }
    final page = await catalog.radioTracks(radio);
    if (!context.mounted) return;
    final tracks = [
      seed,
      for (final id in page.trackIds) ?library.trackById(id),
    ];
    if (tracks.length == 1) {
      showAppMessage(context, 'Radio could not find any playable songs.');
      return;
    }
    await context.read<PlayerController>().playAll(
      tracks,
      queueTitle: radio.title ?? '${seed.title} Radio',
    );
    if (context.mounted) Navigator.of(context).pop();
  }

  Future<void> _copyLink(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    showAppMessage(context, 'Copied.');
  }
}

/// The page itself: cover, identity, progress, transport, volume, actions.
///
/// ## One rhythm, no spans
///
/// Every gap here is a named [PlayerRhythm] step and there is not a [Spacer]
/// among them. There used to be two, and between them they were most of what
/// was wrong with this screen: the page's rhythm changed character halfway
/// down, because the distance from the title to the progress line and the
/// distance from the progress line to the transport were both *whatever was
/// left over*. On a short phone they collapsed and the page read as tight; on
/// a tall one they opened to a hundred points of nothing and the page read as
/// four unrelated bands floating at different heights. A gap that is a
/// leftover cannot communicate hierarchy, because it is a different size on
/// every device.
///
/// What answers a taller phone now is the cover, which is the one element that
/// should — up to [HeroArtwork.disc]'s ceiling, after which the surplus is
/// space around the whole composition rather than inside it. See the [Center]
/// in [NowPlayingScreen.build] for where that surplus lands.
class _Poster extends StatelessWidget {
  const _Poster({
    required this.player,
    required this.track,
    required this.gutter,
    required this.column,
    required this.cover,
    required this.width,
    required this.resolving,
    required this.onMore,
    required this.onLyrics,
  });

  final PlayerController player;
  final Track track;
  final double gutter;

  /// How wide this composition actually is, which is not the screen: a poster
  /// is a page, and past [NowPlayingScreen._column] the page stops growing
  /// and the window grows around it. The seek line is measured against this
  /// and nothing else — a scrub maps a finger's x-position onto a fraction of
  /// the song, so a line told it is 800 points wide while it is drawn 608
  /// points wide sends every touch to the wrong second.
  final double column;

  /// The edge length of the square cover.
  final double cover;

  /// The screen width, which is what the type ramp is tuned against — not the
  /// column, or a phone in a tablet-sized window would get tablet type.
  final double width;

  /// Whether a plugin is being asked for a video right now — drawn on the
  /// overflow glyph, which is where the request was made from.
  final bool resolving;

  final VoidCallback onMore;
  final VoidCallback onLyrics;

  /// How tall the system volume slider is drawn.
  ///
  /// Stated here rather than left to [VolumeSlider]'s own default because the
  /// [Frontmost] wrapper around it has to reserve the same number, and two
  /// places quietly agreeing on 32 is how a hole opens in the page the first
  /// time one of them changes.
  static const double volume = 32;

  /// The whole volume band, gap included.
  ///
  /// Subtracted from [belowTheArtwork] on every platform [VolumeSlider] draws
  /// nothing on. Without it an Android phone reserved room for a control it
  /// does not have and got a smaller cover than it had space for.
  static const double volumeBand = PlayerRhythm.transportToVolume + volume;

  /// What this composition occupies under the cover, at ordinary text scale.
  /// See [NowPlayingScreen._belowTheArtwork] for the arithmetic; this is the
  /// same number with the volume band taken off where there is no slider.
  static double get belowTheArtwork => Platform.isIOS
      ? NowPlayingScreen._belowTheArtwork
      : NowPlayingScreen._belowTheArtwork - volumeBand;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // No gutter: the page view spans the full column so a neighbouring
        // cover arrives from the page edge rather than from a margin. The
        // covers inside it are what the gutter applies to — see
        // [_RecordCarousel], which centres each one in a page of this width.
        _RecordCarousel(player: player, size: cover),
        const SizedBox(height: PlayerRhythm.artworkToIdentity),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _Identity(
            track: track,
            width: width,
            resolving: resolving,
            onMore: onMore,
          ),
        ),
        const SizedBox(height: PlayerRhythm.identityToProgress),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _SeekLine(
            player: player,
            track: track,
            width: math.max(column - gutter * 2, 0),
          ),
        ),
        const SizedBox(height: PlayerRhythm.progressToTransport),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const _Transport(),
        ),
        // The band is present exactly where there is a control to put in it.
        // Reserving the gap on a platform that draws no slider is what left
        // the action row sitting a hand's width under the transport on
        // Android and Windows, which reads as the footer having drifted off
        // the composition rather than as a step down from it.
        if (Platform.isIOS) ...[
          const SizedBox(height: PlayerRhythm.transportToVolume),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: const _Volume(),
          ),
        ],
        const SizedBox(height: PlayerRhythm.volumeToActions),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: _Actions(player: player, onLyrics: onLyrics),
        ),
        // Both of these are nothing at all in the ordinary case and grow
        // downward into the scroll view when they are not, which is why
        // neither is counted in [belowTheArtwork]: they never push the
        // composition around, they only lengthen the page under it.
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const _PlaybackError(),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: const QueueEndDig(),
        ),
        const SizedBox(height: PlayerRhythm.belowActions),
      ],
    );
  }
}

/// Cover and text side by side — the landscape and desktop composition.
///
/// [_Poster] is a page: one column, the cover above the words, because there
/// is nowhere else on a phone held upright for them to go. A wide window has
/// somewhere else — this is the same cast of parts, and the same
/// [PlayerRhythm] between them, laid out as a spread instead of a page, the
/// way [AlbumDetailScreen]'s `_AlbumPoster` turns into a row past
/// [Breakpoint.expanded].
///
/// Reading the same rhythm is the point of it existing as a named thing. Both
/// compositions used to write their own stack out in literals, and they had
/// already drifted: the step from the identity to the seek line was
/// [AppSpace.lg] here and a [Spacer] there, so which orientation you happened
/// to be holding the phone in decided how the page was proportioned. The one
/// thing this still varies is *how much* of the ramp it can afford — see
/// [_compactHeight] — and it varies it by scaling every boundary at once
/// rather than by picking different gaps.
class _WidePoster extends StatelessWidget {
  const _WidePoster({
    required this.player,
    required this.track,
    required this.gutter,
    required this.width,
    required this.resolving,
    required this.onMore,
    required this.onLyrics,
  });

  final PlayerController player;
  final Track track;
  final double gutter;

  /// The screen width, which is what the type ramp is tuned against — see the
  /// same field on [_Poster].
  final double width;

  /// Whether a plugin is being asked for a video right now.
  final bool resolving;

  final VoidCallback onMore;
  final VoidCallback onLyrics;

  /// The gap between the cover column and the text column.
  static const _coverSpan = AppSpace.xxl;

  /// Below this the right-hand column stops being able to afford a two-line
  /// title, a full band boundary between every element and the action row all
  /// at once — the same roughly-370-usable-points an iPhone 15/16 Pro Max in
  /// landscape actually has. A tighter title and tighter gaps, still every
  /// element present. Not a second composition: the same one, compressed, the
  /// way [AppType.displayFor] already compresses type for a narrow phone
  /// rather than switching to a different face.
  static const double _compactHeight = 480;

  /// What a band boundary is worth in the squeeze. One step down the scale
  /// from [PlayerRhythm]'s own 24, applied to every boundary at once so the
  /// ramp keeps its shape.
  static const double _compactBand = AppSpace.sm;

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
        // its cover, because here the artwork is doing the same job alone that
        // the cover and the title share there. The ceiling is
        // [HeroArtwork.disc], shared with the phone composition above; capped
        // again against the height on hand so a short, wide window doesn't
        // hand back a cover taller than the space around it — floored at the
        // same [HeroArtwork.disc] minimum so a very short window still clamps
        // to a legible size instead of asserting (a `.clamp` call needs its
        // floor at or below its ceiling).
        final coverCeiling = math.max(
          HeroArtwork.disc.floor,
          math.min(HeroArtwork.disc.ceiling, constraints.maxHeight * 0.82),
        );
        final cover = (available * 0.46).clamp(
          HeroArtwork.disc.floor,
          coverCeiling,
        );
        final infoWidth = math.max(available - cover - _coverSpan, 0.0);

        final compact = constraints.maxHeight < _compactHeight;
        final band = compact ? _compactBand : PlayerRhythm.identityToProgress;

        // Selected here rather than read off [player], and the phone
        // composition gets this for free because [_RecordCarousel] subscribes
        // to the same fact for its own reasons. Nothing else on this screen
        // rebuilds when playback starts or stops — the screen above selects
        // only the current track — so without this the cover would settle when
        // the song was paused and then stay settled through the next one.
        final playing = context.select<PlayerController, bool>(
          (p) => p.isPlaying,
        );

        // The same scroll treatment the phone composition has, and for the
        // same reason: the parts of this spread that can grow — type scaled to
        // 1.3×, the failure line appearing — grow downward, and a window that
        // was tall enough without them is not tall enough with them. Unlike a
        // page of text this will usually not scroll at all; the minimum height
        // keeps the spread vertically centred exactly as it was whenever it
        // fits.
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
                    SizedBox(
                      width: cover,
                      // No carousel here, on a phone in landscape same as on a
                      // desktop: the cover sits in a fixed-size box with no
                      // page width either side of it for a neighbouring cover
                      // to arrive from, which is the whole gesture. The
                      // transport's skip buttons are the shorter route to the
                      // next song here either way.
                      child: _Cover(
                        track: track,
                        size: cover,
                        playing: playing,
                        hero: true,
                      ),
                    ),
                    const SizedBox(width: _coverSpan),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Identity(
                            track: track,
                            width: width,
                            resolving: resolving,
                            onMore: onMore,
                            compact: compact,
                          ),
                          SizedBox(height: band),
                          _SeekLine(
                            player: player,
                            track: track,
                            width: infoWidth,
                          ),
                          SizedBox(height: band),
                          const _Transport(),
                          if (Platform.isIOS) ...[
                            SizedBox(height: band),
                            const _Volume(),
                          ],
                          SizedBox(height: band),
                          _Actions(player: player, onLyrics: onLyrics),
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

/// The page's handle, and the only control on it that is about the page rather
/// than about the song.
///
/// ## Why a grabber replaced a running head
///
/// There were five glyphs across the top of this screen — close, video,
/// lyrics, visualiser, overflow — under a line of uppercase type naming the
/// queue. Only one of them was about the page. The other four were things to
/// do with the song, given the most prominent band on the screen because a
/// toolbar happened to be there to put them in, and between them they made the
/// first thing the eye landed on a row of small competing controls rather than
/// the cover. All four still exist: lyrics is one of the three actions at the
/// foot, and the video and the visualiser are rows in the overflow on the
/// identity band. The queue's name is on the queue sheet, which is the list it
/// names.
///
/// ## Why it closes on a tap
///
/// The route is a sheet, but only on Apple platforms: `_sheetRouteFor` builds
/// a `CupertinoSheetRoute` there, which brings drag-to-dismiss with it and
/// defers to the content's own scrolling — and everywhere else it builds a
/// full-screen slide-up page with no dismissal gesture at all. So a grabber
/// that was purely decorative would leave Android and the desktops with no way
/// out of the player short of the system back gesture, and would leave a
/// screen-reader user with no way out anywhere: a drag is not a gesture
/// VoiceOver or TalkBack can perform on somebody's behalf.
///
/// Tapping it closes, on every platform, and it is announced as a button
/// labelled "Close". On Apple that sits alongside the sheet's own drag rather
/// than competing with it — this claims taps only, and a vertical drag still
/// reaches the sheet.
///
/// The bar is 36×5, which is Apple's own grabber geometry, read out of
/// `CupertinoSheetRoute`'s `showDragHandle` so the one we draw and the one the
/// framework would have drawn are the same object. The band around it is short
/// of the 44-point touch minimum on purpose: that minimum describes a small
/// square glyph a thumb has to find, and this is a target the full width of the
/// page.
class _Grabber extends StatelessWidget {
  const _Grabber({required this.onClose});

  final VoidCallback onClose;

  static const double _barWidth = 36;
  static const double _barThickness = 5;
  static const double _band = AppSpace.lg;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Close',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onClose,
        child: SizedBox(
          height: _band,
          child: Center(
            child: Container(
              width: _barWidth,
              height: _barThickness,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_barThickness / 2),
                color: PosterSurface.inkFaintOf(context),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The cover, square, on one plane.
///
/// ## What this replaced, and why
///
/// This used to be a [VinylDisc]: a black disc in the field's ink with the
/// cover clipped into a circular label at its centre, a spindle hole punched
/// through it, two hairline grooves, turning while the song played and
/// breathing with the music. It was the best-drawn thing on the screen and it
/// was the wrong idea, for a reason that only became visible once the poster
/// gained an environment of its own.
///
/// A disc is a *second shape*. It says "editorial music experience" at the top
/// of a page whose title says "album poster" and whose transport said
/// "traditional music player", and a screen cannot be all three. Worse, the
/// thing it was competing with was the artwork it was carrying: a record label
/// is a circle punched out of a square, so committing to the disc meant
/// throwing away the corners of every cover in the library to draw a shape
/// that is the same shape for every album ever pressed. The environment behind
/// this composition — a blurred pass of that same cover, scrimmed down to one
/// flat field — is where the expressive work happens now, and it does it
/// *with* the artwork rather than around it.
///
/// So: one plane, whole, square, with the corner treatment
/// [ArtworkShape.album] gives every other cover in the product. Nothing behind
/// it.
///
/// ## The pause
///
/// It settles inward a little when nothing is playing, which is the one piece
/// of expression left on it. [AnimatedScale] rather than a smaller box on
/// purpose, and the difference is load-bearing in two places. The layout does
/// not move, so play and pause are the same composition — the brief for every
/// state on this screen. And [MusicArtwork] is not asked to decode at a new
/// size on every tap of the play button, which it would be if the size were
/// the thing changing.
///
/// The [Hero] still lands correctly under the transform. `Hero` measures its
/// rect with `getTransformTo`, which accumulates the paint transforms of every
/// ancestor — the scale included — so a flight from the mini player into a
/// paused player arrives at the settled size rather than at full size and then
/// jumping.
class _Cover extends StatelessWidget {
  const _Cover({
    required this.track,
    required this.size,
    required this.playing,
    required this.hero,
  });

  final Track track;

  /// The edge length at rest — the box this occupies, whatever [playing] is.
  final double size;

  final bool playing;

  /// Whether this is the copy the mini player flies to and from. Only the song
  /// actually playing may claim it: two widgets sharing one hero tag is an
  /// error, and the pages either side of the current one are the same kind of
  /// object drawn for a different song.
  final bool hero;

  /// How far in the cover settles while nothing is playing.
  ///
  /// Small deliberately. Apple's own player shrinks further, and further reads
  /// as a mechanism you are being shown; this reads as the page relaxing when
  /// the sound stops. Far enough that a still frame of the two states is
  /// obviously different, near enough that the movement itself is barely a
  /// movement.
  static const double _paused = 0.92;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: AnimatedScale(
        scale: playing ? 1.0 : _paused,
        // Reduce motion collapses this to zero, which [AnimatedScale] takes as
        // a cut rather than asserting the way a scroll animation would. The
        // settled state is the same either way.
        duration: AppMotion.of(context, AppMotion.standard),
        curve: AppMotion.curve,
        child: MusicArtwork(
          size: size,
          shape: ArtworkShape.album,
          path: track.artworkPath,
          label: track.album,
          heroTag: hero ? 'now-playing-artwork' : null,
        ),
      ),
    );
  }
}

/// The queue, as covers you can push along with a thumb.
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
/// A cover now follows the thumb, and letting go is what decides. Pull it a
/// little and it settles back; pull it past halfway, or throw it, and the next
/// one arrives. That also answers "which direction is which" without anybody
/// having to be told: you get the cover you dragged towards, because you can
/// see it coming.
///
/// The same movement is what the queue advancing on its own uses, so a song
/// ending slides to the next rather than replacing it — one behaviour, whether
/// a thumb or the end of a song caused it.
///
/// ## Why the pages are wider than the covers
///
/// [size] is the cover; the page is the whole column. The cover used to
/// overflow its page and be cropped by both edges, which a page view could
/// only draw by clipping — so a neighbouring record was invisible until it was
/// already most of the way in. Sized inside its page, the next cover arrives
/// from the page edge across the gutter, which is the part of the gesture that
/// tells you what you are dragging towards before you have committed to it.
class _RecordCarousel extends StatefulWidget {
  const _RecordCarousel({required this.player, required this.size});

  final PlayerController player;

  /// The edge length of one cover, not of one page. The page is as wide as
  /// whatever this is placed in.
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
    final queue = context.select<PlayerController, List<Track>>((p) => p.queue);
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
        // Centred inside a page as wide as the column, which is what leaves a
        // gutter of empty field either side of the cover for a neighbouring
        // one to arrive across.
        itemBuilder: (context, page) => Center(
          child: _Cover(
            track: queue[page],
            size: widget.size,
            // Only the cover of the song actually making sound is at rest
            // size. The two either side are built by the page view before
            // they are reached, and they are stand-ins for songs that are not
            // playing — drawing them at full scale would say they were.
            playing: playing && page == index,
            hero: page == index,
          ),
        ),
      ),
    );
  }
}

/// What this song is, and the two things you can do to it as a song.
///
/// ## One band, not three
///
/// Title, artist and where the audio is coming from used to be a stack of
/// three lines with nothing beside them, and the like and the overflow lived
/// in two other rows entirely — one at the foot of the page, one across the
/// top. That is three bands spent saying one thing. Apple's answer is the
/// right one and this is it: the identity on the left, the two controls that
/// are *about this song rather than about playing it* on the right, on the
/// same line, and the source label moved down into the slot between the two
/// figures under the progress line where a fact about the audio belongs.
///
/// ## The type
///
/// The title is [AppType.displayFor] rather than [AppType.heroFor], which is
/// the same step the artist page's name took for the same reason. Hero scale
/// is for a phrase that *is* the page — `YOUR LIBRARY`, an empty state — and a
/// song title is the loudest thing on a page that also has to carry a
/// progress line and a transport. It is still editorial: 900 weight, tracking
/// pulled tight, and on a phone it is roughly twice the size of anything else
/// on the screen. It simply stopped being four times.
///
/// Everything under it steps down and keeps stepping: the artist is row weight
/// in the stepped-back ink, the source line and the figures below are the
/// small uppercase and mono voices. The artist specifically came *up* out of
/// uppercase utility, which reads as a graphic-design flourish at the top of a
/// page and is the thing that made the old stack feel like three unrelated
/// typographic experiments.
class _Identity extends StatelessWidget {
  const _Identity({
    required this.track,
    required this.width,
    required this.resolving,
    required this.onMore,
    this.compact = false,
  });

  final Track track;
  final double width;

  /// Whether a plugin is being asked for a video right now. Drawn as a ring in
  /// place of the overflow glyph, because the overflow is where that request
  /// was made and a button that looked untouched for a round trip would read
  /// as one that missed the tap. Exactly what the running head's own video
  /// glyph used to do, in the place the action moved to.
  final bool resolving;

  final VoidCallback onMore;

  /// True only inside [_WidePoster]'s short-landscape squeeze. One line of
  /// title instead of two recovers real height in the one place that is short
  /// of it; the phone composition has room to spare and never sets this.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);

    return Row(
      // Centred against the identity column rather than pinned to its top.
      // With a one-line title the two read as one line; with two, the controls
      // sit against the block rather than against its first line, which is
      // what stops them looking like they belong to the title alone.
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Not wrapped in a `Semantics(header: true)`, and that is a real
              // trade rather than an oversight. [TranslatableText] carries its
              // own node — it is a button when the title is in a script this
              // device can offer to translate — and a header annotation around
              // a button would either swallow the action (an excluded parent
              // takes its children's actions with it, as `_ShelfTitle` on Home
              // explains at length) or leave a reader with two nodes for one
              // line. Being able to read the name won out over its being
              // announced as a heading.
              TranslatableText(
                track.title,
                translation: track.alternates.translatedTitle,
                style: AppType.displayFor(width).copyWith(color: ink),
                maxLines: compact ? 1 : 2,
                // Clipped rather than ellipsised. A word cut off by the edge of
                // the column reads as print; three dots read as a table cell
                // that ran out of room. [PlayerRhythm.identityToActions] is
                // what makes that survivable now that there are controls to the
                // right — the crop lands in white space rather than against a
                // heart.
                overflow: TextOverflow.clip,
              ),
              // The line and the gap above it together, or neither. An untagged
              // file has no artist, and an empty string is not nothing on a
              // page: it is a full line of type plus a gap, opening a band of
              // blank under the title that reads as a missing element rather
              // than as air. Most of a person's own music is untagged, so this
              // is the common case rather than the edge one.
              if (track.artist.isNotEmpty) ...[
                const SizedBox(height: PlayerRhythm.titleToArtist),
                Text(
                  track.artist,
                  style: AppType.title.copyWith(
                    color: PosterSurface.inkSoftOf(context),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: PlayerRhythm.identityToActions),
        _LikeGlyph(track: track),
        _Glyph(
          icon: AppIcons.more,
          semanticLabel: 'More actions',
          iconSize: _glyph,
          quiet: true,
          loading: resolving,
          onPressed: resolving ? null : onMore,
        ),
      ],
    );
  }

  /// Every secondary glyph on this page is this size — the two here, the three
  /// at the foot, and the native route picker between them. One number,
  /// because the moment two of them disagree the row they sit in stops reading
  /// as a row.
  static const double _glyph = 22;
}

/// The like, kept apart from [_Identity] so that toggling it redraws a glyph
/// rather than the title beside it.
///
/// The heart is here rather than in [_Transport], and that is a composition
/// decision rather than a shortage of room: the transport plays this song, and
/// a like is true of the song whether or not it is playing. This band is where
/// the things that are true of the song already live.
class _LikeGlyph extends StatelessWidget {
  const _LikeGlyph({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    // By hash rather than by id: a like belongs to the recording, so the copy
    // of this song that happens to be in the queue and the one filed elsewhere
    // in the library are the same like. Answered from the store's own index,
    // which is one lookup rather than a walk of the liked list.
    final liked = context.select<LibraryStore, bool>(
      (s) => s.isLikedHash(track.hash),
    );

    return _Glyph(
      // Filled or hollow, never a colour change alone — which is also what
      // lets the "on" state be the field's own ink. The accent is not
      // available on a poster at all (see [_Transport]) and would be the wrong
      // answer if it were: it means "this is the live thing", and a like is
      // true of a song whether or not it is playing.
      icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      semanticLabel: 'Like',
      iconSize: _Identity._glyph,
      quiet: true,
      active: liked,
      toggled: liked,
      onPressed: () {
        Haptics.toggle();
        context.read<LibraryStore>().toggleLiked(track.id);
      },
    );
  }
}

/// The progress line: two pixels of ink, and three things under it.
///
/// Drawn rather than themed, because every stock slider brings a track colour,
/// an overlay and a shadow with it, and all three are the wrong language on a
/// flat field. Position arrives only from [PlayerController.positionStream],
/// and the [StreamBuilder] is the innermost thing that rebuilds — ten updates a
/// second cost one line and three labels rather than the screen.
///
/// ## The slot in the middle
///
/// Elapsed on the left, remaining on the right, and between them one line that
/// says what is true of this audio right now — see [_NowLabel]. Apple puts
/// "Dolby Atmos" there; the equivalent facts here are where the audio is
/// coming from when that is not the phone itself, and how long a sleep timer
/// has left. Both were lines of their own before, in two different bands, and
/// both are the same kind of statement: not a control, not part of the
/// identity, true only right now.
///
/// The row is sized by the two figures either side, which is what keeps this
/// slot honest. It is empty most of the time — a downloaded song with no timer
/// running says nothing here — and an empty slot has to cost exactly nothing,
/// or every state of this screen would be a different height.
class _SeekLine extends StatefulWidget {
  const _SeekLine({
    required this.player,
    required this.track,
    required this.width,
  });

  final PlayerController player;

  /// Only for the slot in the middle: where this audio is coming from is a
  /// fact about the song, not about the position.
  final Track track;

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
    final figures = AppType.monoSmall.copyWith(
      color: PosterSurface.inkSoftOf(context),
    );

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
        final fraction =
            _dragFraction ??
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
                  : _nudgedLabel(
                      const Duration(seconds: 10),
                      position,
                      duration,
                    ),
              decreasedValue: totalMs <= 0
                  ? null
                  : _nudgedLabel(
                      const Duration(seconds: -10),
                      position,
                      duration,
                    ),
              excludeSemantics: true,
              onIncrease: totalMs <= 0
                  ? null
                  : () =>
                        _nudge(const Duration(seconds: 10), position, duration),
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
                          () => _dragFraction = _fractionAt(
                            details.localPosition.dx,
                          ),
                        );
                      },
                onHorizontalDragUpdate: totalMs <= 0
                    ? null
                    : (details) => setState(
                        () => _dragFraction = _fractionAt(
                          details.localPosition.dx,
                        ),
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
            const SizedBox(height: PlayerRhythm.lineToFigures),
            Row(
              children: [
                // Both figures in the stepped-back ink now, and the elapsed
                // one used to be at full ink to mark it as the number a drag
                // changes. That emphasis had a better home the moment the line
                // above learned to thicken under a finger: the confirmation
                // arrives on contact, on the control being touched, rather
                // than as a difference in weight between two figures somebody
                // would have to compare to notice. What is left is a pair of
                // small mono figures bracketing a slot, which is a frame
                // rather than a statement — and this whole band is meant to be
                // read after the title, not with it.
                //
                // Both are `inkSoft`, which is measured against the body-text
                // floor on this record's own field, so stepping down costs
                // nothing in legibility.
                Text(elapsed, style: figures),
                // The slot takes what is left, so the two figures stay pinned
                // to the ends of the line above them however long the label
                // between them is — or is not.
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: PlayerRhythm.titleToArtist,
                    ),
                    child: _NowLabel(
                      player: widget.player,
                      track: widget.track,
                    ),
                  ),
                ),
                Text(left, style: figures),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Previous · play · next, as flat ink glyphs.
///
/// ## Why three
///
/// There were five. Shuffle and repeat sat at the ends of this row, and both
/// are statements about the *queue* rather than about the song under the
/// finger: shuffle decides what plays after this, repeat decides what happens
/// when the list runs out. Put inside the cluster that plays this song they
/// made the transport read as a control panel, and they made scale stop
/// carrying hierarchy — a row of five things where two are quiet and one is
/// enormous is a row you have to parse rather than one you can hit.
///
/// Both are still one tap away and they were before this pass: the queue
/// sheet's own header has carried them for as long as it has existed, which is
/// the place they are contextually about something. Nothing was deleted here;
/// two glyphs stopped being drawn twice.
///
/// ## Why no filled circle, and why the play button came down
///
/// No fill. The accent circle is the right answer on an ordinary page,
/// whichever of the two grounds that page is standing on, and the wrong one
/// here: an accent dropped onto a saturated field is either invisible against
/// a blue record or a second, competing hue against a red one, and either way
/// it turns the one confident colour on the page into two arguing ones. Scale
/// carries the play button instead.
///
/// It carries it at [_play] rather than the 76 it used to, and 76 was the
/// "traditional music player" note in a composition that is not one. At 76 the
/// transport was the largest object on the page after the cover and it was
/// competing with the title for that place; at [_play] it is still half again
/// the size of the skips beside it, which is all the difference hierarchy
/// needs when nothing else in the row is fighting it.
///
/// Centred with a stated gap rather than spread across the column — see
/// [PlayerRhythm.withinTransport] for why three controls at the page edges
/// read as three unrelated buttons.
class _Transport extends StatelessWidget {
  const _Transport();

  /// The dominant control.
  static const double _play = 56;

  /// The two beside it. Deliberately not [_Identity._glyph]: these are
  /// transport, and the row below is marginalia, and the two rows should not
  /// be reachable by the same reflex.
  static const double _skip = 36;

  @override
  Widget build(BuildContext context) {
    // The whole row genuinely depends on player state — playing, buffering,
    // and whether there is a next song — so it watches, and it is the only
    // part of the screen that does.
    final player = context.watch<PlayerController>();

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _Glyph(
          icon: Icons.skip_previous_rounded,
          semanticLabel: 'Previous',
          iconSize: _skip,
          onPressed: () {
            Haptics.tap();
            player.previous();
          },
        ),
        const SizedBox(width: PlayerRhythm.withinTransport),
        _Glyph(
          icon: player.isPlaying
              ? Icons.pause_rounded
              : Icons.play_arrow_rounded,
          semanticLabel: player.isPlaying ? 'Pause' : 'Play',
          iconSize: _play,
          // Drawn inside the same box the glyph occupies — see [_GlyphState] —
          // so a song that has to buffer before it starts swaps a triangle for
          // a ring and moves nothing else on the page.
          loading: player.isBuffering,
          onPressed: () {
            Haptics.tap();
            player.togglePlayPause();
          },
        ),
        const SizedBox(width: PlayerRhythm.withinTransport),
        _Glyph(
          icon: Icons.skip_next_rounded,
          semanticLabel: 'Next',
          iconSize: _skip,
          onPressed: player.hasNext
              ? () {
                  Haptics.tap();
                  player.next();
                }
              : null,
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
    this.loading = false,
    this.toggled,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  /// Required rather than optional: a transport row is nothing but icons, so an
  /// unlabelled one is invisible to a screen reader.
  final String semanticLabel;

  final double iconSize;

  /// The secondary rows — the actions at the foot, the two controls beside the
  /// identity — set in the stepped-back ink until they are on. The transport is
  /// never quiet.
  final bool quiet;

  /// True when the thing this button controls is switched on. Draws it at full
  /// ink, which is the whole of what "on" looks like here: every control on
  /// this page that has a state also changes its glyph to say so, so the colour
  /// is reinforcement rather than the only signal.
  final bool active;

  /// Shows a ring in place of the glyph while something is being waited for —
  /// the engine buffering, a plugin being asked for a video — so a button does
  /// not look untouched across a round trip. Drawn inside the same box the
  /// glyph occupies, so nothing on the page moves while it is up.
  final bool loading;

  /// On/off, as announced to a screen reader.
  ///
  /// Optional rather than derived, because most of these have no state at all
  /// and a node that reports `toggled: false` for a button that cannot be
  /// toggled is worse than one that says nothing. There used to be a `badge`
  /// flag — a dot drawn under the glyph — that this defaulted from, and both
  /// went with shuffle and repeat: they were the only two controls here whose
  /// icon was the same in both states, which is the whole reason a dot was
  /// needed to say which one it was in. The heart says it by being filled or
  /// hollow.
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
      toggled: widget.toggled,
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The system volume slider, with a speaker glyph at each end.
///
/// The slider is `MPVolumeView` behind a `UiKitView` — the AirPlay-aware
/// system control, drawn by iOS itself. Nothing here reimplements it and
/// nothing here should: an app-side slider against its own audio engine is a
/// different number from the one the hardware buttons move, and two volumes
/// that disagree is worse than one that is not ours.
///
/// The two glyphs are ours, and they are the reason this is a widget rather
/// than a line in [_Poster]. `MPVolumeView` is a bare track: at either end of
/// a page with no other horizontal control on it, it reads as an unexplained
/// rule. A small speaker at each end says what the rule is for, and says it in
/// the same faint ink the unplayed half of the seek line is set in — quiet
/// enough that this band sits below the transport in the reading order, which
/// is where it belongs.
class _Volume extends StatelessWidget {
  const _Volume();

  /// The speaker glyphs. Smaller than every other glyph on the page on
  /// purpose: these are labels for a control rather than controls, and drawing
  /// them at [_Identity._glyph] would offer two taps that do nothing.
  static const double _speaker = 16;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final faint = PosterSurface.inkFaintOf(context);

    return Row(
      children: [
        Icon(Icons.volume_down_rounded, size: _speaker, color: faint),
        const SizedBox(width: AppSpace.xs),
        Expanded(
          // Wrapped, and this is the fix for the one bug on this screen that
          // no amount of Flutter-side ordering could have reached: this is a
          // real UIKit view rather than something Flutter paints, so an action
          // sheet raised from the overflow was landing *under* it — a tinted
          // track and a white thumb sitting across the sheet's own rows. See
          // [Frontmost] for why that happens and why unmounting is the only
          // thing that answers it. The overflow menu, the queue sheet, the
          // sleep timer and every dialog all present a route above this one,
          // so all of them are covered by the one wrapper rather than each
          // needing to say so.
          child: Frontmost(
            height: _Poster.volume,
            child: VolumeSlider(color: ink, height: _Poster.volume),
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        Icon(Icons.volume_up_rounded, size: _speaker, color: faint),
      ],
    );
  }
}

/// The foot of the page: lyrics, the system output route, the queue.
///
/// ## Why three, evenly spread
///
/// There were four, in two clusters at opposite ends of a row — like, queue
/// and route on the left, sleep timer on the right — and the arrangement was
/// saying something that was not true. Two clusters reads as two categories,
/// and these were never two categories: they were four unrelated things that
/// happened to be the ones left over. The like belonged with the identity, and
/// it is there now; the sleep timer belonged in the overflow, and it is there
/// now, with the time remaining stated on the row.
///
/// What is left is three, evenly spread, and they *are* one category: three
/// other places to go with the song that is playing. Words for it, somewhere
/// to hear it, what is coming after it.
///
/// ## Why these are bare glyphs and not capsules
///
/// Both clusters used to sit inside a [GlassSurface] chip, tinted a few
/// percent off the field so that a translucent capsule would be visible
/// against an opaque background at all. That tint is the tell. Glass is a
/// material for letting something show through, and on a poster there is
/// nothing behind these controls but one flat colour — so the capsule was a
/// shape drawn to look like a material rather than a material doing a job, and
/// the tint was the cost of admitting it. [_Transport] states the rule this
/// footer had quietly stopped keeping: the page has no fills and no boxes, and
/// a control on it stays part of the poster rather than sitting on its own
/// little surface.
class _Actions extends StatelessWidget {
  const _Actions({required this.player, required this.onLyrics});

  final PlayerController player;

  /// The lyrics stage. Never null while a song is playing: unlike the video,
  /// the consent prompt for the Genius half lives inside the stage itself, so
  /// there is no fact about a plugin to check before offering it, and LRCLIB
  /// alone is always worth a look.
  final VoidCallback onLyrics;

  /// How big the system output-route glyph is drawn — the same number twice,
  /// for the same reason [_Poster.volume] is stated rather than defaulted: the
  /// [Frontmost] around it reserves this, and the two must not drift.
  static const double _routeGlyph = _Identity._glyph;

  @override
  Widget build(BuildContext context) {
    return Row(
      // Evenly, which is the whole composition of this row. Three glyphs of
      // one size at one weight with equal air between them read as three
      // equal options, which is exactly what they are — and it is what stops
      // any of them being mistaken for the transport a step above.
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _Glyph(
          icon: Icons.lyrics_rounded,
          semanticLabel: 'Show lyrics',
          iconSize: _Identity._glyph,
          quiet: true,
          onPressed: onLyrics,
        ),
        // The second native view on this page, wrapped for the same reason as
        // the volume slider above it: `AVRoutePickerView` is a `UiKitView`
        // too, and it sits in the band of the screen an action sheet's own
        // rows land on.
        //
        // Behind a platform check as well as inside [Frontmost], which reads
        // as one guard too many and is not. [Frontmost] passes its child
        // straight through off iOS, and off iOS that child is
        // [OutputRouteButton]'s own empty box — so the row would be reserving
        // a third of its width for a control that renders nothing on every
        // platform but one. Centred in a target of its own, because the glyphs
        // either side of it are 22 points inside 44 and a bare 22-point native
        // view set against them is a control half the size of its neighbours.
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
        _Glyph(
          icon: Icons.queue_music_rounded,
          semanticLabel: 'Up next',
          iconSize: _Identity._glyph,
          quiet: true,
          onPressed: () => showQueueSheet(context, player),
        ),
      ],
    );
  }
}

/// The one line on this page that says what is true right now.
///
/// Set between the two figures under the progress line, which is where Apple
/// puts "Dolby Atmos" and is the right slot for the same reason: it is beside
/// the numbers that describe the audio rather than among the words that name
/// the song.
///
/// It answers, in order of urgency:
///
/// * **A running sleep timer**, counting down. This was a glyph and a label in
///   the footer before, and it lost its permanent seat when the sleep timer
///   moved into the overflow — but "the music stops in four minutes" is
///   exactly the kind of fact this slot exists for, so it takes the slot while
///   it is true and gives it back when it is not.
/// * **Where the audio is coming from**, when that is not this device. The one
///   thing a streaming app never has to say. Silent when the file is on the
///   phone, because that is the normal case.
/// * **Nothing**, which is most of the time, and costs nothing: the figures
///   either side set the height of the row.
///
/// The timer wins when both are true. The source of the audio will still be
/// what it was in a minute; the countdown will not.
class _NowLabel extends StatelessWidget {
  const _NowLabel({required this.player, required this.track});

  final PlayerController player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final sleeping = context.select<PlayerController, bool>(
      (p) => p.sleepAt != null,
    );
    if (sleeping) return _SleepCountdown(player: player);

    if (track.isPlayableOffline) return const SizedBox.shrink();

    return Text(
      _sourceLabel(context, track).toUpperCase(),
      style: AppType.utility.copyWith(color: PosterSurface.inkSoftOf(context)),
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// What to call the place this audio is coming from.
  ///
  /// The library's own name when this phone knows it, and the state word
  /// otherwise — which covers the computer, where there is no registry to ask,
  /// and a song whose library has since been forgotten. Named where the name
  /// is known: "ON PC" was true of a phone that could be paired with exactly
  /// one computer and is a guess on one that can reach several. The controller
  /// is asked for only on the phone, the same guard every shared screen uses,
  /// because the computer does not register one; that branch is unreachable
  /// there anyway, since a computer's own files are always playable offline.
  ///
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

/// Counts a running sleep timer down, in [_NowLabel]'s slot.
///
/// Coarse while there is a while to go — "Sleeps in 44 min", refreshed every
/// twenty seconds — and second-by-second only in the last minute, when the
/// number is actually worth watching. A per-second tick for three quarters of
/// an hour would rebuild this subtree, and republish it to assistive
/// technology, far more often than anyone needs.
///
/// One line of small uppercase type and no glyph beside it, which is a change
/// from the chip this used to be at the foot of the page. The slot it now sits
/// in is bracketed by two mono figures and its height is set by them: an icon
/// and vertical padding here would make the row taller whenever a timer
/// happened to be running, and a band that changes height with a setting is
/// exactly the reflow the rest of this composition is built to avoid. The word
/// SLEEPS carries what the glyph was carrying.
///
/// Still a button — tapping it reopens the timer sheet, which is the shortest
/// route to cancelling or extending it, and is the one thing anybody wants
/// from a countdown they are reading.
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
        child: Text(
          'SLEEPS IN ${label.toUpperCase()}',
          // Full ink rather than the stepped-back ink the source label in the
          // same slot uses, and it is the one place on this page below the
          // title that asks for the eye. A countdown is the only thing this
          // screen ever says that stops being true if you do not read it.
          style: AppType.utility.copyWith(color: PosterSurface.inkOf(context)),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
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
    final message = context.select<PlayerController, String?>(
      (p) => p.lastError,
    );
    if (message == null) return const SizedBox.shrink();

    final kind = context.select<PlayerController, PlaybackFailure?>(
      (p) => p.lastFailure,
    );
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
          Text(headline, style: AppType.utility.copyWith(color: ink)),
          const SizedBox(height: AppSpace.xs),
          Text(message, style: AppType.metadata.copyWith(color: ink)),
        ],
      ),
    );
  }
}
