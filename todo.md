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

- [x] one signal chain, designed once and run identically everywhere
    - level, ten bands, headphone crossfeed and a safety limiter, designed in
      Dart and frozen into a program of pure numbers; every platform performs
      the same arithmetic in the same order at 64-bit precision
    - Android stopped borrowing `DynamicsProcessing`, which could never have run
      the crossfeed or the limiter — it vendors just_audio's ExoPlayer player
      now (`android/VENDORING.md`) and puts the chain in its audio sink. The
      API-28 floor went with it, and so did `attachSession`
    - "bit perfect" became checkable rather than claimed: settings reads the
      same bypass flag the native runner reads to skip its work
    - verified on Windows against real hardware — +6.000 dB where it should be,
      a hard-panned bass note 4.58 dB down in the far ear, nothing past the
      limiter's ceiling. All four runners are written against one executable
      reference; `flutter test` is 280 tests
    - not verified: neither phone has run the chain on a device, and the
      Android module has only been compiled, not listened to
    - known limit: media3 makes float output and audio processing mutually
      exclusive, so on Android a 24-bit source is reduced to 16-bit before the
      chain. 16-bit material is unaffected. Fixing it means wrapping the whole
      `AudioSink` rather than adding a processor to it — deliberately not done
- [x] a listening test, so the chain gets set up by ear
    - blind A/B rounds labelled A and B rather than by name, because somebody
      told they are hearing "Bass" hears bass
    - offered once, on the first launch where there is music to play it with —
      not on the very first run, which is about pairing a phone
    - the crossfeed round is skipped on outputs where crossfeed is meaningless
    - nothing is kept until the end; closing it leaves the old settings alone,
      and that is the one property with a test of its own
    - not verified: never taken on real hardware, on either phone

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

- [x] the interface takes its colour from the music, and looks like a player
    - the accent stopped being a constant. `AccentPalette` takes any seed —
      the tint read off the cover playing — floors its saturation, walks its
      lightness up until it clears 4.6:1 on the canvas, and works out whether
      black or white goes on top by measuring rather than assuming white, which
      is the thing a fixed `textOnAccent` could never survive on a yellow record
    - `MusicTheme` carries the five accent slots, `AppTheme.dark(accent:)`
      builds every Material component theme from them, and `lerp` cross-fades —
      so changing record travels from one colour to the next instead of cutting
    - Signal Blue is still the brand, not a fallback nobody sees: it is what
      shows with nothing playing, on a genuinely black-and-white sleeve, and for
      anybody who picks a colour and holds it. `AppColors.accent` is now only
      the default, and the live value is `context.music.accent`
    - Android's wallpaper accent went in the same pass, with `dynamic_color` and
      `adoptSystemPalette`. A brand colour that was different on every phone was
      never a brand colour, and the record's own colour is a better answer to
      what Material You was reaching for. The system still draws the media
      notification in its own palette, which is where that belongs
    - `test/accent_palette_test.dart` sweeps the whole hue circle at four
      saturations and five lightnesses: contrast on the canvas, contrast of the
      ink on the accent, the hue coming back where it went in, and the
      monochrome fallback. `accent_theme_test.dart` covers the other failure —
      a palette that is provably legible and never actually leaves the object,
      which throws nothing and just quietly goes back to being blue
    - the desktop window was recomposed as a page with a panel on it. A top bar
      with a centred search *button* (not a second live field — it goes to the
      search screen and focuses the real one, which is what the `Ctrl K` on it
      promises) and the "this computer" chip that used to sit at the foot of the
      sidebar; the sidebar itself on the canvas with no surface behind it, a
      typographic `M/S` wordmark, and a rail of real album covers under the
      destinations. Ctrl+1 … Ctrl+8 reach all eight
    - selection in the sidebar became a filled block in the accent. It was an
      accent bar against the leading edge, on the argument that a filled
      rectangle is how dashboards mark a selection — which loses to the fact
      that every music application marks it this way
    - the sound engineer is a full destination now rather than a card inside
      Settings, with a New pill that retires once the listening test has been
      taken
    - a now playing panel down the right-hand side: cover, title, artist, then
      About the artist, Details and Next in queue. Closed by default, toggled
      from the transport strip, and dropped rather than squeezed below the
      `expanded` breakpoint
    - the transport strip grew from 80 to 96 so the play button could be 48
      rather than 32 — it had been smaller than the skip buttons either side of
      it — over a 56pt cover, with a scrubber that prints elapsed and total
    - Home is composed per platform now. The phone keeps the editorial masthead,
      the feature release and the shelves; the desktop gets a greeting with the
      library's counts under it, a Recently played shelf whose first card is the
      record drawn as a disc on its own colour, New songs as a real table with a
      column per field, and an artists shelf
    - not done: there is no "liked songs" concept in this app, so the heart the
      reference design puts on every row is simply absent rather than drawn and
      inert
    - not done: the panel's middle card is called Details rather than Credits,
      because a library of scanned tags has no personnel data to put behind that
      word — no engineer, no producer, no session players
    - not done: holding one colour offers eight swatches rather than an
      arbitrary colour picker. It answers "I want it to stop moving" completely,
      and a wheel would be a control to build, explain and normalise for one
      more degree of freedom nobody asked for
    - the two "not done" lines above about likes were answered in the next pass,
      below; the one about Credits still stands

