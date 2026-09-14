import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_edit.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Track _track({
  String id = 't1',
  String hash = 'hash-1',
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  String? sourcePath,
  SyncState syncState = SyncState.remote,
}) {
  return Track(
    id: id,
    hash: hash,
    title: title,
    artist: artist,
    albumArtist: artist,
    album: album,
    duration: const Duration(minutes: 3),
    format: 'mp3',
    fileSize: 4096,
    sourcePath: sourcePath,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
    syncState: syncState,
  );
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  test('sqlite is available and the schema is created', () {
    expect(db.trackCount(), 0);
    expect(db.allTracks(), isEmpty);
  });

  group('looking many songs up at once', () {
    test('it answers for every id that exists', () {
      db.upsertTracks(<Track>[
        _track(id: 'a', hash: 'h-a', title: 'First'),
        _track(id: 'b', hash: 'h-b', title: 'Second'),
        _track(id: 'c', hash: 'h-c', title: 'Third'),
      ]);

      final found = db.tracksByIds(<String>['a', 'c']);

      expect(found.keys, unorderedEquals(<String>['a', 'c']));
      expect(found['a']!.title, 'First');
      expect(found['c']!.title, 'Third');
    });

    test('an id that does not exist is absent, not null', () {
      db.upsertTrack(_track(id: 'a', hash: 'h-a'));

      final found = db.tracksByIds(<String>['a', 'nobody']);

      expect(found, hasLength(1));
      expect(
        found.containsKey('nobody'),
        isFalse,
        reason: 'So that map[id] reads exactly the way trackById(id) did.',
      );
    });

    test('no ids costs no query', () {
      expect(db.tracksByIds(const <String>[]), isEmpty);
    });

    test('it survives more ids than SQLite allows in one statement', () {
      // The default host-parameter ceiling is 999. A caller handing over more
      // than that used to be a failure rather than an answer.
      final many = <Track>[
        for (var i = 0; i < 1200; i++)
          _track(id: 't$i', hash: 'h-$i', title: 'Song $i'),
      ];
      db.upsertTracks(many);

      final found = db.tracksByIds(<String>[
        for (var i = 0; i < 1200; i++) 't$i',
      ]);

      expect(found, hasLength(1200));
      expect(found['t1199']!.title, 'Song 1199');
    });

    test('it reads the same row trackById would', () {
      db.upsertTrack(
        _track(id: 'a', hash: 'h-a', sourcePath: r'C:\Music\song.mp3'),
      );

      // Field by field rather than by equality: `Track` has no `==`, so two
      // reads of one row are two objects. What matters is that the batch query
      // and the single one project the same columns the same way — which is
      // exactly what would drift if one of them grew a join the other lacked.
      final batched = db.tracksByIds(<String>['a'])['a']!;
      final single = db.trackById('a')!;
      expect(batched.id, single.id);
      expect(batched.hash, single.hash);
      expect(batched.title, single.title);
      expect(batched.sourcePath, single.sourcePath);
      expect(batched.syncState, single.syncState);
      expect(batched.liked, single.liked);
      expect(batched.albumId, single.albumId);
      expect(batched.explicit, single.explicit);
    });
  });

  test('tracks round-trip through storage', () {
    final track = _track(sourcePath: r'C:\Music\song.mp3');
    db.upsertTrack(track);

    final loaded = db.trackById('t1');
    expect(loaded, isNotNull);
    expect(loaded!.title, 'Song');
    expect(loaded.duration, const Duration(minutes: 3));
    expect(loaded.sourcePath, r'C:\Music\song.mp3');
    expect(loaded.syncState, SyncState.remote);
    expect(loaded.dateAdded.millisecondsSinceEpoch, 1000);
  });

  test(
    'sourceUrl round-trips, and a later upsert with none does not erase it',
    () {
      db.upsertTrack(
        Track(
          id: 't1',
          hash: 'hash-1',
          title: 'Song',
          artist: 'Artist',
          albumArtist: 'Artist',
          album: 'Album',
          duration: const Duration(minutes: 3),
          format: 'mp3',
          fileSize: 4096,
          dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
          lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
          sourceUrl: 'https://soundcloud.com/artist/song',
        ),
      );
      expect(
        db.trackById('t1')!.sourceUrl,
        'https://soundcloud.com/artist/song',
      );

      // A play being registered, or any other caller that rebuilds this row
      // without asking the plugin again, must not scrub a link that was
      // already learned — the same COALESCE contract `media_id`/`album_id`
      // already carry.
      db.upsertTrack(_track(title: 'Song'));
      expect(
        db.trackById('t1')!.sourceUrl,
        'https://soundcloud.com/artist/song',
      );
    },
  );

  test('an upsert that credits nobody keeps the credit already stored', () {
    db.upsertTrack(_track(artist: 'Aster Vale', album: 'Longshore'));

    // What a search result for the same song looks like once the mapper stopped
    // inventing "Unknown artist": a title and nothing else said about the
    // release. It must not scrub what opening the album had already learned.
    db.upsertTrack(_track(artist: '', album: ''));

    final loaded = db.trackById('t1')!;
    expect(loaded.artist, 'Aster Vale');
    expect(loaded.albumArtist, 'Aster Vale');
    expect(loaded.album, 'Longshore');
  });

  test('an upsert that names a different artist still overwrites', () {
    db.upsertTrack(_track(artist: 'Aster Vale'));
    db.upsertTrack(_track(artist: 'Aster Vale & Wren'));

    expect(db.trackById('t1')!.artist, 'Aster Vale & Wren');
  });

  test('upsert updates an existing row instead of duplicating it', () {
    db.upsertTrack(_track());
    db.upsertTrack(_track(title: 'Renamed Song'));

    expect(db.trackCount(), 1);
    expect(db.trackById('t1')!.title, 'Renamed Song');
  });

  test('lookup by hash finds a track regardless of its path', () {
    db.upsertTrack(_track(sourcePath: r'C:\Music\old name.mp3'));
    expect(db.trackByHash('hash-1')!.id, 't1');
    expect(db.trackByHash('nope'), isNull);
  });

  test('sync state and local path can be updated independently', () {
    db.upsertTrack(_track());
    db.updateSyncState('t1', SyncState.downloaded, localPath: '/data/t1.mp3');

    var loaded = db.trackById('t1')!;
    expect(loaded.syncState, SyncState.downloaded);
    expect(loaded.localPath, '/data/t1.mp3');
    expect(loaded.isPlayableOffline, isTrue);

    db.updateSyncState('t1', SyncState.remote, clearLocalPath: true);
    loaded = db.trackById('t1')!;
    expect(loaded.localPath, isNull);
    expect(loaded.isPlayableOffline, isFalse);
  });

  test('source file states expose size and mtime for incremental scans', () {
    db.upsertTrack(_track(sourcePath: r'C:\Music\a.mp3'));
    db.upsertTrack(_track(id: 't2', hash: 'hash-2'));

    final states = db.sourceFileStates();
    expect(states, hasLength(1));
    expect(states[r'C:\Music\a.mp3']!.hash, 'hash-1');
  });

  test('settings persist typed values', () {
    db.setSetting(SettingKeys.musicFolder, r'C:\Music');
    db.setIntSetting(SettingKeys.libraryVersion, 7);
    db.setBoolSetting(SettingKeys.autoSync, true);

    expect(db.getSetting(SettingKeys.musicFolder), r'C:\Music');
    expect(db.getIntSetting(SettingKeys.libraryVersion), 7);
    expect(db.getBoolSetting(SettingKeys.autoSync), isTrue);
    expect(db.getIntSetting('missing', fallback: 3), 3);
  });

  test('paired devices are stored and can be looked up by token', () {
    final device = PairedDevice(
      id: 'phone-1',
      name: 'iPhone',
      token: 'secret-token',
      pairedAt: DateTime.fromMillisecondsSinceEpoch(5000),
    );
    db.upsertDevice(device);

    expect(db.deviceByToken('secret-token')!.name, 'iPhone');
    expect(db.deviceByToken('wrong'), isNull);
    expect(db.devices(), hasLength(1));

    db.deleteDevice('phone-1');
    expect(db.devices(), isEmpty);
  });

  test('a device\'s platform round-trips, and survives a re-pairing', () {
    db.upsertDevice(
      PairedDevice(
        id: 'phone-1',
        name: 'iPhone',
        token: 'secret-token',
        pairedAt: DateTime.fromMillisecondsSinceEpoch(5000),
        platform: 'ios',
      ),
    );
    expect(db.deviceById('phone-1')!.platform, 'ios');

    // A re-pairing hands over a fresh token, and — unlike `hidden` — should
    // take whatever the peer says about itself this time rather than keep
    // what an older build (which may have said nothing at all) reported.
    db.upsertDevice(
      PairedDevice(
        id: 'phone-1',
        name: 'iPhone',
        token: 'new-token',
        pairedAt: DateTime.fromMillisecondsSinceEpoch(6000),
        platform: 'android',
      ),
    );
    expect(db.deviceById('phone-1')!.platform, 'android');
  });

  test(
    'remote computers are stored separately from devices, by direction',
    () {
      // The same peer id can legitimately need a row in both tables at
      // once — an inbound pairing (it paired with me) and an outbound one
      // (I connected out to it) — so the two must never collide.
      db.upsertDevice(
        PairedDevice(
          id: 'peer-1',
          name: "Sean's PC",
          token: 'inbound-token',
          pairedAt: DateTime.fromMillisecondsSinceEpoch(1000),
          platform: 'windows',
        ),
      );
      db.upsertRemoteComputer(
        PairedDevice(
          id: 'peer-1',
          name: "Sean's PC",
          token: 'outbound-token',
          host: '192.168.1.20',
          port: 45777,
          pairedAt: DateTime.fromMillisecondsSinceEpoch(2000),
          platform: 'windows',
        ),
      );

      expect(db.deviceById('peer-1')!.token, 'inbound-token');
      expect(db.remoteComputerById('peer-1')!.token, 'outbound-token');
      expect(db.devices(), hasLength(1));
      expect(db.remoteComputers(), hasLength(1));

      db.setRemoteComputerHidden('peer-1', true);
      expect(db.remoteComputerById('peer-1')!.hidden, isTrue);
      expect(
        db.deviceById('peer-1')!.hidden,
        isFalse,
        reason: 'hiding the outbound row must not touch the inbound one',
      );

      db.deleteRemoteComputer('peer-1');
      expect(db.remoteComputers(), isEmpty);
      expect(
        db.devices(),
        hasLength(1),
        reason: 'deleting the outbound row must not touch the inbound one',
      );
    },
  );

  test(
    'a remote computer reached over an off-Wi‑Fi link remembers its scheme',
    () {
      db.upsertRemoteComputer(
        PairedDevice(
          id: 'peer-2',
          name: "Sean's PC",
          token: 'relay-token',
          host: 'colored-certificate-immediately-brass.trycloudflare.com',
          port: 443,
          pairedAt: DateTime.fromMillisecondsSinceEpoch(3000),
          scheme: 'https',
        ),
      );

      final read = db.remoteComputerById('peer-2')!;
      expect(read.scheme, 'https');
      expect(read.baseUri().toString(), contains('https://'));

      // A LAN pairing made before this column existed reads back as 'http'
      // — see [AppDatabase._rowToRemoteComputer] — exactly what it always was.
      db.upsertRemoteComputer(
        PairedDevice(
          id: 'peer-3',
          name: 'A LAN peer',
          token: 'lan-token',
          host: '192.168.1.20',
          port: 45777,
          pairedAt: DateTime.fromMillisecondsSinceEpoch(4000),
        ),
      );
      expect(db.remoteComputerById('peer-3')!.scheme, 'http');
    },
  );

  test('play counts increment', () {
    db.upsertTrack(_track());
    db.markPlayed('t1', DateTime.fromMillisecondsSinceEpoch(9000));
    db.markPlayed('t1', DateTime.fromMillisecondsSinceEpoch(9500));

    final loaded = db.trackById('t1')!;
    expect(loaded.playCount, 2);
    expect(loaded.lastPlayed!.millisecondsSinceEpoch, 9500);
  });

  test('audio quality survives a round trip', () {
    db.upsertTrack(
      _track().copyWith(
        spec: const AudioSpec(
          codec: AudioCodec.flac,
          sampleRate: 96000,
          bitDepth: 24,
          bitrate: 4608000,
          channels: 2,
        ),
      ),
    );

    final loaded = db.trackById('t1')!;
    expect(loaded.spec.codec, AudioCodec.flac);
    expect(loaded.spec.sampleRate, 96000);
    expect(loaded.spec.bitDepth, 24);
    expect(loaded.spec.tier, QualityTier.hiRes);
  });

  group('upgrading an existing library', () {
    late Directory sandbox;
    late String path;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('music_sync_migrate');
      path = p.join(sandbox.path, 'library.db');

      // Version 1 exactly as it shipped: no quality columns at all.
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
            duration_ms   INTEGER NOT NULL DEFAULT 0,
            format        TEXT NOT NULL,
            file_size     INTEGER NOT NULL DEFAULT 0,
            source_path   TEXT,
            local_path    TEXT,
            artwork_path  TEXT,
            date_added    INTEGER NOT NULL,
            last_modified INTEGER NOT NULL,
            sync_state    TEXT NOT NULL DEFAULT 'remote',
            last_played   INTEGER,
            play_count    INTEGER NOT NULL DEFAULT 0
          )
        ''')
        ..execute('''
          CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)
        ''')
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
        ..execute(
          "INSERT INTO tracks (id, hash, title, artist, album_artist, album, "
          "duration_ms, format, file_size, source_path, date_added, "
          "last_modified, sync_state, play_count) VALUES "
          "('old-1','hash-old','Old Song','Old Artist','Old Artist','Old Album',"
          "180000,'flac',1000,'C:\\music\\old.flac',5,5,'downloaded',7)",
        )
        ..execute("INSERT INTO settings VALUES ('music_folder','C:\\music')")
        ..execute('PRAGMA user_version = 1')
        ..close();
    });

    tearDown(() => sandbox.deleteSync(recursive: true));

    test('keeps every track, and its play history, on the way up', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      final track = upgraded.trackById('old-1');
      expect(track, isNotNull, reason: 'a migration must never lose a library');
      expect(track!.title, 'Old Song');
      expect(track.playCount, 7);
      expect(track.syncState, SyncState.downloaded);
      expect(upgraded.getSetting('music_folder'), r'C:\music');
    });

    test('leaves quality blank rather than guessing it from the extension', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      // The row says `.flac`, but nothing has read the file yet — so the app
      // must not claim to know its sample rate or depth.
      final spec = upgraded.trackById('old-1')!.spec;
      expect(spec.codec, AudioCodec.unknown);
      expect(spec.sampleRate, isNull);
      expect(spec.bitDepth, isNull);
    });

    test('marks pre-upgrade rows as needing a re-read', () {
      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      final state = upgraded.sourceFileStates()[r'C:\music\old.flac'];
      expect(state, isNotNull);
      expect(
        state!.hasSpec,
        isFalse,
        reason: 'the next scan should refresh it instead of skipping it',
      );
    });

    test('is idempotent — reopening an upgraded database is a no-op', () {
      AppDatabase.open(path).dispose();
      final reopened = AppDatabase.open(path);
      addTearDown(reopened.dispose);

      expect(reopened.trackById('old-1'), isNotNull);
      reopened.upsertTrack(
        _track(id: 'old-1', hash: 'hash-old').copyWith(
          spec: const AudioSpec(
            codec: AudioCodec.flac,
            sampleRate: 44100,
            bitDepth: 16,
          ),
        ),
      );
      expect(reopened.trackById('old-1')!.spec.bitDepth, 16);
    });

    test('repairs a current-version database missing a column it declares', () {
      AppDatabase.open(path).dispose();

      // A database stamped by a build that reached the current version by a
      // different route: it claims the version, and is missing a column that
      // version's schema declares. Two feature branches that both landed on
      // one version number is how this happens in practice.
      final damaged = sqlite3.open(path);
      damaged
        ..execute('ALTER TABLE tracks DROP COLUMN can_seed_radio')
        ..execute('PRAGMA user_version = 25')
        ..close();

      final repaired = AppDatabase.open(path);
      addTearDown(repaired.dispose);

      repaired.upsertTrack(_track());
      expect(repaired.trackById('t1')!.canSeedRadio, isFalse);
    });
  });

  /// What merging folders that grew up apart actually produces.
  group('the same song in two places', () {
    test('files sharing bytes are grouped, and singletons are left out', () {
      db
        ..upsertTrack(_track(id: 'a', hash: 'same', sourcePath: r'D:\1.mp3'))
        ..upsertTrack(_track(id: 'b', hash: 'same', sourcePath: r'C:\dl\1.mp3'))
        ..upsertTrack(_track(id: 'c', hash: 'lonely', sourcePath: r'D:\2.mp3'));

      final groups = db.tracksByDuplicateHash();

      expect(groups.keys, ['same']);
      expect(groups['same']!.map((t) => t.id).toSet(), {'a', 'b'});
    });

    test('three copies of one song come back as one group of three', () {
      for (final id in ['a', 'b', 'c']) {
        db.upsertTrack(_track(id: id, hash: 'same', sourcePath: 'D:\\$id.mp3'));
      }

      expect(db.tracksByDuplicateHash()['same'], hasLength(3));
    });

    test('a library with nothing duplicated returns nothing', () {
      db
        ..upsertTrack(_track(id: 'a', hash: 'one'))
        ..upsertTrack(_track(id: 'b', hash: 'two'));

      expect(db.tracksByDuplicateHash(), isEmpty);
    });

    test('removing a quarantined copy leaves the surviving one alone', () {
      db
        ..upsertTrack(
          _track(id: 'a', hash: 'same', sourcePath: r'D:\keep.flac'),
        )
        ..upsertTrack(_track(id: 'b', hash: 'same', sourcePath: r'C:\bin.mp3'))
        // The correction and the heart are keyed by content hash, and the
        // whole reason the copy went is that these exact bytes are still in
        // the library — so both must survive the row being deleted.
        ..setLiked('same', true)
        ..saveEdit(TrackEdit(hash: 'same', title: 'Corrected'));

      db.deleteTracksByPath([r'C:\bin.mp3']);

      final survivors = db.allTracks();
      expect(survivors, hasLength(1));
      expect(survivors.single.sourcePath, r'D:\keep.flac');
      expect(survivors.single.liked, isTrue);
      expect(survivors.single.title, 'Corrected');
    });

    test('deleting by a path nothing sits at changes nothing', () {
      db.upsertTrack(_track(id: 'a', hash: 'one', sourcePath: r'D:\1.mp3'));

      db.deleteTracksByPath([r'D:\never-existed.mp3']);

      expect(db.allTracks(), hasLength(1));
    });
  });
}
