@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/metadata/metadata_service.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;

/// A correction made on the computer, arriving on the phone.
///
/// The requirement in one sentence: fixing an album's details must update every
/// paired phone and must not move a single byte of audio. Both halves are
/// checked here against a real HTTP server and a real sync engine, because the
/// second half is easy to break and impossible to notice until someone watches
/// a 700-song library transfer itself again over a spelling fix.
void main() {
  group('an edit reaches the phone without re-downloading anything', () {
    late Directory sandbox;
    late AppDatabase desktopDb;
    late AppDatabase phoneDb;
    late LibraryStore desktopLibrary;
    late LibraryStore phoneLibrary;
    late MetadataService metadata;
    late LibraryServer server;
    late LibraryClient client;
    late SyncEngine engine;
    late AppPaths phonePaths;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_metasync_');

      final desktopPaths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'pc')),
        makeCurrent: false,
      );
      phonePaths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'phone')),
      );

      desktopDb = AppDatabase.open(desktopPaths.databaseFile);
      phoneDb = AppDatabase.open(phonePaths.databaseFile);
      desktopLibrary = LibraryStore(desktopDb);
      phoneLibrary = LibraryStore(phoneDb);
      engine = SyncEngine(
        database: phoneDb,
        library: phoneLibrary,
        paths: phonePaths,
      );
      metadata = MetadataService(
        database: desktopDb,
        library: desktopLibrary,
        paths: desktopPaths,
        plugins: PluginManager(database: desktopDb, paths: desktopPaths),
      );

      // A real file, so the desktop can serve it and the phone can hold it.
      final music = Directory(p.join(sandbox.path, 'music'))..createSync();
      final file = File(p.join(music.path, 'song.flac'))
        ..writeAsBytesSync(List<int>.generate(4096, (i) => i & 0xff));
      final hash = await hashFile(file);

      final track = Track(
        id: 'track-1',
        hash: hash,
        title: 'Trak Wun',
        artist: 'Teh Band',
        albumArtist: 'Teh Band',
        album: 'Frist Album',
        trackNumber: 1,
        duration: const Duration(minutes: 4),
        format: 'flac',
        fileSize: file.lengthSync(),
        sourcePath: file.path,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
      );
      desktopDb.upsertTrack(track);
      desktopLibrary.reload();

      // The phone already has it, downloaded and verified.
      final localCopy = File(phonePaths.audioFile(track.id, 'flac'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(file.readAsBytesSync());
      phoneDb.upsertTrack(
        track.copyWith(
          sourcePath: '',
          localPath: localCopy.path,
          syncState: SyncState.downloaded,
        ),
      );
      phoneLibrary.reload();

      final pairing = PairingManager(desktopDb);
      server = LibraryServer(
        database: desktopDb,
        pairing: pairing,
        statusProvider: () => ServerStatus(
          deviceId: 'pc-under-test',
          deviceName: 'Test PC',
          libraryVersion: desktopDb.getIntSetting(SettingKeys.libraryVersion),
          trackCount: 1,
          protocolVersion: kProtocolVersion,
          minClientProtocol: kMinCompatibleProtocol,
          appVersion: '9.9.9',
        ),
      );
      final started = await server.start(preferredPort: 47711);
      expect(started.isRunning, isTrue, reason: started.error);

      final device = pairing.redeem(
        code: pairing.begin().code,
        deviceId: 'phone-under-test',
        deviceName: 'Test Phone',
      )!;
      client = LibraryClient(
        baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: started.port!),
        token: device.token,
      );
    });

    tearDown(() async {
      client.close();
      await server.stop();
      metadata.dispose();
      desktopDb.dispose();
      phoneDb.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test('the phone shows the corrected details and keeps its audio', () async {
      final album = desktopLibrary.albums.single;
      metadata.applyEdits(
        album: album,
        albumWide: const MetadataDraft(
          album: 'First Album',
          albumArtist: 'The Band',
          year: 1981,
          genre: 'Post-Punk',
        ),
        perTrack: {
          album.tracks.single.id: const MetadataDraft(title: 'Track One'),
        },
      );

      final plan = await engine.refreshMetadata(
        client,
        profile: SyncProfile.original,
      );
      phoneLibrary.reload();

      final onPhone = phoneLibrary.trackById('track-1')!;
      expect(onPhone.title, 'Track One');
      expect(onPhone.album, 'First Album');
      expect(onPhone.albumArtist, 'The Band');
      expect(onPhone.year, 1981);
      expect(onPhone.genre, 'Post-Punk');

      // The point of the whole design.
      expect(
        plan.missing,
        isEmpty,
        reason: 'a spelling fix must not queue a download',
      );
      expect(onPhone.syncState, SyncState.downloaded);
      expect(File(onPhone.localPath!).existsSync(), isTrue);
    });

    test('the album regroups under its corrected name', () async {
      metadata.applyEdits(
        album: desktopLibrary.albums.single,
        albumWide: const MetadataDraft(
          album: 'First Album',
          albumArtist: 'The Band',
        ),
      );

      await engine.refreshMetadata(client, profile: SyncProfile.original);
      phoneLibrary.reload();

      expect(phoneLibrary.albums.single.name, 'First Album');
      expect(phoneLibrary.albums.single.artist, 'The Band');
    });

    test('reverting reaches the phone too', () async {
      final album = desktopLibrary.albums.single;
      metadata.editAlbum(album, const MetadataDraft(album: 'First Album'));
      await engine.refreshMetadata(client, profile: SyncProfile.original);
      phoneLibrary.reload();
      expect(phoneLibrary.trackById('track-1')!.album, 'First Album');

      metadata.revert(desktopLibrary.tracks);
      final plan = await engine.refreshMetadata(
        client,
        profile: SyncProfile.original,
      );
      phoneLibrary.reload();

      expect(phoneLibrary.trackById('track-1')!.album, 'Frist Album');
      expect(plan.missing, isEmpty);
    });
  });

  group('reading what MusicBrainz sends back', () {
    late HttpServer fake;
    late MusicBrainzClient client;
    late List<String> paths;

    setUp(() async {
      paths = [];
      fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fake.listen((request) async {
        paths.add(request.uri.path);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          request.uri.path.contains('/release/') ? _releaseJson : _searchJson,
        );
        await request.response.close();
      });

      client = MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${fake.port}/ws/2/'),
        coverArtBase: Uri.parse('http://127.0.0.1:${fake.port}/coverart/'),
      );
    });

    tearDown(() async {
      client.close();
      await fake.close(force: true);
    });

    test('a search becomes a list of pressings', () async {
      final matches = await client.searchReleases(
        album: 'Kind of Blue',
        artist: 'Miles Davis',
      );

      expect(matches, hasLength(2));
      expect(matches.first.title, 'Kind of Blue');
      expect(matches.first.artist, 'Miles Davis');
      expect(matches.first.year, 1959);
      expect(matches.first.country, 'US');
      expect(matches.first.format, 'CD');
      expect(matches.first.trackCount, 5);
      expect(matches.first.subtitle, contains('1959'));
    });

    test('joined credits keep the words the record uses', () async {
      final matches = await client.searchReleases(album: 'Anything');
      expect(matches[1].artist, 'Simon & Garfunkel');
    });

    test('a release becomes an ordered track listing', () async {
      final release = await client.release('some-id');

      expect(release.tracks, hasLength(3));
      expect(release.tracks[0].title, 'So What');
      expect(release.tracks[0].position, 1);
      expect(release.tracks[0].length, const Duration(milliseconds: 545426));

      // A track whose title matches its recording's is sent without one, to
      // keep the payload small. It still has to come out with a title.
      expect(release.tracks[1].title, 'Freddie Freeloader');

      // Multi-disc releases number their discs; single-disc ones do not.
      expect(release.tracks[0].discNumber, isNull);
    });

    test('a search that finds nothing is empty, not an error', () async {
      final quiet = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      quiet.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"releases":[]}');
        await request.response.close();
      });
      final other = MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${quiet.port}/ws/2/'),
      );

      expect(await other.searchReleases(album: 'Nothing At All'), isEmpty);

      other.close();
      await quiet.close(force: true);
    });

    test('requests are spaced out to respect the published limit', () async {
      final started = DateTime.now();
      await client.searchReleases(album: 'One');
      await client.searchReleases(album: 'Two');
      await client.searchReleases(album: 'Three');
      final elapsed = DateTime.now().difference(started);

      // MusicBrainz is a donated service that asks for one request per second
      // and blocks IPs that ignore it. Three requests therefore cannot take
      // less than two gaps.
      expect(elapsed.inMilliseconds, greaterThanOrEqualTo(2000));
      expect(paths, hasLength(3));
    });

    test('an unreadable answer is reported, not thrown raw', () async {
      final broken = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      broken.listen((request) async {
        request.response.write('<html>not json</html>');
        await request.response.close();
      });
      final other = MusicBrainzClient(
        base: Uri.parse('http://127.0.0.1:${broken.port}/ws/2/'),
      );

      await expectLater(
        other.searchReleases(album: 'Anything'),
        throwsA(isA<MusicBrainzException>()),
      );

      other.close();
      await broken.close(force: true);
    });
  });
}

