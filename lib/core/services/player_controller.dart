import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../models/track.dart';
import 'library_store.dart';
import 'queue_order.dart';

/// Where a track that isn't downloaded yet can be fetched from, right now.
///
/// More than a URL because a plugin's source is more than one: a service can
/// require headers to serve the bytes at all, and can hand back an address
/// that stops working after a few hours. Both facts have to travel with the
/// address or they are not facts anybody can act on.
class ResolvedSource {
  const ResolvedSource({
    required this.uri,
    this.headers = const {},
    this.expiresAt,
    this.duration,
    this.isHls = false,
    this.isDash = false,
  });

  final Uri uri;

  /// Whether [uri] is an HLS manifest rather than a single media file.
  ///
  /// just_audio's own [AudioSource.uri] guesses the stream type from the
  /// address's file extension, which is a plugin's business to know and
  /// this app's business to act on, not to reverse-engineer from a URL a
  /// service is free to shape however it likes. A resolver that knows better
  /// — because a plugin protocol told it — says so here instead.
  final bool isHls;

  /// Whether [uri] is a DASH manifest, for the same reason as [isHls].
  final bool isDash;

  /// Sent with every request for [uri], and nothing else is.
  ///
  /// The SDK is explicit that these are sufficient on their own — the host
  /// replays exactly what it was given and adds no cookies or credentials of
  /// its own — so an empty map means the address needs nothing, not that
  /// nobody thought about it.
  final Map<String, String> headers;

  /// When this address stops working, or null when nothing said it would.
  ///
  /// Null is the ordinary case: a file on a paired computer is served for as
  /// long as the computer is awake, and there is no moment to plan for.
  final DateTime? expiresAt;

  /// How long the audio at [uri] runs, when whoever resolved it knew exactly.
  ///
  /// Null for a paired computer, which serves the file the library already has
  /// a tagged length for, and for any plugin that does not say.
  final Duration? duration;

  bool get isStale {
    final at = expiresAt;
    return at != null && !DateTime.now().isBefore(at);
  }
}

/// Finds out where a track that isn't downloaded yet can be fetched from.
///
/// Returns null when nothing can serve it, which is the normal case away from
/// home — the player then refuses to start rather than hanging.
///
/// Asynchronous because one of the two things behind it is: a paired computer
/// is a lookup in a table this device already holds, but a plugin has to ask
/// its own service, and the answer can need a round trip and can expire.
typedef RemoteAudioResolver = Future<ResolvedSource?> Function(Track track);

/// One page of a station, as the player receives it.
///
/// Deliberately not a list. A station is endless and pages, so a caller has to
/// be told where to carry on from as well as what arrived — and, much more
/// importantly, it has to be told the difference between a page that happened
/// to be empty and a station that has ended. Those are different facts and
/// only one of them means stop.
class RadioPage {
  const RadioPage({this.tracks = const [], this.cursor});

  /// The station has run out. The only way that is ever said.
  static const ended = RadioPage();

  /// What arrived, already filtered to things worth queueing.
  final List<Track> tracks;

  /// Where the next page begins, and null once there is genuinely no more.
  final String? cursor;

  /// Whether to ask again.
  ///
  /// Defined by the cursor alone, and never by whether [tracks] is empty.
  /// Somebody's station returning nothing this page while still handing back
  /// a cursor is an ordinary event — it is what a source does when a whole
  /// page of its answer turned out to be things this app cannot play — and
  /// treating it as the end is how radio appears to stop at random.
  bool get hasMore => cursor != null;
}

/// Opens an endless station seeded by [seed], or null when nothing can.
///
/// Returns an opaque handle rather than anything this file has a type for.
/// That is the same arrangement [RemoteAudioResolver] already uses and it is
/// load-bearing for the same reason: this class plays audio and has no
/// business knowing where more of it comes from. The handle goes straight back
/// to [RadioPager] and is never looked inside.
typedef RadioOpener = Future<Object?> Function(Track seed);

/// Fetches the page of [station] following [cursor].
typedef RadioPager = Future<RadioPage> Function(Object station, String? cursor);

/// Whether a track could be played at all, answered without asking the
/// network.
///
/// Separate from [RemoteAudioResolver] because the two are asked at completely
/// different rates. This one runs over every track handed to [PlayerController.playAll]
/// — a whole album, a whole library on shuffle — purely to decide what belongs
/// in the queue, and it has to be a field read. Resolving is what happens to
/// the handful that survive.
///
/// It is the same answer every row on screen already draws itself from, so a
/// song the library shows as playable and a song the player agrees to start
/// cannot drift apart.
typedef PlayabilityCheck = bool Function(Track track);

/// Starts a native crossfade toward [queueIndex], where one exists.
///
/// A plain function type rather than a shared base class, because the
/// platforms that can answer it have nothing else in common: Windows and iOS
/// reach it through `JustAudioChannelCrossfade` (a wrapper this object never
/// sees directly, only the one method it hands over), Android through
/// `SoundEnginePlatform` — an id-capturing wrapper on the first two, a player
/// already in hand on the third. This object only needs the one call, so
/// that is the entire contract.
typedef NativeCrossfadeCall =
    Future<void> Function({
      required int queueIndex,
      required Duration fadeDuration,
      Duration position,
      Duration fadeElapsed,
    });

/// What happens when the queue runs out.
enum PlayerRepeat {
  /// Playback stops at the end of the queue.
  off,

  /// The queue starts again from the top.
  all,

  /// The current song repeats until told otherwise.
  one;

  PlayerRepeat get next => switch (this) {
    PlayerRepeat.off => PlayerRepeat.all,
    PlayerRepeat.all => PlayerRepeat.one,
    PlayerRepeat.one => PlayerRepeat.off,
  };
}

/// Which of the two bad answers the player is currently holding.
///
/// The distinction exists because the two read as completely different events
/// to the person holding the phone, and a single headline over both of them
/// tells one of the two a lie. Music that is on a computer which is asleep has
/// not failed at anything — nothing broke, nothing is corrupt, and there is a
/// perfectly good action to take about it. A file the engine choked on is the
/// other thing entirely.
///
/// Two values rather than one per message, because the screen that shows them
/// only has one decision to make — which of two headlines to set — and a
/// vocabulary with a member per sentence would be a vocabulary that has to
/// grow every time the copy is edited.
enum PlaybackFailure {
  /// The audio could not be got hold of: nothing on this device, no library
  /// answering, an address that has stopped working.
  unreachable,

  /// The audio was there and would not play: an unsupported format, a corrupt
  /// file, an engine that refused the source.
  broken,
}

/// Playback, queue and transport state.
///
/// The rule that makes the product work offline lives here: if a track has a
/// verified local file, that file is played. The computer is only ever a
/// fallback, never a requirement.
class PlayerController extends ChangeNotifier {
  /// How much of a stream the engine gathers before it will start, and how
  /// much it is allowed to hold while it runs.
  ///
  /// Both halves of this exist because of one report: tapping play on an
  /// hour-long track froze the app, and the same track at three minutes did
  /// not. Nothing here reads a file whole — a plugin resolves to a URL and the
  /// engine streams it — so length should not have mattered, and the reason it
  /// did is the default on each platform.
  ///
  /// On iOS, `automaticallyWaitsToMinimizeStalling` is on by default and means
  /// what it says: AVPlayer holds playback until it estimates it can get
  /// through *the item* without stalling. That estimate is a function of how
  /// long the item is, so a DJ set on a hotel connection can sit there
  /// gathering audio for a very long time with nothing on screen to say so —
  /// which is indistinguishable from a freeze, and is worse the longer the
  /// track. Off, with a stated buffer ahead of the playhead instead, the engine
  /// starts once it has forty seconds in hand and keeps filling as it goes. The
  /// trade is real and it is the right way round: a long track that starts now
  /// and may stall later beats one that might never start.
  ///
  /// On Android the equivalent risk is memory rather than patience. ExoPlayer
  /// buffers by time and will happily hold fifty seconds of a high-bitrate
  /// stream, so the cap that matters is the one in bytes — eight megabytes,
  /// which is far more than a compressed stream needs and far less than a
  /// low-end phone can be pushed over by. The time figures are ExoPlayer's own
  /// defaults, restated rather than changed, because the byte ceiling is the
  /// only part of this that was ever the problem.
  static const _buffering = AudioLoadConfiguration(
    darwinLoadControl: DarwinLoadControl(
      automaticallyWaitsToMinimizeStalling: false,
      preferredForwardBufferDuration: Duration(seconds: 40),
    ),
    androidLoadControl: AndroidLoadControl(targetBufferBytes: 8 * 1024 * 1024),
  );

  PlayerController({
    required LibraryStore library,
    AudioPlayer? player,
    AppDatabase? database,
    NativeCrossfadeCall? nativeCrossfade,
  }) : _library = library,
       _db = database,
       _nativeCrossfade = nativeCrossfade,
       _player =
           player ??
           AudioPlayer(
             audioLoadConfiguration: _buffering,
             // just_audio's own built-in interruption handling is switched
             // off, in favour of [_onInterruption] and [SoundController]'s
             // route-based pause-on-unplug, which is what left on would
             // fight below.
             //
             // On the interruption side, just_audio's default treats
             // [AudioInterruptionType.unknown] as a pause exactly the way
             // [_onInterruption] used to and no longer does — see that
             // method's doc comment for why that reads a plain background
             // swipe as a reason to stop. Left on, the engine would still
             // pause itself on every one, underneath [_onInterruption],
             // regardless of anything decided there.
             //
             // On the route side, it pauses on every `becomingNoisyEvent`
             // (headphones pulled out) unconditionally — which is the
             // built-in version of what [SoundController.pauseOnUnplug]
             // already does, deliberately, as a setting somebody can turn
             // off. Left on, turning that setting off would stop nothing:
             // the engine would keep pausing on unplug regardless of what
             // the switch said.
             handleInterruptions: false,
           ) {
    _restorePreferences();

    _indexSubscription = _player.currentIndexStream.listen((index) {
      // While a new queue is loading the platform still reports the outgoing
      // one, so ignore it until the load settles — otherwise tapping a song
      // starts a different song.
      if (_loading) return;
      if (index == null || index < 0 || index >= _queue.length) return;
      if (_index == index) return;
      // Before [_index] moves, because what is being judged is the song this
      // event is the end of rather than the one it is the start of.
      _judgeOutgoing();
      _index = index;
      // A new song is on, crossfaded in or not — whichever it was, the fade
      // toward it is done, and the next one has its own boundary to arm.
      _crossfadeArmedFor = null;
      _registerPlay();
      // The queue moved on, so the look-ahead moves with it. Unawaited on
      // purpose: this is work for a song two ahead of the one that just
      // started, and nothing on screen is waiting for it.
      unawaited(_resolveAhead());
      // And the station tops itself up before the queue runs dry rather than
      // at the moment it does, which is the one moment a round trip would be
      // heard as a gap. Also unawaited, and a cheap no-op until the tail is
      // actually close — see [_maybeExtendRadio].
      unawaited(_maybeExtendRadio());
      notifyListeners();
    });

    _stateSubscription = _player.playerStateStream.listen((state) {
      _lastPlayerState = state;
      // The last song of a queue is the one boundary no index change follows,
      // so without this the song somebody sat and listened to all the way to
      // the end of an album would be the one song of that album never recorded
      // as finished. [_judgeOutgoing] consumes what it reads, so a song that
      // reached this and the index change together is still only judged once.
      if (state.processingState == ProcessingState.completed) {
        _judgeOutgoing();
        // Unawaited: nothing here is on the critical path of this event, and
        // the songs it queues up have their own round trips to make.
        unawaited(_maybeKeepGoing());
      }
      notifyListeners();
    });

    _errorSubscription = _player.errorStream.listen((error) {
      // A streamed source that fails is very often a source that expired
      // earlier than whoever handed it over said it would, and the fix for
      // that is to ask again rather than to tell somebody playback failed.
      // Tried once per song per queue, so a genuinely dead address reports
      // itself rather than looping.
      if (_retryCurrentSource()) return;
      _reportEngineFailure(error, stage: 'playing');
      notifyListeners();
    });

    // Subscribed here rather than folded into the `map` on [positionStream],
    // because that stream has several listeners at once — the desktop strip,
    // the mini player and Now Playing can all be alive together — and a `map`
    // with a side effect in it would run the settle once per listener. One
    // subscription owned by the controller keeps the decision in one place.
    _positionSubscription = _player.positionStream.listen(_observePosition);

    // The engine is the only thing that knows how long the audio actually is.
    // Everything else in the app is repeating what a file's tags or a service's
    // metadata claimed, and for a plugin track that claim is scraped off a line
    // of display text.
    _durationSubscription = _player.durationStream.listen(_recordDuration);

    // Its own subscription rather than folded into the seek-settling one
    // above, for the same reason that one gives: one subscription, one
    // decision. This one watches for the moment a crossfade should start.
    _crossfadeSubscription = _player.positionStream.listen(_maybeArmCrossfade);
  }

