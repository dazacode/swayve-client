# Beta 2

Swayve now runs on Windows, Linux, Android, and iOS, syncing one music library
across all of them — no account, no cloud, nothing leaves your network unless
you tell it to.

## Installing

- **Windows** — download `Swayve-v1.2.0-beta.2-windows.zip`, unzip it anywhere,
  and run `music_sync.exe`. No installer.
- **Linux** — three packages, pick one:
  - `Swayve-v1.2.0-beta.2-x86_64.AppImage` — download, `chmod +x`, run. Works
    on essentially any x86_64 distro, nothing installed system-wide.
  - `swayve_v1.2.0-beta.2_amd64.deb` — for Ubuntu/Debian and derivatives:
    `sudo apt install ./swayve_v1.2.0-beta.2_amd64.deb`.
  - `swayve-v1.2.0-0.beta.2.x86_64.rpm` — for Fedora and RPM-based distros:
    `sudo dnf install ./swayve-v1.2.0-0.beta.2.x86_64.rpm`.

  Both the `.deb` and `.rpm` register Swayve in your application menu with a
  proper icon; verify a download against `SHA256SUMS` if you want to.
- **Android** — take `arm64-v8a` unless you know your device is something
  else; it covers essentially every phone still in use. You'll need "install
  unknown apps" enabled for whatever you download it with. Nothing expires.
- **iPhone** — the IPA is unsigned; install it with Sideloadly or AltStore, or
  re-sign it yourself. Signed with a free Apple ID it stops opening after
  seven days and has to be reinstalled.

One computer holds the library (Windows or Linux); phones sync from it
(Android or iOS). Update every device you use together — if one falls far
enough behind, the phone will say so and point back here rather than failing
quietly.

## What's new in beta 2

**Linux is a fully supported platform now**, not just a build target:

- Native playback via a GStreamer-backed audio engine, with the same
  crossfade, DSP chain and gapless behavior as the other platforms.
- The desktop window chrome, local relay tunnel (for phone sync over the
  internet), and FFmpeg-based transcoding all work the same as Windows.
- A headless `--version` / `--diagnostics` CLI mode, for scripting and bug
  reports without a GUI.
- Packaged three ways — AppImage, `.deb`, `.rpm` — each with a proper app icon
  and desktop-menu integration, not just a raw binary.
- The GTK window now sets its own icon at startup instead of falling back to
  a generic placeholder, so it looks right whether you run it packaged or
  straight out of a dev build.
- First-party plugins (YouTube Music, SoundCloud) now declare Linux support
  and actually work there — including a fix for YouTube Music search/browse
  answering 400 on any system with no locale configured (WSL's default),
  which was sending an invalid language code with every request.

**Desktop search now searches everything, not just your local library.**
Previously it only queried the on-device library; it's now wired into the
same federated search every plugin (YouTube Music, SoundCloud) contributes
to, matching what mobile's Explore screen already did. Before you type
anything, it also shows "New from X" / "Trending on X" browse shelves per
installed plugin — and along the way, the same shelves on mobile's Explore
screen turned out to have a real bug (a wrong lookup key) that meant they
likely never populated in production either; that's fixed too.

**Three crashes fixed:**
- A `TextEditingController` used after disposal in prompt dialogs (Rename,
  create playlist, etc.) — a timing race between the dialog's exit animation
  and a provider rebuild that could beat it, now fixed by giving the
  controller a proper owning widget instead of a timer.
- `ScrollingText` (the walking-title effect on long song/album names) crashed
  on its second use per screen — it used a ticker mixin that only ever
  permits one `AnimationController` for a widget's entire lifetime, but the
  title-scroll effect legitimately needs to recreate its controller whenever
  the measured overflow changes.
- The Windows/Fluent search field crashed the instant it was focused, from
  combining a non-uniform border with a border radius in a way Flutter
  doesn't allow.

## Since v1.1.0

Beta 2 also carries everything since the last tagged release, none of which
had a proper changelog until now:

- A full visual and structural redesign — shared design system, genre tabs,
  seeded poster art, a real desktop composition for Now Playing.
- Federated search across every source, and plugins wired in as first-class
  music libraries with their own catalogues, artwork, and browse feeds.
- Crossfade everywhere, tuned repeatedly for buffering, stall detection, and
  timing across all four platforms.
- The Android app, syncing alongside iOS rather than iOS-only.
- Plugin management end to end: import from a GitHub link or a `.swayveplugin`
  file, enable/disable/delete, no MusicBrainz metadata ever overwriting what
  a plugin's own catalogue says.
- Shareable Library Cards and an invite system, hidden libraries, and
  removable downloads.
- Crash and error reporting built in (`Settings → Diagnostics`), plus an
  onboarding flow for a first launch that previously explained nothing.

Full commit-by-commit history:
[v1.1.0...v1.2.0-beta.2](https://github.com/dazacode/swayve-client/compare/v1.1.0...v1.2.0-beta.2).

Built by [swayve-ci](https://github.com/dazacode/swayve-ci).
