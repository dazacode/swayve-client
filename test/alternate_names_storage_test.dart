import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/alternate_names.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Track _track({
  String id = 't1',
  String hash = 'hash-1',
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  AlternateNames alternates = AlternateNames.empty,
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
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
    alternates: alternates,
  );
}

/// The `tracks` table exactly as schema 18 left it — every column the app had
/// before alternate names existed, and none it did not. Written out rather than
/// derived, because a fixture built from today's `CREATE TABLE` would be a
/// database that has never existed and would test nothing.
const _tracksAtEighteen = '''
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
    skip_count       INTEGER NOT NULL DEFAULT 0,
    completed_count  INTEGER NOT NULL DEFAULT 0,
    last_position_ms INTEGER,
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
    local_size        INTEGER,
    media_id          TEXT,
    album_id          TEXT,
    artist_media_id   TEXT,
    source_url        TEXT,
    explicit          INTEGER NOT NULL DEFAULT 0,
    is_video          INTEGER NOT NULL DEFAULT 0
  )
''';

const _settingsTable = '''
  CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)
''';

const _editsTable = '''
  CREATE TABLE track_edits (
    hash TEXT PRIMARY KEY, title TEXT, artist TEXT, album_artist TEXT,
    album TEXT, track_number INTEGER, disc_number INTEGER, year INTEGER,
    genre TEXT, artwork_path TEXT, source TEXT NOT NULL DEFAULT 'manual',
    edited_at INTEGER NOT NULL
  )
''';

const _likesTable = '''
  CREATE TABLE track_likes (hash TEXT PRIMARY KEY, liked_at INTEGER NOT NULL)
''';

