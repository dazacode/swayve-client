import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:sound_engine/sound_engine.dart';

import 'app/app.dart';
import 'core/audio/launch_sting.dart';
import 'core/database/app_database.dart';
import 'core/plugins/plugin_catalog.dart';
import 'core/plugins/plugin_downloader.dart';
import 'core/plugins/plugin_manager.dart';
import 'core/services/accent_controller.dart';
import 'core/services/theme_controller.dart';
import 'core/services/app_paths.dart';
import 'core/services/app_role.dart';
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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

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
    // path, and two of the three manage it without anybody in Dart noticing.
    // iOS taps the AVPlayerItem stock just_audio is already playing. Windows
    // has no `just_audio_windows` in this app at all, so `sound_engine` answers
    // just_audio's own channel names and the default platform implementation
    // reaches it without knowing anything has changed.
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

    // Windows and iOS crossfade both need the id just_audio assigns its one
    // player, and never exposes: see JustAudioChannelCrossfade's own doc
    // comment. Capturing it is the only thing this wrapper does — playback
    // itself still reaches the real engine exactly as the comment above
    // describes, untouched by anything here. Before `JustAudioBackground.init`
    // on iOS, and the order is load-bearing there for the same reason as the
    // Android line above: that call captures whatever `JustAudioPlatform.instance`
    // is at the moment it runs and installs a wrapper delegating to it.
    // Installing ours afterwards would discard that wrapper and take the
    // lock-screen controls with it. Windows never calls it at all, so the
    // ordering is moot there, but installing at the same point keeps this
    // block from needing to reason about two different places in the file.
    JustAudioChannelCrossfade? channelCrossfade;
    if (Platform.isWindows || Platform.isIOS) {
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
        preloadArtwork: true,
      );
    }

    final paths = await AppPaths.init(role);
    final database = AppDatabase.open(paths.databaseFile);

    // The splash's sting, decoded now so that the first frame can simply play
    // it. Started here rather than from the widget that fires it because the
    // notes are pinned to the frames the mark's four bars land on, and a decode
    // begun at the same moment as the animation would put the sound a hundred
    // milliseconds behind the picture — which the ear reads as a fault rather
    // than as a delay. Never awaited: everything below is a better use of the
    // time, and a launch sound that could hold up a launch would be absurd.
    unawaited(
      LaunchSting.prepare(
        enabled: database.getBoolSetting(SettingKeys.launchSound, fallback: true),
      ),
    );

    final identity = await DeviceIdentity.load(database);

    final library = LibraryStore(database)..reload();
    final player = PlayerController(
      library: library,
      database: database,
      nativeCrossfade: channelCrossfade?.crossfadeTo ?? soundEngine?.crossfadeTo,
    );

    // The plugins, built here rather than inside the widget tree because
    // `MobileController` takes the catalogue as a constructor argument — a
    // plugin is one of the libraries it composes, and a controller that
    // acquired its libraries after the first frame would draw Explore once
    // without them.
    //
    // Both roles get them. Importing and running a plugin is not a phone-only
    // idea, and the desktop's Settings offers the same screen.
    final plugins = PluginManager(database: database, paths: paths);
    final catalog = PluginCatalog(
      plugins: plugins,
      database: database,
      library: library,
      paths: paths,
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
    debugPrint('Fatal startup error: $error\n$stackTrace');
    runApp(StartupErrorApp(message: '$error'));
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
  final iconBrightness =
      ground == Brightness.dark ? Brightness.light : Brightness.dark;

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
Brightness _initialGroundBrightness(ThemeMode mode) => switch (mode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };
