import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'app/app.dart';
import 'app/theme/platform.dart';
import 'app/theme/tokens.dart';
import 'core/database/app_database.dart';
import 'core/services/app_paths.dart';
import 'core/services/app_role.dart';
import 'core/services/device_identity.dart';
import 'core/services/library_store.dart';
import 'core/services/player_controller.dart';
import 'core/services/sound_controller.dart';
import 'desktop/desktop_controller.dart';
import 'desktop/metadata/metadata_service.dart';
import 'mobile/mobile_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final role = detectAppRole();

  try {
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

    if (Platform.isAndroid) {
      await _adoptSystemAccent();
      _drawBehindTheSystemBars();
    }

    // Compiling the glass shaders costs a beat, and paying it here avoids a
    // white flash the first time a glass surface appears. Only worth it on the
    // platforms that will actually draw the material — everywhere else the
    // chrome is opaque and the shaders would never be used.
    if (AppPlatform.usesLiquidGlass) {
      await LiquidGlassWidgets.initialize(enablePerformanceMonitor: false);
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

    runApp(
      // Glass reads the brightness cascade to decide how it tints. The resolver
      // bridges Material's ThemeMode across, since the package deliberately
      // imports no Material at all.
      LiquidGlassWidgets.wrap(
        brightnessResolver: Theme.maybeBrightnessOf,
        child: MusicSyncApp(
        role: role,
        database: database,
        library: library,
        player: player,
        sound: sound,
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
      ),
    );
  } catch (error, stackTrace) {
    debugPrint('Fatal startup error: $error\n$stackTrace');
    runApp(StartupErrorApp(message: '$error'));
  }
}

/// Takes Android's wallpaper accent, before the first frame is built.
///
/// Read once rather than through `DynamicColorBuilder`, because the palette
/// does not change while the app is open and the design tokens are plain
/// statics that 366 call sites read directly. Doing it here means no widget
/// has to know this happened.
///
/// Android 11 and earlier have no core palette and throw or answer null; that
/// is not a failure, it is the brand violet staying where it is.
Future<void> _adoptSystemAccent() async {
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    final primary = palette?.primary.get(60);
    AppColors.adoptSystemPalette(primary == null ? null : Color(primary));
  } catch (error) {
    debugPrint('Theme: no system palette to read ($error)');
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