  /// just_audio's front end, which is not the same thing as just_audio's
  /// player: on Windows and Android the engine underneath this object is
  /// `sound_engine`, so that the signal chain has somewhere to run. Nothing in
  /// this file can tell the difference, which is the point — the substitution
  /// is made once, in `main()`, and the reasoning lives there.
  final AudioPlayer _player;

  final LibraryStore _library;

  /// Optional, so tests can build a controller without a database.
  final AppDatabase? _db;

  /// Reaches whichever native crossfade this platform supports, if any. Null
  /// where none does yet, which is what makes [crossfadeSupported] a plain
  /// field read rather than a platform check this object would otherwise
  /// have to make itself. See [NativeCrossfadeCall].
  final NativeCrossfadeCall? _nativeCrossfade;

  StreamSubscription<int?>? _indexSubscription;
  StreamSubscription<PlayerState>? _stateSubscription;
  StreamSubscription<Object>? _errorSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  StreamSubscription<Duration>? _crossfadeSubscription;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;

  /// The running order — exactly what the player will play, in order.
  List<Track> _queue = const [];

  /// The same songs in the order they were handed over (album order, search
  /// results, …). Kept so turning shuffle off restores the real sequence.
  List<Track> _natural = const [];

  int _index = 0;
  String? _queueTitle;
  String? _lastError;
  PlaybackFailure? _lastFailure;
  PlayerState? _lastPlayerState;

  bool _shuffle = false;
  PlayerRepeat _repeat = PlayerRepeat.off;

  /// On unless somebody has turned it off. See [crossfadeLength].
  bool _crossfadeEnabled = true;

  /// On unless somebody has turned it off. See [_maybeKeepGoing].
  bool _nonstopEnabled = true;

  /// The id of the track a crossfade has already been started for, so a
  /// position stream ticking several times a second doesn't call
  /// [WindowsCrossfade.crossfadeTo] again on every tick inside the fade
  /// window. Cleared the moment the queue actually advances — see
  /// [_indexSubscription] — so the next boundary arms cleanly rather than
  /// staying "already armed" for a track that isn't playing anymore.
  String? _crossfadeArmedFor;

  final _random = math.Random();

  Timer? _sleepTimer;
  DateTime? _sleepAt;

  /// True between asking the platform to load a queue and that load settling.
  bool _loading = false;

  /// Incremented per load so a superseded load can't publish its result.
  int _loadGeneration = 0;

  /// Set by the app wiring so the player can stream from a connected computer
  /// or from a plugin's service.
  RemoteAudioResolver? remoteResolver;

  /// Set by the app wiring so the player can tell which songs belong in a
  /// queue without asking anything over the network. See [PlayabilityCheck].
  PlayabilityCheck? playabilityCheck;

  /// Set by the app wiring so nonstop can carry on into a station rather than
  /// only into the rest of this device's library. Null leaves nonstop exactly
  /// as it was — see [_pickMore].
  RadioOpener? radioOpener;

  /// The other half of [radioOpener]. Both or neither; one without the other
  /// is a station that can be started and never continued, so [_radioRefill]
  /// checks for both before it does anything.
  RadioPager? radioPager;

  /// The station currently feeding nonstop, as an opaque handle, and null
  /// when none is open.
  Object? _radio;

  /// Where the station left off. Null both before the first page and, once
  /// [_radioEnded] is set, after the last.
  String? _radioCursor;

  /// Whether this queue's station has been tried and is finished with —
  /// either because nothing could seed one or because a page came back empty
  /// with no cursor.
  ///
  /// Sticky per queue on purpose. Without it, every boundary of a long
  /// local-library nonstop run would re-ask the network whether a station
  /// exists for a seed that has already said no once.
  bool _radioEnded = false;

  /// True while a page is being fetched, so a boundary and a look-ahead
  /// arriving together cost one request rather than two.
  bool _radioBusy = false;

  /// Where each track in the queue is being fetched from.
  ///
  /// Keyed by track id and held across queue edits, which is what stops
  /// turning shuffle on from re-resolving twenty songs that were resolved
  /// forty seconds ago.
  final Map<String, ResolvedSource> _resolved = {};

  /// Told when a source turned out not to work, so whatever produced it can
  /// stop handing back the same dead address.
  ///
  /// A hook rather than a call into the plugin catalogue, for the reason
  /// `LibraryStore.likeSink` is one: this class plays audio and has no
  /// business knowing where a URL came from.
  void Function(Track track)? onSourceFailed;

  // ------------------------------------------------------------------ state

  AudioPlayer get raw => _player;
  List<Track> get queue => _queue;
  int get index => _index;
  String? get queueTitle => _queueTitle;

  /// The last thing that went wrong, in words a person can act on.
  ///
  /// Never an exception's own text and never a code — see
  /// [_describePlaybackError]. The raw failure goes to [Log] at the same
  /// moment, which is where a developer reading a tester's export finds the
  /// half this sentence deliberately leaves out.
  String? get lastError => _lastError;

  /// Which kind of failure [lastError] is describing, or null when there is
  /// none. Read by the player so it can headline the two differently.
  PlaybackFailure? get lastFailure => _lastFailure;

