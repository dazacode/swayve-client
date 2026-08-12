import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_role.dart';

/// Every on-disk location the app owns.
///
/// Storage is namespaced per role so a desktop instance and a mobile instance
/// can run side by side on the same machine during development without
/// trampling each other's library.
class AppPaths {
  AppPaths._(this.root);

  final Directory root;

  static AppPaths? _instance;

  /// Available after [init] has run. Throws if used too early, which surfaces
  /// bootstrap ordering mistakes immediately instead of silently writing to the
  /// wrong place.
  static AppPaths get instance {
    final value = _instance;
    if (value == null) {
      throw StateError('AppPaths.init() must run before accessing storage');
    }
    return value;
  }

  static Future<AppPaths> init(AppRole role) async {
    final support = await getApplicationSupportDirectory();
    return forRoot(
      Directory(p.join(support.path, 'MusicSync', role.storageKey)),
    );
  }

  /// Builds a storage layout rooted at an explicit directory.
  ///
  /// Used by tests, and by anything that needs a second storage area without
  /// going through the platform's app-support lookup.
  static Future<AppPaths> forRoot(
    Directory root, {
    bool makeCurrent = true,
  }) async {
    await root.create(recursive: true);
    final paths = AppPaths._(root);
    await paths.artworkDir.create(recursive: true);
    await paths.audioDir.create(recursive: true);
    if (makeCurrent) _instance = paths;
    return paths;
  }

  /// SQLite database holding the library, settings and pairings.
  String get databaseFile => p.join(root.path, 'library.db');

  /// Extracted / downloaded cover art, one file per album key.
  Directory get artworkDir => Directory(p.join(root.path, 'artwork'));

  /// Downloaded audio (phone side only).
  Directory get audioDir => Directory(p.join(root.path, 'audio'));

  /// Where partially downloaded files live until they're verified.
  Directory get tempDir => Directory(p.join(root.path, 'audio', '.partial'));

  /// Smaller copies of the library, made on the computer for phones to take
  /// (desktop side only).
  ///
  /// Not under [audioDir]: this holds derived files that can always be rebuilt
  /// from the music folder, so it is the one directory in here that is safe to
  /// delete outright when space is needed.
  Directory get transcodeDir => Directory(p.join(root.path, 'transcode'));

  String artworkFile(String key) => p.join(artworkDir.path, '$key.img');

  String audioFile(String trackId, String format) =>
      p.join(audioDir.path, '$trackId.$format');
}
