/// Native audio processing for Swayve.
///
/// This package is deliberately almost empty on the Dart side. The app already
/// owns the interesting half — designing the filters, working out the headroom,
/// choosing the profile — and hands the result over a channel whose name is the
/// contract. What lives here is the per-platform implementation of that
/// contract, and, on the two platforms where there was nowhere else to stand,
/// the player the audio has to travel through to reach it.
///
/// ## The contract
///
/// Channel `dev.seanmusic.music_sync/sound`:
///
/// * `probe` → `{available: bool, engine: String, maxBands: int,
///   runsChain: bool, precisionBits: int, sampleRate: double?}` — what this
///   platform can do, in its own words. Answering `available: false` is a
///   perfectly good answer; the app then says so rather than showing controls
///   that move nothing.
/// * `setEnabled({enabled: bool})` — bypass without discarding settings.
/// * `setChain(program)` — the whole signal path, described below.
/// * `matchSampleRate({sampleRate: int})` → the rate the hardware actually
///   settled on, which may not be the one that was asked for.
/// * `currentRoute` → `{type: String, name: String, sampleRate: double?}`.
///
/// Event channel `dev.seanmusic.music_sync/sound_route` pushes the same route
/// map whenever the output changes, on platforms that can tell.
///
/// ## A second, unrelated concession: one-shot file fixup
///
/// `fixupAudioFile({source, destination})` → the fixed file's path, or `null`.
/// iOS only today. It has nothing to do with the live DSP contract below —
/// it decodes and re-encodes one audio file on disk, once, before that file
/// is ever played — and exists here only because the AVFoundation import and
/// Podfile registration this package already carries for the equaliser tap
/// happened to be everything it needed too. See `PluginDownloader` in the
/// main app for what it corrects and why: YouTube's downloaded AAC audio
/// carries no edit list or encoder-delay hint at all, so the codec's own
/// standard priming samples play as an audible gap unless something that
/// understands AAC removes them.
///
/// ## One method carries the sound, and it carries only numbers
///
/// `setChain` receives a program that has had every decision taken out of it:
/// `gain`, a flat run of `coefficients` — `bandCount` sections of
/// `[b0, b1, b2, a1, a2]`, already normalised for a direct-form II transposed
/// loop — three `crossfeed` constants, two `limiter` constants, the
/// `sampleRate` those numbers are correct for, and `bypass`, which is true when
/// running the program would be indistinguishable from not running it.
///
/// There is nothing else in the payload, and in particular no second,
/// parametric description of the same curve. There used to be one, in
/// frequencies and gains, because Android was running its own multiband effect
/// and needed the filters described in terms it understood. It went when
/// Android started executing these coefficients like everywhere else. Two
/// descriptions of one filter are two things that can disagree, and the rule
/// this contract exists to enforce is that nothing about the sound is decided
/// natively: every platform runs the same arithmetic, in the same order, at
/// 64-bit precision, which is what makes "the PC and the phone sound the same"
/// a fact rather than a hope.
///
/// ## Getting into the signal path
///
/// Running the program is the easy half. Being somewhere the samples pass
/// through is the hard one, and each platform concedes it differently.
///
/// iOS is the one that got off lightly. An audio tap attaches to the
/// `AVPlayerItem` that stock just_audio is already playing, which puts this
/// package inside somebody else's player without either of them having to know.
/// Nothing about playback changes there, which is why iOS keeps just_audio
/// exactly as shipped.
///
/// Windows and Android offer no such seam, so on both of them this package
/// stopped asking and became the player.
///
/// ## Windows and Android own playback
///
/// On Windows that means answering a contract this package did not invent:
/// `com.ryanheise.just_audio.methods`, in place of `just_audio_windows`, which
/// the app does not depend on. That package wraps the WinRT `MediaPlayer`,
/// which has no effect slot at all, so playback runs here on an `AudioGraph`
/// instead — a frame output node hands over the decoded audio and a frame input
/// node takes it back filtered. Because the channel names are just_audio's own
/// and no other plugin claims them, nothing in Dart had to change: just_audio's
/// stock client talks to this plugin believing it is talking to
/// `just_audio_windows`.
///
/// Android could not be arranged that quietly. Its stock player does have
/// somewhere to put a filter — an `AudioProcessor` in ExoPlayer's audio sink —
/// but that player lives inside just_audio's own Android plugin, which the
/// app's `just_audio` dependency still registers whatever this package does.
/// Two plugins cannot own one channel name. So the vendored player here speaks
/// the identical protocol under names nobody is competing for:
/// `dev.seanmusic.sound_engine/player.methods`, and `player.methods.<id>`,
/// `player.events.<id>` and `player.data.<id>` for each player.
///
/// Different names mean the Dart side has to be told, and that is the one thing
/// this package exports: [SoundEnginePlatform] is just_audio's own
/// method-channel client with those names substituted. The app installs it as
/// `JustAudioPlatform.instance` on Android and on no other platform — see the
/// reasoning at that call site, which is where the ordering against
/// `JustAudioBackground` also has to be got right.
///
/// ## Crossfade
///
/// Each platform that owns playback answers a `crossfadeTo` method outside
/// just_audio's own protocol, but reaches it a different way, because each
/// arrived at "own playback" a different way.
///
/// On Windows, `AudioGraph`'s own mixing does the hard part: a second
/// decoded source, connected to the same frame output node as the first, is
/// summed in before either one reaches the filter — no second signal path to
/// keep in step, no second `DspChain`. That lives natively in
/// `AudioGraphPlayer::HandleMethodCall`'s `crossfadeTo` branch, on the same
/// per-player channel just_audio's own client already uses. Reaching it from
/// Dart needs the id that channel is named after, which just_audio generates
/// internally and never hands back — [JustAudioChannelCrossfade] is where
/// that gets solved: it wraps whatever [JustAudioPlatform.instance] already
/// is, purely to see the id [InitRequest] carries past on its way through,
/// then calls the native method directly. The same class answers iOS, once
/// forked, for the same reason: a forked plugin is still upstream's plugin,
/// still on upstream's channel name.
///
/// Android has no such single shared graph to mix into — two `ExoPlayer`s
/// summing through one `DspChain` is exactly the race [DspChain]'s own
/// class comment warns against — so its crossfade trades a little fidelity
/// for a lot of safety: the incoming track plays on a second, plain
/// `ExoPlayer` that never touches the chain, mixed by Android's own audio
/// mixer the way two apps' sounds already mix, muted until the outgoing
/// track's own chain-routed player has handed off. That id is already in
/// hand — `SoundEnginePlatform` built the player it names — so
/// [SoundEnginePlatform.crossfadeTo] needs no wrapper at all.
///
/// ## Adding a platform
///
/// Implement those five methods, declare the platform in `pubspec.yaml`, and
/// the app picks it up with no changes: it probes at startup and believes
/// whatever it is told. A platform that only answers `currentRoute` and reports
/// `available: false` still improves the app — the output card starts working
/// while the equaliser honestly stays off.
///
/// Taking over playback is a much larger decision, and the order the existing
/// three were done in is the order to take it in: look for a tap on the
/// platform's own player first, and vendor a player only once it is clear there
/// is nowhere in the existing one to stand. Windows and Android are not a
/// pattern to follow. They are two places where the alternative was an
/// equaliser that does nothing.
library;

// The app installs [SoundEnginePlatform] itself rather than this package doing
// it on registration, because the decision is the app's: it depends on which
// platform is running and on when `JustAudioBackground` gets its turn, and a
// plugin cannot see either. `JustAudioPlatform` comes with it so that the one
// line which performs the installation does not oblige the app to name
// just_audio's platform interface as a dependency it otherwise has no use for.
export 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;

export 'src/method_channel_sound_engine.dart';
export 'src/just_audio_channel_crossfade.dart';
