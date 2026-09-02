@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/desktop/server/webdav_handler.dart';
import 'package:path/path.dart' as p;

/// A general WebDAV client — Symfonium, `rclone`, a NAS browser — has no idea
/// this app's own sync protocol exists, so it only ever speaks HTTP Basic
/// auth and a handful of DAV verbs. Exercised on those terms directly with
/// `package:http`, rather than through `LibraryClient`, which speaks the
/// bearer-token protocol this surface deliberately doesn't.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryServer server;
  late int port;
  WebDavCredentials? credentials;

  final bytes = List<int>.generate(64 * 1024, (i) => i & 0xff);

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_webdav_');
    final paths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'pc')),
      makeCurrent: false,
    );
    db = AppDatabase.open(paths.databaseFile);

    final music = Directory(p.join(sandbox.path, 'music'))..createSync();
    final file = File(p.join(music.path, 'song.mp3'))..writeAsBytesSync(bytes);

    db.upsertTrack(
      Track(
        id: 'track-1',
        hash: 'hash-1',
        title: 'A Song',
        artist: 'An Artist',
        albumArtist: 'An Artist',
        album: 'An Album',
        trackNumber: 3,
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

    credentials = (username: 'swayve', password: 'letmein');
    server = LibraryServer(
      database: db,
      pairing: PairingManager(db),
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: 1,
        trackCount: 1,
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: '9.9.9',
      ),
      webdavCredentials: () => credentials,
    );

    final started = await server.start(preferredPort: 47711);
    expect(started.isRunning, isTrue, reason: started.error);
    port = started.port!;
  });

  tearDown(() async {
    await server.stop();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Uri davUri([String path = '']) =>
      Uri.parse('http://127.0.0.1:$port/dav/$path');

  Map<String, String> authHeader({String password = 'letmein'}) => {
    'authorization': 'Basic ${base64Encode(utf8.encode('swayve:$password'))}',
  };

  test('an unauthenticated request is challenged, not answered', () async {
    final response = await http.get(davUri());
    expect(response.statusCode, 401);
    expect(response.headers['www-authenticate'], contains('Basic'));
  });

  test('the wrong password is refused the same way', () async {
    final response = await http.get(
      davUri(),
      headers: authHeader(password: 'wrong'),
    );
    expect(response.statusCode, 401);
  });

  test('sharing turned off answers as if the route did not exist', () async {
    credentials = null;
    final response = await http.get(davUri(), headers: authHeader());
    expect(response.statusCode, 404);
  });

  test('OPTIONS advertises WebDAV level 1', () async {
    final request = http.Request('OPTIONS', davUri())
      ..headers.addAll(authHeader());
    final response = await http.Response.fromStream(await request.send());
    expect(response.headers['dav'], '1');
    expect(response.headers['allow'], contains('PROPFIND'));
  });

  test('PROPFIND on the root lists the artist folder', () async {
    final request = http.Request('PROPFIND', davUri())
      ..headers.addAll(authHeader())
      ..headers['depth'] = '1';
    final response = await http.Response.fromStream(await request.send());

    expect(response.statusCode, 207);
    expect(response.body, contains('<D:collection/>'));
    expect(response.body, contains('An Artist'));
  });

  test('depth 0 answers only for the resource asked about', () async {
    final request = http.Request('PROPFIND', davUri('An Artist'))
      ..headers.addAll(authHeader())
      ..headers['depth'] = '0';
    final response = await http.Response.fromStream(await request.send());

    expect(response.statusCode, 207);
    expect('<D:response>'.allMatches(response.body).length, 1);
    expect(response.body, isNot(contains('An Album')));
  });

  test(
    'walking down to the album finds a numbered file, not a collection',
    () async {
      final request = http.Request('PROPFIND', davUri('An Artist/An Album'))
        ..headers.addAll(authHeader())
        ..headers['depth'] = '1';
      final response = await http.Response.fromStream(await request.send());

      expect(response.statusCode, 207);
      expect(response.body, contains('03 - A Song.mp3'));
      expect(
        response.body,
        contains('<D:getcontentlength>${bytes.length}</D:getcontentlength>'),
      );
    },
  );

  test('GET streams the real file', () async {
    final response = await http.get(
      davUri('An Artist/An Album/03 - A Song.mp3'),
      headers: authHeader(),
    );
    expect(response.statusCode, 200);
    expect(response.bodyBytes, bytes);
    expect(response.headers['content-type'], 'audio/mpeg');
  });

  test('a range request seeks instead of restarting', () async {
    final response = await http.get(
      davUri('An Artist/An Album/03 - A Song.mp3'),
      headers: {...authHeader(), 'range': 'bytes=100-199'},
    );
    expect(response.statusCode, 206);
    expect(response.bodyBytes, bytes.sublist(100, 200));
    expect(response.headers['content-range'], 'bytes 100-199/${bytes.length}');
  });

  test('a name that is not in the library is not found', () async {
    final response = await http.get(
      davUri('An Artist/An Album/nope.mp3'),
      headers: authHeader(),
    );
    expect(response.statusCode, 404);
  });
}