- [x] the phone gets the same treatment, on a page that can be white
    - a light ground, and a setting. `GroundPalette` holds the sixteen surface
      and text slots the way `AccentPalette` holds the five accent ones, both
      ride the same `ThemeExtension`, and `lerp` carries all twenty-one — so
      changing theme cross-fades the whole interface in `MaterialApp`'s own
      animation rather than cutting. `ThemeController` follows the system by
      default, because somebody who has already told their OS they want light
      has not asked to be asked again
    - the design system used to argue there should be no light theme at all —
      album artwork is photographic and reads against black the way a sleeve
      reads against a shelf. That was true and it was overruled: the reason
      people ask is not that they think white flatters album art, it is that
      they are using the app in daylight. What it costs is written down rather
      than glossed
    - the accent's walk had to learn about the ground. It moved lightness *up*
      until a colour cleared the near-black canvas, which is exactly backwards
      on white — a yellow record "cleared" by being made harder to see. It moves
      away from the ground now, whichever way that is, and the hue sweep runs on
      both
    - `AppColors` stopped being the palette and became the dark default. About
      four hundred sites now read `context.music`; a widget that reads the
      constant is a widget painting near-white type on a near-white page
    - **liked songs, properly.** A `track_likes` overlay keyed by content hash,
      beside the corrections table and for the same reason: `tracks` is a
      description of what the files say and is rewritten wholesale by every
      scan, so a column there would be erased by a rescan, a Rebuild library, or
      moving the music folder — silently. It stores *when*, not whether, so a
      freshly-synced phone doesn't show fifty hearts all stamped with the minute
      the sync ran, in library order
    - the phone can heart a song away from the computer, which is where a phone
      usually is. Likes queue in a durable outbox keyed by hash — intentions,
      not events, so four taps collapse to one entry — and go up on the next
      connection. Protocol 4, additive; an old phone syncs unchanged, and a new
      phone against an old desktop keeps the like locally rather than reading
      that desktop's silence as "none of these are liked" and wiping every heart
    - the phone shell is four tabs now: Home, Library, Search and Settings.
      Settings was a glyph in the corner of Home, which is where you put a
      destination you are hiding
    - the mini player became a floating card filled with the accent, which works
      because the accent is the playing record's own colour — the bar is
      literally the colour of what it is playing. Its type is black or white by
      measurement, not by assumption, which is the whole reason a teal record
      doesn't produce white-on-teal
    - phone Home: a greeting at page scale over the library's counts, a shelf of
      cards each in its own record's colour with the newest drawn as a disc, the
      songs list as one card of rows with a heart on each, and a Sound Engineer
      card — the first prominent way into the listening test the phone has had
    - a bounded poster now draws a hairline in its *own* ink. On black a bright
      record met the page at 3:1 or better; on white a yellow one meets it at
      about 1.3:1 and the edge disappears. Ink rather than a divider colour is
      what makes the fix self-correcting on both grounds
    - the heart is the ground's own ink, not red. Red here means `negative` —
      something failed — and the accent means "this is the live thing"; a heart
      wearing the accent would change hue with the music and claim to be
      playback. Fill against outline carries the state, so the colour is free to
      be plain type
    - a minimum window size on Windows, which there had never been. The
      transport strip's middle column is five fixed controls in five elevenths
      of the window and gives out around 507pt; the alternative was to let the
      bar shed Play, and a music player that answers being made narrow by taking
      away Play has stopped being one
    - fixed on the way past: the track row announced itself to a screen reader
      as a button that could not be pressed, and because its semantics wrapped
      the whole row, the overflow button did not exist to assistive technology
      at all
    - not verified: neither phone has run any of this on a device. The light
      ground, the four tabs, the accent mini player and the like outbox have all
      been driven on Windows with the mobile role forced, which is a real
      instance of the phone half and is not a phone
    - the accent turned out to be two colours doing one job. A *mark* — 11px
      type, a progress line, a glyph — is drawn on the page and has to clear
      contrast against it, which on white forces it dark; a *field* — the mini
      player, a selected nav block, the filled play button — is a patch of page
      whose contrast is against its own ink, and wants the colour the sleeve
      actually is. On black the two land a percent apart and the distinction was
      invisible for the product's whole life. On white the mini player was a deep
      pine sitting under a shelf of mint cards taken from the same record
    - so `accentField` is now `PosterPalette`'s field for the same tint. The same
      call, not a similar calculation — measured `#32E5C1` on both, where it had
      been `#32E5C1` against `#12725F`. `hover` and `pressed` step from the field
      too, since every control that reads them is a filled one
    - still not done: the now playing panel's middle card is still Details
      rather than Credits, and for the same reason as before — a library of
      scanned tags has no personnel data to put behind that word

