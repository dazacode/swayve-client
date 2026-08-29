import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import '../audio/audio_quality.dart';
import '../audio/dsp_chain.dart';
import '../audio/equalizer.dart';
import '../audio/level_meter.dart';
import '../audio/output_route.dart';
import '../audio/sound_bridge.dart';
import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../models/track.dart';
import 'player_controller.dart';

/// Everything about how the music is shaped on its way out.
///
/// One object owns the whole decision: what you're listening through, which
/// chain belongs to it, what rate the hardware should run at, and whether the
/// native engine is actually able to do any of it. The UI only reads and edits
/// state here; nothing about the sound is decided in a widget.
///
/// The rule that keeps this honest: when there is no native engine, nothing
/// here pretends there is. [isProcessing] is false, the controls are disabled,
/// and the Sound screen says why.
class SoundController extends ChangeNotifier {
  SoundController({
    required AppDatabase database,
    PlayerController? player,
    SoundBridge bridge = const SoundBridge(),
  })  : _db = database,
        _player = player,
        _bridge = bridge {
    _restore();
    _player?.addListener(_onPlayerChanged);
  }

  final AppDatabase _db;
  final PlayerController? _player;
  final SoundBridge _bridge;

  StreamSubscription<Set<AudioDevice>>? _deviceSubscription;
  StreamSubscription<OutputRoute>? _routeSubscription;

  SoundEngineInfo _engine = SoundEngineInfo.none;
  OutputRoute _route = OutputRoute.unknown;

  /// Chains by output kind. The "unknown" slot doubles as the single chain used
  /// when per-output profiles are switched off.
  final Map<OutputKind, SoundChain> _chains = {};

  /// What the listening test is auditioning right now.
  ///
  /// Held apart from the stored chains rather than written straight through:
  /// a test that is still running has not decided anything yet, and somebody
  /// who abandons it half way should find their old setting exactly where they
  /// left it rather than wearing whichever candidate happened to be playing.
  SoundChain? _audition;

  /// Whether the engine was switched on before the test began, so leaving the
  /// test can put it back.
  bool? _enabledBeforeTuning;

  bool _enabled = false;
  bool _adaptive = true;
  bool _matchSampleRate = true;
  bool _pauseOnUnplug = true;
  bool _tuned = false;
  bool _launchSound = true;
  bool _ambientVisualizer = true;
  int _visualizerStyleIndex = 0;

  /// The rate the chain was last designed for.
  double _designRate = 48000;

  String? _currentTrackId;
  AudioSpec? _nowPlayingSpec;

  /// What the computer holds for the same song, when this device converted it
  /// on the way over. Null when they are the same file.
  AudioSpec? _nowPlayingSource;

  // ------------------------------------------------------------------ state

  SoundEngineInfo get engine => _engine;
  OutputRoute get route => _route;

  /// True when a real engine is running and switched on.
  bool get isProcessing => _engine.available && _enabled;

  /// True when the platform has an engine at all, whatever its current state.
  bool get hasEngine => _engine.available;

  bool get enabled => _enabled;
  bool get adaptive => _adaptive;
  bool get matchSampleRate => _matchSampleRate;
  bool get pauseOnUnplug => _pauseOnUnplug;

  /// True when this platform can report [LevelReading]s at all.
  ///
  /// Independent of [enabled]/[isProcessing]: the level meter is a listening
  /// tap, not a shaping stage, so it keeps working whether or not the
  /// equaliser is switched on — a listener with the equaliser off has not
  /// asked to lose the visualiser too.
  bool get levelsSupported => _engine.supportsLevels;

  /// Raw level readings from the native tap, roughly thirty times a second
  /// while something is listening and never otherwise. See
  /// [SoundBridge.levelChanges] — most callers want `LevelEnvelope` instead
  /// of this directly.
  Stream<LevelReading> levelChanges() => _bridge.levelChanges();

  /// Whether the record on Now Playing is allowed to breathe with the music.
  /// The full-screen visualiser stage needs no such switch — reaching it is
  /// itself the opt-in — this is only for motion nobody explicitly asked to
  /// see.
  bool get ambientVisualizerEnabled => _ambientVisualizer;

