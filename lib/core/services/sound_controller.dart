import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import '../audio/audio_quality.dart';
import '../audio/equalizer.dart';
import '../audio/output_route.dart';
import '../audio/sound_bridge.dart';
import '../database/app_database.dart';
import '../models/track.dart';
import 'player_controller.dart';

/// Everything about how the music is shaped on its way out.
///
/// One object owns the whole decision: what you're listening through, which
/// curve belongs to it, what rate the hardware should run at, and whether the
/// native effect is actually able to do any of it. The UI only reads and edits
/// state here; nothing about the sound is decided in a widget.
///
/// The rule that keeps this honest: when there is no native DSP, nothing here
/// pretends there is. [isProcessing] is false, the sliders are disabled, and
/// settings says why.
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
  StreamSubscription<int?>? _sessionSubscription;

  SoundEngineInfo _engine = SoundEngineInfo.none;
  OutputRoute _route = OutputRoute.unknown;

  /// Curves by output kind. The "unknown" slot doubles as the single curve
  /// used when per-output profiles are switched off.
  final Map<OutputKind, EqCurve> _curves = {};

  bool _enabled = false;
  bool _adaptive = true;
  bool _matchSampleRate = true;
  bool _pauseOnUnplug = true;

  /// The rate the filters were last designed for.
  double _designRate = 48000;

  String? _currentTrackId;
  AudioSpec? _nowPlayingSpec;

  /// What the computer holds for the same song, when this device converted it
  /// on the way over. Null when they are the same file.
  AudioSpec? _nowPlayingSource;

  // ------------------------------------------------------------------ state

  SoundEngineInfo get engine => _engine;
  OutputRoute get route => _route;

  /// True when a real effect is running and switched on.
  bool get isProcessing => _engine.available && _enabled;

  /// True when the platform has an effect at all, whatever its current state.
  bool get hasEngine => _engine.available;

  bool get enabled => _enabled;
  bool get adaptive => _adaptive;
  bool get matchSampleRate => _matchSampleRate;
  bool get pauseOnUnplug => _pauseOnUnplug;

  /// The rate the output is running at, as reported by the platform.
  double get outputSampleRate => _engine.hardwareSampleRate ?? _designRate;

  /// Which slot the current settings are being written to.
  OutputKind get activeSlot => _adaptive ? _route.kind : OutputKind.unknown;

  /// The curve in force right now.
  EqCurve get curve =>
      _curves[activeSlot] ?? defaultCurveFor(activeSlot);

  /// The preset this curve matches, or null once it's been hand-adjusted.
  EqPreset? get matchedPreset => presetMatching(curve);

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

  /// Finds the native effect and the current output, then applies the curve.
  ///
  /// Safe to call more than once, and safe to fail: a platform with no effect
  /// and no route reporting simply ends up with [hasEngine] false.
  Future<void> init() async {
    _engine = await _bridge.probe();

    _followAudioSession();
    await _listenForRouteChanges();
    await _refreshRoute();
    await _apply();

    notifyListeners();
  }

  /// Keeps Android's equaliser attached to whatever session is playing.
  ///
  /// ExoPlayer's session id is not stable: it changes when the player is
  /// rebuilt, and it is null before anything has been loaded. An effect
  /// attached to a session that has gone is silently doing nothing, so the id
  /// is followed rather than read once — and the curve is re-applied each time,
  /// because a fresh effect starts flat.
  ///
  /// Nothing here is guarded by a platform check. On iOS and Windows the call
  /// lands on a method neither implements, which the bridge already treats as
  /// an answer, and their session id stream never emits anything but null.
  void _followAudioSession() {
    final player = _player;
    if (player == null) return;

    _sessionSubscription =
        player.raw.androidAudioSessionIdStream.distinct().listen(
      (id) async {
        await _bridge.attachSession(id);
        await _apply();
      },
      onError: (Object error) =>
          debugPrint('Sound: audio session stream failed ($error)'),
    );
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
        // Leave the route unknown; the curve then stays flat by default.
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
      unawaited(_player?.pause());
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

  /// Whether each kind of output keeps its own curve.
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

  void setPauseOnUnplug(bool value) {
    if (_pauseOnUnplug == value) return;
    _pauseOnUnplug = value;
    _db.setBoolSetting(SettingKeys.soundPauseOnUnplug, value);
    notifyListeners();
  }

  /// Moves one band, and re-derives the headroom the new shape needs.
  Future<void> setBandGain(int index, double gainDb) =>
      _store(curve.withGain(index, gainDb).withAutoPreamp());

  Future<void> selectPreset(String id) async {
    _db.setSetting(SettingKeys.soundPreset, id);
    await _store(presetById(id).curve);
  }

  /// Back to whatever this output starts on.
  Future<void> resetCurve() => _store(defaultCurveFor(activeSlot));

  Future<void> _store(EqCurve updated) async {
    _curves[activeSlot] = updated;
    _db.setSetting(
      SettingKeys.soundCurveFor(activeSlot.name),
      updated.encode(),
    );
    await _apply();
    notifyListeners();
  }

  // ----------------------------------------------------------- applying

  /// Designs the active curve for the rate the hardware is running at and
  /// hands the coefficients to the native effect.
  ///
  /// The rate matters: a filter designed for 44.1 kHz and run at 48 kHz has
  /// its corners in the wrong place. Redesigning on every rate change is what
  /// keeps the curve on screen equal to the curve in the air.
  Future<void> _apply() async {
    if (!_engine.available) return;
    _designRate = outputSampleRate;
    await _bridge.setEnabled(_enabled);
    if (!_enabled) return;
    await _bridge.applyCurve(curve, sampleRate: _designRate);
  }

  /// Asks the hardware to run at the current file's own sample rate.
  Future<void> _applySourceRate() async {
    final source = _nowPlayingSpec?.sampleRate;
    if (!_matchSampleRate || source == null || !_engine.available) return;

    final actual = await _bridge.matchSampleRate(source);
    if (actual == null) return;

    final changed = (_engine.hardwareSampleRate ?? 0) != actual;
    _engine = _engine.copyWith(hardwareSampleRate: actual);

    // The output moved, so the filters are now designed for the wrong rate.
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

    for (final kind in OutputKind.values) {
      final stored = EqCurve.decode(
        _db.getSetting(SettingKeys.soundCurveFor(kind.name)),
      );
      if (stored != null) _curves[kind] = stored;
    }
  }

  @override
  void dispose() {
    _player?.removeListener(_onPlayerChanged);
    unawaited(_deviceSubscription?.cancel());
    unawaited(_routeSubscription?.cancel());
    unawaited(_sessionSubscription?.cancel());
    super.dispose();
  }
}
