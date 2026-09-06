import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:sound_engine/sound_engine.dart';

import 'app/app.dart';
import 'core/app_info.dart';
import 'core/audio/launch_sting.dart';
import 'core/database/app_database.dart';
import 'core/diagnostics/cli_diagnostics.dart';
import 'core/diagnostics/crash_reporter.dart';
import 'core/diagnostics/log.dart';
import 'core/diagnostics/log_event.dart';
import 'core/native/chrome_bridge.dart';
import 'core/native/mac_window_chrome.dart';
import 'core/native/native_now_playing_bridge.dart';
import 'core/plugins/plugin_catalog.dart';
import 'core/plugins/plugin_downloader.dart';
import 'core/plugins/plugin_manager.dart';
import 'core/services/accent_controller.dart';
import 'core/services/theme_controller.dart';
import 'core/services/app_paths.dart';
import 'core/services/app_role.dart';
import 'core/services/artwork_recovery.dart';
import 'core/services/canonical_artwork_resolver.dart';
import 'core/metadata/musicbrainz.dart';
import 'core/metadata/resolver/metadata_resolver.dart';
import 'core/metadata/resolver/sources/musicbrainz_source.dart';
import 'core/metadata/resolver/sources/plugin_metadata_source.dart';
import 'core/services/device_identity.dart';
import 'core/services/library_store.dart';
import 'core/services/player_controller.dart';
import 'core/services/sound_controller.dart';
import 'core/utils/touch.dart';
import 'design/design.dart';
import 'design/gallery/component_gallery.dart';
import 'desktop/desktop_controller.dart';
import 'desktop/metadata/metadata_service.dart';
import 'mobile/mobile_controller.dart';

/// The process, and the net underneath it.
///
/// Everything the app does happens inside one guarded zone, which is the only
/// place an uncaught *asynchronous* error can be seen at all. A `Future` that
/// fails with nobody awaiting it does not reach [FlutterError.onError] and does
/// not reach the `try` below — without this it reaches nothing, and a beta
/// tester's crash is a report that says "it closed" and no more.
///
/// The zone is the outermost thing in the process on purpose. Installing it
/// after `ensureInitialized`, or around `runApp` alone, would leave the window
/// of startup where the most interesting failures actually live — opening the
/// database, resolving storage, waking the audio stack — outside the net.
///
/// [wantsCliDiagnostics] is checked ahead of the zone, and deliberately never
/// enters it. `--version` and `--diagnostics` are for a CI runner or a tester
/// checking a binary launches at all, and that caller wants a process exit
/// code it can trust — a zone built to keep a person's session alive through
/// a crash is exactly the thing that would swallow a diagnostics failure and
/// report success anyway. See `cli_diagnostics.dart` for the error handling
/// that path carries instead, and for why it calls `ensureInitialized` itself
/// rather than falling through to `_run`'s copy: `--diagnostics` needs it for
/// `AppPaths` to resolve storage the way a real launch would, and paying for
/// it costs nothing on this path either — no window exists until the engine
/// draws a first frame, which nothing here ever asks it to do.
Future<void> main(List<String> args) async {
  if (wantsCliDiagnostics(args)) {
    await runCliDiagnostics(args);
    return; // Unreachable in practice: runCliDiagnostics exits the process.
  }

  runZonedGuarded(_run, (error, stack) => CrashReporter.report(error, stack));
}