  Track? get current =>
      (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;

  bool get hasTrack => current != null;
  bool get isPlaying => _player.playing;

  bool get isBuffering =>
      _player.processingState == ProcessingState.loading ||
      _player.processingState == ProcessingState.buffering;

  bool get shuffle => _shuffle;
  PlayerRepeat get repeat => _repeat;

  /// Whether this build can actually run a crossfade, on this device, right
  /// now — not whether the person wants one. [setCrossfadeEnabled] means
  /// nothing where this is false, which is why Settings gates the whole
  /// control on it rather than showing a switch that would silently do
  /// nothing on two of three platforms.
  bool get crossfadeSupported => _nativeCrossfade != null;

  bool get crossfadeEnabled => _crossfadeEnabled;

  bool get nonstopEnabled => _nonstopEnabled;

  /// When playback will stop by itself, or null when no timer is set.
  DateTime? get sleepAt => _sleepAt;

  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return null;
    final left = at.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether the skip buttons should be live.
  ///
  /// Repeating the whole queue always leaves somewhere to go; otherwise it is
  /// plain position in the running order, because shuffling reorders [queue]
  /// itself rather than asking the platform to play it out of sequence.
  bool get hasNext {
    if (_queue.length < 2) return false;
    if (_repeat == PlayerRepeat.all) return true;
    return _index < _queue.length - 1;
  }

  bool get hasPrevious {
    if (_queue.length < 2) return false;
    if (_repeat == PlayerRepeat.all) return true;
    return _index > 0;
  }

  /// Positions in [queue] still to come, in the order they will really play.
  List<int> get upcomingIndices {
    if (_queue.isEmpty || _index + 1 >= _queue.length) return const [];
    return [for (var i = _index + 1; i < _queue.length; i++) i];
  }

  /// Where a seek asked to go, until the engine has actually got there.
  ///
  /// This is what stops the scrubber flickering. `seek` returns as soon as the
  /// request is made, but the position stream goes on reporting the *old*
  /// position for as long as the backend takes to move — a few frames on a
  /// local file, longer over the network. Every scrubber in the product
  /// released its drag value the instant it called `seek`, so the bar snapped
  /// back to where the song used to be, sat there for a tick or two, then
  /// jumped forward: drag to the middle of a six-minute song and it visibly
  /// bounces between the middle and thirteen seconds.
  ///
  /// Holding the target here rather than in each scrubber means the three of
  /// them — the full-screen player, the desktop strip and Now Playing's own
  /// line — cannot disagree about it, and a fourth one added later gets it
  /// without knowing the problem exists.
  Duration? _seekTarget;

  /// When the current seek was asked for, so a target can never stick forever
  /// if the engine simply never reports near it.
  DateTime? _seekAt;

  /// How close the engine has to land before the target is released.
  ///
  /// The stream ticks roughly five times a second during playback, so anything
  /// under about a quarter of a second is the same instant as far as a seek is
  /// concerned. Too tight and the target is held until the timeout on a backend
  /// that lands a hair off; too loose and the bar releases while the engine is
  /// still audibly somewhere else.
  static const _seekSettled = Duration(milliseconds: 500);

  /// The longest a target is held with no sign of the engine arriving.
  ///
  /// A seek that never lands — a source that failed, a track changed underneath
  /// it — must not leave the scrubber frozen at a position nothing is playing.
  static const _seekGivesUp = Duration(seconds: 3);

  /// What the interface should draw: the seek's destination while one is in
  /// flight, and the engine's own answer the rest of the time — never past the
  /// end of the audio.
  ///
  /// The clamp is not cosmetic. [duration] falls back to the tagged length when
  /// the engine has not reported one, and a tagged length is only ever as good
  /// as whoever wrote it: a plugin reads it off a line of display text, and a
  /// service that says 3:32 for a recording that runs 3:11 is not a rare event.
  /// Left unclamped, the bar carried on past the last note — still moving,
  /// still counting down, apparently mid-song — for as long as the difference
  /// lasted. The audio was over; only the drawing disagreed.
  ///
  /// The clamp keeps the drawing honest; [_recordDuration] is what stops the
  /// tagged length from being wrong again next time.
  Duration _displayed(Duration raw) {
    final total = duration;
    if (total <= Duration.zero || raw <= total) return _seekTarget ?? raw;
    return _seekTarget ?? total;
  }

  /// Settles any seek in flight, and remembers how far the song has got.
  ///
  /// Two jobs on one subscription deliberately. The note above
  /// [_positionSubscription] explains why this object owns exactly one listener
  /// on the position stream, and nothing about wanting to know where a song was
  /// left changes that argument — a second subscription would be a second place
  /// for the same decision to be made differently.
  void _observePosition(Duration raw) {
    _settleSeek(raw);

    // Recorded only while the engine and this object agree about which song is
    // playing, the same agreement [_recordDuration] insists on and for a
    // sharper version of the same reason. At a handover the engine has already
    // moved to the next item while [_index] has not, so the incoming song's
    // first position — a few milliseconds — would be filed against the outgoing
    // one. An album played end to end would then record twelve skips.
    if (_loading || _player.currentIndex != _index) return;

    // A final position event can arrive after the engine has already declared
    // the item complete — the same late event [_maybeArmCrossfade] guards
    // against. By then the song has been judged, and taking this would refill
    // what judging emptied and leave it to be judged a second time at the next
    // boundary.
    if (_lastPlayerState?.processingState == ProcessingState.completed) return;

    _observedTrack = current;
    _observedPosition = raw;
  }

  /// The song the position stream is currently describing, and where it had got
  /// to when it was last heard from.
  ///
  /// Held as a pair because neither half means anything alone: judging one song
  /// against another's position is exactly how a record played to the end gets
  /// written down as a skip. The [Track] itself rather than its id, so the
  /// judgement can be made entirely out of what was observed — by the time it
  /// happens the queue has moved on, and a lookup would be a lookup of the
  /// wrong song.
  Track? _observedTrack;
  Duration? _observedPosition;

  /// Below this fraction of a song, leaving is a skip rather than listening.
  ///
  /// A fifth, and a fraction rather than a number of seconds, because the same
  /// twenty seconds is most of a punk single and the introduction of a Mahler
  /// movement. The figure is deliberately generous: it has to sit past the
  /// point where somebody is still deciding whether they want this song, and
  /// past a false start where they meant to press something else, without
  /// reaching into the stretch where a song was genuinely being listened to
  /// before the phone rang.
  static const _skippedUnder = 0.2;

  /// Above this fraction, the song was heard rather than abandoned.
  ///
  /// Not 1.0, and not close to it. Almost nobody sits through an outro, and a
  /// threshold that demanded the last note would record most finished songs as
  /// abandoned in the last few seconds — the least informative moment there is.
  /// Six-sevenths of the way through, a song has been heard.
  static const _completedOver = 0.85;

  /// How long the song being judged runs.
  ///
  /// Deliberately not the [duration] getter, which answers about whatever is
  /// playing *now* — and by the moment a song is judged, that is the song after
  /// it, whose length the engine is already reporting. So this asks the two
  /// sources [duration] trusts most, in the same order, about a named track
  /// instead of about the current one.
  Duration _judgedLength(Track track) {
    final stated = _resolved[track.id]?.duration;
    if (stated != null && stated > Duration.zero) return stated;
    return track.duration;
  }

  /// Where this song's own audio actually stops being heard.
  ///
  /// [crossfadeLength] short of the end whenever a crossfade is really going to
  /// happen, because that is where the handover is: the next song is brought up
  /// underneath this one and the position of this one stops there. Measured
  /// against the raw length instead, the fraction a finished song reports
  /// depends on how long the song is — a five-minute track that played out
  /// reports 99%, a fifteen-second interlude that played out reports 87%, and a
  /// twelve-second one reports 83% and is written down as unfinished. The
  /// shorter the song the more certainly it would be misjudged, which is
  /// backwards: a short song is the easiest kind to finish.
  ///
  /// Zero adjustment when crossfade is switched off or the platform has none,
  /// so the arithmetic there is exactly what it would have been without any of
  /// this. Never moved past the start either — a song shorter than the fade has
  /// no earlier finish line to offer, and its own length is the honest answer.
  Duration _finishLine(Duration total) {
    if (!crossfadeSupported || !_crossfadeEnabled) return total;
    final handover = total - crossfadeLength;
    return handover > Duration.zero ? handover : total;
  }

  /// Decides what became of the song the queue has just left, and records it.
  ///
  /// Called from the two places a song can stop being the one playing: the
  /// queue advancing, and the queue running out. Both go through here rather
  /// than each writing its own answer, because the two would drift and the
  /// figures they write are the same figures.
  void _judgeOutgoing() {
    final track = _observedTrack;
    final reached = _observedPosition;
    // Consumed rather than read, which is what makes this safe to call twice.
    // It has to be: the last song of a queue reaches it through the state
    // stream and every other song reaches it through the index stream, and a
    // queue set to repeat reaches it through both at once.
    _observedTrack = null;
    _observedPosition = null;

    // A song nothing ever reported a position for. That is a queue swapped out
    // before its first tick, or a source that never started — and there is no
    // observation to write down, only an assumption that it was skipped, which
    // is the one thing worth not guessing at.
    if (track == null || reached == null) return;

    final total = _judgedLength(track);
    // A length nobody knows. Every judgement below is a fraction of this, and a
    // fraction of zero is not a small number — it would make every unmeasured
    // song a completion, which is the shape that would then be recommended back
    // to somebody as their favourite music.
    if (total <= Duration.zero) return;

    if (reached < total * _skippedUnder) {
      _library.registerSkip(track.id);
      return;
    }
    if (reached > _finishLine(total) * _completedOver) {
      _library.registerCompletion(track.id);
      return;
    }
    // Everything in between: not rejected, not finished, and the only one of
    // the three where where they got to is worth keeping.
    _library.registerResumePoint(track.id, reached);
  }

  /// Releases the target once the engine agrees, or once it has had long
  /// enough not to.
  void _settleSeek(Duration raw) {
    final target = _seekTarget;
    if (target == null) return;
    final arrived = (raw - target).abs() <= _seekSettled;
    final waited =
        _seekAt != null && DateTime.now().difference(_seekAt!) > _seekGivesUp;
    if (!arrived && !waited) return;
    _seekTarget = null;
    _seekAt = null;
  }

  /// The songs whose stored length has already been corrected this session.
  ///
  /// Once per song is enough: the engine reports a duration when a source loads
  /// and does not change its mind about it, and a row rewritten on every report
  /// would reload the library under whoever is reading it.
  final Set<String> _timed = {};

  /// How far the stored length may be out before it is worth rewriting.
  ///
  /// A second covers rounding — a service that states whole seconds against a
  /// container that knows milliseconds — and nothing that anybody would see.
  static const _durationDrift = Duration(seconds: 1);

  /// Replaces a song's tagged length with the one the audio actually has.
  ///
  /// The tagged length is a claim, and for anything that arrived over a network
  /// it is somebody else's claim: a plugin reads it off a subtitle such as
  /// `Artist • Album • 3:32`, which is rounded at best and describes a
  /// different upload of the same song at worst. That claim is what the seek
  /// bar falls back to before the engine has loaded the source — see
  /// [duration] — so a wrong one is a bar scaled to a song that is not playing.
  ///
  /// Writing the real figure back fixes it everywhere at once and permanently:
  /// the row is what the track list, the album page and the next session all
  /// read, so the second play of a song is drawn against its own length rather
  /// than against what a search result said about it.
  void _recordDuration(Duration? reported) {
    if (reported == null || reported <= Duration.zero) return;
    final track = current;
    final db = _db;
    if (track == null || db == null) return;

    // Only when the engine and this object agree about which song is playing.
    //
    // A duration arrives when a *source* loads, and during a queue swap the two
    // move independently: `_replaceQueue` sets `_index` before the engine has
    // been handed the new list, and index events are deliberately ignored while
    // that is in flight — so a report can land describing the song that is on
    // its way out while `current` already names the one coming in. Writing it
    // then stamps one song's length onto another, in the database, permanently.
    // The seek bar for that song is wrong from then on and re-playing it does
    // not help, because the wrong figure is now what the row says.
    //
    // Skipping the report costs nothing: the engine restates the duration once
    // the load settles.
    if (_loading || _player.currentIndex != _index) return;

    // Not over an answer that came from whoever resolved the audio.
    //
    // That figure is a fact about the bytes; this one is the engine's reading
    // of them, and the two are not equally good. For a file on this device
    // they agree and it does not matter. For a stream they can disagree badly
    // — a rendition whose container and codec disagree about a sample rate is
    // reported at twice its real length — and the damage is not confined to
    // the moment: this writes to the library, so one bad reading becomes the
    // stored length of that song for good, and every later play starts from
    // the wrong figure rather than correcting it.
    //
    // So where something authoritative exists, that is what the row gets, and
    // it is written by [_recordStatedDuration] rather than here.
    if (_resolved[track.id]?.duration != null) return;

    if ((track.duration - reported).abs() <= _durationDrift) return;
    // Marked only once there is something to write, so a track whose duration
    // arrives late still gets corrected on the report that carries it.
    if (!_timed.add(track.id)) return;

    _writeDuration(track, reported);
  }

  /// Writes the lengths the resolver stated, for the tracks it just resolved.
  ///
  /// Called once a queue's addresses are in hand rather than waiting for each
  /// song to be played, because by then the figures are already here and the
  /// rows they correct are the rows about to be drawn — a queue that lists ten
  /// songs at the wrong length and fixes each one as it reaches it is a list
  /// that rewrites itself under whoever is reading it.
  void _recordStatedDuration(Iterable<Track> tracks) {
    final db = _db;
    if (db == null) return;

    for (final track in tracks) {
      final stated = _resolved[track.id]?.duration;
      if (stated == null || stated <= Duration.zero) continue;
      if ((track.duration - stated).abs() <= _durationDrift) continue;
      // Marked with the same set the engine's answers use, so the two cannot
      // both write to one song and take turns overwriting each other.
      if (!_timed.add(track.id)) continue;
      _writeDuration(track, stated);
    }
  }

  /// Puts [length] on [track]'s row and everywhere the queue is holding a copy.
  void _writeDuration(Track track, Duration length) {
    final db = _db;
    if (db == null) return;

    final corrected = track.copyWith(duration: length);
    db.upsertTracks([corrected]);
    // The queue holds its own copies, and the one being played is the one the
    // mini player and Now Playing are reading. Left stale it would keep drawing
    // the wrong figure until the queue was rebuilt for some other reason.
    _queue = [
      for (final entry in _queue) entry.id == track.id ? corrected : entry,
    ];
    _library.reload();
    notifyListeners();
  }

  /// Forgets any seek in flight. Called wherever the position becomes
  /// meaningless — a new queue, a jump to another song, stopping altogether —
  /// because a target left over from the last track would pin the new one's
  /// scrubber to a time it has no reason to be at.
  void _clearSeek() {
    _seekTarget = null;
    _seekAt = null;
  }

  /// Playback position, sampled for display.
  ///
  /// The backend scales its emission rate to the length of the track, so a
  /// short one is reported roughly every frame. Nothing on screen can use that:
  /// a seek bar moves less than a pixel between frames. What it does do is
  /// rebuild a slider — and republish its accessibility node — sixty times a
  /// second, which on Windows leaves the platform's accessibility bridge
  /// rejecting the same malformed update every frame for as long as music is
  /// playing.
  ///
  /// A tenth of a second is finer than the eye resolves on a progress bar and
  /// an order of magnitude less work.
  Stream<Duration> get positionStream => _player.positionStream
      .map(_displayed)
      .distinct(
        (previous, next) =>
            (next - previous).abs() < const Duration(milliseconds: 100),
      );

  /// The unsampled stream, for anything that needs every update.
  Stream<Duration> get rawPositionStream =>
      _player.positionStream.map(_displayed);
  Stream<Duration> get bufferedPositionStream => _player.bufferedPositionStream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;

  /// How long the song being played actually runs.
  ///
  /// Three answers, in the order they deserve to be believed.
  ///
  /// **What resolved the audio said**, when it said anything. This is the only
  /// one of the three that is a fact about the bytes being decoded rather than
  /// a description of them, and it costs nothing — the plugin read it out of
  /// the same response that carried the address.
  ///
  /// **What the engine reports**, which is exact for a file on this device and
  /// is a moving target for anything else. It arrives late, it can be
  /// provisional while a stream buffers, and — this is the part that showed —
  /// a rendition whose container and codec disagree about a sample rate can
  /// have it out by a factor of two. That is what put a three-minute song on a
  /// six-minute scrubber, still counting down after the audio had stopped.
  ///
  /// **The tagged length**, last, because for anything that arrived over a
  /// network it is somebody else's claim about a recording rather than about
  /// this rendition of it. It is still worth having: it is the only one of the
  /// three available before a source loads, which is what keeps the bar from
  /// being empty for the first second of every song.
  Duration get duration {
    final stated = _resolved[current?.id]?.duration;
    if (stated != null && stated > Duration.zero) return stated;
    final reported = _player.duration;
    if (reported != null && reported > Duration.zero) return reported;
    return current?.duration ?? Duration.zero;
  }

  // -------------------------------------------------------------- transport

  /// Replaces the queue and starts playing.
  ///
  /// [startIndex] names the song to begin on. Omitting it means "no particular
  /// song", which is the difference between the two buttons on an album: Play
  /// starts at the top, Shuffle starts anywhere.
  ///
  /// Passing [shuffle] turns shuffle mode on or off as part of starting
  /// playback, so a Shuffle button leaves the toggle in the player reading
  /// "on" rather than quietly handing over a pre-scrambled list.
  ///
  /// [startAt] begins the first song part-way through, which is what turns a
  /// stored [Track.lastPosition] back into picking up where somebody left off.
  /// It is handed to the engine as the initial position rather than seeked
  /// after playback starts, and the difference is audible: a seek after the
  /// fact plays a fraction of a second from the top of the song first, which is
  /// exactly the "wrong song for a moment" that makes resuming feel broken.
  ///
  /// It is honoured only for the song [startIndex] actually names — see the
  /// guard below, which is doing more work than it looks like.
  Future<void> playAll(
    List<Track> tracks, {
    int? startIndex,
    String? queueTitle,
    bool? shuffle,
    Duration? startAt,
  }) async {
    final playable = tracks.where(_canPlay).toList();
    if (playable.isEmpty) {
      // Two different situations, and the advice for them is opposite. Nothing
      // downloaded *and nothing reachable* means the machines holding this
      // music are not around, and telling somebody to sync would be telling
      // them to do the one thing that also cannot happen right now.
      if (tracks.isEmpty) {
        // Nobody asked for anything, so there is nothing to report. What the
        // caller does about it is the caller's business — see `playAndShow`,
        // which is the one place that knows a person pressed a button.
        _clearFailure();
      } else {
        _noteFailure(
          // "Libraries", and "download" rather than "sync": sync is the
          // background operation that keeps a whole library in step, and what
          // is being suggested here is keeping these particular songs.
          'None of this is on this device, and the libraries holding it are '
          'not connected. Reconnect to one of them, or download these '
          'songs while you are in range.',
          PlaybackFailure.unreachable,
        );
        Log.warn(
          LogSubsystem.playback,
          'Queue refused: nothing playable',
          data: {'requested': tracks.length},
        );
      }
      notifyListeners();
      return;
    }

    if (shuffle != null) {
      _shuffle = shuffle;
      _persist(SettingKeys.shuffle, '$shuffle');
    }

    // Keep the requested song selected even when unplayable tracks were
    // filtered out of the queue.
    final anchor =
        (startIndex != null && startIndex >= 0 && startIndex < tracks.length)
        ? tracks[startIndex]
        : null;

    final running = _shuffle ? _rolled(playable, anchor) : playable;
    var resolvedIndex = anchor == null
        ? 0
        : running.indexWhere((t) => t.id == anchor.id);
    if (resolvedIndex < 0) resolvedIndex = 0;

    final generation = ++_loadGeneration;
    _loading = true;
    _retried.clear();
    // A new queue is a new station. Whatever was feeding the last one was
    // seeded by a song nobody is listening to any more, and carrying it over
    // would refill an album with neighbours of something else entirely.
    _forgetRadio();
    _natural = playable;
    _queue = running;
    _index = resolvedIndex;
    _queueTitle = queueTitle;
    _clearFailure();

    // Everything above this line is synchronous, and deliberately so. By the
    // time this call returns to its first `await` the queue is published, the
    // song is chosen and the listeners have been told — which is what lets
    // `playAndShow` raise the player on the same frame as the tap instead of
    // half a second later, behind a network round trip it has no reason to
    // wait for. Nothing below may be moved above it without breaking that.
    notifyListeners();

    Log.info(
      LogSubsystem.playback,
      'Queue starting',
      data: {
        'requested': tracks.length,
        'playable': playable.length,
        'index': resolvedIndex,
        'shuffle': _shuffle,
      },
    );

    try {
      // The song being started, and a couple behind it. Not the whole queue.
      //
      // ## Why this is a window rather than everything
      //
      // A plugin's address has to be asked for over the network and
      // `AudioSource.uri` wants a URI in hand, so something has to be resolved
      // before the engine can be handed anything. This used to resolve the
      // *entire* queue first, in parallel, on the reasoning that the engine
      // could then open a complete list immediately.
      //
      // What that actually bought was a wait proportional to the size of the
      // queue in front of the first note. Starting an album is twelve round
      // trips; starting a library on shuffle is hundreds, fired at once — and
      // a service answering a burst like that throttles it, so the slowest of
      // them decides when the music starts. Pressing play sat there for five to
      // twenty seconds, doing work for songs nobody had got to yet and might
      // never reach.
      //
      // Only the song being started has to exist before playback begins. The
      // two behind it are look-ahead, so an ordinary advance never waits, and
      // the rest are resolved as the queue moves — see [_resolveAhead]. A song
      // three minutes away has three minutes to be looked up in.
      //
      // The generation guard below already covers this await: a second tap
      // while an address is being looked up bumps the counter, and this load
      // publishes nothing.
      await _resolveNear(running, resolvedIndex);
      if (generation != _loadGeneration) return;

      final loading = _player.setAudioSources(
        [for (final track in running) _sourceFor(track)],
        initialIndex: resolvedIndex,
        initialPosition: _openingPosition(
          startAt,
          running[resolvedIndex],
          anchor,
        ),
      );

      // `play()` doesn't complete until playback *finishes*, so it must never
      // be awaited. Requesting it now — rather than after the load — means
      // sound starts the moment the source is ready.
      _requestPlay();

      await loading;

      // A newer request arrived while this one was loading; let it win.
      if (generation != _loadGeneration) return;

      await _applyModes();
      if (generation != _loadGeneration) return;

      _index = _player.currentIndex ?? resolvedIndex;
      _loading = false;
      _registerPlay();
    } on PlayerException catch (error, stack) {
      if (generation == _loadGeneration) {
        _loading = false;
        _reportEngineFailure(error, stack: stack, stage: 'opening the queue');
      }
    } catch (error, stack) {
      if (generation == _loadGeneration) {
        _loading = false;
        _reportEngineFailure(error, stack: stack, stage: 'opening the queue');
      }
    }
    if (!_disposed && generation == _loadGeneration) notifyListeners();
  }

  Future<void> playTrack(Track track, {String? queueTitle}) =>
      playAll([track], queueTitle: queueTitle);

  Future<void> togglePlayPause() async {
    if (!hasTrack) return;
    if (_player.playing) {
      await pause(reason: 'toggle');
    } else {
      _requestPlay();
    }
    notifyListeners();
  }

  /// Starts playback without waiting for it to finish.
  ///
  /// `AudioPlayer.play()` returns a future that completes only when the audio
  /// ends or is paused, so anything that awaits it stalls until then.
  void _requestPlay() {
    unawaited(
      _reassertPlaybackSession().then((_) => _player.play()).catchError((
        Object error,
        StackTrace stack,
      ) {
        _reportEngineFailure(error, stack: stack, stage: 'starting');
        notifyListeners();
      }),
    );
  }

  /// Puts the one shared iOS audio session back on `.playback` immediately
  /// before this object actually starts making sound.
  ///
  /// A real-device diagnostic caught the session sitting on
  /// `AVAudioSessionCategoryAmbient` *while a track was actively playing* —
  /// the category [LaunchSting] deliberately sets for the launch chime,
  /// never reasserted afterward. Ambient cannot keep playing once the app
  /// backgrounds and never gets a lock-screen Now Playing entry, which
  /// matches the bug exactly: audio present and the position clock ticking,
  /// nothing surviving a background swipe. [configureAudioSession] already
  /// sets this once at startup, but `AudioSession.configure` only decides
  /// what the *next* activation uses — it does not win back a category
  /// something else changed afterward, and startup is exactly where
  /// [LaunchSting]'s own ambient session and this one race with no ordering
  /// guaranteed between them. Redone here, on every explicit request to
  /// play, closes that race for good rather than depending on winning it
  /// once.
  Future<void> _reassertPlaybackSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (error) {
      // Best-effort: a session reconfigure failing here must not block
      // playback, which is what the rest of this method still tries to do
      // regardless.
      Log.debug(
        LogSubsystem.playback,
        'Could not reassert the playback session',
        data: {'error': error.toString()},
      );
    }
  }

