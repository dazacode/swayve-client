import 'dart:async';

// Prefixed, and it has to be: `audio_session` and `audioplayers` both publish
// `AVAudioSessionCategory` and `AndroidAudioFocus`, and this is the one file in
// the app that needs a name from each of them.
import 'package:audio_session/audio_session.dart' as session;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// The sound the splash makes.
///
/// Two calls, and the split between them is the whole design: [prepare] does
/// everything slow — deciding whether the sound is wanted at all, asking the
/// operating system whether anybody else is using the speaker, and getting the
/// file decoded and buffered — while [start] does nothing but let go of it. The
/// animation cannot wait on a decode, and a sting that arrives eighty
/// milliseconds after the note it was written for is worse than no sting: the
/// four notes are pinned to the four frames the bars land on, and the ear
/// hears a miss of that size as a mistake rather than as a delay.
///
/// ## It never interrupts anybody
///
/// This is a launch sound, which is the category of sound most likely to be
/// played over the top of something a person actually chose. Three separate
/// things stop that happening:
///
/// * On the phone, if any other audio is playing — another app's music, a
///   podcast, a navigation voice — [prepare] declines and [start] has nothing
///   to fire. The desktop has no equivalent question to ask and does not try;
///   there, a sound simply mixes, as every other sound on that machine does.
/// * The session is **ambient** on iOS, which by definition cannot interrupt a
///   non-mixable app and is silenced by the Ring/Silent switch. On Android the
///   player asks for no audio focus at all, so nothing is ducked or paused.
/// * The person can switch it off, and Settings is where that lives.
///
/// Everything here swallows its own failures. There is no version of "the
/// launch sound did not load" that is worth a message, let alone a crash on the
/// first screen of the app.
abstract final class LaunchSting {
  const LaunchSting._();

  /// Relative to `AssetSource`'s own `assets/` prefix, so this is
  /// `assets/sound/launch.wav` — the file `tool/make_launch_sound.dart` writes.
  static const String _asset = 'sound/launch.wav';

  /// Well under the top of the file's own headroom. A launch sound is heard
  /// once, unrequested, often in a quiet room and frequently on headphones
  /// somebody has just put on, and the correct volume for that is "quieter than
  /// you think".
  static const double _volume = 0.55;

  /// Loaded, positioned at zero, and waiting. Null whenever there is nothing to
  /// play — which includes every launch where the setting is off, where another
  /// app is already making noise, and where anything at all went wrong.
  static AudioPlayer? _ready;

  /// Decides whether there is a sound this launch, and if so gets it as close
  /// to the speaker as it can without making one.
  ///
  /// Call from `main()`, as early as the setting can be read. Everything it
  /// does is off the critical path — it is deliberately never awaited — and the
  /// window it has to work in is the rest of startup, which is far more time
  /// than decoding two seconds of PCM needs.
  static Future<void> prepare({required bool enabled}) async {
    if (!enabled || _ready != null) return;

    try {
      if (await _somebodyElseIsPlaying()) return;

      final player = AudioPlayer();
      // The context first: on iOS this is what picks the session category, and
      // picking it after the source is loaded would mean the file was prepared
      // under whatever category happened to be in force.
      await player.setAudioContext(_ambient);
      await player.setReleaseMode(ReleaseMode.stop);
      await player.setVolume(_volume);
      // Decodes and buffers without producing a sound. This is the expensive
      // call, and the entire reason this method exists apart from [start].
      await player.setSource(AssetSource(_asset));
      _ready = player;
    } catch (error) {
      debugPrint('Launch sound unavailable: $error');
    }
  }