Future<void> _run() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Before anything that can fail, and before any storage exists to write to.
  // [CrashReporter] holds what it catches in memory until [Log.attachFile]
  // gives it somewhere to put it, which is exactly the ordering a crash during
  // bootstrap needs: the failure most worth recording is the one that happens
  // before the app has finished becoming able to record anything.
  CrashReporter.install();

  // The design-system catalogue, for looking at every component at once
  // without walking the application to find them:
  //
  //     flutter run -d windows --dart-define=MUSICSYNC_GALLERY=true
  //
  // Returns before any of the startup work below, so it needs no database, no
  // library and no audio engine — which is the point. A component that only
  // renders once a real library is loaded is a component that can't be
  // reviewed in isolation.
  if (ComponentGallery.enabled) {
    runApp(
      // Both grounds, following the machine. The gallery is the one screen
      // whose entire job is to show what the design system is currently doing,
      // and a gallery that could only ever be reviewed on the dark ground is
      // how a light-mode regression ships — the component that broke would be
      // on this page, correct, in the wrong theme. There is no in-app toggle
      // because there is no database here to remember one, and flipping the
      // operating system is one keystroke on all three platforms.
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        scrollBehavior: const AppScrollBehavior(),
        home: const ComponentGallery(),
      ),
    );
    return;
  }

  final role = detectAppRole();

  try {
    // On Android, and only there, the thing playing the audio is `sound_engine`
    // rather than just_audio, and Dart is the only place that can be told so.
    //
    // Every platform has to get the signal chain somewhere into the playback
    // path, and most manage it without anybody in Dart noticing. iOS taps the
    // AVPlayerItem stock just_audio is already playing. Windows and Linux have
    // no `just_audio_windows`/`just_audio_linux` in this app at all, so
    // `sound_engine` answers just_audio's own channel names on both and the
    // default platform implementation reaches it without knowing anything has
    // changed.
    //
    // Android is the case where that trick is unavailable: the app depends on
    // `just_audio`, so the real Android plugin registers itself regardless, and
    // two plugins cannot own one channel name. The vendored ExoPlayer in
    // `sound_engine` therefore listens on names of its own, and this line is
    // what points Dart at them. Without it the app would play perfectly through
    // the stock plugin and the equaliser would move nothing.
    //
    // Before `JustAudioBackground.init`, and the order is load-bearing: that
    // call captures whatever `JustAudioPlatform.instance` is at the moment it
    // runs and installs a wrapper delegating to it. Installing ours afterwards
    // would discard that wrapper and take the lock-screen controls with it.
    // Kept rather than discarded once installed: SoundEnginePlatform already
    // knows the id of the one player it builds, which is exactly what its
    // own crossfadeTo needs and nothing else has to solve for Android — see
    // sound_engine's own doc comment on why that differs from Windows/iOS.
    SoundEnginePlatform? soundEngine;
    if (Platform.isAndroid) {
      soundEngine = SoundEnginePlatform();
      JustAudioPlatform.instance = soundEngine;
    }

    // Windows, Linux, iOS and macOS crossfade all need the id just_audio
    // assigns its one player, and never exposes: see
    // JustAudioChannelCrossfade's own doc comment. Capturing it is the only
    // thing this wrapper does — playback itself still reaches the real engine
    // exactly as the comment above describes, untouched by anything here.
    // Before `JustAudioBackground.init` on iOS, and the order is load-bearing
    // there for the same reason as the Android line above: that call captures
    // whatever `JustAudioPlatform.instance` is at the moment it runs and
    // installs a wrapper delegating to it. Installing ours afterwards would
    // discard that wrapper and take the lock-screen controls with it. Windows,
    // Linux and macOS never call it at all, so the ordering is moot there, but
    // installing at the same point keeps this block from needing to reason
    // about three different places in the file.
    //
    // macOS is on this list for exactly iOS's reason and no other: just_audio
    // plays through AVPlayer on both, so neither hands back the id of the
    // player it built. It is not here because it is a desktop.
    JustAudioChannelCrossfade? channelCrossfade;
    if (Platform.isWindows ||
        Platform.isLinux ||
        Platform.isIOS ||
        Platform.isMacOS) {
      channelCrossfade = JustAudioChannelCrossfade(JustAudioPlatform.instance);
      JustAudioPlatform.instance = channelCrossfade;
    }

    // Lock-screen and background playback. Only the mobile platforms have an
    // implementation; a desktop build (or the mobile role forced onto a PC for
    // testing) skips it and plays in-process.
    if (Platform.isIOS || Platform.isAndroid) {
      await JustAudioBackground.init(
        androidNotificationChannelId: 'dev.seanmusic.music_sync.playback',
        androidNotificationChannelName: 'Playback',
        androidNotificationOngoing: true,
        // Named rather than left to default, and the default is the reason.
        // Unset, this is `mipmap/ic_launcher` — the full-colour launcher
        // bitmap — and Android draws a status icon from its alpha channel
        // alone, so an opaque PNG arrives as a solid white square. The sync
        // notification has always passed a proper monochrome vector and looked
        // right; playback is the notification every listener sees constantly
        // and was the one getting the blob.
        androidNotificationIcon: 'drawable/ic_stat_playback',
        preloadArtwork: true,
        // Preloading without a ceiling is how a phone runs out of memory
        // holding a picture nobody is looking at. A 3000×3000 embedded cover —
        // ordinary in a FLAC rip — decodes to roughly 36MB, kept alive for the
        // lock screen and the notification for as long as the song plays. The
        // lock screen is a few hundred points across; 512 is already generous
        // for it, and it is the difference between a beta tester's older
        // Android phone playing an album and killing the app halfway through.
        artDownscaleWidth: 512,
        artDownscaleHeight: 512,
      );
    }

    final paths = await AppPaths.init(role);

    // The log gets somewhere to live as early as there is anywhere at all —
    // the line after storage resolves, and before the database is opened. That
    // ordering is the point: opening the database is the first thing in this
    // function that touches a file somebody else's disk might refuse, and a
    // logger attached afterwards would be a logger that cannot record the one
    // failure it was most needed for.
    //
    // Never awaited for its own sake and never allowed to matter: attaching
    // cannot throw, and a directory that refuses to be written to simply
    // leaves the in-memory ring running — the Diagnostics screen still has the
    // session, and only the part that survives a relaunch is lost.
    await Log.attachFile(paths.root);
    // `paths.root` lives under Application Support, which the Files app
    // cannot browse even with file sharing enabled — only Documents is
    // exposed there. This second sink is what makes a severe failure
    // actually retrievable by someone without Xcode when the app never
    // reaches Settings → Diagnostics at all. See `Log.attachCrashMirror`'s
    // own doc comment.
    await Log.attachCrashMirror();

    final database = AppDatabase.open(paths.databaseFile);
    Log.info(LogSubsystem.database, 'Library database opened');

    _repairRelocatedStorage(database, paths);

    // Read once, here, rather than watched: the level a log is written at has
    // to be decided before the first event, and a switch that only took effect
    // on the events after somebody flipped it is a switch that cannot be used
    // to investigate what already happened. The Diagnostics screen sets the
    // static directly as well, so turning it on is live for everything after
    // the tap and this line is only about what the *next* launch starts as.
    Log.verbose = database.getBoolSetting(SettingKeys.verboseLogging);

    Log.info(
      LogSubsystem.app,
      'Application launched',
      data: {
        'build': kBuildLabel,
        'role': role.name,
        'platform': Platform.operatingSystem,
      },
    );

    // The splash's sting, decoded now so that the first frame can simply play
    // it. Started here rather than from the widget that fires it because the
    // notes are pinned to the frames the mark's four bars land on, and a decode
    // begun at the same moment as the animation would put the sound a hundred
    // milliseconds behind the picture — which the ear reads as a fault rather
    // than as a delay. Never awaited: everything below is a better use of the
    // time, and a launch sound that could hold up a launch would be absurd.
    unawaited(
      LaunchSting.prepare(
        enabled: database.getBoolSetting(
          SettingKeys.launchSound,
          fallback: true,
        ),
      ),
    );

    final identity = await DeviceIdentity.load(database);

    final library = LibraryStore(database)..reload();
    final player = PlayerController(
      library: library,
      database: database,
      nativeCrossfade:
          channelCrossfade?.crossfadeTo ?? soundEngine?.crossfadeTo,
    );
    // Not awaited: nothing below depends on the session being configured yet.
    unawaited(player.configureAudioSession());

    // The plugins, built here rather than inside the widget tree because
    // `MobileController` takes the catalogue as a constructor argument — a
    // plugin is one of the libraries it composes, and a controller that
    // acquired its libraries after the first frame would draw Explore once
    // without them.
    //
    // Both roles get them. Importing and running a plugin is not a phone-only
    // idea, and the desktop's Settings offers the same screen.
    final plugins = PluginManager(database: database, paths: paths);
    final canonicalArtwork = CanonicalArtworkResolver(
      metadata: MetadataResolver([
        MusicBrainzSource(MusicBrainzClient()),
        ...pluginMetadataSources(plugins),
      ]),
      paths: paths,
    );
    final catalog = PluginCatalog(
      plugins: plugins,
      database: database,
      library: library,
      paths: paths,
      canonicalArtwork: canonicalArtwork,
    );
    // What to do when a cover a row points at is not on disk any more. Wired
    // here because it is the one place all three halves exist at once — the
    // table that holds the stale reference, the library that has to be
    // re-derived once it is cleared, and the catalogue that can go and get the
    // picture back. See `ArtworkRecovery` for why the observation happens far
    // away from this, down in the design system.
    ArtworkRecovery.install(
      database: database,
      library: library,
      refetch: catalog.refreshMissingArtwork,
    );

    // Probing the native effect and the current output both touch platform
    // channels, so the object is built here and initialised after first frame
    // along with the rest of the startup work.
    final sound = SoundController(database: database, player: player);
    // The interface's one colour, taken from whatever record is playing. Built
    // here rather than inside the widget tree because it has to be listening
    // before the first frame — otherwise the window paints Signal Blue and then
    // turns, which reads as a bug rather than as a design.
    final accent = AccentController(player: player, database: database);
    // The mini player's real state, relayed to iOS 26's native accessory
    // through `NativeNowPlayingBridge.swift` — built here, beside the
    // accent, for the same reason: it has to already be listening before
    // native's first request for the current state arrives, and because it
    // reads the accent that was just built. A complete no-op below iOS 26 and
    // on every non-Apple platform — see `NativeNowPlayingRelay`'s own doc
    // comment.
    //
    // Bracketed with its own `Log.info` calls, not just wrapped in a `try`:
    // a real device is known to render the native tab bar and then never
    // paint a first Flutter frame, with no crash log yet retrievable. If
    // something between the two lines below hangs rather than throws, these
    // are what tell a later reading of the log how far startup actually got.
    Log.info(LogSubsystem.playback, 'Starting NativeNowPlayingRelay');
    NativeNowPlayingRelay(player: player, accent: accent, catalog: catalog);
    NativeNowPlayingInbound.install(player);
    Log.info(LogSubsystem.playback, 'NativeNowPlayingRelay started');
    // How much of the bottom edge iOS 26's native tab bar and mini player are
    // covering. Started here rather than from a widget so the handler is
    // installed before native's first measurement lands — that arrives right
    // after the tab bar's first layout pass, which is comfortably before
    // anything has built a `MediaQuery`. A no-op everywhere the channel does
    // not exist.
    ChromeBridge.listen();
    // The same measurement at the top edge on a Mac, where the window is
    // drawn with `fullSizeContentView` and the titlebar is therefore sitting
    // on top of the app rather than above it. Beside `ChromeBridge.listen()`
    // and for its reason: the handler has to be installed before native's
    // first push, which happens one runloop turn after the window is built.
    // A no-op on every other platform.
    MacWindowChrome.listen();
    // And keep the bar off the launch animation and the introduction. Native
    // built it during `willConnectTo`, well before this line runs, so it is
    // already on screen by now — see `ChromeBridge.holdForBoot`.
    ChromeBridge.holdForBoot();
    // Read before the first frame for the same reason as the accent, and more
    // urgently: a window that paints dark and then turns white is not a
    // transition, it is a flash in a dark room.
    final theme = ThemeController(database: database);

    // No wallpaper accent is read here, and that has not changed now that the
    // interface has a dynamic accent of its own.
    //
    // The accent follows the *record*, which is content this app already holds
    // and which looks the same on every device showing it. A Material You
    // accent follows the phone's wallpaper, which would have made the same
    // album a different colour on every handset. Android still gets its dynamic
    // colour where the *system* draws — the media notification and lock-screen
    // controls — which is where the convention actually earns its place.
    //
    // The system bars are the exception: they are drawn by the platform but
    // sit on top of *our* canvas, so the platform has to be told which ground
    // it is drawing over. That is why this sits below [theme] rather than at
    // the top of startup where it used to — the controller is what knows.
    applySystemBarsForGround(_initialGroundBrightness(theme.mode));

    // The last line of `main()` before Flutter takes over. `MobileShell`'s own
    // `initState` (see `lib/app/shell/mobile_shell.dart`) logs moments after
    // this, once the shell itself has mounted — so a log that ends here and
    // never reaches that line says the widget tree started building and
    // something inside `SwayveApp`'s own build (or a screen ahead of the
    // shell) is where things went wrong, rather than in `main()` itself.
    Log.info(LogSubsystem.app, 'Startup finished, calling runApp');

    runApp(
      SwayveApp(
        role: role,
        database: database,
        library: library,
        player: player,
        sound: sound,
        accent: accent,
        theme: theme,
        plugins: plugins,
        catalog: catalog,
        desktop: role.isDesktop
            ? DesktopController(
                database: database,
                library: library,
                identity: identity,
                paths: paths,
              )
            : null,
        metadata: role.isDesktop
            ? MetadataService(
                database: database,
                library: library,
                paths: paths,
                plugins: plugins,
              )
            : null,
        mobile: role.isMobile
            ? MobileController(
                database: database,
                library: library,
                paths: paths,
                identity: identity,
                plugins: catalog,
                pluginDownloader: PluginDownloader(
                  catalog: catalog,
                  database: database,
                  library: library,
                  paths: paths,
                ),
              )
            : null,
      ),
    );
  } catch (error, stackTrace) {
    // Recorded twice, deliberately, because the two records answer different
    // questions. [CrashReporter] files it where a relaunch can still find it —
    // a startup that fails is a startup nobody can open Diagnostics after — and
    // [Log.fatal] puts it in the session's own stream so that the *next* thing
    // to read the log sees it in sequence with whatever got as far as running.
    CrashReporter.report(error, stackTrace, origin: 'startup');
    Log.fatal(
      LogSubsystem.app,
      'Startup failed',
      error: error,
      stack: stackTrace,
    );
    await Log.flush();

    // What reaches the screen is not what reaches the log. `$error` here is a
    // `FileSystemException` or a `SqliteException` — true, and no use at all to
    // somebody holding a phone — so [StartupErrorApp] is given the one sentence
    // that describes what they can do about it, and the exception stays in the
    // file the Diagnostics export reads.
    runApp(const StartupErrorApp());
  }
}

