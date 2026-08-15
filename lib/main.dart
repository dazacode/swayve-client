import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:sound_engine/sound_engine.dart';

import 'app/app.dart';
import 'core/database/app_database.dart';
import 'core/services/accent_controller.dart';
import 'core/services/theme_controller.dart';
import 'core/services/app_paths.dart';
import 'core/services/app_role.dart';
import 'core/services/device_identity.dart';
import 'core/services/library_store.dart';
import 'core/services/player_controller.dart';
import 'core/services/sound_controller.dart';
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
    if (Platform.isAndroid) {
      JustAudioPlatform.instance = SoundEnginePlatform();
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

    // No wallpaper accent is read here, and that has not changed now that the
    // interface has a dynamic accent of its own.
    //
    // The accent follows the *record*, which is content this app already holds
    // and which looks the same on every device showing it. A Material You
    // accent follows the phone's wallpaper, which would have made the same
    // album a different colour on every handset. Android still gets its dynamic
    // colour where the *system* draws — the media notification and lock-screen
    // controls — which is where the convention actually earns its place.
    if (Platform.isAndroid) {
      _drawBehindTheSystemBars();
    }

    final paths = await AppPaths.init(role);
    final database = AppDatabase.open(paths.databaseFile);
    final identity = await DeviceIdentity.load(database);

    final library = LibraryStore(database)..reload();
    final player = PlayerController(library: library, database: database);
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

    runApp(
      SwayveApp(
        role: role,
        database: database,
        library: library,
        player: player,
        sound: sound,
        accent: accent,
        theme: theme,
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
              )
            : null,
      ),
    );
  } catch (error, stackTrace) {
    debugPrint('Fatal startup error: $error\n$stackTrace');
    runApp(StartupErrorApp(message: '$error'));
  }
}

/// Puts the app behind the status and navigation bars.
///
/// Android 15 enforces this for anything targeting SDK 35 — the insets are
/// drawn over regardless — so the choice is between doing it deliberately and
/// having it done badly. The bars themselves are made transparent with light
/// icons, because this app has exactly one background and it is nearly black.
void _drawBehindTheSystemBars() {
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
    ),
  );
}
