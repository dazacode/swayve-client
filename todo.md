- test and finalize plugin system
- test test test

## Wire up plugins to the actual app screens (paused mid-plan 2026-08-15)

### The bug that started this
Explore/search shows "NO MATCHES" for everything even with YouTube Music
plugin imported + enabled. Root cause (confirmed in code):
`lib/features/explore/explore_screen.dart` `_search()` only calls
`LibraryStore.search()`, which walks the local/paired-device track table.
Nothing anywhere calls into a plugin's registered `SwayveSearchProvider`.
`lib/core/plugins/plugin_host_context.dart` even says so directly in a
comment (~line 91): "Nothing here is read by any UI yet — a future
Explore-integration pass is what gives these lists a reader." Plugins
successfully initialize and register their providers
(`registeredSearchProviders` etc. on `PluginHostContext`), the registration
just has zero UI reader today.

### What the user wants (full scope, said explicitly)
Not just "show plugin search results" — plugin content should be treated
like a **paired library you're connected to**:
- Streamable directly (play now, no download required)
- Downloadable for on-device/offline use, same as synced library tracks
- Can be added to Liked Songs, same as library tracks
- Full playback experience should match the rest of the app (mini-player,
  queue, etc.) — NOT a bolted-on separate surface
- One addition: a toggle/button (top of the player, ideally) to switch to a
  "music video" view that shows the actual embed/video instead of just
  audio — for plugins whose only playback path is a web embed

This is explicitly the "properly use plugins" ask, applied to every screen
that should surface plugin content (Explore/search confirmed; likely also
Home, Library-adjacent surfaces, artwork everywhere a plugin track's cover
shows up) — not a search-only patch.

### Why this is a real architectural project, not a quick wire-up
Explored and confirmed in code before pausing:

1. **YouTube Music can only play via web embed.**
   `swayve-plugins/plugins/youtube_music/lib/src/providers/stream_provider.dart`
   deliberately never extracts a direct media URL (by design, see its doc
   comment — reproducing signature logic is exactly what they chose not to
   do). It only ever returns `SwayvePlayableSource.webEmbed(...)` pointing at
   `youtube.com/embed/<videoId>` with `enablejsapi=1`.

2. **The host has zero webview/embed infrastructure today.**
   `PluginHostContext.webView` (`lib/core/plugins/plugin_host_context.dart`)
   is `_UnsupportedWebViewController` — throws unconditionally. That
   getter is for plugin *auth* sign-in flows (`presentForResult`), not for
   rendering a playback embed — those are two different concerns in the SDK.
   `PluginHostContext.host.supportedEmbeds` is hardcoded to `const {}`, so
   `YouTubeMusicStreamProvider.resolvePlayback` will currently always throw
   `SwayvePluginUnsupportedException` (it checks `_host.supportsEmbed(kind)`
   before returning anything). No `webview_flutter` dependency exists in
   `pubspec.yaml` yet.

3. **`PlayerController` (`lib/core/services/player_controller.dart`) is
   built entirely around `just_audio` + a synchronous remote-URL resolver.**
   `remoteResolver` is `typedef RemoteAudioResolver = Uri? Function(Track)`,
   wired to `MobileController.streamUriFor` for paired-device HTTP
   streaming (`lib/app/app.dart:273`). `_sourceFor()` builds a `just_audio`
   `AudioSource` synchronously — there's no async resolution step in the
   play path today, so plugin stream resolution (async, may need headers,
   may expire) doesn't fit this contract as-is.

4. **`Track` (`lib/core/models/track.dart`) is tightly coupled to the
   synced-library identity model** — `hash` (SHA-256 of file bytes, used as
   the like/dedup key), `originDeviceId` (a paired device's id),
   `sourcePath`/`localPath`, `syncState`. A plugin-origin track has none of
   these natively. `LibraryStore.registerPlay()` (`library_store.dart:558`)
   also unconditionally calls `_db.markPlayed(trackId, ...)` before checking
   whether the id exists in the local track list — would need a guard so
   plugin-origin ids don't write bogus rows.

5. Wanting plugin tracks to be **likeable and downloadable exactly like
   library tracks** means either extending `Track` with optional
   `pluginId`/external-media-id fields (so the existing like/download/queue
   machinery "just works" for them), or building a parallel model — the
   former is almost certainly the right call architecturally but touches a
   lot of surface area (album/artist grouping keys, the `liked_at` DB
   overlay keyed by `hash`, download manager, etc.) and needs a real design
   pass, not an improvised one.

### Where we left off
Was mid-plan-mode (had asked the user two scoping questions, got answers
above) when the user said to pause. **No code has been written yet** —
everything so far is investigation only. Next session should:
1. Re-enter plan mode with the scope above already confirmed by the user
   (paired-library treatment: stream + download + like + queue integration,
   plus a "switch to music video" toggle for embed-only plugins).
2. Design the `Track` extension (or parallel model) for plugin-origin
   tracks, the download path for plugin audio (note: YouTube Music's
   manifest declares `downloadable: false` since it only has an embed — so
   "download for offline" may only be achievable for a *future* plugin with
   a real stream provider, not for YouTube Music as it exists today; worth
   flagging back to the user since it conflicts with "can download it" for
   this specific plugin).
3. Design the async plugin-resolution step for `PlayerController` and the
   "music video" embed toggle UI.
4. Implement, test, then build the IPA per `BUILDING.md` (`gh workflow run
   "Build iOS IPA" --repo dazacode/swayve-ci -f ref=main`, then `gh run
   watch` / `gh run download` — cannot build on Windows locally).

Also worth a decision next session: point 2 above (download) is genuinely
in conflict with what YouTube Music's plugin manifest currently allows —
should surface that contradiction to the user early rather than assume.