/// Puts the app behind the status and navigation bars, with icons that can
/// still be seen against [ground].
///
/// Android 15 enforces the drawing-behind part for anything targeting SDK 35 —
/// the insets are painted over regardless — so the choice is between doing it
/// deliberately and having it done badly.
///
/// ## Why this takes an argument
///
/// The icon colours were fixed at [Brightness.light], on the entirely true
/// premise that this app had one background and it was nearly black. It has two
/// grounds now, and `ThemeController` defaults to [ThemeMode.system], so that
/// constant became a phone set to Light showing white icons on a white canvas:
/// an invisible clock, an invisible battery and an invisible gesture bar. That
/// is not a cosmetic regression, it is chrome the person can no longer read.
///
/// So the brightness is derived, and the derivation is the one part of this API
/// that is easy to get backwards. [ground] is the brightness of the *surface
/// behind the bars*, and the properties that consume it want opposite things:
///
/// * `statusBarIconBrightness` and `systemNavigationBarIconBrightness` are
///   Android's, and describe the **icons**, so they are the inverse of the
///   ground — dark glyphs on a light page.
/// * `statusBarBrightness` is iOS's, and describes the **background**, so it is
///   the ground itself; iOS then picks its own contrasting foreground.
///
/// Setting one of those correctly and the other by copying it is invisible on
/// whichever platform was in front of you and unreadable on the other, which is
/// why both are stated here rather than left to default.
///
/// ## Who calls this, and when
///
/// Once from [main], with the ground resolved from the saved theme mode, so
/// that the very first frame is already right rather than correcting itself —
/// the same reason `ThemeController` is read before `runApp` at all.
///
/// After that it has to be re-applied every time the ground changes: the
/// setting being switched, the system flipping at sunset under
/// [ThemeMode.system], or the reinforced grounds being substituted when the
/// platform reports high contrast. None of those are visible from this file.
/// They are all visible in one place — the `MaterialApp.builder` closure in
/// `lib/app/app.dart`, which already reads `Theme.of(context).brightness` for
/// the Fluent theme precisely because that is the ground *actually in force*
/// after `themeMode` and `ReinforcedGround` have both had their say. One call
/// to this function from there, passing that brightness, is the entire
/// subscription; a listener on `ThemeController` would not do, because it can
/// see the setting and not the platform's answer to it.
///
/// Calling it from inside a `build` is fine, which is worth saying because it
/// looks like it should not be. `SystemChrome.setSystemUIOverlayStyle` keeps
/// the last style it was given and only sends a platform message when the new
/// one differs, so the repeat calls a rebuild produces cost a comparison each.
///
/// Returns without doing anything off a phone, so that call site needs no
/// platform test of its own and the finished desktop build cannot be reached by
/// it.
void applySystemBarsForGround(Brightness ground) {
  if (!AppTouch.isPhone) return;

  // Dark ground, light icons. The inverse, spelled out once and used for both
  // Android properties below.
  final iconBrightness = ground == Brightness.dark
      ? Brightness.light
      : Brightness.dark;

  // [SystemUiMode] is an Android concept — there is no edge-to-edge flag to set
  // on iOS, where a full-screen app already draws under the bars — so asking
  // for it there would be a platform-channel round trip that changes nothing.
  if (Platform.isAndroid) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  SystemChrome.setSystemUIOverlayStyle(
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: ground,
      statusBarIconBrightness: iconBrightness,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: iconBrightness,
      systemNavigationBarContrastEnforced: false,
    ),
  );
}

