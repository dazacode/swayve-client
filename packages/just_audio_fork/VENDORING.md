# Why there is a whole copy of just_audio in here

This is a fork of [just_audio](https://pub.dev/packages/just_audio) itself,
taken from **version 0.10.6** — the same version the app's own `pubspec.yaml`
otherwise depends on — installed via a `dependency_overrides` entry at the
root of this repository rather than `sound_engine`'s narrower trick of
answering a different plugin's channel names. It has to be the whole package,
not just the darwin folder: pub resolves one source per package name across
every platform a build targets, so a path override for `just_audio` replaces
what Android and Windows see too, and both of those still need to be the
real, unmodified upstream package underneath. `example/` and `test/` were
left behind — pub needs neither to consume this as a dependency, and both
together were over half the package's size.

## Why a copy exists at all

Crossfade needs two sources audible at once for the length of a fade, and
just_audio's own protocol has no such method — nothing to override, nothing
to inject. iOS has no custom native layer of its own the way Android and
Windows do (see `packages/sound_engine`'s own doc comment on why: an
equaliser tap was all iOS ever needed, so it stayed on stock just_audio) — so
there is nowhere to add one *except* just_audio's own plugin. Hence the fork.

**Unlike `sound_engine`'s Android fork, this one does not need to rename
anything.** just_audio's own plugin already owns
`com.ryanheise.just_audio.methods.<id>` unopposed on iOS — there is no
`just_audio_ios` for it to conflict with — so `JustAudioChannelCrossfade`
(in `packages/sound_engine/lib/src/just_audio_channel_crossfade.dart`) reaches
this fork on the exact same channel name upstream already used. The Dart side
of just_audio is untouched entirely; only the darwin native files changed.

## What diverges from upstream

**`AudioPlayer.m`** — the file the fork exists for.

- one import added: `CrossfadeSession.h`;
- one ivar added: `CrossfadeSession *_crossfadeSession`;
- a new `crossfadeTo` branch in `handleMethodCall:`, and a new
  `crossfadeToIndex:durationMs:positionMs:` method that builds a *fresh*
  player item for the target index (clip-aware — see below) and hands it to
  a new `CrossfadeSession`;
- `load:` and `seek:index:completionHandler:` each cancel any crossfade in
  flight at their very start — a fresh load or a manual seek has no clean
  meaning for a track that hasn't been promoted yet;
- the `currentItem` KVO branch in `observeValueForKeyPath:` notifies
  `_crossfadeSession` whenever `_index` changes, so a fade waiting on the
  primary's own gapless advance to reach its target index knows the moment
  it does;
- `dispose:` cancels any crossfade in flight before tearing anything else
  down.

**`CrossfadeSession.h`/`.m`** — new files, not part of upstream at all. A
second, transient `AVPlayer` plays the incoming track — outside any
equaliser tap this plugin's Dart side might have attached, since the
transient item is never handed to it — ramped against the primary on an
`NSTimer` tick, ended by `observeValueForKeyPath:` noticing the primary's own
gapless advance reached the target rather than by any seek this class could
force: unlike Android's ExoPlayer, `AVQueuePlayer` has no `seekTo(index,
position)` to hand off with. See the fidelity trade this makes —
`sound_engine.dart`'s own doc comment covers it, and it's the same trade
Android's crossfade makes for the same underlying reason.

**`ClippingAudioSource.h`** — `start` and `end` exposed as read-only
properties. They were already there as private ivars (`_start`/`_end`);
`CrossfadeSession` needs them to build a second player item clipped to the
same range as the one already playing, and there is no other way to read
them from outside the class.

**`UriAudioSource.h`** — `createPlayerItem:` exposed; it was `.m`-file-private
upstream. It already knows how to build a correct player item for a URI —
headers, streaming knobs, the iOS 16 user-agent special case — and
`CrossfadeSession` needs a *second, independent* item for the same URI
(`ClippingAudioSource` calls this exact method a second time already, for
its own gapless loop-around via `playerItem2`). Duplicating that logic
inline in `AudioPlayer.m` would be the alternative, and a worse one: two
places that build a player item are two places that can build it differently.

**Nothing else has been improved on.** Upstream's naming, its commented-out
experiments, its own TODOs — all of it stays, for the reason `sound_engine`'s
own `VENDORING.md` gives: this is a wire implementation of somebody else's
protocol, and every gratuitous change is a way for the next version to be
harder to merge.

## What this fork has *not* been able to verify

Everything above was written and reviewed without a Mac, Xcode, or an iOS
device or simulator available in the environment that produced it — there is
no way to compile Objective-C targeting Apple platforms from Windows. Every
API used here (`forwardPlaybackEndTime`, `AVPlayer.volume`,
`createPlayerItem:`'s signature, `IndexedPlayerItem`'s inheriting from
`AVPlayerItem`) was checked against the vendored source directly rather than
assumed, but that is not the same thing as a compiler and a device agreeing.
**Building and running this on an actual iOS/macOS target, before trusting it
in production, is not optional polish — it is the one verification step that
has not happened yet.**

## Re-syncing when just_audio updates

Bump the pin in this file, take upstream's diff for `AudioPlayer.m`,
`ClippingAudioSource.h`, and `UriAudioSource.h` between the old version and
the new one, and replay the list above on top of the result. `CrossfadeSession.h`/`.m`
are new files with no upstream counterpart, so they carry across unchanged
unless something they depend on (`IndexedPlayerItem`, `forwardPlaybackEndTime`
still meaning what it means today) moves underneath them.

Worth checking every time:

- **`AVPlayerItem.forwardPlaybackEndTime` still exists and still means "stop
  playback at this absolute time."** It's the entire mechanism
  `crossfadeToIndex:` relies on to make a clipped target actually clip.
- **`createPlayerItem:`'s signature.** If upstream ever changes what it takes
  or returns, the header exposure here has to match exactly or the fork
  silently calls something else.
- **`_indexedAudioSources`'s shape.** `crossfadeToIndex:` reads it directly,
  by index, exactly the way `getCurrentPosition`/`getDuration` already do —
  if that array's meaning ever changes, this reads the wrong thing.
