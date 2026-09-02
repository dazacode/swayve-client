@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:path/path.dart' as p;

/// [DesktopController]'s WebDAV settings, followed all the way down to a real
/// socket — not just that a setting is stored, but that flipping it actually
/// changes what a WebDAV client sees on the wire, through the exact same
/// [LibraryServer] the running app serves from.
///
/// Plain `test()`s only, deliberately: a file that also has a `testWidgets()`
/// runs under `TestWidgetsFlutterBinding`, which fakes every `HttpClient` in
/// the whole isolate — including these ones — into returning 400 without ever
/// touching the network. The widget-level check on the same screen lives in
/// `webdav_settings_screen_test.dart` instead, for that reason.
void main() {
  late Directory tempRoot;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;

  final bytes = List<int>.generate(4096, (i) => i & 0xff);

  setUp(() async {
    tempRoot = Directory.systemTemp.createTempSync('swayve_webdav_settings_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    desktop = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
      paths: paths,
    );

    final music = Directory(p.join(tempRoot.path, 'music'))..createSync();
    final file = File(p.join(music.path, 'song.mp3'))..writeAsBytesSync(bytes);
    db.upsertTrack(
      Track(
        id: 'track-1',
        hash: 'hash-1',
        title: 'A Song',
        artist: 'An Artist',
        albumArtist: 'An Artist',
        album: 'An Album',
        duration: const Duration(minutes: 3),
        format: 'mp3',
        fileSize: bytes.length,
        sourcePath: file.path,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        spec: const AudioSpec(
          codec: AudioCodec.mp3,
          sampleRate: 44100,
          bitDepth: 16,
          bitrate: 320000,
          channels: 2,
        ),
      ),
    );

    await desktop.init();
  });

  tearDown(() async {
    await desktop.stopServer();
    desktop.dispose();
    db.dispose();
    try {
      tempRoot.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle for a moment after the last close.
    }
  });

  Uri davUri([String path = '']) =>
      Uri.parse('http://127.0.0.1:${desktop.serverPort}/dav/$path');

  // GET only ever succeeds on a file — the root is a collection, and a
  // WebDAV client streams a track, never "downloads the whole library" — so
  // the 200-path checks below GET the one real file the library holds rather
  // than the root itself.
  const trackPath = 'An Artist/An Album/A Song.mp3';

  test('WebDAV is off until asked for', () async {
    expect(desktop.webdavEnabled, isFalse);
    final response = await http.get(davUri());
    expect(response.statusCode, 404);
  });

  test(
    'turning it on generates credentials that actually authenticate',
    () async {
      desktop.setWebdavEnabled(true);
      final password = desktop.webdavPassword;
      expect(password, isNotNull);

      final request = http.Request('PROPFIND', davUri())
        ..headers['authorization'] =
            'Basic ${base64Encode(utf8.encode('${desktop.webdavUsername}:$password'))}'
        ..headers['depth'] = '1';
      final response = await http.Response.fromStream(await request.send());

      expect(response.statusCode, 207);
      expect(response.body, contains('An Artist'));
    },
  );

  test('turning it off again answers as if the route never existed', () async {
    desktop.setWebdavEnabled(true);
    final password = desktop.webdavPassword!;
    desktop.setWebdavEnabled(false);

    final response = await http.get(
      davUri(),
      headers: {
        'authorization':
            'Basic '
            '${base64Encode(utf8.encode('${desktop.webdavUsername}:$password'))}',
      },
    );
    expect(response.statusCode, 404);
  });

  test('a new password retires the old one', () async {
    desktop.setWebdavEnabled(true);
    final oldPassword = desktop.webdavPassword!;
    final username = desktop.webdavUsername;

    desktop.regenerateWebdavPassword();
    final newPassword = desktop.webdavPassword!;
    expect(newPassword, isNot(oldPassword));

    final withOld = await http.get(
      davUri(trackPath),
      headers: {
        'authorization':
            'Basic ${base64Encode(utf8.encode('$username:$oldPassword'))}',
      },
    );
    expect(withOld.statusCode, 401);

    final withNew = await http.get(
      davUri(trackPath),
      headers: {
        'authorization':
            'Basic ${base64Encode(utf8.encode('$username:$newPassword'))}',
      },
    );
    expect(withNew.statusCode, 200);
  });
}
