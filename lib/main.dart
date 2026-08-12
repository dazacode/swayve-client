import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'app/app.dart';
import 'core/database/app_database.dart';
import 'core/services/app_paths.dart';
import 'core/services/app_role.dart';
import 'core/services/device_identity.dart';
import 'core/services/library_store.dart';
import 'core/services/player_controller.dart';
import 'desktop/desktop_controller.dart';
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

    final paths = await AppPaths.init(role);
    final database = AppDatabase.open(paths.databaseFile);
    final identity = await DeviceIdentity.load(database);

    final library = LibraryStore(database)..reload();
    final player = PlayerController(library: library, database: database);

    runApp(
      MusicSyncApp(
        role: role,
        database: database,
        library: library,
        player: player,
        desktop: role.isDesktop
            ? DesktopController(
                database: database,
                library: library,
                identity: identity,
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
