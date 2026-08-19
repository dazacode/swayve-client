# Linux Audio Backend Decision

This document records the architecture decision for Linux audio playback + DSP, made ahead of
Phase 3 implementation per the audit's flagged blocker (`docs/linux-port-audit.md`, §1). It will be
expanded with implementation details, device-testing results, and known limitations as Phase 3
proceeds.

## Decision

**Vendor a GStreamer-based Linux player inside `packages/sound_engine/linux/`, replacing
`just_audio` on Linux entirely** — the same "own the player" pattern already used on Windows
(`AudioGraph`) and Android (vendored ExoPlayer), not the cheaper "tap into the stock player" pattern
used on iOS.

## Why not tap into `just_audio`'s Linux backend

The audit flagged checking for a cheap tap seam first, mirroring the iOS pattern. That option was
evaluated and rejected:

- **just_audio has no official Linux implementation.** Linux support requires a separate,
  community-maintained companion package (`just_audio_media_kit`, backed by `media_kit`/libmpv, or
  `just_audio_libwinmedia`, explicitly marked untested). This is a different governance/maintenance
  risk profile than the officially-maintained Android/iOS/Windows backends Swayve otherwise depends on.
- **media_kit/libmpv exposes no documented DSP filter injection API.** Its public Dart surface covers
  volume/rate/pitch only — no equalizer, biquad, crossfeed, or limiter hook. Reaching mpv's internal
  `af` (audio filter) chain would mean going around media_kit's abstraction via raw FFI against a
  library media_kit doesn't guarantee API stability for.
- **media_kit doesn't bundle libmpv on Linux.** Its own docs state Linux uses distro-installed system
  libraries ("this is how GNU/Linux works"), unlike its Windows/Android builds which do bundle.
  That's a workable dependency for `.deb`/`.rpm` packages (declare `libmpv` as a dependency) but is a
  real complication for the AppImage portable fallback, which needs to bundle everything it uses.

None of that rules out `media_kit` as *a* option, but it fails the same bar the Windows/Android
implementations were held to: a stable, first-party-adjacent seam for sample-accurate, dropout-free,
live-adjustable DSP. It isn't there today.

## Why GStreamer, and why this isn't as expensive as it sounds

Vendoring on Windows meant writing an 891-line WinRT `AudioGraph` player from scratch, because
Windows has no de facto standard cross-app media pipeline. Linux is different:

- **GStreamer is the de facto Linux media pipeline**, present out of the box or one
  `apt`/`dnf`/`pacman install` away on every Tier 1 and Tier 2 target (Ubuntu, Debian, Fedora, Arch).
  It's what Firefox, Chromium's Linux media stack, and most native Linux media players already use.
- **GStreamer's pipeline model makes DSP insertion structurally cheap.** Decode, buffering, and
  output are handled by stock elements (`decodebin`, `audioconvert`, `autoaudiosink`/`pulsesink`/
  `pipewiresink`); Swayve only needs to write one custom element — a `GstAudioFilter` subclass — and
  drop it into the pipeline: `decodebin ! audioconvert ! swayvedsp ! audioconvert ! autoaudiosink`.
  This is much closer in scope to the iOS tap (one focused piece of native code) than to the Windows
  AudioGraph rewrite (an entire player).
- **It reuses existing work directly.** `packages/sound_engine/windows/dsp_chain.cpp` (155 lines) was
  already flagged in the audit as self-contained, Win32-independent C++ — the biquad/crossfeed/limiter
  math itself has no OS dependency. The Linux `GstAudioFilter::transform_ip` implementation is a thin
  wrapper porting that same math, which keeps the three native DSP runners (Windows, Android, Linux)
  aligned against the same Dart-side spec (`lib/core/audio/dsp_chain.dart`) the audit identified as
  the canonical source of truth.
- **Coefficient updates stay dropout-free.** `transform_ip` runs per-buffer with no pipeline state
  change required to update filter coefficients — matching the live-drag-slider requirement from the
  Sound Tuner screen, the same way the Windows/Android implementations already avoid audible glitches
  on `setChain` calls.
- **PipeWire/PulseAudio compatibility comes for free.** GStreamer output elements
  (`pulsesink`/`pipewiresink`/`autoaudiosink`) work uniformly across both — PipeWire itself implements
  the PulseAudio protocol and ships native GStreamer elements, so this satisfies the "avoid
  PipeWire-only APIs, avoid PulseAudio-only assumptions" requirement without extra branching.
- **Device enumeration/routing** uses `GstDeviceMonitor`, which surfaces both PipeWire and
  PulseAudio-managed devices identically, giving `currentRoute`/output-device detection a single
  implementation instead of two.
- **Licensing is compatible.** GStreamer core + `gst-plugins-base`/`gst-plugins-good` are LGPL, in
  line with the LGPL FFmpeg build already used for transcoding — no new licensing posture for the
  private beta.

## Scope for Phase 3

- New native Linux implementation of the 5-method `sound_engine` channel contract (`probe`,
  `setEnabled`, `setChain`, `matchSampleRate`, `currentRoute` + route-change events), under
  `packages/sound_engine/linux/`.
- A `GstAudioFilter`-derived element porting `dsp_chain.cpp`'s biquad/crossfeed/limiter math.
- Playback control (play/pause/seek/queue-advance) via a GStreamer `playbin3` (or manually assembled
  `decodebin`-based) pipeline — this is the "player" Swayve owns on Linux, same as Windows/Android.
- Device change detection via `GstDeviceMonitor` bus messages.
- Graceful fallback: if GStreamer or a required plugin is missing at runtime, `sound_bridge.dart`
  already treats `MissingPluginException`/probe failure as a valid "no advanced engine" state and
  falls back to plain playback rather than crashing — the same contract every other platform relies on.
- `.deb`/`.rpm` packages declare `gstreamer1.0-plugins-good` (and `-base`) as a dependency; the
  AppImage bundles the required `.so` plugins directly (GStreamer's plugin scanning path can be
  redirected via `GST_PLUGIN_PATH` inside the AppImage runtime).

## Real-hardware validation still required

This is an architecture decision, not a completion claim. Per the audit's compatibility rules, this
implementation is not considered validated until tested on real hardware across the outputs listed in
the original brief (built-in speakers, wired headphones, Bluetooth headphones, USB audio, HDMI audio)
on at least one real Ubuntu/Debian machine and one real Fedora machine.
