- [x] optimize mobile devices to handle big library for less storage
    - download quality profiles (AAC 128/192/256 or the originals), converted
      on the PC by a bundled ffmpeg and cached by source hash
    - storage ceiling on the phone with least-recently-played eviction
    - default is High: 34% off the library with nothing compressed twice
    - still to try on the phone: run a real sync at High and check the sound,
      the sizes and the Now Playing badge against the numbers above
- [x] when you play a song, it should open the player screen
    - every "play this now" action raises Now Playing on the phone; queueing
      actions (play next) deliberately don't
- [x] the floating music player should accorss all screen
    - each tab owns a Navigator, so albums / artists / settings / sync open
      inside the shell and the mini player and tabs stay put
    - Now Playing and pairing still cover everything, and "go to album" from
      inside the player dismisses it and lands in the tab underneath
- [x] proper metadata for artists, albums, and songs
    - year and genre added through scanner, database, wire and UI
    - Edit details on any album: album-wide fields plus a row per song
    - corrections stored in a track_edits overlay keyed by content hash, so
      they survive renames, rescans and Rebuild library
    - MusicBrainz lookup (opt-in, 1 req/sec, proper User-Agent) + Cover Art
      Archive; every match shown before anything is applied
    - edits bump the library version, so phones pick them up and re-download
      nothing — the audio files are never rewritten
    - not done: writing the corrections back into the audio files themselves,
      so other players still see the old tags
- [x] add settings on mobile
    - it existed but nothing opened it; a gear on Home now does
    - This phone (rename, and the name now travels on every request so the
      computer's paired-devices list actually follows it)
    - Storage, Downloads, Sync (auto-sync, computer, last sync)
    - Remove: all downloads, or disconnect the computer

- update to Flutter 3.47 https://flutter.dev/blog/whats-new-in-flutter-3-47 
- test: material UI3 on Android with apk and apk on github action 

- soon: branding and name