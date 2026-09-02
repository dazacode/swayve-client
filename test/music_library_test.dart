import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/sync_status.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// A library is a source of music, and the four things a song can be are
/// independent of each other.
///
/// The product this app became rests on both of those sentences. A phone reaches
/// several libraries, only one of which is itself; a song can be liked without
/// being downloaded, downloaded without being liked, and available or not
/// regardless of either. These are the tests that stop those four states
/// collapsing back into "is it on my PC".
void main() {
  Track song(
    String id, {
    required String title,
    String? localPath,
    String? origin,
    DateTime? likedAt,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: 'Artist',
      albumArtist: 'Artist',
      album: 'Album',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: localPath,
      originDeviceId: origin,
      syncState: localPath == null ? SyncState.remote : SyncState.downloaded,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      likedAt: likedAt,
    );
  }

  group('what a library permits', () {
    test('a computer that says nothing is granting everything', () {
      // The compatibility promise the whole grant rests on. A desktop from
      // before grants existed sends no key at all, and reading that as
      // "restricted" would take away downloads that worked yesterday.
      expect(LibraryGrant.fromJson(null), LibraryGrant.full);
      expect(
        LibraryGrant.fromJson(const <String, Object?>{}),
        LibraryGrant.full,
      );
      expect(LibraryGrant.full.allowStreaming, isTrue);
      expect(LibraryGrant.full.allowDownload, isTrue);
      expect(LibraryGrant.full.isPermanent, isTrue);
    });

    test('survives a round trip through the wire', () {
      final ends = DateTime.fromMillisecondsSinceEpoch(1800000000000);
      final grant = LibraryGrant(allowDownload: false, expiresAt: ends);

      expect(LibraryGrant.fromJson(grant.toJson()), grant);
    });

    test('lending is not giving', () {
      const lend = LibraryGrant.streamOnly;

      expect(lend.allowsStreamingNow(), isTrue);
      expect(lend.allowsDownloadNow(), isFalse);
    });

    test('an access window closes on its own', () {
      final start = DateTime(2026, 8, 14, 12);
      final week = LibraryAccessWindow.week.expiryFrom(start);
      final grant = LibraryGrant(expiresAt: week);

      expect(LibraryAccessWindow.always.expiryFrom(start), isNull);
      expect(grant.hasExpired(now: start), isFalse);
      expect(
        grant.hasExpired(now: start.add(const Duration(days: 6))),
        isFalse,
      );

      // Expiry beats permission: the grant still says downloading is allowed,
      // and the answer is still no.
      final after = start.add(const Duration(days: 8));
      expect(grant.allowDownload, isTrue);
      expect(grant.hasExpired(now: after), isTrue);
      expect(grant.allowsDownloadNow(now: after), isFalse);
      expect(grant.allowsStreamingNow(now: after), isFalse);
      expect(grant.isLive(now: after), isFalse);
    });
  });

  group('a library as a place', () {
    test('this phone is one, and it is the one that never goes away', () {
      final here = MusicLibrary.onThisDevice(name: 'My iPhone', trackCount: 37);

      expect(here.id, MusicLibrary.thisDeviceId);
      expect(here.kind, LibraryKind.thisDevice);
      expect(here.kind.isAlwaysReachable, isTrue);
      expect(here.isOnThisDevice, isTrue);
      expect(here.isReachable, isTrue);
      // Its state as a library, not the label on the count of what it holds.
      // The only interesting thing to say about this one in a list of sources
      // that come and go is that it does not.
      expect(here.statusLabel, 'Always available');
      // Nothing streams from the phone to itself.
      expect(here.canStream(), isFalse);
    });

    test('says which state it is in, in a word', () {
      const base = MusicLibrary(
        id: 'pc',
        name: "Sean's PC",
        kind: LibraryKind.myComputer,
        trackCount: 724,
      );

      expect(base.copyWith(link: LinkState.connected).statusLabel, 'Connected');
      expect(base.copyWith(link: LinkState.offline).statusLabel, 'Offline');
      expect(
        base.copyWith(link: LinkState.searching).statusLabel,
        'Looking for it',
      );
      expect(
        base.copyWith(link: LinkState.incompatible).statusLabel,
        'Update needed',
      );
    });

    test('keeps its size while its computer is asleep', () {
      // The reason `trackCount` is cached rather than asked for. A source that
      // forgot how big it was the moment it went offline would read as broken
      // rather than as away.
      const offline = MusicLibrary(
        id: 'pc',
        name: "Sean's PC",
        kind: LibraryKind.myComputer,
        trackCount: 724,
      );

      expect(offline.isReachable, isFalse);
      expect(offline.trackCount, 724);
      expect(offline.canDownload(), isFalse);
      expect(offline.canStream(), isFalse);
    });

    test('a shared library that lends refuses a copy while it is awake', () {
      const shared = MusicLibrary(
        id: 'alex',
        name: "Alex's Library",
        kind: LibraryKind.sharedLibrary,
        trackCount: 1284,
        grant: LibraryGrant.streamOnly,
        link: LinkState.connected,
      );

      expect(shared.kind.isSomeoneElses, isTrue);
      expect(shared.isReachable, isTrue);
      expect(shared.canStream(), isTrue);
      expect(shared.canDownload(), isFalse);
    });
  });

  group('a paired library on disk', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('remembers whose it is, what it allows, and how big it is', () {
      final ends = DateTime.fromMillisecondsSinceEpoch(1800000000000);
      db.upsertDevice(
        PairedDevice(
          id: 'alex',
          name: "Alex's Library",
          token: 'token',
          pairedAt: DateTime(2026),
          kind: LibraryKind.sharedLibrary,
          grant: LibraryGrant(allowDownload: false, expiresAt: ends),
          trackCount: 1284,
        ),
      );

      final loaded = db.deviceById('alex')!;
      expect(loaded.kind, LibraryKind.sharedLibrary);
      expect(loaded.grant.allowStreaming, isTrue);
      expect(loaded.grant.allowDownload, isFalse);
      expect(loaded.grant.expiresAt, ends);
      expect(loaded.trackCount, 1284);
    });

    test('re-pairing reissues a token without forgetting the size', () {
      // Re-pairing runs before any sync, so the count it carries is zero. It
      // must not be allowed to overwrite a number the library already gave.
      db.upsertDevice(
        PairedDevice(
          id: 'pc',
          name: 'Studio PC',
          token: 'first',
          pairedAt: DateTime(2026),
          trackCount: 724,
        ),
      );
      db.upsertDevice(
        PairedDevice(
          id: 'pc',
          name: 'Studio PC',
          token: 'second',
          pairedAt: DateTime(2026),
        ),
      );

      final loaded = db.deviceById('pc')!;
      expect(loaded.token, 'second');
      expect(loaded.trackCount, 724);
    });

    test('a grant can be narrowed without touching the address', () {
      db.upsertDevice(
        PairedDevice(
          id: 'pc',
          name: 'Studio PC',
          token: 'token',
          host: '192.168.1.20',
          port: 45777,
          pairedAt: DateTime(2026),
        ),
      );

      db.setDeviceGrant('pc', LibraryGrant.streamOnly);
      db.setDeviceTrackCount('pc', 91);

      final loaded = db.deviceById('pc')!;
      expect(loaded.grant.allowDownload, isFalse);
      expect(loaded.grant.allowStreaming, isTrue);
      expect(loaded.trackCount, 91);
      expect(loaded.host, '192.168.1.20');
      expect(loaded.port, 45777);
    });
  });

  group('upgrading a phone that was paired before libraries existed', () {
    late Directory sandbox;
    late String path;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('music_sync_libraries');
      path = p.join(sandbox.path, 'library.db');

      // Version 8: tracks know where they came from, devices do not yet know
      // what they are or what they permit.
      final legacy = sqlite3.open(path);
      legacy
        ..execute('''
          CREATE TABLE tracks (
            id            TEXT PRIMARY KEY,
            hash          TEXT NOT NULL,
            title         TEXT NOT NULL,
            artist        TEXT NOT NULL,
            album_artist  TEXT NOT NULL,
            album         TEXT NOT NULL,
            track_number  INTEGER,
            disc_number   INTEGER,
            year          INTEGER,
            genre         TEXT,
            duration_ms   INTEGER NOT NULL DEFAULT 0,
            format        TEXT NOT NULL,
            file_size     INTEGER NOT NULL DEFAULT 0,
            source_path   TEXT,
            local_path    TEXT,
            artwork_path  TEXT,
            origin_device_id TEXT,
            date_added    INTEGER NOT NULL,
            last_modified INTEGER NOT NULL,
            sync_state    TEXT NOT NULL DEFAULT 'remote',
            last_played   INTEGER,
            play_count    INTEGER NOT NULL DEFAULT 0,
            codec         TEXT,
            sample_rate   INTEGER,
            bit_depth     INTEGER,
            bitrate       INTEGER,
            channels      INTEGER,
            local_codec       TEXT,
            local_sample_rate INTEGER,
            local_bit_depth   INTEGER,
            local_bitrate     INTEGER,
            local_channels    INTEGER,
            local_profile     TEXT,
            local_size        INTEGER
          )
        ''')
        ..execute(
          'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
        )
        ..execute('''
          CREATE TABLE devices (
            id        TEXT PRIMARY KEY,
            name      TEXT NOT NULL,
            token     TEXT NOT NULL,
            host      TEXT,
            port      INTEGER,
            paired_at INTEGER NOT NULL,
            last_seen INTEGER
          )
        ''')
        // Both arrived before version 8 and every read of a track joins them,
        // so a fixture without them would be testing a database that has never
        // existed.
        ..execute('''
          CREATE TABLE track_edits (
            hash         TEXT PRIMARY KEY,
            title        TEXT,
            artist       TEXT,
            album_artist TEXT,
            album        TEXT,
            track_number INTEGER,
            disc_number  INTEGER,
            year         INTEGER,
            genre        TEXT,
            artwork_path TEXT,
            source       TEXT NOT NULL DEFAULT 'manual',
            edited_at    INTEGER NOT NULL
          )
        ''')
        ..execute('''
          CREATE TABLE track_likes (
            hash     TEXT PRIMARY KEY,
            liked_at INTEGER NOT NULL
          )
        ''')
        ..execute(
          "INSERT INTO devices (id, name, token, paired_at) "
          "VALUES ('studio','Studio PC','token',5)",
        );

      for (var i = 0; i < 3; i++) {
        legacy.execute(
          "INSERT INTO tracks (id, hash, title, artist, album_artist, album, "
          "duration_ms, format, file_size, origin_device_id, date_added, "
          "last_modified, sync_state, play_count) VALUES "
          "('t$i','h$i','Song $i','A','A','Alb',180000,'flac',1000,'studio',"
          "5,5,'remote',0)",
        );
      }
      legacy
        ..execute('PRAGMA user_version = 8')
        ..close();
    });

    tearDown(() => sandbox.deleteSync(recursive: true));

    test('reads an existing pairing as this person\'s own computer', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      final device = upgraded.deviceById('studio')!;
      // Not a neutral guess — until sharing existed, a pairing could only ever
      // have been this. Anything stricter would take away downloads that
      // worked before the update.
      expect(device.kind, LibraryKind.myComputer);
      expect(device.grant, LibraryGrant.full);
      expect(device.name, 'Studio PC');
      expect(device.token, 'token');
    });

    test('gives it a size from the mirror rather than leaving it at zero', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      // Otherwise every connected computer reads "0 songs" in Explore until
      // its next sync finishes — on the one screen whose job is to say how
      // much music is within reach.
      expect(upgraded.deviceById('studio')!.trackCount, 3);
    });

    test('keeps every track on the way up', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      expect(upgraded.allTracks().length, 3);
      expect(upgraded.trackById('t0')!.originDeviceId, 'studio');
    });
  });

  group('what a grant is allowed to stop', () {
    // Both halves of a grant have to reach the interface, and for a while only
    // one did: every download affordance asked permission and streaming asked
    // nothing at all. A library that had said "listen but do not keep", or
    // whose week had run out, went on playing — while the screen beside it
    // described the same library as having ended access.
    test('a lend-only library still streams', () {
      const lend = MusicLibrary(
        id: 'alex',
        name: "Alex's Library",
        kind: LibraryKind.sharedLibrary,
        trackCount: 12,
        grant: LibraryGrant.streamOnly,
        link: LinkState.connected,
      );

      expect(lend.canStream(), isTrue);
      expect(lend.canDownload(), isFalse);
    });

    test('a library that refuses streaming cannot be played from', () {
      const listenNever = MusicLibrary(
        id: 'alex',
        name: "Alex's Library",
        kind: LibraryKind.sharedLibrary,
        trackCount: 12,
        grant: LibraryGrant(allowStreaming: false),
        link: LinkState.connected,
      );

      expect(listenNever.canStream(), isFalse);
      // Reachable and permitted-to-copy is still a legal combination, and the
      // two answers must not be derived from one another.
      expect(listenNever.canDownload(), isTrue);
    });

    test('an expired grant stops both, however generous its terms', () {
      final ended = MusicLibrary(
        id: 'alex',
        name: "Alex's Library",
        kind: LibraryKind.sharedLibrary,
        trackCount: 12,
        grant: LibraryGrant(
          expiresAt: DateTime.now().subtract(const Duration(days: 1)),
        ),
        link: LinkState.connected,
      );

      expect(ended.grant.allowStreaming, isTrue);
      expect(ended.grant.allowDownload, isTrue);
      expect(ended.canStream(), isFalse);
      expect(ended.canDownload(), isFalse);
      expect(ended.statusLabel, 'Access ended');
    });
  });

  group('a liked song is never hidden for being out of reach', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      db.upsertTracks([
        song('here', title: 'Held Here', localPath: '/phone/here.flac'),
        song('away', title: 'On The Studio PC', origin: 'studio'),
        song('loved', title: 'Liked And Away', origin: 'studio'),
      ]);
      db.setLiked('hash-loved', true, at: DateTime(2026));
      library = LibraryStore(db)..reload();
    });

    tearDown(() => db.dispose());

    test('stays listed when everything else unreachable is filtered out', () {
      // The rule the phone actually applies: anything not playable right now is
      // kept out of the listings unless asked for.
      library.applyVisibility(
        isHidden: (track) => !track.isPlayableOffline,
        showHidden: false,
      );

      final titles = library.tracks.map((t) => t.title).toList();
      expect(titles, contains('Held Here'));
      expect(titles, contains('Liked And Away'));
      // The unliked, unreachable one is still filtered — nothing about this
      // change makes the library list everything.
      expect(titles, isNot(contains('On The Studio PC')));
    });

    test('and it is still counted as hidden nowhere', () {
      library.applyVisibility(
        isHidden: (track) => !track.isPlayableOffline,
        showHidden: false,
      );

      expect(library.hiddenCount, 1);
      expect(library.likedCount, 1);
      expect(library.likedTracks.single.title, 'Liked And Away');
    });

    test('liking something out of reach brings it back into the list', () {
      library.applyVisibility(
        isHidden: (track) => !track.isPlayableOffline,
        showHidden: false,
      );
      expect(
        library.tracks.map((t) => t.title),
        isNot(contains('On The Studio PC')),
      );

      library.setLiked('away', true);

      expect(
        library.tracks.map((t) => t.title),
        contains('On The Studio PC'),
        reason:
            'a heart is a statement that this song is part of a '
            'collection, and it must survive the machine going to sleep',
      );
    });

    test('the four states stay independent of one another', () {
      final here = library.trackById('here')!;
      final loved = library.trackById('loved')!;

      // Downloaded, not liked.
      expect(here.isPlayableOffline, isTrue);
      expect(here.liked, isFalse);

      // Liked, not downloaded.
      expect(loved.liked, isTrue);
      expect(loved.isPlayableOffline, isFalse);
      expect(loved.syncState, SyncState.remote);

      // And the source is a third, separate fact.
      expect(loved.originDeviceId, 'studio');
      expect(here.originDeviceId, isNull);
    });
  });
}