const _searchJson = '''
{
  "releases": [
    {
      "id": "e32a3f0b-1c19-3170-bb1c-650893774744",
      "score": 100,
      "title": "Kind of Blue",
      "date": "1959-08-17",
      "country": "US",
      "artist-credit": [{"name": "Miles Davis"}],
      "media": [{"format": "CD", "track-count": 5}]
    },
    {
      "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
      "score": 88,
      "title": "Bookends",
      "date": "1968",
      "artist-credit": [
        {"name": "Simon", "joinphrase": " & "},
        {"name": "Garfunkel"}
      ],
      "media": [{"format": "12\\" Vinyl", "track-count": 12}]
    }
  ]
}
''';

const _releaseJson = '''
{
  "id": "e32a3f0b-1c19-3170-bb1c-650893774744",
  "title": "Kind of Blue",
  "date": "1959-08-17",
  "artist-credit": [{"name": "Miles Davis"}],
  "media": [
    {
      "format": "CD",
      "track-count": 3,
      "tracks": [
        {
          "position": 1,
          "title": "So What",
          "length": 545426,
          "recording": {"title": "So What", "length": 545426}
        },
        {
          "position": 2,
          "recording": {"title": "Freddie Freeloader", "length": 575800}
        },
        {
          "position": 3,
          "title": "Blue in Green",
          "recording": {"title": "Blue in Green"}
        }
      ]
    }
  ]
}
''';