  /// Plays it, if [prepare] left anything to play. Returns immediately.
  ///
  /// Deliberately not a `Future`. The caller is a widget starting an animation
  /// on the first frame of the app, and there is nothing it could usefully do
  /// with the answer except be slower.
  static void start() {
    final player = _ready;
    if (player == null) return;
    // Cleared before playing rather than after, so that a second call — a hot
    // restart, a gate rebuilt by something unexpected — cannot start the same
    // player twice or dispose it out from under itself.
    _ready = null;

    unawaited(() async {
      try {
        await player.resume();
        await player.onPlayerComplete.first;
      } catch (error) {
        debugPrint('Launch sound failed: $error');
      } finally {
        // The tail rings on past the splash and into the app, so this is a
        // couple of seconds after launch rather than at the end of it — which
        // is exactly when releasing a decoder costs nothing.
        await player.dispose();
        await _restoreSharedSession();
      }
    }());
  }

  /// Puts the one shared iOS audio session back the way the rest of the app
  /// needs it, after [_ambient] leaves it on a category built only for a
  /// foreground sound.
  ///
  /// `AVAudioSessionCategoryAmbient` isn't just quieter than `.playback` —
  /// unlike `.playback`, it is not allowed to keep making sound once the app
  /// backgrounds or the screen locks, and iOS never gives an app on it a
  /// lock-screen or Control Center Now Playing entry. `PlayerController`
  /// already configures `.playback` once at startup, but `configure` only
  /// sets what the *next* activation should use — it does not reassert
  /// itself over a category something else changed to afterward. Without this,
  /// whichever of these two ran last during startup is the one that sticks
  /// for the rest of the process, and on a real device that was ambient:
  /// every song played for the whole session with no lock-screen card and no
  /// audio surviving a background swipe, both explained by this one category
  /// being wrong.
  ///
  /// Best-effort and swallowed on failure: a real track's own
  /// [PlayerController._requestPlay] reasserts `.playback` again right
  /// before it plays, which is the fix that actually matters — this is only
  /// here so nothing is left wrong in the gap between the splash and a
  /// person's first tap on a song.
  static Future<void> _restoreSharedSession() async {
    try {
      final instance = await session.AudioSession.instance;
      await instance.configure(const session.AudioSessionConfiguration.music());
    } catch (error) {
      debugPrint('Could not restore the shared audio session: $error');
    }
  }

  /// Whether the speaker is already spoken for.
  ///
  /// Answered by the platform rather than by this app's own player, because
  /// this app's own player is the least likely candidate: nothing of ours is
  /// playing one frame into a cold launch. What this is really asking about is
  /// the podcast somebody is already listening to, and only the audio session
  /// knows about that.
  ///
  /// Anything it cannot answer — every desktop platform, and any failure —
  /// counts as "no", because a launch sound that refused to play whenever it
  /// was unsure would be a feature nobody could tell was broken.
  static Future<bool> _somebodyElseIsPlaying() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return await session.AVAudioSession().isOtherAudioPlaying;
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        return await session.AndroidAudioManager().isMusicActive();
      }
    } catch (error) {
      debugPrint('Could not ask about other audio: $error');
    }
    return false;
  }

  /// Ambient on iOS, focus-free on Android.
  ///
  /// Built by hand rather than through `AudioContextConfig`, which cannot
  /// express this: its `respectSilence` flag gives the ambient category but
  /// asserts against being combined with any mixing focus, and its Android half
  /// answers the same flag by reaching for the *notification ringtone* usage —
  /// which is emphatically not what a launch sound is.
  static final AudioContext _ambient = AudioContext(
    iOS: AudioContextIOS(
      // Silenced by the Ring/Silent switch and by the screen locking, and
      // incapable of interrupting a non-mixable app. Every one of those is
      // wanted. `mixWithOthers` is not set alongside it and must not be —
      // ambient already mixes, and the package asserts on the combination.
      category: AVAudioSessionCategory.ambient,
      options: const {},
    ),
    android: AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: false,
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.media,
      // Never requests focus, so nothing else is ever ducked or paused. The
      // sting simply mixes in over whatever is there — and by the time this
      // runs, [_somebodyElseIsPlaying] has already established that nothing is.
      audioFocus: AndroidAudioFocus.none,
    ),
  );
}
