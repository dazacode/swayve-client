@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/like_outbox.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Liking a song, and the two things that make it hard.
///
/// A like is user-authored: nothing in the music files says it, so nothing can
/// re-derive it, and losing one means somebody's work is gone with no way to
/// notice. That is why it lives in an overlay keyed by content hash rather than
/// in `tracks`, which every scan rewrites from scratch.
///
/// And the computer owns the library while the phone is the device usually
/// holding it, so a like has to be able to start on either side and arrive on
/// the other — including when it was made with no computer in sight.
void main() {
  Track scanned(
    String id, {
    required String hash,
    String title = 'Song',
    String artist = 'Artist',
    String album = 'Album',
    String? sourcePath,
  }) {
    return Track(
      id: id,
      hash: hash,
      title: title,
      artist: artist,
      albumArtist: artist,
      album: album,
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      sourcePath: sourcePath ?? '/music/$id.flac',
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
    );
  }

  group('a like outlives the things that destroy scanned data', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      library = LibraryStore(db);
    });
    tearDown(() => db.dispose());

    test('a rescan that rewrites the row', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
      library.setLiked('t1', true);

      // What a rescan does: the same file, read again, written over the top.
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();

      expect(library.trackById('t1')!.liked, isTrue);
    });

    test('a full rebuild that throws away every id', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
      library.setLiked('t1', true);

      // "Rebuild library": the table is emptied and re-imported, and the file
      // comes back under a brand new id.
      db.clearTracks();
      db.upsertTrack(scanned('rebuilt-id', hash: 'h1'));
      library.reload();

      expect(
        library.trackById('rebuilt-id')!.liked,
        isTrue,
        reason: 'the like is keyed by content hash, which the file kept',
      );
    });

    test('moving the whole music folder', () {
      db.upsertTrack(scanned('t1', hash: 'h1', sourcePath: r'D:\Music\a.flac'));
      library.reload();
      library.setLiked('t1', true);

      // A new drive letter is a new path for every file, and the scanner
      // rediscovers each of them from nothing.
      db.clearTracks();
      db.upsertTrack(scanned('n1', hash: 'h1', sourcePath: r'E:\Music\a.flac'));
      library.reload();

      expect(library.likedTracks.single.id, 'n1');
    });

    test('but not a file whose audio actually changed', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
      library.setLiked('t1', true);

      // A different recording at the same path hashes differently, and has no
      // claim on something somebody said about the old one.
      db.upsertTrack(scanned('t1', hash: 'different'));
      library.reload();

      expect(library.trackById('t1')!.liked, isFalse);
    });

    test('two copies of the same recording are both liked', () {
      db.upsertTrack(scanned('t1', hash: 'h1', album: 'Album'));
      db.upsertTrack(scanned('t2', hash: 'h1', album: 'Greatest Hits'));
      library.reload();

      library.setLiked('t1', true);

      // The like is about the recording. A library that filed it twice would
      // otherwise show one heart full and one hollow over the same audio.
      expect(library.trackById('t2')!.liked, isTrue);
      expect(library.likedTracks, hasLength(2));
    });
  });

  group('the liked list', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      library = LibraryStore(db);
      for (var i = 1; i <= 3; i++) {
        db.upsertTrack(scanned('t$i', hash: 'h$i', title: 'Song $i'));
      }
      library.reload();
    });
    tearDown(() => db.dispose());

    test('is the same object until something actually changes it', () {
      // The regression this catches has already happened once, to
      // `recentlyAddedAlbums`: a getter that builds a fresh list per call is
      // unequal to its own previous answer, so every `context.select` watching
      // it rebuilds on every notification — and this store notifies once per
      // song played.
      final before = library.likedTracks;
      library.registerPlay('t2');
      expect(identical(library.likedTracks, before), isTrue);

      library.setLiked('t1', true);
      expect(identical(library.likedTracks, before), isFalse);
    });

    test('puts the most recently hearted song first', () {
      // Stated moments rather than three taps in the same millisecond, which
      // is how a like arriving from another device is stored anyway.
      db
        ..setLiked('h1', true, at: DateTime(2026, 1, 1))
        ..setLiked('h3', true, at: DateTime(2026, 1, 2))
        ..setLiked('h2', true, at: DateTime(2026, 1, 3));
      library.reload();

      expect(library.likedTracks.map((t) => t.id), ['t2', 't3', 't1']);
    });

    test('liking and unliking notifies, and saying it twice does not', () {
      var notifications = 0;
      library.addListener(() => notifications++);

      library.setLiked('t1', true);
      expect(notifications, 1);

      // A screen that calls this on every rebuild must not turn into a loop of
      // notifications, or into a queue of messages for the computer.
      library.setLiked('t1', true);
      expect(notifications, 1);

      library.toggleLiked('t1');
      expect(notifications, 2);
      expect(library.likedTracks, isEmpty);
      expect(library.isLiked('t1'), isFalse);
    });

    test('a liked song keeps its play count up to date', () {
      library.setLiked('t2', true);
      library.registerPlay('t2');

      expect(library.likedTracks.single.playCount, 1);
    });
  });

  group('upgrading a library that predates likes', () {
    late Directory sandbox;
    late String path;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('musicsync_likes_migrate');
      path = p.join(sandbox.path, 'library.db');

      // Version 5 is exactly today's schema without the likes table, so it is
      // made by taking that table away again rather than by copying sixty
      // lines of CREATE statements here — a second description of the same
      // schema would only rot next to the first one.
      AppDatabase.open(path)
        ..upsertTrack(scanned('old-1', hash: 'hash-old', title: 'Old Song'))
        ..dispose();

      sqlite3.open(path)
        ..execute('DROP TABLE track_likes')
        ..execute('PRAGMA user_version = 5')
        ..close();
    });

    tearDown(() {
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test('steps up in place, keeping the library and gaining somewhere to '
        'put a like', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      expect(
        upgraded.trackById('old-1'),
        isNotNull,
        reason: 'a migration must never lose a library',
      );
      expect(upgraded.likedCount(), 0);

      upgraded.setLiked('hash-old', true);
      expect(upgraded.trackById('old-1')!.liked, isTrue);
    });

    test(
      'and the like is still there after the app is closed and reopened',
      () {
        AppDatabase.open(path)
          ..setLiked('hash-old', true)
          ..dispose();

        final reopened = AppDatabase.open(path);
        addTearDown(reopened.dispose);

        expect(reopened.trackById('old-1')!.liked, isTrue);
        expect(reopened.likedCount(), 1);
      },
    );
  });

  group('a like made on the phone reaches the computer', () {
    late Directory sandbox;
    late AppDatabase desktopDb;
    late AppDatabase phoneDb;
    late LibraryStore desktopLibrary;
    late LibraryStore phoneLibrary;
    late LibraryServer server;
    late LibraryClient client;
    late SyncEngine engine;
    late String hash;
    late int likesRecorded;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_likes_');
      likesRecorded = 0;

      final desktopPaths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'pc')),
        makeCurrent: false,
      );
      final phonePaths = await AppPaths.forRoot(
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

      // A real file, so the desktop is serving something it actually has.
      final music = Directory(p.join(sandbox.path, 'music'))..createSync();
      final file = File(p.join(music.path, 'song.flac'))
        ..writeAsBytesSync(List<int>.generate(4096, (i) => i & 0xff));
      hash = await hashFile(file);

      final track = scanned(
        'track-1',
        hash: hash,
        sourcePath: file.path,
      ).copyWith(fileSize: file.lengthSync());
      desktopDb.upsertTrack(track);
      desktopLibrary.reload();

      phoneDb.upsertTrack(
        track.copyWith(sourcePath: '', syncState: SyncState.remote),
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
        onLikeChanged: () {
          likesRecorded++;
          desktopDb.setIntSetting(
            SettingKeys.libraryVersion,
            desktopDb.getIntSetting(SettingKeys.libraryVersion) + 1,
          );
          desktopLibrary.reload();
        },
      );
      final started = await server.start(preferredPort: 47811);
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

      // What the phone's controller does at start-up: point the store's
      // outbound hook at the computer.
      phoneLibrary.likeSink = (track, liked) {
        LikeOutbox.load(phoneDb)
          ..record(
            PendingLike(
              trackId: track.id,
              hash: track.hash,
              liked: liked,
              at: track.likedAt ?? DateTime.now(),
            ),
          )
          ..save(phoneDb);
      };
    });

    tearDown(() async {
      client.close();
      await server.stop();
      desktopDb.dispose();
      phoneDb.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    /// Delivers everything the phone owes, the way the controller's flush does.
    Future<void> flush() async {
      for (final like in LikeOutbox.load(phoneDb).entries) {
        await client.setLiked(
          trackId: like.trackId,
          hash: like.hash,
          liked: like.liked,
          likedAt: like.at,
        );
        LikeOutbox.load(phoneDb)
          ..forget(like.hash)
          ..save(phoneDb);
      }
    }

    test('the heart fills on the phone before the network is touched', () {
      phoneLibrary.setLiked('track-1', true);

      // The decisive property: no await between the tap and the truth. A phone
      // is usually away from its computer, and a heart that waited for one
      // would be a heart that mostly did not work.
      expect(phoneLibrary.trackById('track-1')!.liked, isTrue);
      expect(phoneDb.trackById('track-1')!.liked, isTrue);
      expect(LikeOutbox.load(phoneDb).length, 1);
    });

    test('and the computer has it once the two can talk', () async {
      phoneLibrary.setLiked('track-1', true);
      await flush();

      expect(desktopDb.trackById('track-1')!.liked, isTrue);
      expect(desktopLibrary.likedTracks, hasLength(1));
      expect(
        LikeOutbox.load(phoneDb).isEmpty,
        isTrue,
        reason: 'a delivered like must not be sent again',
      );
    });

    test('a like made while the computer was away still arrives', () async {
      // Hearted with nothing listening, then the app is closed. The queue is
      // on disk, which is the whole reason it is a queue.
      phoneLibrary.setLiked('track-1', true);
      expect(LikeOutbox.load(phoneDb).length, 1);

      await flush();

      expect(desktopDb.trackById('track-1')!.liked, isTrue);
    });

    test(
      'the like keeps the moment it was tapped, not the moment it landed',
      () async {
        final tappedAt = DateTime.fromMillisecondsSinceEpoch(1700000000000);
        LikeOutbox.load(phoneDb)
          ..record(
            PendingLike(
              trackId: 'track-1',
              hash: hash,
              liked: true,
              at: tappedAt,
            ),
          )
          ..save(phoneDb);

        await flush();

        // Otherwise everybody's liked songs would be ordered by when their
        // computer happened to be awake.
        expect(desktopDb.trackById('track-1')!.likedAt, tappedAt);
      },
    );

    test('unliking travels too, and the computer stops listing it', () async {
      phoneLibrary.setLiked('track-1', true);
      await flush();
      expect(desktopLibrary.likedTracks, hasLength(1));

      phoneLibrary.setLiked('track-1', false);
      await flush();

      expect(desktopDb.trackById('track-1')!.liked, isFalse);
      expect(desktopLibrary.likedTracks, isEmpty);
    });

    test(
      'the computer tells its other phones by moving the library version',
      () async {
        final before = desktopDb.getIntSetting(SettingKeys.libraryVersion);
        phoneLibrary.setLiked('track-1', true);
        await flush();

        expect(likesRecorded, 1);
        expect(
          desktopDb.getIntSetting(SettingKeys.libraryVersion),
          greaterThan(before),
          reason:
              'nothing pushes; a phone only comes and looks when the '
              'version moves',
        );
      },
    );

    test('a like made on the computer arrives on the phone', () async {
      desktopLibrary.setLiked('track-1', true);

      await engine.refreshMetadata(client, profile: SyncProfile.original);
      phoneLibrary.reload();

      expect(phoneLibrary.trackById('track-1')!.liked, isTrue);
      expect(phoneLibrary.likedTracks, hasLength(1));
    });

    test(
      'and one taken back on the computer is taken back on the phone',
      () async {
        desktopLibrary.setLiked('track-1', true);
        await engine.refreshMetadata(client, profile: SyncProfile.original);
        phoneLibrary.reload();
        expect(phoneLibrary.trackById('track-1')!.liked, isTrue);

        desktopLibrary.setLiked('track-1', false);
        await engine.refreshMetadata(client, profile: SyncProfile.original);
        phoneLibrary.reload();

        expect(phoneLibrary.trackById('track-1')!.liked, isFalse);
      },
    );

    test(
      'a refresh does not undo a like that is still waiting to be sent',
      () async {
        // The order that makes this hard: hearted on the phone, and a library
        // refresh happens before the message goes out. The computer's answer
        // says "not liked", and believing it would silently revert the tap.
        phoneLibrary.setLiked('track-1', true);

        await engine.refreshMetadata(client, profile: SyncProfile.original);
        phoneLibrary.reload();

        expect(phoneLibrary.trackById('track-1')!.liked, isTrue);

        await flush();
        await engine.refreshMetadata(client, profile: SyncProfile.original);
        phoneLibrary.reload();

        expect(phoneLibrary.trackById('track-1')!.liked, isTrue);
        expect(desktopDb.trackById('track-1')!.liked, isTrue);
      },
    );

    test('a like never queues a download', () async {
      desktopLibrary.setLiked('track-1', true);
      final plan = await engine.refreshMetadata(
        client,
        profile: SyncProfile.original,
      );

      // The track was never downloaded, so it is still missing — but nothing
      // about the like may change the *bytes* the phone is owed.
      expect(plan.missing, hasLength(1));
      expect(desktopDb.trackById('track-1')!.hash, hash);
    });
  });

  group('a like made on the computer', () {
    late Directory sandbox;
    late AppDatabase db;
    late LibraryStore library;
    late DesktopController controller;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_pclike_');
      final paths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'storage')),
      );
      db = AppDatabase.openInMemory();
      library = LibraryStore(db);
      controller = DesktopController(
        database: db,
        library: library,
        identity: const DeviceIdentity(id: 'pc-test', name: 'Test PC'),
        paths: paths,
      );
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
    });

    tearDown(() {
      controller.dispose();
      db.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test('moves the library version so the phones come and look', () {
      final before = controller.libraryVersion;
      library.setLiked('t1', true);

      // There is no push channel here. A phone only ever finds out that
      // something changed by noticing the version has moved, so a like that
      // left it alone would be a like that never left the computer.
      expect(controller.libraryVersion, greaterThan(before));
    });

    test('and does not move it when nothing actually changed', () {
      library.setLiked('t1', true);
      final after = controller.libraryVersion;
      library.setLiked('t1', true);

      expect(
        controller.libraryVersion,
        after,
        reason: 'every bump costs each paired phone a full library read',
      );
    });
  });

  group('an older computer', () {
    late Directory sandbox;
    late AppDatabase phoneDb;
    late LibraryStore phoneLibrary;
    late SyncEngine engine;
    late HttpServer stub;
    late LibraryClient client;
    late List<String> paths;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_oldpeer_');
      final phonePaths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'phone')),
      );
      phoneDb = AppDatabase.open(phonePaths.databaseFile);
      phoneLibrary = LibraryStore(phoneDb);
      engine = SyncEngine(
        database: phoneDb,
        library: phoneLibrary,
        paths: phonePaths,
      );

      phoneDb.upsertTrack(scanned('track-1', hash: 'h1', title: 'Song'));
      phoneLibrary.reload();

      paths = [];
      // A desktop on protocol 3: it serves a library, it has never heard of
      // likes, and it has no route to be told about one.
      stub = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      stub.listen((request) async {
        paths.add(request.uri.path);
        if (request.uri.path == ApiRoutes.library) {
          request.response
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'version': 4,
                'protocol': 3,
                'tracks': [
                  {
                    'id': 'track-1',
                    'hash': 'h1',
                    'title': 'Song',
                    'artist': 'Artist',
                    'albumArtist': 'Artist',
                    'album': 'Album',
                    'durationMs': 180000,
                    'format': 'flac',
                    'fileSize': 4096,
                    'hasArtwork': false,
                    'dateAdded': 0,
                    'lastModified': 0,
                  },
                ],
              }),
            );
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      client = LibraryClient(
        baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
        token: 'irrelevant',
      );
    });

    tearDown(() async {
      client.close();
      await stub.close(force: true);
      phoneDb.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold the WAL briefly; the temp dir is disposable.
      }
    });

    test(
      'still syncs, and the sync is not failed by the missing route',
      () async {
        final plan = await engine.refreshMetadata(
          client,
          profile: SyncProfile.original,
        );

        expect(plan.missing, hasLength(1));
        expect(plan.libraryVersion, 4);
        expect(phoneDb.getIntSetting(SettingKeys.libraryVersion), 4);
      },
    );

    test('does not erase the likes already on the phone', () async {
      phoneLibrary.setLiked('track-1', true);

      await engine.refreshMetadata(client, profile: SyncProfile.original);
      phoneLibrary.reload();

      // The trap: an old computer says *nothing* about likes, and reading
      // silence as "none of them are liked" would wipe every heart on the
      // phone on the first sync after somebody's desktop fell a version behind.
      expect(phoneLibrary.trackById('track-1')!.liked, isTrue);
      expect(phoneLibrary.likedTracks, hasLength(1));
    });

    test(
      'answers a like with 404, which the phone treats as "keep it here"',
      () async {
        final accepted = await client.setLiked(
          trackId: 'track-1',
          hash: 'h1',
          liked: true,
        );

        // Not an exception. A computer that cannot keep likes is still a
        // computer this phone syncs music with perfectly well, and a sync that
        // failed over one bit would have its priorities backwards.
        expect(accepted, isFalse);
        expect(paths, contains(ApiRoutes.trackLike('track-1')));
      },
    );
  });

  group('the wire', () {
    test('carries a like both ways, and says nothing when there is none', () {
      final liked = Track(
        id: 't1',
        hash: 'h1',
        title: 'Song',
        artist: 'Artist',
        albumArtist: 'Artist',
        album: 'Album',
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 10,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        likedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );

      final wire = liked.toWireJson(hasArtwork: false);
      expect(wire['likedAt'], 1700000000000);

      final onPhone = Track.fromWireJson(wire);
      expect(onPhone.liked, isTrue);
      expect(onPhone.likedAt, liked.likedAt);

      final plain = liked.copyWith(clearLiked: true);
      expect(plain.liked, isFalse);
      expect(plain.toWireJson(hasArtwork: false)['likedAt'], isNull);
    });

    test(
      'a payload from before likes existed reads as no like, not as a lie',
      () {
        final onPhone = Track.fromWireJson({
          'id': 't1',
          'hash': 'h1',
          'title': 'Song',
          'durationMs': 1,
          'format': 'mp3',
        });
        expect(onPhone.liked, isFalse);
      },
    );

    test('the minimum stays put, because an old peer still works', () {
      // The rule this file exists to protect: additive changes negotiate. A
      // phone that never sends a like syncs exactly as it always did, and a
      // computer that cannot keep one is not a reason to make anybody install
      // anything.
      expect(kProtocolVersion, greaterThanOrEqualTo(kLikesProtocol));
      expect(kMinCompatibleProtocol, 1);
      expect(
        checkCompatibility(peerProtocol: 1, peerMinProtocol: 1).isOk,
        isTrue,
      );
    });
  });

  group('the outbox', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('collapses a song hearted and unhearted into one intention', () {
      final outbox = LikeOutbox.load(db);
      for (final liked in [true, false, true]) {
        outbox.record(
          PendingLike(
            trackId: 't1',
            hash: 'h1',
            liked: liked,
            at: DateTime(2026, 1, liked ? 1 : 2),
          ),
        );
      }
      outbox.save(db);

      // Four taps are not four facts. The queue holds what is true about the
      // song, which also bounds its size by the library rather than by how
      // often somebody prods the button.
      final reloaded = LikeOutbox.load(db);
      expect(reloaded.length, 1);
      expect(reloaded.entries.single.liked, isTrue);
    });

    test('survives the app being closed', () {
      LikeOutbox.load(db)
        ..record(
          PendingLike(
            trackId: 't1',
            hash: 'h1',
            liked: true,
            at: DateTime(2026),
          ),
        )
        ..save(db);

      expect(LikeOutbox.load(db).entries.single.hash, 'h1');
    });

    test(
      'a like tapped again during delivery is not dropped with the old one',
      () {
        final sent = PendingLike(
          trackId: 't1',
          hash: 'h1',
          liked: true,
          at: DateTime(2026),
        );
        final outbox = LikeOutbox(<String, PendingLike>{'h1': sent});
        expect(outbox.holds(sent), isTrue);

        // The tap that happened while the request was in flight.
        outbox.record(
          PendingLike(
            trackId: 't1',
            hash: 'h1',
            liked: false,
            at: DateTime(2026, 1, 2),
          ),
        );
        expect(
          outbox.holds(sent),
          isFalse,
          reason:
              'forgetting it here would strand the phone disagreeing with '
              'the computer and nothing left to say about it',
        );
      },
    );

    test('a corrupt queue is discarded rather than blocking start-up', () {
      db.setSetting(SettingKeys.pendingLikes, 'not json at all');
      expect(LikeOutbox.load(db).isEmpty, isTrue);
      expect(db.getSetting(SettingKeys.pendingLikes), isNull);
    });
  });
}