/// Which ground is in force before there is a widget tree to ask.
///
/// [ThemeMode.system] is the default and is the one answer the stored setting
/// cannot give, so the platform is asked directly. This deliberately duplicates
/// the resolution `MaterialApp` is about to perform a few milliseconds later —
/// the alternative is a first frame with the wrong icons that fixes itself once
/// `app.dart` calls in, and a flash of unreadable chrome is exactly what
/// reading the theme before `runApp` exists to avoid.
/// Re-points the library's stored file paths if this install's storage has
/// moved since the last launch.
///
/// ## Why an app's own storage moves
///
/// On iOS the app lives in `…/Containers/Data/Application/<UUID>/`, and that
/// UUID is re-minted **every time the app is installed** — a rebuild from
/// Xcode, a TestFlight update, a reinstall from the App Store. iOS carries the
/// container's contents across, so the database is the same database and the
/// cached covers are the same files; what does not come across is any absolute
/// path stored *inside* that data, because every one of them still names the
/// container that is gone.
///
/// `tracks.artwork_path` and `tracks.local_path` are both absolute and both
/// under [AppPaths.root], so on the first launch after any reinstall the
/// library holds a full set of addresses that resolve to nothing. On screen
/// that is every cover in the app turning into a placeholder at once, and in
/// the log it is the `PathNotFoundException` behind each of them; in the ear it
/// is a downloaded song that will not play. Nothing about it is self-healing:
/// the row keeps the dead path until something rewrites it, and until this
/// existed, nothing did.
///
/// ## Why it is a prefix swap and why that is safe
///
/// Everything this touches sits under a root whose last two segments this app
/// chose — `MusicSync/<role>` — so that pair marks the exact seam between "the
/// part the OS decides" and "the part we laid out". Splicing the current root
/// onto everything to the right of the seam is therefore not a guess; it is
/// the same path, re-addressed. `source_path` is left alone, because that one
/// points into somebody's own music folder on a desktop and is not ours to
/// move.
///
/// ## Why it is skipped almost every time
///
/// The last root is recorded in settings, so the ordinary launch — where
/// nothing moved — costs one settings read and stops. The three `UPDATE`s only
/// run on a launch that genuinely relocated, which for a released app is once
/// per update and for a development build is once per `flutter run`.
///
/// Failure is swallowed and logged rather than raised. A library whose paths
/// could not be corrected is the state the app was already shipping in, and
/// refusing to start over it would turn a cosmetic fault into a dead app.
void _repairRelocatedStorage(AppDatabase database, AppPaths paths) {
  try {
    final current = paths.root.path;
    if (database.getSetting(SettingKeys.storageRoot) == current) return;

    final moved = database.repairStoragePaths(
      root: current,
      anchor: paths.anchor,
    );
    database.setSetting(SettingKeys.storageRoot, current);

    if (moved > 0) {
      Log.info(
        LogSubsystem.storage,
        'Storage moved since last launch; re-pointed stored paths',
        data: {'rows': moved, 'root': current},
      );
    }
  } catch (error, stack) {
    Log.error(
      LogSubsystem.storage,
      'Could not re-point stored paths after storage moved',
      error: error,
      stack: stack,
    );
  }
}

Brightness _initialGroundBrightness(ThemeMode mode) => switch (mode) {
  ThemeMode.light => Brightness.light,
  ThemeMode.dark => Brightness.dark,
  ThemeMode.system =>
    WidgetsBinding.instance.platformDispatcher.platformBrightness,
};