  void setAmbientVisualizerEnabled(bool value) {
    if (_ambientVisualizer == value) return;
    _ambientVisualizer = value;
    _db.setBoolSetting(SettingKeys.soundAmbientVisualizer, value);
    notifyListeners();
  }

  /// Which of `VisualizerStyle.values` the full-screen stage was last left
  /// on. Kept here rather than as local state on `VisualizerStage` so
  /// leaving and reopening the stage — or the app — finds the same one.
  int get visualizerStyleIndex => _visualizerStyleIndex;

  void setVisualizerStyleIndex(int index) {
    if (_visualizerStyleIndex == index) return;
    _visualizerStyleIndex = index;
    _db.setIntSetting(SettingKeys.soundVisualizerStyle, index);
    notifyListeners();
  }

  /// Whether the splash makes a sound.
  ///
  /// It lives here rather than in a controller of its own because this is
  /// already the object that owns "what this app sounds like", and a switch
  /// with its own three-line ChangeNotifier behind it is a class nobody would
  /// thank anyone for. What it is *not* is part of the signal chain: the sting
  /// never goes near the equaliser, and playing it is not this controller's
  /// job either. This holds the answer; `LaunchSting` holds the sound.
  bool get launchSound => _launchSound;

  /// True once somebody has been through the listening test at least once.
  bool get isTuned => _tuned;

  /// True while the listening test is auditioning something.
  bool get isAuditioning => _audition != null;

  /// The rate the output is running at, as reported by the platform.
  double get outputSampleRate => _engine.hardwareSampleRate ?? _designRate;

  /// Which slot the current settings are being written to.
  OutputKind get activeSlot => _adaptive ? _route.kind : OutputKind.unknown;

  /// The chain in force right now — the audition if one is playing, otherwise
  /// whatever this output is set to.
  SoundChain get chain =>
      _audition ?? _chains[activeSlot] ?? defaultChainFor(activeSlot);

  /// The chain this output is actually set to, ignoring any audition.
  SoundChain get storedChain =>
      _chains[activeSlot] ?? defaultChainFor(activeSlot);

  /// The ten bands of the chain in force.
  EqCurve get curve => chain.curve;

  Crossfeed get crossfeed => chain.crossfeed;

  /// True when crossfeed is worth offering for what's currently connected.
  bool get crossfeedApplicable => crossfeedApplies(_route.kind);

  /// The preset this chain's curve matches, or null once it's been adjusted.
  EqPreset? get matchedPreset => presetMatching(curve);

  /// True when nothing in the chain would change a single sample, so the audio
  /// reaches the hardware exactly as it left the decoder.
  ///
  /// The claim the Sound screen makes out of this is checkable rather than
  /// decorative: it is the same flag the native side reads to skip its work.
  bool get isBitPerfect =>
      !isProcessing || chain.design(outputSampleRate).isBypassed;

  /// What's playing, as measured at scan time.
  ///
  /// On a phone this describes the file *here*, which is not always the file
  /// on the computer — see [nowPlayingSource].
  AudioSpec? get nowPlayingSpec => _nowPlayingSpec;

  /// What the computer holds for the same song, when this device converted it
  /// to save space. Null when both sides have the same file.
  AudioSpec? get nowPlayingSource => _nowPlayingSource;

  /// The full journey from file to ear, for the quality card.
  SignalPath get signalPath => SignalPath(
        spec: _nowPlayingSpec ?? AudioSpec.unknown,
        output: _route.kind,
        sourceSpec: _nowPlayingSource,
      );

  /// True when the output is running at the rate the file was recorded at, so
  /// nothing is being resampled on the way out.
  bool get isRateMatched {
    final source = _nowPlayingSpec?.sampleRate;
    final hardware = _engine.hardwareSampleRate;
    if (source == null || hardware == null) return false;
    return (hardware - source).abs() < 1;
  }

  // ------------------------------------------------------------------- setup