void main() {
  group('the column arriving', () {
    late Directory sandbox;
    late String path;

    void writeLegacyDatabase({required bool alreadyAltered}) {
      final legacy = sqlite3.open(path);
      legacy
        ..execute(_tracksAtEighteen)
        ..execute(_settingsTable)
        ..execute(_editsTable)
        ..execute(_likesTable);
      if (alreadyAltered) {
        // The state a process killed between the `ALTER TABLE` and the
        // `PRAGMA user_version` that follows it comes back to: the column is
        // there and the database still says 18. Without the `_hasColumn` guard
        // this is a permanent duplicate-column error on every launch.
        legacy.execute('ALTER TABLE tracks ADD COLUMN alternates TEXT');
      }
      for (var i = 0; i < 3; i++) {
        legacy.execute(
          "INSERT INTO tracks (id, hash, title, artist, album_artist, album, "
          "duration_ms, format, file_size, date_added, last_modified, "
          "sync_state, play_count) VALUES "
          "('t$i','h$i','Song $i','A','A','Alb',180000,'flac',1000,5,5,"
          "'remote',4)",
        );
      }
      legacy
        ..execute('PRAGMA user_version = 18')
        ..close();
    }

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('alternates_migration');
      path = p.join(sandbox.path, 'library.db');
    });

    tearDown(() => sandbox.deleteSync(recursive: true));

    test('an upgraded library keeps every track, with no names known', () {
      writeLegacyDatabase(alreadyAltered: false);

      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      expect(upgraded.allTracks().length, 3);
      // Nothing is backfilled and nothing is guessed: a romanization this app
      // has not computed is absent rather than invented.
      expect(upgraded.trackById('t0')!.alternates, AlternateNames.empty);
      expect(upgraded.trackById('t0')!.playCount, 4);
    });

    test('it survives a database that already holds the column', () {
      writeLegacyDatabase(alreadyAltered: true);

      final upgraded = AppDatabase.open(path);
      addTearDown(upgraded.dispose);

      expect(upgraded.allTracks().length, 3);
    });

    test('opening the same library again changes nothing', () {
      writeLegacyDatabase(alreadyAltered: false);

      final first = AppDatabase.open(path);
      first.mergeAlternates(<String, AlternateNames>{
        't0': const AlternateNames(romanizedTitle: 'Uta'),
      });
      first.dispose();

      // The migration is a step forward, not a reset. Running it twice must not
      // touch what the first run left behind.
      final second = AppDatabase.open(path);
      addTearDown(second.dispose);
      expect(second.allTracks().length, 3);
      expect(second.trackById('t0')!.alternates.romanizedTitle, 'Uta');

      final third = AppDatabase.open(path);
      addTearDown(third.dispose);
      expect(third.trackById('t0')!.alternates.romanizedTitle, 'Uta');
    });
  });

  group('storing names on a track', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('a fresh library has the column', () {
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(
            romanizedTitle: 'Yoru ni Kakeru',
            translatedTitle: 'Racing into the Night',
            aliases: <String>['Into the Night'],
          ),
        ),
      );

      final stored = db.trackById('t1')!.alternates;
      expect(stored.romanizedTitle, 'Yoru ni Kakeru');
      expect(stored.translatedTitle, 'Racing into the Night');
      expect(stored.aliases, <String>['Into the Night']);
    });

    test('an English library stores nothing at all', () {
      db.upsertTrack(_track());
      expect(db.trackById('t1')!.alternates, AlternateNames.empty);
      expect(db.alternatesFor('t1'), AlternateNames.empty);
    });
  });

  group('what an upsert may and may not overwrite', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('a rescan that says nothing keeps the names already fetched', () {
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(
            translatedTitle: 'Racing into the Night',
          ),
        ),
      );

      // What a scanner, a download landing or a wire payload being mirrored all
      // look like: a `Track` rebuilt from a file, carrying no alternate names.
      db.upsertTrack(_track(title: 'Song (rescanned)'));

      expect(db.trackById('t1')!.title, 'Song (rescanned)');
      expect(
        db.trackById('t1')!.alternates.translatedTitle,
        'Racing into the Night',
      );
    });

    test('a source with better names may correct the ones stored', () {
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(romanizedTitle: 'Yoru ni kakeru'),
        ),
      );

      // A plugin re-filing the song with what its service publishes now.
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(
            romanizedTitle: 'Yoru ni Kakeru',
            translatedTitle: 'Racing into the Night',
          ),
        ),
      );

      final stored = db.trackById('t1')!.alternates;
      expect(stored.romanizedTitle, 'Yoru ni Kakeru');
      expect(stored.translatedTitle, 'Racing into the Night');
    });

    test('the play counts are still nobody else\'s to write', () {
      // The clause above sits directly beside the exclusions, and adding it
      // must not have let anything through with it.
      db.upsertTrack(_track());
      db.markPlayed('t1', DateTime.fromMillisecondsSinceEpoch(9000));
      db.upsertTrack(
        _track(alternates: const AlternateNames(romanizedTitle: 'Uta')),
      );
      expect(db.trackById('t1')!.playCount, 1);
    });
  });

  group('merging names onto a row', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('it fills holes', () {
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(romanizedTitle: 'Yoru ni Kakeru'),
        ),
      );

      db.mergeAlternates(<String, AlternateNames>{
        't1': const AlternateNames(
          translatedTitle: 'Racing into the Night',
          origins: <String, NameOrigin>{
            'translatedTitle': NameOrigin.translated,
          },
        ),
      });

      final stored = db.alternatesFor('t1');
      expect(stored.romanizedTitle, 'Yoru ni Kakeru');
      expect(stored.translatedTitle, 'Racing into the Night');
      expect(stored.origins['translatedTitle'], NameOrigin.translated);
    });

    test('what is already stored wins every contested field', () {
      db.upsertTrack(
        _track(
          alternates: const AlternateNames(
            translatedTitle: 'Racing into the Night',
            origins: <String, NameOrigin>{'translatedTitle': NameOrigin.source},
          ),
        ),
      );

      // A machine translation arriving late with an opinion about a title the
      // service itself already published.
      db.mergeAlternates(<String, AlternateNames>{
        't1': const AlternateNames(
          translatedTitle: 'Run at night',
          origins: <String, NameOrigin>{
            'translatedTitle': NameOrigin.translated,
          },
        ),
      });

      final stored = db.alternatesFor('t1');
      expect(stored.translatedTitle, 'Racing into the Night');
      expect(stored.origins['translatedTitle'], NameOrigin.source);
    });

    test('a song deleted mid-pass is skipped rather than resurrected', () {
      db.mergeAlternates(<String, AlternateNames>{
        'gone': const AlternateNames(translatedTitle: 'Something'),
      });
      expect(db.trackById('gone'), isNull);
    });

    test('an empty set is not a write', () {
      db.upsertTrack(
        _track(alternates: const AlternateNames(romanizedTitle: 'Uta')),
      );
      db.mergeAlternates(<String, AlternateNames>{'t1': AlternateNames.empty});
      expect(db.alternatesFor('t1').romanizedTitle, 'Uta');
    });
  });

  group('crossing the wire', () {
    test('names travel, because they are facts about the song', () {
      final track = _track(
        alternates: const AlternateNames(
          romanizedTitle: 'Yoru ni Kakeru',
          translatedTitle: 'Racing into the Night',
        ),
      );
      final wire = track.toWireJson(hasArtwork: false);
      final received = Track.fromWireJson(wire);

      expect(received.alternates.romanizedTitle, 'Yoru ni Kakeru');
      expect(received.alternates.translatedTitle, 'Racing into the Night');
    });

    test('a library with no other names costs nothing per track', () {
      expect(_track().toWireJson(hasArtwork: false)['alternates'], isNull);
    });

    test('a peer on an older build says nothing, and that is not an error', () {
      final wire = _track().toWireJson(hasArtwork: false)..remove('alternates');
      expect(Track.fromWireJson(wire).alternates, AlternateNames.empty);
    });

    test(
      'a peer sending nonsense degrades to nothing rather than throwing',
      () {
        for (final rubbish in <Object?>[
          '',
          'not json',
          42,
          <int>[1, 2],
        ]) {
          final wire = _track().toWireJson(hasArtwork: false)
            ..['alternates'] = rubbish;
          expect(Track.fromWireJson(wire).alternates, AlternateNames.empty);
        }
      },
    );
  });
}
