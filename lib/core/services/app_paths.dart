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
    await paths.artistImageDir.create(recursive: true);
    await paths.audioDir.create(recursive: true);
    if (makeCurrent) _instance = paths;
    return paths;
  }

  /// SQLite database holding the library, settings and pairings.
  String get databaseFile => p.join(root.path, 'library.db');

  /// Extracted / downloaded cover art, one file per album key.
  Directory get artworkDir => Directory(p.join(root.path, 'artwork'));

  /// Pictures of artists, one file per profile.
  ///
  /// Separate from [artworkDir] because the two are named on different
  /// principles and cleaned up on different occasions: covers are keyed by the
  /// album they belong to and go when the album does, while a photograph
  /// belongs to a person who outlives any one record in the library.
  Directory get artistImageDir => Directory(p.join(root.path, 'artists'));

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

  /// The named-tunnel config a relay is run from (desktop side only).
  ///
  /// Authored by `RelayManager` itself rather than left to cloudflared's own
  /// default file layout — the port it points at can move between launches
  /// (see `kPortSearchSpan`), so this is rewritten every time a named tunnel
  /// starts rather than trusted to still be correct from last time.
  Directory get relayDir => Directory(p.join(root.path, 'relay'));

  String artworkFile(String key) => p.join(artworkDir.path, '$key.img');

  /// [key] is expected to be a cache key rather than an artist's name — a
  /// name can contain slashes, colons and every other character a filesystem
  /// refuses, and "AC/DC" would otherwise be asking for a directory.
  String artistImageFile(String key) => p.join(artistImageDir.path, '$key.img');

  String audioFile(String trackId, String format) =>
      p.join(audioDir.path, '$trackId.$format');

  /// Every installed plugin's isolated storage, one subdirectory each.
  ///
  /// Created lazily by [pluginDir], matching how [transcodeDir] and
  /// [relayDir] are never made in [forRoot] — most installs run with no
  /// plugins at all, and an empty `plugins/` folder next to the library would
  /// be created for a feature nobody has touched yet.
  Directory get pluginsDir => Directory(p.join(root.path, 'plugins'));

  /// One plugin's own directory, named by its reverse-DNS id.
  ///
  /// Plugin ids are filesystem-safe by construction — the manifest validator
  /// requires reverse-DNS segments — so no extra sanitisation happens here.
  Directory pluginDir(String pluginId) =>
      Directory(p.join(pluginsDir.path, pluginId));
}
