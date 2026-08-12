import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'app/app.dart';
import 'app/theme/platform.dart';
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
