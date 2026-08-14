# Why there is a copy of just_audio's Android player in here

`src/main/java/dev/seanmusic/sound_engine/player/` is a fork of the Android
half of [just_audio](https://pub.dev/packages/just_audio), taken from **version
0.10.6** — the same version `pubspec.yaml` at the root of this repository still
depends on. Four files came across:

| Upstream, under `android/src/main/java/com/ryanheise/just_audio/` | Here |
| --- | --- |
| `AudioPlayer.java` | `AudioPlayer.java` |
| `MainMethodCallHandler.java` | `MainMethodCallHandler.java` |
| `JustAudioPlugin.java` | `PlayerPlugin.java` |
| `BetterEventChannel.java` | `BetterEventChannel.java` |

The Dart client that talks to them is forked too, from
**just_audio_platform_interface 4.6.0**, and lives at
`packages/sound_engine/lib/src/method_channel_sound_engine.dart` with its own
provenance header. The two halves are one decision and only make sense read
together; whichever one you arrived at first, the other is the rest of the
story.

The licence is `android/LICENSE.just_audio` — just_audio's MIT terms, with
ExoPlayer's Apache 2.0 notice appended, because upstream's own file carries
both and dropping half of somebody's licence is not a tidy-up. The Dart half
cites `packages/sound_engine/LICENSE.just_audio`, which is the same document at
the root of this package.

Pinning the version matters more than it looks. The entire value of a vendored
fork is being able to put it side by side with the release it came from and see
exactly what somebody did to it; a copy with no version on it is not a fork, it
is an orphan.

## Why a copy exists at all

Two reasons, and only the first one is interesting.

**The signal chain needs somewhere to stand.** Android's own multiband effect,
`DynamicsProcessing`, cannot run this app's filters: it takes frequencies and
gains and builds its own biquads out of them, so the phone would be running the
manufacturer's arithmetic while the PC ran ours, and the promise that they
sound the same would be a hope rather than a fact. It also needs API 28 and an
audio session belonging to somebody else. The only other stage between the
decoder and the hardware is an `AudioProcessor` on ExoPlayer's
`DefaultAudioSink` — and `DefaultRenderersFactory.buildAudioSink`, the one
method that decides how that sink is built, is `protected`. There is no
listener, no setter and no injection point: the only way in is to *be* the
class that constructs the sink. That is `ChainRenderersFactory`, and something
has to build an `ExoPlayer` that uses it. Upstream's `AudioPlayer` constructs
its renderers factory inline, in `ensurePlayerInitialized()`, with no seam
anywhere near it. So the player is ours now.

**Two plugins cannot own one channel name.** The app still depends on
`just_audio` — its Dart API is what the rest of the app is written against, and
`just_audio_background` sits on top of it — which means the real
`JustAudioPlugin` still registers itself on Android and still claims
`com.ryanheise.just_audio.methods`. A fork answering the same name would be a
race between two plugin registrations, decided by load order, silently, and
differently on somebody else's device. So all four channel names moved into
`dev.seanmusic.sound_engine/player.*`, and the Dart client had to be forked to
call the new names.

Windows is the useful contrast. There is no `just_audio_windows` in this
project — it wraps the WinRT `MediaPlayer`, which has nowhere to put an
equaliser — so nothing is registered to argue with, and `sound_engine`'s
Windows half simply answers upstream's channel names. Upstream's own Dart
client reaches it and no fork of anything is required. Android needed the
rename for exactly one reason: the plugin it is standing beside is still there.

## What diverges from upstream

Short enough to re-check by hand, which is the point of writing it down.

**`AudioPlayer.java`** — the file the fork exists for.

- package renamed to `dev.seanmusic.sound_engine.player`;
- two imports added: `ChainRenderersFactory` and `DspChain`;
- a `final DspChain chain` constructor parameter, stored in a field;
- `ensurePlayerInitialized()` builds `new ChainRenderersFactory(context, chain)`
  where upstream builds a stock `DefaultRenderersFactory(context)`. Everything
  around it — the lambda, the appended `ObserverRenderer` — is upstream's;
- the three per-player channel names (`player.methods.<id>`,
  `player.events.<id>`, `player.data.<id>`) moved into this namespace.

**`MainMethodCallHandler.java`**

- package renamed;
- `DspChain` imported, taken as a third constructor parameter and kept in a
  field, so every `AudioPlayer` this handler creates is handed the same one;
- the `new AudioPlayer(...)` call gained the `chain` argument, and while that
  line was being touched anyway the `useLazyPreparation` line above it lost the
  two literal tabs upstream indents it with, in a block that is spaces
  everywhere else. Straightening whitespace on a line the fork already has to
  edit costs nothing at merge time; straightening it anywhere else would not.

**`PlayerPlugin.java`** — `JustAudioPlugin` renamed, because a class called
`JustAudioPlugin` in a package called `sound_engine` would be a lie either way
round.

- package and class renamed;
- `DspChain` imported and taken as a constructor parameter, passed straight to
  `MainMethodCallHandler`;
- the main channel name moved into this namespace;
- **not registered by Flutter.** This package's `pubspec.yaml` names one
  Android `pluginClass`, and it is `SoundEnginePlugin`; that class constructs
  this one, owns the shared `DspChain`, and forwards `onAttachedToEngine` and
  `onDetachedFromEngine` to it. Registering both independently would make the
  order they attach in load-bearing and leave the player looking for the chain
  instead of being given it.

**`BetterEventChannel.java`** — package renamed. Nothing else; upstream's stray
tab on the constructor line is still there, deliberately, because a whitespace
fix is a diff hunk that has to be re-resolved on every merge for no benefit at
all.

**Nothing else has been improved on.** Upstream's naming, its deprecated
`ConcatenatingMediaSource` usage, its comment about the import that warns
anyway — all of it stays. Every gratuitous change is a way for the next version
to be harder to merge, and this file is a wire implementation of somebody
else's protocol, not a place to have opinions.

## Re-syncing when just_audio updates

Bump the pin at the top of this file, take upstream's diff between the old
version and the new one for those four files, and replay the list above on top
of the result. In practice the substitution is one line and the renames are
mechanical, so the merge is usually a matter of minutes; what takes the time is
noticing that one of the things below moved.

Worth checking every time:

- **`ensurePlayerInitialized()` still builds its own renderers factory.** If
  upstream ever takes a `RenderersFactory` from the caller, most of this fork
  stops being necessary and the right move is to delete it rather than merge
  it.
- **`DefaultRenderersFactory.buildAudioSink`'s signature.** media3 changes it:
  the `enableOffload` parameter went away in the 1.4 line, and the override in
  `ChainRenderersFactory.kt` has to match whatever the pinned version declares.
- **The media3 version in `build.gradle` still matches just_audio's.** Upstream
  pins it in `android/build.gradle.kts`; this package pins the same number. If
  the two drift, Gradle resolves the higher one and the vendored code compiles
  against a library its author never tested it with, which is exactly the kind
  of thing that fails at the first awkward stream rather than at build time.
- **The channel names are still ours.** A merge that quietly restores
  `com.ryanheise.just_audio.methods` will look like it works right up until
  both plugins are registered on the same engine.
- **Upstream is halfway to Kotlin** — its `build.gradle.kts` carries commented
  out Kotlin scaffolding. If that lands, this fork becomes four Kotlin files
  and the list above still applies, one for one.
