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

## Implementation status (this first pass)

Built under `packages/sound_engine/linux/` and wired into `packages/sound_engine/pubspec.yaml`'s
`linux:` platform entry:

- The 5-method `sound_engine` channel contract (`probe`, `setEnabled`, `setChain`, `matchSampleRate`,
  `currentRoute`) plus the `sound_route` event channel — `sound_engine_plugin.cc`.
- `dsp_chain.h`/`.cc` — a line-for-line port of `windows/dsp_chain.h`/`.cpp`'s biquad/crossfeed/limiter
  math, with no GStreamer or GLib dependency of its own.
- The DSP seam turned out simpler than the original plan's `GstAudioFilter`-derived element: rather
  than a full custom GStreamer element subclass, `dsp_bin_` in `gst_player.cc` is a small
  `audioconvert ! capsfilter(F32LE, interleaved) ! audioconvert` bin with a plain pad probe on the
  capsfilter's src pad running `DspChain::Process` in place per buffer, and a second probe reading
  negotiated rate/channels off the `GST_EVENT_CAPS` event. Same effect, far less GObject boilerplate.
- Playback (`gst_player.h`/`.cc`, `GstPlayer`) owns a `playbin` per just_audio player id, with
  `dsp_bin_` attached via playbin's own `audio-filter` property — the exact seam this document
  proposed. Implements the actual protocol subset this app sends (confirmed by reading
  `windows/audio_graph_player.cpp`'s `HandleMethodCall` line by line): `load`, `play`, `pause`,
  `setVolume`, `setSpeed`, `setLoopMode`, `setShuffleMode` (recorded only), `seek`,
  `concatenatingInsertAll/RemoveRange/Move`, `dispose`, plus the plugin-wide `init`/`disposePlayer`/
  `disposeAllPlayers`. On the same channel names just_audio's own client already uses
  (`com.ryanheise.just_audio.methods[.<id>]`), the same impersonation Windows already relies on —
  confirmed no separate Linux companion package (`just_audio_linux` et al.) is present to compete for
  those names.
- `audio_output.h`/`.cc` — `GstDeviceMonitor`-based route detection and change watching, working
  uniformly across PipeWire and PulseAudio since both ship a GStreamer device provider.
- `lib/main.dart` needed one real Dart-side change beyond the plugin itself: the id-capturing
  `JustAudioChannelCrossfade` wrapper was gated to `Platform.isWindows || Platform.isIOS` only, which
  would have made `crossfadeTo` calls silently unreachable on Linux (never sent, not merely a no-op on
  the native side). Added `Platform.isLinux` to that condition.

**Known, deliberate gap: `crossfadeTo` does not overlap tracks yet.** It performs an ordinary track
change instead of a fade — see the class comment in `gst_player.h`. Windows mixes a second AudioGraph
node into the same output before the filter; Android mixes a second ExoPlayer via the OS. The GStreamer
equivalent (a persistent `audiomixer` with dynamically requested/ramped pads per track) is real,
tractable work, deliberately deferred rather than shipped half-tested — see the effort/risk discussion
that led to this whole implementation choice.

**Validated so far (2026-08-19, this session, WSL2 Ubuntu 24.04):**

- Compiles clean with `-Wall -Werror` (the app's own standard CMake settings) — first attempt, no
  warnings.
- The plugin registers and the app launches without error; the `sound_route` `MissingPluginException`
  found in Phase 2's WSL launch test (`docs/linux-wsl-development.md`) is gone.
- The exact mechanism `GstPlayer` uses — `playbin` with a custom `audio-filter` bin containing the DSP
  pad probe — was validated standalone (outside the Flutter build) against a real 2-second WAV file:
  every sample crossed the probe (176,400 = 44,100 Hz × 2 ch × 2 s, exactly), negotiated caps correctly
  reported 44,100 Hz / 2 channels, and position/duration queries matched the file's real length exactly.

**Also validated (2026-08-19, same session): the full protocol round-trip through the real app UI.**
Seeded a native-Linux test folder (`~/test-music/Test Tone.wav`) into the desktop database's
`musicFolder` setting via a new dev helper (`test/dev_inspect_library.dart`, alongside the existing
`test/dev_seed_folder.dart`), launched the real built binary under WSLg with `xdotool`/`import` driving
it, and clicked an actual track in the actual UI:

- The library scanner picked up the seeded file on startup with no extra steps —
  `desktop_controller.dart`'s existing `musicFolder`-set-at-launch path (audit §2, already portable)
  worked exactly as documented.
- Clicking the track logged `Queue starting requested=1 playable=1 index=0 shuffle=false` and
  `Track started track=... format=wav offline=true`, then the transport bar's position readout
  advanced from 0:01 to 0:02 in real time, matching the file's real 2-second length, with a "LOSSLESS"
  quality badge and a live "currently playing" indicator in the track list.
- No `sound_route` crash and no other errors appeared in `swayve.log` across the whole session.
- Reaching the end of a single-track queue left the transport in a clean, non-crashing, non-hung state;
  clicking the track again correctly reloaded and replayed it from the start.
- Screenshots of this run were reviewed directly (not just inferred from logs).

This confirms the channel-message plumbing end to end, not just the native mechanism underneath it —
the one gap the previous validation pass explicitly flagged as unproven is now closed.

**Not yet validated — genuine gaps, not claims:**

- Real audio hardware output of any kind — WSLg's audio path is a virtualized RDP sink (see
  `docs/linux-wsl-development.md`), not real ALSA/PipeWire/PulseAudio hardware. Everything validated so
  far proves the pipeline processes and reports on real audio data correctly; it says nothing about what
  actually comes out of a speaker.
- Individual pause/seek/volume interactions weren't cleanly isolated in this UI pass (the 2-second test
  file completes almost as fast as it can be clicked), though `Play`/`Pause`/`SeekToPosition` share the
  exact same `HandleMethodCallImpl` dispatch already exercised by `load`, so this is a low-risk gap, not
  an unexercised code path.
- `currentRoute`'s "is this the default device" heuristic (`LooksDefault` in `audio_output.cc`) against
  a real multi-device PipeWire/PulseAudio system — it currently falls back to "first device enumerated"
  when no provider-specific default marker is found, which is an honest best-effort, not a guarantee.
- `.deb`/`.rpm` packages declaring `gstreamer1.0-plugins-good`/`-base` as a dependency, and the
  AppImage bundling the required `.so` plugins (`GST_PLUGIN_PATH` inside the AppImage runtime) — that's
  Phase 8 packaging work, not attempted yet.

Per the audit's compatibility rules, none of the above stands in for real-hardware testing (built-in
speakers, wired headphones, Bluetooth headphones, USB audio, HDMI audio) on at least one real
Ubuntu/Debian machine and one real Fedora machine — that's Phase 11, still ahead.