- [x] branding: the name, the mark, and the icon on three platforms
    - the app is Swayve - sway and wave - and the supplied logo is now the
      master: one optimised SVG carrying `currentColor` and a viewBox and no
      fixed size, so the same file serves a favicon, a poster and either ground
      without a second copy tinted white
    - iOS 26 gets a real Icon Composer bundle rather than a flat picture:
      `AppIcon.icon`, two layer groups, the system supplying the specular, the
      shadow and the parallax. The wave sits behind the S and the two never
      overlap, so the depth reads as depth rather than as one shape muddying
      another
    - dark is an inversion, not a dimming - Signal Blue on #090909, which is
      what the product already looks like with nothing playing
    - Android gets an adaptive icon with a monochrome layer for themed icons.
      The mark is 54dp inside the 108dp viewport, which is measured rather than
      guessed: its furthest point from centre is the S's bottom-left shoulder,
      at 0.605 of its own half-width, so 54dp lands at r=32.7 and clears the
      33dp circle every launcher mask is guaranteed to keep
    - both iOS workflows moved to `macos-26`. Xcode 26 is the only toolchain
      that reads a `.icon`, and an older one skips it in silence rather than
      failing - which would have shipped the flat icon and looked like a fault
      in the artwork
    - `tool/make_icons.ps1` regenerates every PNG and the .ico from one master
      drawing, so the rasters have provenance instead of being binaries nobody
      can rebuild
    - verified: the debug APK compiles both VectorDrawables and carries all
      fourteen launcher resources. aapt2 is what actually validates that path
      data, and it passed - which is why the optimiser is told to keep the
      curves cubic and never emit arcs
    - not verified: no phone has drawn any of it, and no Mac has compiled the
      `.icon` bundle - CI is the first thing that will
    - the rename went with it. The app is Swayve everywhere a person can read
      it - the display name on three platforms, about forty strings of copy,
      the User-Agent it sends to GitHub, MusicBrainz and Wikipedia - and
      `music_sync` everywhere a machine has already written the name down.
      Bundle identifiers, the method channels, the Keystore alias holding the
      pairing token, the playback notification channel and %APPDATA%/MusicSync
      all stay: renaming those is a data migration wearing a branding costume,
      and the cost of getting it wrong is a phone that has forgotten its
      computer and a library that has forgotten its music
    - the sidebar was still wearing the old monogram, which only turned up by
      running the thing and looking at it. It reads SWAYVE now, set in Geist
      Black at the tracking the rest of the display type uses, and collapses to
      S when the rail does - the same letter the app icon falls back to at 29pt,
      so the two are one identity at two sizes. That overrules a documented
      decision not to let the mark change between widths; six glyphs do not fit
      a 48pt lane, and the argument is rewritten next to the code rather than
      left contradicting it
    - driven on Windows in both roles: the title bar, the wordmark at both rail
      widths, Settings, About, Sync and the phone's pairing copy all read
      Swayve, and the new icon is in the title bar. `flutter analyze` is clean
      and 361 tests pass
    - still to do: the name wants a trademark check before it reaches a store
      listing, and there is no *drawn* wordmark - the rail sets live type, which
      the brief's typography-led direction asks for, but artwork would be the
      next thing
    - written down in docs/BRAND.md

- [x] the Windows title bar follows the app's ground, not the system's
    - it was pinned dark, with a comment explaining that the app had no light
      theme to switch to. That was true when it was written and stopped being
      true when the light ground shipped, so the frame was wrong in both
      directions: a near-white page under a black caption, and the reverse
    - Windows takes a frame's brightness from `AppsUseLightTheme` and gives an
      application no way to say it has chosen otherwise, so the answer has to
      come down from Dart - which is also the only place `ThemeMode.system` has
      been resolved into one of the two grounds. `WindowFrame` sits below
      `MaterialApp`, reads the brightness that was actually chosen, and sends it
      over `dev.seanmusic.music_sync/window`. The runner remembers it, so the
      theme messages Windows sends afterwards do not undo it
    - the registry is still read, but only for the few frames between the window
      existing and the engine running, and the system's answer is the right
      guess for that gap: the setting ships as "follow the system", so for the
      default it is also the answer about to arrive
    - verified by reading `DWMWA_USE_IMMERSIVE_DARK_MODE` back off the live
      window while changing the setting: Dark gives 1, Light gives 0, and
      "follow the system" gives 1 on a machine set to dark
    - not visible on the machine it was written on, and that is not a fault.
      This user has "show accent colour on title bars" switched on, so DWM
      paints the caption in the accent regardless of the attribute. The fix
      shows on the default setting, which is the case that was broken