  /// Stops playback where it stands, keeping the queue and position.
  ///
  /// Separate from [togglePlayPause] because the reason for pausing sometimes
  /// comes from outside the transport controls — headphones being unplugged,
  /// for instance — and those callers must not accidentally start playback.
  Future<void> pause({String reason = 'unspecified'}) async {
    if (!_player.playing) return;
    // TEMPORARY DIAGNOSTIC — every caller of pause() now says why, so a
    // background-pause report can show which one actually fired. Remove
    // once the swipe-up-pauses-audio bug is found.
    Log.debug(
      LogSubsystem.playback,
      'pause() called',
      data: {'reason': reason},
    );
    await _player.pause();
    notifyListeners();
  }

  /// TEMPORARY DIAGNOSTIC — snapshots the engine's own view of playback (not
  /// just the target [playing] flag [isPlaying] reads) at a lifecycle
  /// transition, so a background report can show whether the engine itself
  /// stalled — buffered ran dry, processing state stuck on buffering, rate
  /// silently zero — while `isPlaying` kept reporting true. Remove once the
  /// swipe-up-pauses-audio bug is found.
  void logLifecycleSnapshot(String state) {
    if (!hasTrack) return;
    Log.debug(
      LogSubsystem.playback,
      'Lifecycle snapshot',
      data: {
        'state': state,
        'playing': _player.playing,
        'processingState': _player.processingState.name,
        'positionMs': _player.position.inMilliseconds,
        'bufferedMs': _player.bufferedPosition.inMilliseconds,
      },
    );
    // TEMPORARY DIAGNOSTIC — tests the theory that the engine's own clock
    // keeps ticking (as the log above already shows it does) while iOS
    // silences actual output because this app isn't recognised as the
    // system's current Now Playing session. `secondaryAudioShouldBeSilencedHint`
    // is exactly the API Apple ties to that: true means "you're still active,
    // but something else owns Now Playing and you should mute yourself."
    // Fire-and-forget: platform channel calls are async and nothing here
    // should delay the lifecycle callback that triggered it. Remove once the
    // swipe-up-pauses-audio bug is found.
    if (Platform.isIOS) {
      unawaited(() async {
        try {
          final session = AVAudioSession();
          final category = await session.category;
          final active = await session.isOtherAudioPlaying;
          final silenced = await session.secondaryAudioShouldBeSilencedHint;
          Log.debug(
            LogSubsystem.playback,
            'AVAudioSession snapshot',
            data: {
              'state': state,
              'category': category.rawValue,
              'otherAudioPlaying': active,
              'secondaryAudioShouldBeSilenced': silenced,
            },
          );
        } catch (error) {
          Log.debug(
            LogSubsystem.playback,
            'AVAudioSession snapshot failed',
            data: {'state': state, 'error': error.toString()},
          );
        }
      }());
    }
  }