  /// Finds the native engine and the current output, then applies the chain.
  ///
  /// Safe to call more than once, and safe to fail: a platform with no engine
  /// and no route reporting simply ends up with [hasEngine] false.
  Future<void> init() async {
    _engine = await _bridge.probe();

    await _listenForRouteChanges();
    await _refreshRoute();
    await _apply();
    await _applyLevelMeter();

    notifyListeners();
  }

  /// Subscribes to whichever route source this platform offers.
  ///
  /// The native plugin is preferred wherever it exists, because it reports the
  /// sample rate along with the device — and the rate is not a detail: filters
  /// designed for 44.1 kHz have their corner frequencies in the wrong place at
  /// 48. `audio_session` knows the device but not the rate, so it serves as the
  /// fallback for platforms this app has no native implementation for yet.
  Future<void> _listenForRouteChanges() async {
    _routeSubscription = _bridge.routeChanges().listen(
          (route) => _onRoute(route),
          onError: (Object error) =>
              debugPrint('Sound: native route stream failed ($error)'),
        );

    if (await _bridge.currentRoute() != null) return;

    if (Platform.isIOS || Platform.isAndroid) {
      try {
        final session = await AudioSession.instance;
        _deviceSubscription = session.devicesStream.listen(
          (devices) => _onDevices(devices),
          onError: (Object error) =>
              debugPrint('Sound: device stream failed ($error)'),
        );
      } catch (error) {
        debugPrint('Sound: no audio session available ($error)');
      }
    }
  }

  Future<void> _refreshRoute() async {
    final native = await _bridge.currentRoute();
    if (native != null) {
      _onRoute(native, apply: false);
      return;
    }

    if (Platform.isIOS || Platform.isAndroid) {
      try {
        final session = await AudioSession.instance;
        _onDevices(await session.getDevices(includeInputs: false), apply: false);
      } catch (_) {
        // Leave the route unknown; the chain then stays flat by default.
      }
    }
  }

  void _onDevices(Set<AudioDevice> devices, {bool apply = true}) {
    final outputs = devices.where((device) => device.isOutput).toList();
    if (outputs.isEmpty) return;

    // Several outputs can be listed at once — the built-in speaker is always
    // there. Anything the listener deliberately connected wins over it.
    final chosen = outputs.firstWhere(
      (device) => classifyOutput(
            typeHint: device.type.name,
            name: device.name,
          ) !=
          OutputKind.speaker,
      orElse: () => outputs.first,
    );

    _onRoute(
      OutputRoute(
        kind: classifyOutput(typeHint: chosen.type.name, name: chosen.name),
        name: chosen.name,
      ),
      apply: apply,
    );
  }

  void _onRoute(OutputRoute route, {bool apply = true}) {
    final previous = _route;
    if (previous == route) return;
    _route = route;

    // TEMPORARY DIAGNOSTIC — this method used to change the route silently;
    // logged now so a background-pause report can show whether a route
    // change (rather than an interruption) is what triggers pauseOnUnplug.
    // Remove once the swipe-up-pauses-audio bug is found.
    Log.debug(
      LogSubsystem.playback,
      'Route changed',
      data: {'from': previous.kind.name, 'to': route.kind.name},
    );

    // A route report carries the rate the output is running at. Filters
    // designed for a different one would sit at the wrong frequencies, so this
    // is what drives the redesign below rather than being merely displayed.
    final reported = route.sampleRate;
    if (reported != null && reported > 0) {
      _engine = _engine.copyWith(hardwareSampleRate: reported.toDouble());
    }

    // Headphones pulled out. Nobody wants the album continuing through the
    // phone's own speaker on a quiet train.
    if (_pauseOnUnplug &&
        previous.kind != OutputKind.unknown &&
        previous.kind != OutputKind.speaker &&
        route.kind == OutputKind.speaker &&
        (_player?.isPlaying ?? false)) {
      unawaited(_player?.pause(reason: 'route_unplug'));
    }

    if (apply) unawaited(_apply());
    notifyListeners();
  }

