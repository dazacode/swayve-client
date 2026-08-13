/// Native audio processing for Music Sync.
///
/// This package is deliberately almost empty on the Dart side. The app already
/// owns the interesting half — designing filters, choosing profiles, working
/// out headroom — and talks to the native code over a channel whose name is the
/// contract. What lives here is the per-platform implementation of that
/// contract, and nothing else.
///
/// ## The contract
///
/// Channel `dev.seanmusic.music_sync/sound`:
///
/// * `probe` → `{available: bool, engine: String, maxBands: int,
///   sampleRate: double?}` — what this platform can do. Answering
///   `available: false` is a perfectly good answer; the app then says so
///   rather than showing controls that move nothing.
/// * `setEnabled({enabled: bool})` — bypass without discarding settings.
/// * `setCurve({sampleRate, preampDb, coefficients, bands})` — the filters to
///   run. `coefficients` is a list of `[b0, b1, b2, a1, a2]`, already
///   normalised, ready for a direct-form II transposed loop. `bands` describes
///   the same filters parametrically, for platforms whose built-in equaliser
///   wants frequencies and gains instead.
/// * `matchSampleRate({sampleRate: int})` → the rate the hardware actually
///   settled on, which may not be the one that was asked for.
/// * `currentRoute` → `{type: String, name: String, sampleRate: double?}`.
///
/// Event channel `dev.seanmusic.music_sync/sound_route` pushes the same route
/// map whenever the output changes, on platforms that can tell.
///
/// One method is not part of the contract because only one platform needs it:
/// `attachSession({sessionId: int})` → `bool`, answered by Android alone. The
/// others return "not implemented", which the app already treats as an answer.
/// See below for why it exists.
///
/// ## Windows also plays the audio
///
/// On Windows this package answers a second contract it did not invent:
/// `com.ryanheise.just_audio.methods`, in place of `just_audio_windows`. That
/// package wraps the WinRT `MediaPlayer`, which has no effect slot, so there is
/// no way to insert an equaliser into it. Playback therefore runs on an
/// `AudioGraph`, where a frame output node hands over the decoded audio and a
/// frame input node takes it back filtered.
///
/// It speaks the protocol just_audio's Dart side already expects, on the same
/// channel names, so nothing above it knows the engine changed. Neither phone
/// needs any of this: iOS keeps just_audio and attaches an audio tap to the
/// item being played, and Android keeps it too — see below.
///
/// ## Android ignores the coefficients
///
/// It is the one platform with a real multiband equaliser of its own.
/// `DynamicsProcessing` (API 28+) takes frequencies and gains and builds the
/// filters itself, so the Android implementation reads the `bands` half of
/// `setCurve` and never looks at `coefficients`. That is why both descriptions
/// of the same curve go over the wire: designing once in Dart is what stops
/// them from disagreeing.
///
/// Its difficulty is finding the audio. `DynamicsProcessing` attaches to an
/// audio session, the decoded audio belongs to just_audio's ExoPlayer, and no
/// native code can see across two plugins. Dart can see both, so
/// `SoundController` follows the player's `androidAudioSessionIdStream` and
/// hands the id over — which is the whole reason `attachSession` exists.
///
/// ## Adding a platform
///
/// Implement those five methods, declare the platform in `pubspec.yaml`, and
/// the app picks it up with no changes: it probes at startup and believes
/// whatever it's told. A platform that only answers `currentRoute` and reports
/// `available: false` still improves the app — the output card starts working
/// while the equaliser honestly stays off.
///
/// Android's sixth method is the exception that shows the rule: reach for one
/// only when the audio cannot be found any other way.
library;