  Future<void> next() async {
    if (!hasNext) return;
    _clearSeek();
    await _player.seekToNext();
  }

  // ------------------------------------------------------------ audio session

  /// Configures this app's audio session and starts listening for
  /// interruptions — a phone call, Siri, another app taking audio focus.
  ///
  /// Called once from `main()` rather than from the constructor: this touches
  /// a platform channel, and plenty of this file's own tests build a
  /// [PlayerController] directly in a plain `test()` body with no Flutter
  /// binding alive to answer it. Fire-and-forget from the caller's side too —
  /// nothing here needs to be ready before playback can start.
  Future<void> configureAudioSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    _interruptionSubscription = session.interruptionEventStream.listen(
      _onInterruption,
    );
  }

  /// Reacts to another app taking audio focus, or giving it back.
  ///
  /// Deliberately asymmetric. The begin side pauses through [pause] — the same
  /// entry point headphones-unplugged already uses, for the same reason: this
  /// is not a person's tap and must not accidentally be read as one. The end
  /// side does nothing at all. Auto-resuming when a call ends would mean music
  /// starting on its own, in someone's pocket, after they hung up — which is
  /// the same call [SoundController]'s route handling already makes for a
  /// route returning after `pauseOnUnplug`, and the two are kept consistent on
  /// purpose.
  ///
  /// Only [AudioInterruptionType.pause] — Android's unambiguous focus-loss
  /// signal — calls [pause] directly. [AudioInterruptionType.unknown] does
  /// not, and that is deliberate rather than an omission: on iOS,
  /// `audio_session` reports *every* `began` interruption as `unknown`,
  /// because `AVAudioSessionInterruptionType.began` carries no information
  /// about whether it deserves a pause or a duck — that distinction only
  /// exists on `.ended`, via `shouldResume`. That includes real focus loss
  /// (a call, Siri) — but it is also what a phone reports when this app is
  /// simply being backgrounded, with nothing else asking for the speaker at
  /// all. Calling [pause] here treated every background swipe as if
  /// somebody had tapped pause, which is the opposite of what a background
  /// playback mode exists for.
  ///
  /// Dropping it costs nothing for a genuine interruption: the system
  /// deactivates this app's session as part of delivering one, which stops
  /// the engine's own `rate` regardless of anything this method does, and
  /// [_stateSubscription] already turns that into `isPlaying == false` for
  /// the UI. What this method decides is only whether *this app* additionally
  /// tells the engine to stop — which is exactly the part that must not
  /// happen for a false alarm.
  void _onInterruption(AudioInterruptionEvent event) {
    // TEMPORARY DIAGNOSTIC — logs every interruption event, begin or end,
    // regardless of type, so a background-pause report can show whether this
    // stream fired at all. Remove once the swipe-up-pauses-audio bug is
    // confirmed to have a different cause than the interruption stream.
    Log.debug(
      LogSubsystem.playback,
      'Interruption event',
      data: {'begin': event.begin, 'type': event.type.name},
    );

    if (!event.begin) return;
    if (event.type != AudioInterruptionType.pause) return;

    Log.info(
      LogSubsystem.playback,
      'Paused for an audio interruption',
      data: {'type': event.type.name},
    );
    unawaited(pause(reason: 'interruption'));
    // AudioInterruptionType.duck: intentionally a no-op — no volume control
    // exists on this controller today and duck events are rare for a
    // foreground music app.
  }

  // ------------------------------------------------------- shuffle & repeat

  /// Flips shuffle, re-rolling the running order when turning it on and
  /// restoring the original sequence when turning it off.
  ///
  /// The song playing right now keeps playing either way, from where it had
  /// got to — only what comes after it changes.
  Future<void> toggleShuffle() => setShuffle(!_shuffle);

  Future<void> setShuffle(bool enabled) async {
    if (_shuffle == enabled) return;
    _shuffle = enabled;
    _persist(SettingKeys.shuffle, '$enabled');

    final playing = current;
    if (playing == null) {
      notifyListeners();
      return;
    }

    final running = enabled ? _rolled(_natural, playing) : _natural;
    var index = running.indexWhere((track) => track.id == playing.id);
    if (index < 0) index = 0;

    await _replaceQueue(running, index);
    notifyListeners();
  }

  List<Track> _rolled(List<Track> tracks, Track? anchor) =>
      rollShuffled(tracks, anchor: anchor, random: _random);

  /// Steps off → repeat all → repeat one → off, the order every music player
  /// uses, so one control covers three states.
  Future<void> cycleRepeat() => setRepeat(_repeat.next);

  Future<void> setRepeat(PlayerRepeat mode) async {
    if (_repeat == mode) return;
    _repeat = mode;
    _persist(SettingKeys.repeatMode, mode.name);
    notifyListeners();
    await _applyModes();
    notifyListeners();
  }

  /// Pushes the repeat setting down to the platform.
  ///
  /// The platform's own shuffle stays off on purpose. Owning the running order
  /// here is what lets the queue be reordered while shuffled, keeps "Up next"
  /// honest without interrogating the backend, and means a backend with no
  /// shuffle support behaves identically to one that has it.
  Future<void> _applyModes() async {
    try {
      await _player.setShuffleModeEnabled(false);
      await _player.setLoopMode(switch (_repeat) {
        PlayerRepeat.off => LoopMode.off,
        PlayerRepeat.all => LoopMode.all,
        PlayerRepeat.one => LoopMode.one,
      });
    } catch (_) {
      // A backend that doesn't implement looping must not break playback; the
      // repeat button simply won't take effect there.
    }
  }

  // ----------------------------------------------------------------- crossfade

  /// How long every crossfade runs. One length, not a setting.
  ///
  /// Two seconds is the middle of the band that is safe on every source this
  /// app plays. The floor is about a second — anything shorter is a fumble
  /// rather than a fade, audible as a stumble between two songs instead of a
  /// join. The ceiling is where the risk starts: the whole fade has to be
  /// carried by a second decode running alongside the first, and on a plugin's
  /// stream that means an incoming connection holding up for the entire
  /// window before `CrossfadeSession`'s health check gives up and falls back to
  /// a cut (see the Android and iOS engines). Four seconds asks twice as much
  /// of that connection as two, for a difference nobody has ever asked to
  /// hear.
  ///
  /// It was a slider from one to eight seconds, and the top half of that range
  /// was the half that failed on the sources people actually stream. A number
  /// somebody has to choose is also a number they can choose wrongly — and a
  /// wrong one here is not a preference, it is a fade that gives up halfway
  /// and cuts. So the length is the app's answer now, and the switch below is
  /// all that is left: whether songs run into each other, or don't.
  static const crossfadeLength = Duration(seconds: 2);

  /// How long before track-end to start *preparing* the incoming source —
  /// building and warming up the second native player — rather than how long
  /// the audible fade itself runs.
  ///
  /// Every platform's crossfade session used to conflate the two: the incoming
  /// `AVPlayer`/`ExoPlayer`/`MediaSourceAudioInputNode` was built at the exact
  /// moment the fade was armed, so its own "become ready" latency ate directly
  /// into [crossfadeLength]'s two seconds — audible as a stutter or an abrupt
  /// jump even for a fully local file, since a fresh player object still needs
  /// a moment to become ready regardless of where its bytes live. This gives it
  /// several seconds of headroom to do that quietly, muted, before the audible
  /// ramp is allowed to begin. Comfortably larger than the health-confirm
  /// windows the native sessions already use to decide "this is really
  /// flowing" (150-600ms) — a guess at a safe margin, not a measured constant.
  static const crossfadePrepareLead = Duration(seconds: 5);

  Future<void> setCrossfadeEnabled(bool enabled) async {
    if (_crossfadeEnabled == enabled) return;
    _crossfadeEnabled = enabled;
    _persist(SettingKeys.crossfadeEnabled, '$enabled');
    notifyListeners();
  }

  Future<void> setNonstopEnabled(bool enabled) async {
    if (_nonstopEnabled == enabled) return;
    _nonstopEnabled = enabled;
    _persist(SettingKeys.nonstopEnabled, '$enabled');
    notifyListeners();
  }

  /// Arms the native crossfade once the current track has [crossfadePrepareLead]
  /// or less left to run — early enough for the incoming source to be built
  /// and warmed up quietly before the audible [crossfadeLength] ramp needs it.
  ///
  /// Watches [positionStream] rather than a timer armed once up front, because
  /// [duration] itself can still change underneath a playing song — a plugin's
  /// stated length can arrive after playback has already started, per
  /// [_recordStatedDuration] — so the one figure worth trusting is whatever the
  /// engine is reporting right now, read the same way [sleepAtEndOfTrack]
  /// already does.
  void _maybeArmCrossfade(Duration position) {
    if (!crossfadeSupported || !_crossfadeEnabled) return;
    // A final position event can arrive after the engine has already declared
    // the item complete. Without this gate a stale duration/position pair can
    // arm a second player after the source has ended, leaving two sessions
    // fighting over the output.
    if (_lastPlayerState?.processingState == ProcessingState.completed) return;
    // Fading a track into itself is a different feature — repeat-one exists
    // to hear the same recording again, not a self-overlapping remix of it.
    if (!hasNext || _repeat == PlayerRepeat.one) return;

    final track = current;
    if (track == null || _crossfadeArmedFor == track.id) return;

    final remaining = duration - position;
    if (remaining <= Duration.zero || remaining > crossfadePrepareLead) return;

    // Repeat-all can point "next" back at the top of the queue rather than
    // the following index — the same wraparound the engine's own advance
    // already resolves in [_applyModes]'s absence, just decided here because
    // this object is what owns the running order.
    final nextIndex = _index + 1 < _queue.length
        ? _index + 1
        : (_repeat == PlayerRepeat.all ? 0 : -1);
    if (nextIndex < 0) return;

    final nextTrack = _queue[nextIndex];
    // Racing ahead of resolution would hand the native side an address it
    // cannot yet reach. The look-ahead in [_resolveAhead] almost always wins
    // this race; when it doesn't, the ordinary gapless advance is still
    // there to fall back on for this one transition.
    if (!nextTrack.isPlayableOffline && _resolved[nextTrack.id] == null) {
      return;
    }

    _crossfadeArmedFor = track.id;
    unawaited(
      _nativeCrossfade!(
        queueIndex: nextIndex,
        fadeDuration: crossfadeLength,
        fadeElapsed: crossfadeLength - remaining,
      ),
    );
  }

  // ------------------------------------------------------------ sleep timer

  /// Stops playback after [duration]. Passing null cancels a pending timer.
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    if (duration == null || duration <= Duration.zero) {
      _sleepTimer = null;
      _sleepAt = null;
      notifyListeners();
      return;
    }

    _sleepAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () {
      _sleepTimer = null;
      _sleepAt = null;
      unawaited(pause(reason: 'sleep_timer'));
      notifyListeners();
    });
    notifyListeners();
  }

  /// Stops when the current song ends — the option people actually want when
  /// they're falling asleep mid-album.
  void sleepAtEndOfTrack() {
    final remaining = duration - _player.position;
    setSleepTimer(remaining > Duration.zero ? remaining : null);
  }

  // ---------------------------------------------------------- queue editing

  /// Drops a song from the queue without interrupting what's playing.
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;
    if (index == _index) {
      return; // Removing the current song is a skip, not an edit.
    }

    final dropped = _queue[index];
    final updated = [..._queue]..removeAt(index);
    if (updated.isEmpty) return stop();

    _natural = [..._natural]..removeWhere((track) => track.id == dropped.id);
    await _replaceQueue(updated, index < _index ? _index - 1 : _index);
    notifyListeners();
  }

  /// Reorders the queue, keeping the playing song selected wherever it lands.
  ///
  /// Works with shuffle on as well as off: the running order is this object's
  /// to arrange, so a drag means the same thing either way. While shuffled it
  /// rearranges this roll of the dice only — turning shuffle off still brings
  /// back the album's real sequence.
  ///
  /// [to] is the destination index *after* the song has been lifted out, which
  /// is what `ReorderableListView.onReorderItem` reports.
  Future<void> reorderQueue(int from, int to) async {
    if (from < 0 || from >= _queue.length) return;
    if (from == to) return;

    final updated = moveItem(_queue, from, to);
    if (!_shuffle) _natural = updated;

    final playing = _queue[_index];
    final index = updated.indexWhere((track) => track.id == playing.id);
    await _replaceQueue(updated, index < 0 ? _index : index);
    notifyListeners();
  }

  /// Restarts the current song if it's already a few seconds in — the standard
  /// music-player behaviour — otherwise steps back a track.
  Future<void> previous() async {
    if (_player.position > const Duration(seconds: 3) || !hasPrevious) {
      // Restarting the song is a seek like any other, and the bar has to hold
      // at zero rather than sliding back from wherever it was.
      await seek(Duration.zero);
      return;
    }
    _clearSeek();
    await _player.seekToPrevious();
  }

  /// Moves playback, and holds the scrubber at the destination until the engine
  /// actually gets there.
  ///
  /// The hold is the whole point — see [_seekTarget]. Without it the bar shows
  /// where the song used to be for as long as the backend takes to move, which
  /// on a drag reads as a flicker between the old position and the new one.
  Future<void> seek(Duration position) async {
    _seekTarget = position;
    _seekAt = DateTime.now();
    // So anything reading the position off a rebuild rather than off the stream
    // is holding the same answer as the scrubber beside it.
    notifyListeners();
    await _player.seek(position);
  }

  /// Jumps straight to a position in the queue, e.g. from the queue sheet.
  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= _queue.length || index == _index) return;
    _clearSeek();

    // Looked up before the jump rather than after it fails. Landing on a song
    // the window never reached is what happens when somebody scrolls the queue
    // and taps something twenty rows down, and the recovery path would get
    // there eventually — by starting it, failing, asking again and rebuilding
    // the queue, which is a stutter where a short wait would do.
    final target = _queue[index];
    if (!target.isPlayableOffline) {
      final held = _resolved[target.id];
      if (held == null || held.isStale) {
        final generation = _loadGeneration;
        await _resolveAll([target]);
        if (generation != _loadGeneration) return;
        if (index >= _queue.length) return;
        // The engine is still holding whatever stood in for this song, so it
        // has to be given the real one before being sent there.
        if (_resolved[target.id] != null) {
          try {
            await _player.insertAudioSource(index, _sourceFor(target));
            await _player.removeAudioSourceAt(index + 1);
          } catch (_) {
            // The playlist moved; the seek below still lands somewhere sane
            // and the error path can take it from there.
          }
        }
      }
    }

    await _player.seek(Duration.zero, index: index);
    // Judged here rather than left to the index stream, which will report this
    // move and find [_index] already equal to it and say nothing — see the
    // early return in [_indexSubscription]. A song jumped away from is a song
    // that was left, and it is the same departure as any other; without this it
    // would be the one kind the history never sees. Done before [_index] moves,
    // for the reason given there, and after the seek, so the position events in
    // between are rejected as belonging to the incoming song.
    _judgeOutgoing();
    _index = index;
    _registerPlay();
    unawaited(_resolveAhead());
    notifyListeners();
  }

  Future<void> stop() async {
    _clearSeek();
    await _player.stop();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _queue = const [];
    _natural = const [];
    _index = 0;
    _queueTitle = null;
    _forgetRadio();
    // The addresses go with the queue. Several of them expire, and a stopped
    // player is exactly the state that can sit for an hour before anything
    // happens next.
    _resolved.clear();
    _retried.clear();
    notifyListeners();
  }

  /// Queues a track to play directly after the current one.
  void playNext(Track track) {
    if (!_canPlay(track)) return;
    if (_queue.isEmpty) {
      unawaited(playTrack(track));
      return;
    }
    final updated = [..._queue]..insert(_index + 1, track);

    // Also give it a home in the unshuffled order, so turning shuffle off
    // doesn't silently drop a song the user explicitly queued.
    if (!_natural.any((t) => t.id == track.id)) {
      final natural = [..._natural];
      final at = natural.indexWhere((t) => t.id == _queue[_index].id);
      natural.insert(at < 0 ? natural.length : at + 1, track);
      _natural = natural;
    }

    unawaited(_replaceQueue(updated, _index));
  }

  Future<void> _replaceQueue(List<Track> tracks, int index) async {
    final position = _player.position;
    final generation = ++_loadGeneration;
    _loading = true;
    _queue = tracks;
    _index = index;
    notifyListeners();
    try {
      // Almost always a no-op: everything here was resolved when the queue was
      // built, and this method exists for shuffling, reordering and removing,
      // none of which change where the audio lives. It earns its place for
      // [playNext], which puts a song into a running queue that has never been
      // looked up.
      await _resolveAll(tracks);
      if (generation != _loadGeneration) return;

      await _player.setAudioSources(
        [for (final track in tracks) _sourceFor(track)],
        initialIndex: index,
        initialPosition: position,
      );
      // Rebuilding the sources resets the platform's loop mode.
      if (generation == _loadGeneration) await _applyModes();
    } finally {
      if (generation == _loadGeneration) _loading = false;
    }
  }

  /// How many songs are added at a time once the queue runs dry.
  ///
  /// Enough to cover a real stretch of listening without asking the library
  /// again on almost every boundary — the same "ask once, cover a while"
  /// shape [_lookAhead] uses for resolving addresses, just sized for tracks
  /// rather than round trips.
  static const _nonstopBatchSize = 20;

  /// Refills the queue with more of what's available, rather than letting
  /// music just stop.
  ///
  /// Reachable only at the one moment [ProcessingState.completed] actually
  /// means "the engine has nowhere left to go" — the same reading the
  /// queue-end dig card upstairs relies on. A queue set to repeat never
  /// reaches here at all: [PlayerRepeat.all] and [PlayerRepeat.one] are
  /// handed straight to just_audio's own `LoopMode`, which loops the engine
  /// before it ever reports itself finished. The `hasNext`/`repeat` checks
  /// below are stated anyway, because a mode delegated to another package's
  /// enum is exactly the kind of fact a future refactor there could quietly
  /// invalidate.
  Future<void> _maybeKeepGoing() async {
    if (!_nonstopEnabled) return;
    if (_repeat != PlayerRepeat.off) return;
    if (_queue.isEmpty || hasNext) return;

    // The station first, this device's own library second. Both are "more
    // music"; only one of them is more music *like this*, and a source that
    // can say what comes after a song is a better answer than a shuffle of
    // everything on the phone. The local path is untouched below it and is
    // still the whole of nonstop for a library with no plugins at all.
    final more = await _radioRefill();
    if (more.isEmpty) {
      final local = _pickMore();
      if (local.isEmpty) return;
      await _extendQueue(local, fromRadio: false);
      return;
    }
    await _extendQueue(more, fromRadio: true);
  }

  /// Adds [more] to the running queue and hands the engine the longer list.
  Future<void> _extendQueue(List<Track> more, {required bool fromRadio}) async {
    final startIndex = _queue.length;
    final extended = [..._queue, ...more];
    final generation = ++_loadGeneration;
    _loading = true;
    _natural = [..._natural, ...more];
    _queue = extended;
    notifyListeners();

    try {
      await _resolveNear(extended, startIndex);
      if (generation != _loadGeneration) return;

      await _player.setAudioSources([
        for (final track in extended) _sourceFor(track),
      ], initialIndex: startIndex);
      if (generation != _loadGeneration) return;

      await _applyModes();
      if (generation != _loadGeneration) return;

      _index = _player.currentIndex ?? startIndex;
      _loading = false;
      _requestPlay();
      _registerPlay();

      Log.info(
        LogSubsystem.playback,
        'Nonstop refilled the queue',
        data: {'added': more.length, 'from': fromRadio ? 'radio' : 'library'},
      );
    } catch (error, stack) {
      if (generation == _loadGeneration) {
        _loading = false;
        _reportEngineFailure(error, stack: stack, stage: 'continuing nonstop');
      }
    }
    if (!_disposed && generation == _loadGeneration) notifyListeners();
  }

  /// How close to the end of the queue the station tops itself up.
  ///
  /// A station's page is a network round trip, and asking for it at the exact
  /// moment the last song ends means a gap. Three songs ahead is far enough
  /// that even a slow answer lands before anybody could reach the end and
  /// near enough that a queue somebody is about to abandon has not fetched
  /// half an hour of music nobody will hear.
  static const _radioLookAhead = 3;

  /// How many consecutive empty-but-continuing pages to follow before giving
  /// up on a station.
  ///
  /// Not a correctness rule — an empty page with a cursor genuinely means
  /// "ask again", and following it is the whole point — but a stop against a
  /// source whose cursor never terminates and never returns anything, which
  /// would otherwise be an infinite loop of network requests inside one
  /// refill.
  static const _radioEmptyPageLimit = 5;

  /// Tops the station up before the queue actually runs out.
  ///
  /// Called on every song boundary rather than only at the end, because the
  /// end is the one moment where the round trip is audible. A no-op unless
  /// there are fewer than [_radioLookAhead] songs left after the current one.
  Future<void> _maybeExtendRadio() async {
    if (!_nonstopEnabled) return;
    if (_repeat != PlayerRepeat.off) return;
    if (_radioBusy || _radioEnded) return;
    if (_queue.isEmpty) return;
    if (_queue.length - _index - 1 > _radioLookAhead) return;

    final more = await _radioRefill();
    if (more.isEmpty) return;
    await _extendQueue(more, fromRadio: true);
  }

  /// The next batch of songs from the station, or an empty list when there is
  /// no station to be had.
  ///
  /// An empty list is the caller's signal to fall back to [_pickMore], and it
  /// covers every way this can decline: no wiring, a seed that cannot start a
  /// station, a station that has ended, a page that failed. That is
  /// deliberate — nonstop's promise is that the music does not stop, and the
  /// local library is always there to keep it.
  Future<List<Track>> _radioRefill() async {
    final opener = radioOpener;
    final pager = radioPager;
    if (opener == null || pager == null) return const [];
    if (_radioEnded || _radioBusy) return const [];

    final seed = current;
    if (seed == null) return const [];

    _radioBusy = true;
    try {
      if (_radio == null) {
        // Asked of the song actually playing rather than of whatever started
        // the queue: a station seeded by where somebody has *got to* is the
        // one they are more likely to want, and by the time nonstop runs the
        // two are usually not the same song.
        final station = await opener(seed);
        if (station == null) {
          _radioEnded = true;
          return const [];
        }
        _radio = station;
        _radioCursor = null;
      }

      final station = _radio!;
      final heard = {for (final track in _queue) track.id};

      for (var attempt = 0; attempt < _radioEmptyPageLimit; attempt++) {
        final page = await pager(station, _radioCursor);
        _radioCursor = page.cursor;

        final fresh = [
          for (final track in page.tracks)
            if (!heard.contains(track.id) && _canPlay(track)) track,
        ];
        if (fresh.isNotEmpty) return fresh;

        // Nothing usable this page. Whether that is the end is decided by the
        // cursor and by nothing else — see [RadioPage.hasMore], and see the
        // failure it exists to prevent.
        if (!page.hasMore) {
          _radioEnded = true;
          _radio = null;
          return const [];
        }
      }

      // Several pages in a row with nothing on them. The station has not said
      // it is over, so it is not marked as over — the cursor is kept and the
      // next boundary picks up exactly where this left off — but this refill
      // gives up rather than spinning, and the local library covers the gap.
      return const [];
    } catch (error) {
      // A station that could not be reached is not a reason for the music to
      // stop, so this is logged and the caller falls through to the library.
      // The station is *not* ended: a phone that changed network mid-page has
      // not run out of music.
      Log.warn(LogSubsystem.playback, 'Radio refill failed', error: error);
      return const [];
    } finally {
      _radioBusy = false;
    }
  }

  /// Drops the station, so the next refill starts a new one from whatever is
  /// playing then.
  void _forgetRadio() {
    _radio = null;
    _radioCursor = null;
    _radioEnded = false;
  }

  /// The next batch of songs nonstop should add, picked from what this device
  /// can actually play right now — never a network guess about what somebody
  /// might like, only the same playability [_canPlay] already gates every
  /// other queue on.
  ///
  /// Excludes everything already in this listening session's queue, so a
  /// refill does not hand back the song that just finished. Once nothing
  /// playable is left unheard — the whole library has had a turn — the
  /// exclusion is dropped and the pool opens back up to everything again,
  /// which is what makes nonstop loop rather than dry up.
  List<Track> _pickMore() {
    final pool = _library.tracks.where(_canPlay).toList();
    if (pool.isEmpty) return const [];

    final heard = {for (final track in _queue) track.id};
    var candidates = pool.where((track) => !heard.contains(track.id)).toList();
    if (candidates.isEmpty) candidates = pool;

    candidates.shuffle(_random);
    return candidates.take(_nonstopBatchSize).toList();
  }

  void clearError() {
    _clearFailure();
    notifyListeners();
  }

  /// Records bad news without announcing it.
  ///
  /// The message and its kind are set together, in one call, because they are
  /// two halves of one fact and the way a pair like that rots is by being
  /// assigned in six different places, five of which get updated. Nothing here
  /// notifies: every caller is already in the middle of a change that ends in
  /// its own [notifyListeners], and a helper that notified as well would send
  /// two rebuilds for one event.
  void _noteFailure(String message, PlaybackFailure kind) {
    _lastError = message;
    _lastFailure = kind;
  }

  void _clearFailure() {
    _lastError = null;
    _lastFailure = null;
  }

  /// Turns something the engine threw into a sentence, and files the original.
  ///
  /// This is the whole of the "the interface says what happened, the log says
  /// why" rule in one place. The person gets a plain sentence about their
  /// music; the exception — with its stack, its `OSStatus`, its HTTP status,
  /// whatever else it was carrying — goes to [Log] at the same instant, which
  /// is what makes the failure recoverable from a tester's export rather than
  /// only from their description of it.
  ///
  /// [stage] says which part of playback was in progress, because the same
  /// exception means different things arriving from a queue that was still
  /// opening and from one that had been playing for two minutes.
  void _reportEngineFailure(
    Object error, {
    required String stage,
    StackTrace? stack,
  }) {
    final (message, kind) = _describePlaybackError(error);
    _noteFailure(message, kind);

    final track = current;
    Log.error(
      LogSubsystem.playback,
      'Playback failed',
      data: {
        'stage': stage,
        'track': track?.id,
        'format': track?.format,
        'offline': track?.isPlayableOffline,
        'kind': kind.name,
      },
      error: error,
      stack: stack,
    );
  }

  // --------------------------------------------------------------- internals

  void _restorePreferences() {
    final db = _db;
    if (db == null) return;
    _shuffle = db.getBoolSetting(SettingKeys.shuffle);
    final stored = db.getSetting(SettingKeys.repeatMode);
    _repeat = PlayerRepeat.values.firstWhere(
      (mode) => mode.name == stored,
      orElse: () => PlayerRepeat.off,
    );
    // On unless this library holds somebody's decision to the contrary. The
    // row is only ever written by the switch, so "absent" means nobody has
    // been asked yet rather than "off" — an install that predates the default
    // therefore gets the crossfade too, while one where it was deliberately
    // turned off stays off through the change.
    //
    // Any length such an install had stored is not read back. There is one
    // length now, and it is [crossfadeLength]; the old row is left where it is
    // rather than migrated, since deleting settings a downgrade might still
    // want is a worse trade than an ignored key.
    _crossfadeEnabled = db.getBoolSetting(
      SettingKeys.crossfadeEnabled,
      fallback: true,
    );
    _nonstopEnabled = db.getBoolSetting(
      SettingKeys.nonstopEnabled,
      fallback: true,
    );
  }

  void _persist(String key, String value) => _db?.setSetting(key, value);

  bool _canPlay(Track track) {
    if (track.isPlayableOffline) return true;
    return playabilityCheck?.call(track) ?? false;
  }

  /// Finds an address for every track in [tracks] that needs one.
  ///
  /// All at once rather than one after another. A queue of plugin tracks is a
  /// queue of network lookups, and doing them in sequence would put the whole
  /// album's round trips in front of the first note.
  ///
  /// Anything already resolved and still valid is left alone, which is what
  /// makes turning shuffle on or dragging the queue about free: those rebuild
  /// the sources but change nothing about where the audio lives.
  ///
  /// A track whose address cannot be found is left out of the map rather than
  /// failing the load. [_sourceFor] then falls back, and the one song that
  /// could not be reached is the one song that does not play — which is a far
  /// better outcome than a queue that refuses to start.
  Future<void> _resolveAll(List<Track> tracks) async {
    final resolver = remoteResolver;
    if (resolver == null) return;

    final pending = <Track>[];
    for (final track in tracks) {
      if (track.isPlayableOffline) continue;
      final held = _resolved[track.id];
      if (held != null && !held.isStale) continue;
      pending.add(track);
    }
    if (pending.isEmpty) return;

    await Future.wait([
      for (final track in pending)
        resolver(track)
            .then((source) {
              if (source != null) {
                _resolved[track.id] = source;
                return;
              }
              // An answer of "nowhere", which is not an exception and is the
              // ordinary shape of being away from home. Worth a line all the
              // same: it is the reason a track will not start, and without one
              // the log shows a queue opening and then nothing at all.
              Log.warn(
                LogSubsystem.playback,
                'No source offered for a track',
                data: {'track': track.id},
              );
            })
            .catchError((Object error, StackTrace stack) {
              // Still swallowed as far as the queue is concerned. The
              // resolver's own failures are already described in the library —
              // a plugin that cannot answer says so on the row — and a thrown
              // exception here would take the rest of the queue down with the
              // one song it was about. What has changed is that it is no
              // longer swallowed as far as *we* are concerned: "the song did
              // nothing when I pressed play" is one of the two reports this
              // subsystem exists to explain, and this is the branch that
              // produces it silently.
              _resolved.remove(track.id);
              Log.warn(
                LogSubsystem.playback,
                'Could not find an address for a track',
                data: {'track': track.id},
                error: error,
              );
            }),
    ]);

    _recordStatedDuration(pending);
  }

  /// How many songs past the one being started are looked up with it.
  ///
  /// Two is enough that an ordinary advance never waits — the next song is
  /// already resolved before the current one ends, and the one after it is
  /// found while that plays — and small enough that pressing play costs one
  /// round trip's wait rather than a queue's worth.
  static const _lookAhead = 2;

  /// Resolves the song at [index] and the [_lookAhead] behind it.
  Future<void> _resolveNear(List<Track> queue, int index) => _resolveAll([
    for (var i = index; i < queue.length && i <= index + _lookAhead; i++)
      queue[i],
  ]);

  /// Looks up the songs coming next, and hands them to the engine in place.
  ///
  /// Called as the queue advances rather than when it is built. Everything it
  /// resolves is *ahead* of what is playing, which is what makes replacing
  /// those entries safe: the item under the needle is never one of them, so
  /// nothing being edited is being decoded.
  ///
  /// The swap is an insert followed by a remove rather than the other way
  /// round. Removing first would leave the list a song short for as long as the
  /// two calls take, and a queue that briefly loses an entry is a queue that
  /// can briefly advance to the wrong one.
  Future<void> _resolveAhead() async {
    if (remoteResolver == null) return;
    final generation = _loadGeneration;
    final queue = _queue;
    final from = _index + 1;

    for (var i = from; i < queue.length && i <= _index + _lookAhead; i++) {
      final track = queue[i];
      if (track.isPlayableOffline) continue;
      final held = _resolved[track.id];
      if (held != null && !held.isStale) continue;

      await _resolveAll([track]);
      // Everything below reads state that the await above gave other things a
      // chance to replace.
      if (generation != _loadGeneration || !identical(queue, _queue)) return;
      if (_resolved[track.id] == null) continue;
      if (i == _player.currentIndex) continue;

      try {
        await _player.insertAudioSource(i, _sourceFor(track));
        await _player.removeAudioSourceAt(i + 1);
      } catch (_) {
        // The playlist moved underneath this — a reorder, a removal, a new
        // queue. The address is still cached either way, so whatever rebuilds
        // the sources next will use it; there is nothing here worth reporting.
        return;
      }
    }
  }

  /// Asks again for the current song's address, once.
  ///
  /// Returns true when a retry was started, which is the caller's signal to
  /// say nothing yet: an expired URL that is about to be replaced is not
  /// something worth putting an error message on screen about.
  ///
  /// Only ever for a streamed song. A local file that will not play is a file
  /// that is corrupt or gone, and asking for it a second time answers nothing.
  bool _retryCurrentSource() {
    final track = current;
    if (track == null) return false;
    if (track.isPlayableOffline) return false;
    if (!_retried.add(track.id)) return false;

    // Held rather than required. This used to refuse unless an address was
    // already cached, on the reasoning that a source can only *expire* if it
    // once existed. That stopped being the only way to arrive here: a queue is
    // resolved a window at a time now, so somebody who skips far past the
    // look-ahead lands on a song that was never looked up at all — and of the
    // two, that one is the more recoverable, because the answer is one request
    // away rather than a repeat of one that just failed.
    _resolved.remove(track.id);
    onSourceFailed?.call(track);

    Log.info(
      LogSubsystem.playback,
      'Source failed, asking for a fresh address',
      data: {'track': track.id},
    );

    unawaited(() async {
      final generation = _loadGeneration;
      await _resolveAll([track]);
      if (generation != _loadGeneration) return;
      if (_resolved[track.id] == null) {
        // The second answer was no better than the first. Now it is worth
        // saying so.
        _noteFailure(
          'This song could not be reached. It may have moved, or the service '
          'holding it may be unavailable right now.',
          PlaybackFailure.unreachable,
        );
        Log.error(
          LogSubsystem.playback,
          'Retry found no source either',
          data: {'track': track.id},
        );
        notifyListeners();
        return;
      }
      await _replaceQueue(_queue, _index);
      _requestPlay();
    }());
    return true;
  }

  /// Songs whose address has already been asked for a second time.
  ///
  /// Cleared with every new queue, so the same song started again tomorrow
  /// gets its retry back. Holding it across queues would mean one bad evening
  /// permanently costing a song its second chance.
  final Set<String> _retried = {};

  /// Local file first, always. Streaming exists only so a song can be heard
  /// before it finishes syncing, or because the library it belongs to is one
  /// nothing can be kept from.
  ///
  /// The tag carries whichever duration this object currently trusts most —
  /// see [duration] — rather than [Track.duration] on its own. That figure is
  /// a database column, and a queue is often built the instant a stream
  /// resolves, before [_recordStatedDuration] has had a chance to write the
  /// resolver's answer back to it. Reading [_resolved] directly here closes
  /// that gap: the address and its stated length arrive together, in the same
  /// [ResolvedSource], so nothing about waiting for one to catch up to the
  /// other.
  ///
  /// This is also the only figure that reaches iOS's lock screen and Control
  /// Center. `just_audio_background` publishes whatever the *engine* reports
  /// as a track's duration, correcting its own notification the moment the
  /// two disagree — a good instinct aimed at the wrong number for a plugin
  /// track, where the engine's reading is the one this app already learned
  /// not to trust. Nothing this object writes to the database afterwards is
  /// in time to stop that first, wrong publish.
  AudioSource _sourceFor(Track track) {
    final stated = _resolved[track.id]?.duration;
    final trusted = (stated != null && stated > Duration.zero)
        ? stated
        : (track.duration > Duration.zero ? track.duration : null);

    // Absent rather than empty: these two are nullable on [MediaItem] and the
    // lock screen and Control Center draw nothing for a null, where an empty
    // string still reserves the line it would have filled.
    final tag = MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist.trim().isEmpty ? null : track.artist,
      album: track.album.trim().isEmpty ? null : track.album,
      duration: trusted,
      artUri: track.artworkPath == null ? null : Uri.file(track.artworkPath!),
    );

    final local = track.playablePath;
    if (track.isPlayableOffline && local != null) {
      return AudioSource.file(local, tag: tag);
    }

    final remote = _resolved[track.id];
    if (remote != null) {
      // Empty is the common case and costs nothing; a plugin's service that
      // requires a user agent or a referer is the case this exists for, and
      // the SDK promises these are sufficient on their own.
      final headers = remote.headers.isEmpty ? null : remote.headers;

      // A manifest, not a single file — just_audio's own `AudioSource.uri`
      // only guesses this from the address's file extension, and a signed
      // CDN url is under no obligation to carry one that survives the
      // query string. The resolver already knows which this is because a
      // plugin protocol told it, which is a fact worth acting on rather
      // than re-guessing. Clipping to the stated length is skipped here:
      // an adaptive manifest carries its own end, and clipping one is not
      // the same operation clipping a single file is.
      if (remote.isHls) {
        return HlsAudioSource(remote.uri, headers: headers, tag: tag);
      }
      if (remote.isDash) {
        return DashAudioSource(remote.uri, headers: headers, tag: tag);
      }

      // When the resolver stated exactly how long this stream runs, that is
      // enforced as a hard stop rather than left as a number this app prints
      // over whatever the engine decides to do.
      //
      // A rendition whose container and codec disagree about a sample rate
      // can have the engine's own reading of it out by a factor of two — see
      // [_recordDuration] — and that used to cost more than a wrong figure on
      // screen. Auto-advance in just_audio fires off the engine actually
      // reaching the end of the stream, so a track whose real audio stopped
      // at three minutes but whose container claims six sat there for the
      // three minutes' difference before the queue moved on: not frozen,
      // just waiting on bytes that were never coming.
      //
      // Clipping to the stated length turns that claim into where playback
      // *actually* ends. The engine reaches it, reports it as the track's own
      // duration from then on, and stops precisely there rather than
      // eventually — so the two things this was ever about follow from the
      // one change: nothing left to wait out, and nothing left for
      // just_audio_background to "correct" back to the wrong number.
      //
      // The tag belongs on the clip itself, not the source inside it — a
      // wrapped source is what `just_audio_background` actually reads when
      // walking the queue.
      if (stated != null && stated > Duration.zero) {
        return ClippingAudioSource(
          child: AudioSource.uri(remote.uri, headers: headers),
          end: stated,
          tag: tag,
        );
      }
      return AudioSource.uri(remote.uri, headers: headers, tag: tag);
    }

    // Should be unreachable — playAll filters these out — but a missing file
    // must not crash the player.
    return AudioSource.file(local ?? '', tag: tag);
  }

  /// Where the queue's first song should open, given what the caller asked for.
  ///
  /// Three ways a requested [startAt] is refused, and each one is a bug that
  /// would otherwise be very hard to recognise from the outside.
  ///
  /// **The song moved.** [playAll] filters unplayable tracks out and may roll
  /// the list for shuffle, so the track that ends up at the opening index is
  /// not always the one [startIndex] named. A position is a fact about one
  /// recording; carrying it onto whatever the roll landed on would drop
  /// somebody two minutes into a song they did not choose, which reads as the
  /// app losing its place rather than as the shuffle it actually was. So the
  /// position is taken only when [opening] is still the [anchor].
  ///
  /// **No song was named at all.** `startAt` without a `startIndex` is a
  /// caller asking to begin part-way through "whatever comes first", which is
  /// not a thing anybody means.
  ///
  /// **The position is at or past the end.** A stored resume point is written
  /// only for a song left in the middle — the judging in [_judgeOutgoing]
  /// clears it on completion — but a row can outlive the rules that wrote it,
  /// and a queue opened past its own duration ends the track instantly and
  /// advances. That looks exactly like a song that refuses to play. Two seconds
  /// of margin, because a position within a breath of the end is the same
  /// situation and deserves the same answer.
  static Duration _openingPosition(
    Duration? startAt,
    Track opening,
    Track? anchor,
  ) {
    if (startAt == null || startAt <= Duration.zero) return Duration.zero;
    if (anchor == null || opening.id != anchor.id) return Duration.zero;
    final length = opening.duration;
    if (length > Duration.zero &&
        startAt >= length - const Duration(seconds: 2)) {
      return Duration.zero;
    }
    return startAt;
  }

  /// One line per song, which is the rate the playback log is worth reading at.
  ///
  /// Called when the queue advances and when a queue is opened, so a session
  /// reads as the list of songs that were actually started — the context a
  /// failure three tracks later needs, and about twenty lines an hour rather
  /// than the ten a second a position stream would cost.
  void _registerPlay() {
    final track = current;
    if (track == null) return;
    _library.registerPlay(track.id);
    Log.info(
      LogSubsystem.playback,
      'Track started',
      data: {
        'track': track.id,
        'format': track.format,
        'offline': track.isPlayableOffline,
      },
    );
  }

  /// What to put on screen, and which kind of failure it is.
  ///
  /// ## Why none of the engine's own words survive this
  ///
  /// What used to stand here caught ExoPlayer's two common phrasings and then
  /// gave up: anything else was shown as `Playback failed: $message`, which is
  /// how an HTTP 403, an `OSStatus -12939` and a Dart type error all ended up
  /// on a poster, in a product whose copy rule is that a person is never shown
  /// an exception. The engine's message is not written for the person holding
  /// the phone — it is written for whoever is reading a stack trace, and it is
  /// now sent to exactly them, by [_reportEngineFailure], in the same breath as
  /// this sentence is chosen.
  ///
  /// ## Why matching on text at all
  ///
  /// Because there is nothing better on offer. `PlayerException` carries a
  /// platform integer code whose meaning is different on each of the three
  /// engines this app runs on, so a table of codes would be three tables that
  /// each drift with their platform's next release. The words are the one part
  /// that is stable enough to sort into two piles — *could not fetch it* and
  /// *could not play it* — and two piles is all the interface asks for. A
  /// phrase that matches nothing lands on [PlaybackFailure.broken], which is
  /// the safer default: it points at the file rather than at the network, and
  /// the file is the thing the person can act on without guessing.
  (String, PlaybackFailure) _describePlaybackError(Object error) {
    const unreachable = (
      'This song could not be reached. It may have moved, or the service '
          'holding it may be unavailable right now.',
      PlaybackFailure.unreachable,
    );
    const unplayable = (
      'This song could not be played. The file may be damaged, or in a format '
          'this device does not support.',
      PlaybackFailure.broken,
    );

    final words = switch (error) {
      PlayerException(:final message) => (message ?? '').toLowerCase(),
      _ => error.toString().toLowerCase(),
    };

    // Everything that means "the bytes never arrived". The status numbers are
    // in here because a service that answers 403 to a stream it issued an hour
    // ago is the expiry case wearing a different hat, and a person reading
    // "could not be reached" about it is being told the truth.
    const reachWords = [
      'network',
      'connection',
      'connect',
      'timeout',
      'timed out',
      'unreachable',
      'host',
      'dns',
      'socket',
      'ssl',
      'certificate',
      'http',
      '403',
      '404',
      '410',
      '429',
      '500',
      '503',
      'unauthorized',
      'forbidden',
      'not found',
      'offline',
      'no address',
    ];
    if (reachWords.any(words.contains)) return unreachable;

    return unplayable;
  }

  /// Set the moment this controller is torn down, and checked beside
  /// [_loadGeneration] everywhere a load reports back.
  ///
  /// A load is a chain of awaits against the audio engine, and the widget that
  /// owns this controller can be disposed part-way through one — in the app by
  /// leaving the screen mid-open, in a test by finishing before the engine
  /// answers. The generation guard already stops a superseded load from
  /// reporting; this stops a load whose listener list is gone from reporting
  /// to it, which `ChangeNotifier` treats as a use-after-dispose and throws
  /// for. Same pairing `AccentController` uses for the same reason.
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _sleepTimer?.cancel();
    unawaited(_indexSubscription?.cancel());
    unawaited(_stateSubscription?.cancel());
    unawaited(_errorSubscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    unawaited(_durationSubscription?.cancel());
    unawaited(_crossfadeSubscription?.cancel());
    unawaited(_interruptionSubscription?.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }
}
