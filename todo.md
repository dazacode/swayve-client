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
- [x] artists and songs get their own details, not just albums
    - Edit details on one song, from its own menu; MusicBrainz recording
      lookup takes the title, performer, release and year, and deliberately
      not the track number
    - artists get a profile table of their own (name, biography, photograph)
      keyed the same way artists are grouped
    - Wikipedia for the text, Wikimedia Commons for the picture, Wikidata to
      tell two identical names apart; candidates always shown before applying
    - attribution stored and shown on both halves — CC BY-SA on the text, the
      photographer's own terms on the image; the phone is where it is read
    - opt-in separately from the MusicBrainz lookup, off until asked
- [x] a sync you can stop, and that survives closing the app
    - Stop tears down the transfer in flight instead of waiting for the song
    - the queue is written down after every song, so reopening continues at
      "431 of 700" rather than starting a new run at one
    - the half-received song resumes by byte range
    - backgrounding pauses on purpose; playing music keeps it running
    - Live Activity on the Lock Screen and Dynamic Island: running, paused,
      finished, and nothing that claims downloads continue while suspended
    - not verified: the iOS widget extension has never been compiled — the
      Xcode target was written by hand from Windows and CI is the first thing
      that will actually build it
- [x] pairing tells you it worked
    - the scanner confirms and closes instead of sitting on a spinner until
      the whole library has downloaded
    - one sheet after it asks how this phone should sync — quality, storage
      limit, auto-sync — with the real library's sizes in front of you

- update to Flutter 3.47 https://flutter.dev/blog/whats-new-in-flutter-3-47 

- [x] test: material UI3 on Android with apk and apk on github action
    - `android/` created and building; Material 3 was already switched on and
      had simply never been rendered — Android now takes the wallpaper accent
      on 12+, draws edge to edge, and keeps the near-black surfaces so artwork
      still carries the colour
    - the native half, matched to what iOS already had: a foreground service
      and a progress notification where iOS has borrowed background time and a
      Live Activity, and `DynamicsProcessing` where iOS has an audio tap
    - a sync genuinely continues in the background here, which iOS cannot do —
      and finding that out uncovered a real bug: coming back to the foreground
      started a second run alongside the first. Reachable on iOS too, inside
      the borrowed half minute
    - pairing token moved into the Keystore, device identity from the SSAID so
      a reinstall rejoins its pairing, artist biographies and their licences
      read in-app rather than in Chrome
    - `build-android.yml` builds the APKs on every push; the release carries
      all three ABIs beside the IPA
    - verified on an emulator only — not yet on real hardware, and the
      equaliser has never been listened to on either phone

- soon: branding and name