  // -------------------------------------------------------------- edits

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    _db.setBoolSetting(SettingKeys.soundEnabled, value);
    await _bridge.setEnabled(value && _engine.available);
    if (value) await _apply();
    notifyListeners();
  }

  /// Whether each kind of output keeps its own chain.
  Future<void> setAdaptive(bool value) async {
    if (_adaptive == value) return;
    _adaptive = value;
    _db.setBoolSetting(SettingKeys.soundAdaptive, value);
    await _apply();
    notifyListeners();
  }

  Future<void> setMatchSampleRate(bool value) async {
    if (_matchSampleRate == value) return;
    _matchSampleRate = value;
    _db.setBoolSetting(SettingKeys.soundMatchSampleRate, value);
    if (value) {
      await _applySourceRate();
    }
    notifyListeners();
  }

  /// Takes effect next launch, which is the only launch it can affect — the
  /// sting is decoded before the first frame and the splash is long gone by the
  /// time anybody reaches Settings.
  void setLaunchSound(bool value) {
    if (_launchSound == value) return;
    _launchSound = value;
    _db.setBoolSetting(SettingKeys.launchSound, value);
    notifyListeners();
  }

  void setPauseOnUnplug(bool value) {
    if (_pauseOnUnplug == value) return;
    _pauseOnUnplug = value;
    _db.setBoolSetting(SettingKeys.soundPauseOnUnplug, value);
    notifyListeners();
  }

  /// Moves one band, and re-derives the headroom the new shape needs.
  Future<void> setBandGain(int index, double gainDb) => _store(
        storedChain.copyWith(
          curve: storedChain.curve.withGain(index, gainDb).withAutoPreamp(),
        ),
      );

  Future<void> selectPreset(String id) async {
    _db.setSetting(SettingKeys.soundPreset, id);
    await _store(storedChain.copyWith(curve: presetById(id).curve));
  }

  Future<void> setCrossfeed(Crossfeed value) =>
      _store(storedChain.copyWith(crossfeed: value));

  Future<void> setTrim(double db) =>
      _store(storedChain.copyWith(trimDb: db.clamp(-12.0, 6.0)));

  Future<void> setLimiter(bool value) =>
      _store(storedChain.copyWith(limiter: value));

  /// Back to whatever this output starts on.
  Future<void> resetChain() => _store(defaultChainFor(activeSlot));

  // ------------------------------------------------------------- the tuner

  /// Puts the engine into the state the listening test needs.
  ///
  /// The test is a comparison, and a comparison against an engine that is
  /// switched off is a comparison of one thing with itself. Whatever the switch
  /// was set to is remembered and restored by [endTuning].
  Future<void> beginTuning() async {
    _enabledBeforeTuning ??= _enabled;
    if (!_enabled) {
      _enabled = true;
      await _bridge.setEnabled(_engine.available);
    }
    await _apply();
    notifyListeners();
  }

  /// Plays a candidate without committing to it.
  ///
  /// Applied to the hardware immediately and to nothing else: the stored chain
  /// is untouched, so the sound follows the listener's finger while their
  /// actual setting waits to hear whether they meant it.
  Future<void> audition(SoundChain candidate) async {
    _audition = candidate;
    await _apply();
    notifyListeners();
  }

  /// Takes the test's answer and makes it this output's setting.
  Future<void> adopt(SoundChain result) async {
    _audition = null;
    _enabledBeforeTuning = null;
    if (!_tuned) {
      _tuned = true;
      _db.setBoolSetting(SettingKeys.soundTuned, true);
    }
    await _store(result);
  }

  /// Leaves the test without taking its answer.
  Future<void> endTuning() async {
    _audition = null;
    final restore = _enabledBeforeTuning;
    _enabledBeforeTuning = null;

    if (restore != null && restore != _enabled) {
      _enabled = restore;
      await _bridge.setEnabled(restore && _engine.available);
    }
    await _apply();
    notifyListeners();
  }

  /// Records that the test has been offered and answered, even when the answer
  /// was "leave it alone" — so first run asks once and then stops asking.
  void markTuned() {
    if (_tuned) return;
    _tuned = true;
    _db.setBoolSetting(SettingKeys.soundTuned, true);
    notifyListeners();
  }

  Future<void> _store(SoundChain updated) async {
    _chains[activeSlot] = updated;
    _db.setSetting(
      SettingKeys.soundChainFor(activeSlot.name),
      updated.encode(),
    );
    await _apply();
    notifyListeners();
  }

  // ----------------------------------------------------------- applying

  /// Designs the chain in force for the rate the hardware is running at and
  /// hands the program to the native engine.
  ///
  /// The rate matters: a filter designed for 44.1 kHz and run at 48 kHz has its
  /// corners in the wrong place. Redesigning on every rate change is what keeps
  /// the chain on screen equal to the chain in the air.
  Future<void> _apply() async {
    if (!_engine.available) return;
    _designRate = outputSampleRate;
    unawaited(_applyLevelMeter());
    await _bridge.setEnabled(_enabled);
    if (!_enabled) return;
    await _bridge.applyChain(chain, sampleRate: _designRate);
  }

  /// Designs the level-meter filter bank for the current rate and hands it
  /// over — see [levelsSupported]'s doc comment for why this runs regardless
  /// of [_enabled]. A platform that hasn't ported the tap yet answers
  /// [SoundEngineInfo.supportsLevels] false and this is a no-op there.
  Future<void> _applyLevelMeter() async {
    if (!_engine.supportsLevels) return;
    await _bridge.applyLevelMeter(LevelMeterProgram.design(_designRate));
  }

  /// Asks the hardware to run at the current file's own sample rate.
  Future<void> _applySourceRate() async {
    final source = _nowPlayingSpec?.sampleRate;
    if (!_matchSampleRate || source == null || !_engine.available) return;

    final actual = await _bridge.matchSampleRate(source);
    if (actual == null) return;

    final changed = (_engine.hardwareSampleRate ?? 0) != actual;
    _engine = _engine.copyWith(hardwareSampleRate: actual);

    // The output moved, so the chain is now designed for the wrong rate.
    if (changed) await _apply();
  }

  void _onPlayerChanged() {
    final Track? track = _player?.current;
    if (track?.id == _currentTrackId) return;
    _currentTrackId = track?.id;
    // The file being played is the one this device is holding, which on a
    // phone may be a converted copy. The computer's spec is kept alongside it
    // so the quality card can count both encoders rather than only the last.
    _nowPlayingSpec = track?.heldSpec;
    _nowPlayingSource = track != null && track.wasConverted ? track.spec : null;
    unawaited(_applySourceRate());
    notifyListeners();
  }

  // ------------------------------------------------------------ persistence

  void _restore() {
    _enabled = _db.getBoolSetting(SettingKeys.soundEnabled);
    _adaptive = _db.getBoolSetting(SettingKeys.soundAdaptive, fallback: true);
    _matchSampleRate =
        _db.getBoolSetting(SettingKeys.soundMatchSampleRate, fallback: true);
    _pauseOnUnplug =
        _db.getBoolSetting(SettingKeys.soundPauseOnUnplug, fallback: true);
    _tuned = _db.getBoolSetting(SettingKeys.soundTuned);
    _launchSound = _db.getBoolSetting(SettingKeys.launchSound, fallback: true);
    _ambientVisualizer =
        _db.getBoolSetting(SettingKeys.soundAmbientVisualizer, fallback: true);
    _visualizerStyleIndex = _db.getIntSetting(SettingKeys.soundVisualizerStyle);

    for (final kind in OutputKind.values) {
      // The chain's own key first, then the curve key that preceded it. A
      // setting somebody chose in an earlier version should survive the update
      // rather than quietly reverting to flat — and `SoundChain.decode` already
      // knows how to read a bare curve, so the fallback is one lookup.
      final stored =
          SoundChain.decode(_db.getSetting(SettingKeys.soundChainFor(kind.name))) ??
              SoundChain.decode(_db.getSetting(SettingKeys.soundCurveFor(kind.name)));
      if (stored != null) _chains[kind] = stored;
    }
  }

  @override
  void dispose() {
    _player?.removeListener(_onPlayerChanged);
    unawaited(_deviceSubscription?.cancel());
    unawaited(_routeSubscription?.cancel());
    super.dispose();
  }
}
