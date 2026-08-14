import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../audio/audio_quality.dart';
import '../models/artist_profile.dart';
import '../models/device.dart';
import '../models/track.dart';
import '../models/track_edit.dart';

/// SQLite storage shared by both roles.
///
/// The desktop stores the scanned library (rows carry `source_path`); the phone
/// stores a mirror of that library plus its own download state (`local_path`,
/// `sync_state`). Keeping one table means the library UI is identical on both
/// sides and only the fields that are populated differ.
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  static const _schemaVersion = 6;

  static AppDatabase open(String path) {
    final db = sqlite3.open(path);
    db
      ..execute('PRAGMA journal_mode = WAL')
      ..execute('PRAGMA foreign_keys = ON')
      ..execute('PRAGMA synchronous = NORMAL');
    final database = AppDatabase._(db);
    database._migrate();
    return database;
  }

  /// In-memory database, used by tests.
  static AppDatabase openInMemory() {
    final database = AppDatabase._(sqlite3.openInMemory());
    database._migrate();
    return database;
  }

  void _migrate() {
    final current = _db.select('PRAGMA user_version').first['user_version'] as int;
    if (current >= _schemaVersion) return;

    // A fresh database is created at the current schema; an existing one is
    // stepped forward. Splitting the two keeps the create statements a
    // description of today's schema rather than a history of patches.
    if (current > 0) {
      _upgrade(from: current);
      _db.execute('PRAGMA user_version = $_schemaVersion');
      return;
    }

    _db.execute('''
      CREATE TABLE IF NOT EXISTS tracks (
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
    ''');
    _db
      ..execute('CREATE INDEX IF NOT EXISTS idx_tracks_hash ON tracks(hash)')
      ..execute(
          'CREATE INDEX IF NOT EXISTS idx_tracks_source ON tracks(source_path)')
      ..execute(
          'CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album_artist, album)')
      ..execute('''
        CREATE TABLE IF NOT EXISTS settings (
          key   TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''')
      ..execute('''
        CREATE TABLE IF NOT EXISTS devices (
          id        TEXT PRIMARY KEY,
          name      TEXT NOT NULL,
          token     TEXT NOT NULL,
          host      TEXT,
          port      INTEGER,
          paired_at INTEGER NOT NULL,
          last_seen INTEGER
        )
      ''')
      ..execute(_createEditsTable)
      ..execute(_createArtistProfilesTable)
      ..execute(_createLikesTable)
      ..execute('PRAGMA user_version = $_schemaVersion');
  }

  /// Steps an existing database up to [_schemaVersion].
  ///
  /// Each block is additive and safe to run against a database that has
  /// already been through the earlier ones. Nothing is ever dropped: an
  /// upgrade that loses a library because a migration misfired is not a trade
  /// this app makes.
  void _upgrade({required int from}) {
    if (from < 2) {
      // What a file actually is, as opposed to what its extension implies.
      // Null on every existing row until the next scan re-reads the file.
      for (final column in const [
        'codec TEXT',
        'sample_rate INTEGER',
        'bit_depth INTEGER',
        'bitrate INTEGER',
        'channels INTEGER',
      ]) {
        _db.execute('ALTER TABLE tracks ADD COLUMN $column');
      }
    }

    if (from < 3) {
      // What this device is holding, as opposed to what the computer has.
      // Null everywhere on an existing phone, which reads correctly: every
      // file downloaded before quality profiles existed is the original.
      for (final column in const [
        'local_codec TEXT',
        'local_sample_rate INTEGER',
        'local_bit_depth INTEGER',
        'local_bitrate INTEGER',
        'local_channels INTEGER',
        'local_profile TEXT',
        'local_size INTEGER',
      ]) {
        _db.execute('ALTER TABLE tracks ADD COLUMN $column');
      }
    }

    if (from < 4) {
      for (final column in const ['year INTEGER', 'genre TEXT']) {
        _db.execute('ALTER TABLE tracks ADD COLUMN $column');
      }
      _db.execute(_createEditsTable);
    }

    if (from < 5) {
      // A new table beside the others rather than columns on anything. There
      // was nowhere to put a biography before, because there is no artist row
      // to put it on — artists are worked out from the tracks every time the
      // library is read.
      _db.execute(_createArtistProfilesTable);
    }

    if (from < 6) {
      // Likes, and for the same reason as corrections: a column on `tracks`
      // would have been simpler to write and would have been erased by the
      // next scan. See [_createLikesTable].
      _db.execute(_createLikesTable);
    }
  }

  /// Corrections made by hand, or accepted from a metadata lookup.
  ///
  /// Kept apart from `tracks` rather than written into it, because a scan
  /// rewrites `tracks` wholesale from what the files say. An edit living in
  /// that table would be erased by the next rescan — and erased silently,
  /// which is the worst way to lose someone's work.
  ///
  /// Keyed by content hash, not by track id. A hash survives renaming a file,
  /// moving it, re-indexing it, and the "Rebuild library" button that discards
  /// every id in the database. Corrections reattach themselves afterwards
  /// without anyone being asked to do the work twice.
  static const _createEditsTable = '''
    CREATE TABLE IF NOT EXISTS track_edits (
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
  ''';

  /// Who an artist is, as opposed to which songs happen to name them.
  ///
  /// Kept apart from `tracks` for the same reason `track_edits` is, and rather
  /// more urgently: there is no artist row to attach this to in the first
  /// place. Artists are re-derived from the track list on every read, and a
  /// scan rewrites that list wholesale from what the files say. A biography
  /// living anywhere near it would be erased by the next rescan, and erased
  /// without a word.
  ///
  /// Keyed by the normalised artist name — the same `name.trim().toLowerCase()`
  /// the groupings use — because that is the only identity an artist has here.
  /// It survives re-indexing, "Rebuild library", and moving the whole music
  /// folder somewhere else, all of which discard every track id in the
  /// database. It does not survive renaming the artist in the tags, which is
  /// correct: after that rename it is, as far as this library is concerned, a
  /// different artist.
  ///
  /// `manual_fields` lists the parts somebody typed themselves, so that a
  /// later lookup can fill in the rest without quietly overwriting them.
  static const _createArtistProfilesTable = '''
    CREATE TABLE IF NOT EXISTS artist_profiles (
      key              TEXT PRIMARY KEY,
      name             TEXT,
      biography        TEXT,
      source           TEXT NOT NULL DEFAULT 'manual',
      source_url       TEXT,
      image_path       TEXT,
      image_credit     TEXT,
      image_licence    TEXT,
      image_source_url TEXT,
      manual_fields    TEXT,
      fetched_at       INTEGER,
      edited_at        INTEGER NOT NULL
    )
  ''';

  /// The songs somebody has said they like.
  ///
  /// The third thing in this file kept out of `tracks` and for the third time
  /// the same reason, which is worth stating plainly because it is the whole
  /// design: `tracks` is a description of what the files say, rewritten
  /// wholesale by every scan. A `liked` column there would be the obvious
  /// place to put this, and it would be wiped by the next rescan, the next
  /// "Rebuild library", and by moving the music folder — silently, which is
  /// the worst way to lose something somebody meant.
  ///
  /// Keyed by content hash, like [_createEditsTable]. A hash survives renaming
  /// a file, moving it, re-indexing it, and every operation that discards the
  /// track ids. So a like reattaches itself to the song afterwards rather than
  /// being something anybody has to do twice. It does not survive re-encoding
  /// the file, which is correct: different bytes are a different recording as
  /// far as this library can tell, and inheriting a like across that would be
  /// a guess.
  ///
  /// A row means liked; no row means not. The alternative — a `liked INTEGER`
  /// column holding 0 or 1 — was rejected because a row saying "not liked" is
  /// indistinguishable in meaning from no row at all, while being distinctly
  /// worse to keep: unliking a song would leave a permanent tombstone behind,
  /// and the count of liked songs would become a filtered query over a table
  /// that grows with every tap rather than a count of its rows.
  ///
  /// [liked_at] is what "Liked songs" is ordered by. Most recently hearted
  /// first is the order every other music app uses, and the only one anybody
  /// can predict.
  static const _createLikesTable = '''
    CREATE TABLE IF NOT EXISTS track_likes (
      hash     TEXT PRIMARY KEY,
      liked_at INTEGER NOT NULL
    )
  ''';

  void dispose() => _db.close();

  // ---------------------------------------------------------------- tracks

  /// Every read of a track goes through this.
  ///
  /// The left join is what makes a correction stick. `tracks` holds what the
  /// files say and is rewritten by every scan; `track_edits` holds what someone
  /// decided they should say instead. Reading them together means a rescan can
  /// be as destructive as it likes to the scanned half without any correction
  /// noticing, and no caller has to remember which of the two it wanted.
  ///
  /// `track_likes` rides along on the same principle, and its presence here is
  /// what lets [Track.liked] be an ordinary field: nothing that reads a track
  /// has to know a second table exists, and nothing that *writes* one can
  /// destroy a like, because [upsertTracks] has no column to write it to.
  static const _selectTracks = """
    SELECT t.*,
           e.title        AS edit_title,
           e.artist       AS edit_artist,
           e.album_artist AS edit_album_artist,
           e.album        AS edit_album,
           e.track_number AS edit_track_number,
           e.disc_number  AS edit_disc_number,
           e.year         AS edit_year,
           e.genre        AS edit_genre,
           e.artwork_path AS edit_artwork_path,
           e.source       AS edit_source,
           l.liked_at     AS liked_at
    FROM tracks t
    LEFT JOIN track_edits e ON e.hash = t.hash
    LEFT JOIN track_likes l ON l.hash = t.hash
  """;

  List<Track> allTracks() =>
      _db.select(_selectTracks).map(_rowToTrack).toList();

  Track? trackById(String id) {
    final rows = _db.select('$_selectTracks WHERE t.id = ?', [id]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  Track? trackByHash(String hash) {
    final rows = _db.select('$_selectTracks WHERE t.hash = ? LIMIT 1', [hash]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  Track? trackBySourcePath(String path) {
    final rows =
        _db.select('$_selectTracks WHERE t.source_path = ? LIMIT 1', [path]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  /// Every `source_path -> (size, modified, hash)` currently known.
  ///
  /// The scanner uses this to skip re-hashing files that haven't changed.
  Map<String, ScannedFileState> sourceFileStates() {
    final result = <String, ScannedFileState>{};
    for (final row in _db.select(
      'SELECT source_path, file_size, last_modified, hash, id, codec '
      'FROM tracks WHERE source_path IS NOT NULL',
    )) {
      result[row['source_path'] as String] = ScannedFileState(
        id: row['id'] as String,
        size: row['file_size'] as int,
        modifiedMs: row['last_modified'] as int,
        hash: row['hash'] as String,
        hasSpec: row['codec'] != null,
      );
    }
    return result;
  }

  void upsertTrack(Track track) => upsertTracks([track]);

  void upsertTracks(Iterable<Track> tracks) {
    if (tracks.isEmpty) return;
    final statement = _db.prepare('''
      INSERT INTO tracks (
        id, hash, title, artist, album_artist, album, track_number, disc_number,
        year, genre,
        duration_ms, format, file_size, source_path, local_path, artwork_path,
        date_added, last_modified, sync_state, last_played, play_count,
        codec, sample_rate, bit_depth, bitrate, channels,
        local_codec, local_sample_rate, local_bit_depth, local_bitrate,
        local_channels, local_profile, local_size
      ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET
        hash = excluded.hash,
        title = excluded.title,
        artist = excluded.artist,
        album_artist = excluded.album_artist,
        album = excluded.album,
        track_number = excluded.track_number,
        disc_number = excluded.disc_number,
        year = excluded.year,
        genre = excluded.genre,
        duration_ms = excluded.duration_ms,
        format = excluded.format,
        file_size = excluded.file_size,
        source_path = excluded.source_path,
        local_path = excluded.local_path,
        artwork_path = excluded.artwork_path,
        last_modified = excluded.last_modified,
        sync_state = excluded.sync_state,
        codec = excluded.codec,
        sample_rate = excluded.sample_rate,
        bit_depth = excluded.bit_depth,
        bitrate = excluded.bitrate,
        channels = excluded.channels,
        local_codec = excluded.local_codec,
        local_sample_rate = excluded.local_sample_rate,
        local_bit_depth = excluded.local_bit_depth,
        local_bitrate = excluded.local_bitrate,
        local_channels = excluded.local_channels,
        local_profile = excluded.local_profile,
        local_size = excluded.local_size
    ''');
    try {
      _db.execute('BEGIN');
      for (final track in tracks) {
        statement.execute([
          track.id,
          track.hash,
          track.title,
          track.artist,
          track.albumArtist,
          track.album,
          track.trackNumber,
          track.discNumber,
          track.year,
          track.genre,
          track.duration.inMilliseconds,
          track.format,
          track.fileSize,
          track.sourcePath,
          track.localPath,
          track.artworkPath,
          track.dateAdded.millisecondsSinceEpoch,
          track.lastModified.millisecondsSinceEpoch,
          track.syncState.name,
          track.lastPlayed?.millisecondsSinceEpoch,
          track.playCount,
          track.spec.codec == AudioCodec.unknown ? null : track.spec.codec.name,
          track.spec.sampleRate,
          track.spec.bitDepth,
          track.spec.bitrate,
          track.spec.channels,
          track.localSpec?.codec == null ||
                  track.localSpec!.codec == AudioCodec.unknown
              ? null
              : track.localSpec!.codec.name,
          track.localSpec?.sampleRate,
          track.localSpec?.bitDepth,
          track.localSpec?.bitrate,
          track.localSpec?.channels,
          track.localProfile,
          track.localSize,
        ]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      statement.close();
    }
  }

  void deleteTracks(Iterable<String> ids) {
    if (ids.isEmpty) return;
    final statement = _db.prepare('DELETE FROM tracks WHERE id = ?');
    try {
      _db.execute('BEGIN');
      for (final id in ids) {
        statement.execute([id]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      statement.close();
    }
  }

  void clearTracks() => _db.execute('DELETE FROM tracks');

  void updateSyncState(
    String id,
    SyncState state, {
    String? localPath,
    bool clearLocalPath = false,
  }) {
    if (clearLocalPath) {
      // The audio is gone, so everything that described *this device's* copy
      // of it goes too. Leaving "AAC 192" behind on a row with no file would
      // put a number on screen that nothing on disk backs up.
      _db.execute(
        'UPDATE tracks SET sync_state = ?, local_path = NULL, '
        'local_codec = NULL, local_sample_rate = NULL, local_bit_depth = NULL, '
        'local_bitrate = NULL, local_channels = NULL, local_profile = NULL, '
        'local_size = NULL WHERE id = ?',
        [state.name, id],
      );
    } else if (localPath != null) {
      _db.execute(
        'UPDATE tracks SET sync_state = ?, local_path = ? WHERE id = ?',
        [state.name, localPath, id],
      );
    } else {
      _db.execute(
        'UPDATE tracks SET sync_state = ? WHERE id = ?',
        [state.name, id],
      );
    }
  }

  /// Records a finished download, along with what the stored file actually is.
  ///
  /// One statement rather than a state change followed by a spec change,
  /// because a row that says "downloaded" while still describing the previous
  /// copy is a row the storage screen would add up wrongly.
  void recordDownload(
    String id, {
    required String localPath,
    required AudioSpec spec,
    required String profileId,
    required int size,
  }) {
    _db.execute(
      'UPDATE tracks SET sync_state = ?, local_path = ?, local_codec = ?, '
      'local_sample_rate = ?, local_bit_depth = ?, local_bitrate = ?, '
      'local_channels = ?, local_profile = ?, local_size = ? WHERE id = ?',
      [
        SyncState.downloaded.name,
        localPath,
        spec.codec == AudioCodec.unknown ? null : spec.codec.name,
        spec.sampleRate,
        spec.bitDepth,
        spec.bitrate,
        spec.channels,
        profileId,
        size,
        id,
      ],
    );
  }

  // ----------------------------------------------------------------- edits

  /// The correction stored against [hash], or null when there isn't one.
  TrackEdit? editFor(String hash) {
    final rows =
        _db.select('SELECT * FROM track_edits WHERE hash = ?', [hash]);
    return rows.isEmpty ? null : TrackEdit.fromRow(rows.first);
  }

  Map<String, TrackEdit> allEdits() {
    final result = <String, TrackEdit>{};
    for (final row in _db.select('SELECT * FROM track_edits')) {
      final edit = TrackEdit.fromRow(row);
      result[edit.hash] = edit;
    }
    return result;
  }

  int editCount() => _db
      .select('SELECT COUNT(*) AS c FROM track_edits')
      .first['c'] as int;

  /// Stores [edit], replacing whatever was there.
  ///
  /// An edit with nothing set is deleted rather than written: a row of all
  /// nulls would mean "corrected to exactly what the file already says", which
  /// is not a correction and would show a track as edited forever.
  void saveEdit(TrackEdit edit) {
    if (edit.isEmpty) {
      clearEdit(edit.hash);
      return;
    }
    _db.execute(
      'INSERT INTO track_edits (hash, title, artist, album_artist, album, '
      'track_number, disc_number, year, genre, artwork_path, source, edited_at) '
      'VALUES (?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(hash) DO UPDATE SET '
      'title = excluded.title, artist = excluded.artist, '
      'album_artist = excluded.album_artist, album = excluded.album, '
      'track_number = excluded.track_number, disc_number = excluded.disc_number, '
      'year = excluded.year, genre = excluded.genre, '
      'artwork_path = excluded.artwork_path, source = excluded.source, '
      'edited_at = excluded.edited_at',
      [
        edit.hash,
        edit.title,
        edit.artist,
        edit.albumArtist,
        edit.album,
        edit.trackNumber,
        edit.discNumber,
        edit.year,
        edit.genre,
        edit.artworkPath,
        edit.source,
        edit.editedAt.millisecondsSinceEpoch,
      ],
    );
  }

  void saveEdits(Iterable<TrackEdit> edits) {
    if (edits.isEmpty) return;
    try {
      _db.execute('BEGIN');
      for (final edit in edits) {
        saveEdit(edit);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Puts a track back to whatever its file says.
  void clearEdit(String hash) =>
      _db.execute('DELETE FROM track_edits WHERE hash = ?', [hash]);

  void clearEdits(Iterable<String> hashes) {
    if (hashes.isEmpty) return;
    final statement = _db.prepare('DELETE FROM track_edits WHERE hash = ?');
    try {
      _db.execute('BEGIN');
      for (final hash in hashes) {
        statement.execute([hash]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      statement.close();
    }
  }

  // ----------------------------------------------------------------- likes

  /// Whether the song with these bytes is liked.
  bool isLiked(String hash) => _db
      .select('SELECT 1 FROM track_likes WHERE hash = ? LIMIT 1', [hash])
      .isNotEmpty;

  int likedCount() =>
      _db.select('SELECT COUNT(*) AS c FROM track_likes').first['c'] as int;

  /// Likes or unlikes the song with these bytes.
  ///
  /// [at] is the moment the heart was actually pressed, and passing it is how
  /// a like that travelled keeps its place: one made on a phone on Tuesday and
  /// delivered on Friday belongs on Tuesday in the list, or the order of
  /// somebody's liked songs would depend on when their computer happened to be
  /// awake.
  ///
  /// Omitting it means "now, and only if this is new" — the tap case. A repeat
  /// of a like that is already stored leaves the original moment alone, so a
  /// screen that says the same thing twice cannot quietly shuffle a song to the
  /// top of the list. A stated [at] does overwrite, because a stated one comes
  /// from the device that owns the answer.
  void setLiked(String hash, bool liked, {DateTime? at}) {
    if (!liked) {
      _db.execute('DELETE FROM track_likes WHERE hash = ?', [hash]);
      return;
    }
    _db.execute(
      'INSERT INTO track_likes (hash, liked_at) VALUES (?, ?) '
      'ON CONFLICT(hash) DO ${at == null ? 'NOTHING' : 'UPDATE SET '
          'liked_at = excluded.liked_at'}',
      [hash, (at ?? DateTime.now()).millisecondsSinceEpoch],
    );
  }

  /// Applies a whole set of likes at once, for a sync that has just been told
  /// all of them. A null moment means the song is not liked.
  void setLikes(Map<String, DateTime?> byHash) {
    if (byHash.isEmpty) return;
    try {
      _db.execute('BEGIN');
      byHash.forEach((hash, at) => setLiked(hash, at != null, at: at));
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // -------------------------------------------------------- artist profiles

  /// The profile stored against [key], or null when nobody has filled one in.
  ArtistProfile? artistProfile(String key) {
    final rows = _db.select(
      'SELECT * FROM artist_profiles WHERE key = ?',
      [key.trim().toLowerCase()],
    );
    return rows.isEmpty ? null : ArtistProfile.fromRow(rows.first);
  }

  /// Every profile, by key. Read whole because a library has tens of artists
  /// with details, not thousands, and the groupings need all of them at once.
  Map<String, ArtistProfile> allArtistProfiles() {
    final result = <String, ArtistProfile>{};
    for (final row in _db.select('SELECT * FROM artist_profiles')) {
      final profile = ArtistProfile.fromRow(row);
      result[profile.key] = profile;
    }
    return result;
  }

  int artistProfileCount() => _db
      .select('SELECT COUNT(*) AS c FROM artist_profiles')
      .first['c'] as int;

  /// Stores [profile], replacing whatever was there.
  ///
  /// A profile with nothing left in it is deleted rather than written, so
  /// clearing every box genuinely puts the artist back to being nothing but
  /// the sum of their songs.
  void saveArtistProfile(ArtistProfile profile) {
    if (profile.isEmpty) {
      deleteArtistProfile(profile.key);
      return;
    }
    _db.execute(
      'INSERT INTO artist_profiles (key, name, biography, source, source_url, '
      'image_path, image_credit, image_licence, image_source_url, '
      'manual_fields, fetched_at, edited_at) '
      'VALUES (?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(key) DO UPDATE SET '
      'name = excluded.name, biography = excluded.biography, '
      'source = excluded.source, source_url = excluded.source_url, '
      'image_path = excluded.image_path, '
      'image_credit = excluded.image_credit, '
      'image_licence = excluded.image_licence, '
      'image_source_url = excluded.image_source_url, '
      'manual_fields = excluded.manual_fields, '
      'fetched_at = excluded.fetched_at, edited_at = excluded.edited_at',
      [
        profile.key,
        profile.name,
        profile.biography,
        profile.source ?? ArtistProfileSource.manual,
        profile.sourceUrl,
        profile.imagePath,
        profile.imageCredit,
        profile.imageLicence,
        profile.imageSourceUrl,
        profile.manualFieldsColumn,
        profile.fetchedAt?.millisecondsSinceEpoch,
        profile.editedAt.millisecondsSinceEpoch,
      ],
    );
  }

  void saveArtistProfiles(Iterable<ArtistProfile> profiles) {
    if (profiles.isEmpty) return;
    try {
      _db.execute('BEGIN');
      for (final profile in profiles) {
        saveArtistProfile(profile);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Puts an artist back to being nothing but their songs.
  void deleteArtistProfile(String key) => _db.execute(
        'DELETE FROM artist_profiles WHERE key = ?',
        [key.trim().toLowerCase()],
      );

  void deleteArtistProfiles(Iterable<String> keys) {
    if (keys.isEmpty) return;
    final statement = _db.prepare('DELETE FROM artist_profiles WHERE key = ?');
    try {
      _db.execute('BEGIN');
      for (final key in keys) {
        statement.execute([key.trim().toLowerCase()]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      statement.close();
    }
  }

  void updateArtworkPath(String id, String? artworkPath) => _db.execute(
        'UPDATE tracks SET artwork_path = ? WHERE id = ?',
        [artworkPath, id],
      );

  void markPlayed(String id, DateTime when) => _db.execute(
        'UPDATE tracks SET last_played = ?, play_count = play_count + 1 WHERE id = ?',
        [when.millisecondsSinceEpoch, id],
      );

  int trackCount() =>
      _db.select('SELECT COUNT(*) AS c FROM tracks').first['c'] as int;

  // -------------------------------------------------------------- settings

  String? getSetting(String key) {
    final rows = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void setSetting(String key, String value) => _db.execute(
        'INSERT INTO settings (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [key, value],
      );

  void deleteSetting(String key) =>
      _db.execute('DELETE FROM settings WHERE key = ?', [key]);

  int getIntSetting(String key, {int fallback = 0}) =>
      int.tryParse(getSetting(key) ?? '') ?? fallback;

  void setIntSetting(String key, int value) => setSetting(key, '$value');

  bool getBoolSetting(String key, {bool fallback = false}) {
    final raw = getSetting(key);
    if (raw == null) return fallback;
    return raw == 'true';
  }

  void setBoolSetting(String key, bool value) => setSetting(key, '$value');

  // --------------------------------------------------------------- devices

  List<PairedDevice> devices() => _db
      .select('SELECT * FROM devices ORDER BY paired_at DESC')
      .map(_rowToDevice)
      .toList();

  PairedDevice? deviceById(String id) {
    final rows = _db.select('SELECT * FROM devices WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToDevice(rows.first);
  }

  PairedDevice? deviceByToken(String token) {
    final rows = _db.select('SELECT * FROM devices WHERE token = ?', [token]);
    return rows.isEmpty ? null : _rowToDevice(rows.first);
  }

  void upsertDevice(PairedDevice device) => _db.execute(
        'INSERT INTO devices (id, name, token, host, port, paired_at, last_seen) '
        'VALUES (?,?,?,?,?,?,?) '
        'ON CONFLICT(id) DO UPDATE SET name = excluded.name, token = excluded.token, '
        'host = excluded.host, port = excluded.port, last_seen = excluded.last_seen',
        [
          device.id,
          device.name,
          device.token,
          device.host,
          device.port,
          device.pairedAt.millisecondsSinceEpoch,
          device.lastSeen?.millisecondsSinceEpoch,
        ],
      );

  void deleteDevice(String id) =>
      _db.execute('DELETE FROM devices WHERE id = ?', [id]);

  // --------------------------------------------------------------- mapping

  /// The corrected value when there is one, otherwise what the file says.
  ///
  /// A row read without the join has no `edit_*` columns at all, so the lookup
  /// is guarded rather than assumed — that keeps ad-hoc queries working instead
  /// of throwing on a missing column.
  static Object? _override(Row row, String column) {
    try {
      return row[column];
    } catch (_) {
      return null;
    }
  }

  Track _rowToTrack(Row row) => Track(
        id: row['id'] as String,
        hash: row['hash'] as String,
        title: (_override(row, 'edit_title') as String?) ?? row['title'] as String,
        artist:
            (_override(row, 'edit_artist') as String?) ?? row['artist'] as String,
        albumArtist: (_override(row, 'edit_album_artist') as String?) ??
            row['album_artist'] as String,
        album:
            (_override(row, 'edit_album') as String?) ?? row['album'] as String,
        trackNumber: (_override(row, 'edit_track_number') as int?) ??
            row['track_number'] as int?,
        discNumber: (_override(row, 'edit_disc_number') as int?) ??
            row['disc_number'] as int?,
        year: (_override(row, 'edit_year') as int?) ?? row['year'] as int?,
        genre: (_override(row, 'edit_genre') as String?) ?? row['genre'] as String?,
        duration: Duration(milliseconds: row['duration_ms'] as int),
        format: row['format'] as String,
        fileSize: row['file_size'] as int,
        sourcePath: row['source_path'] as String?,
        localPath: row['local_path'] as String?,
        artworkPath: (_override(row, 'edit_artwork_path') as String?) ??
            row['artwork_path'] as String?,
        dateAdded: DateTime.fromMillisecondsSinceEpoch(row['date_added'] as int),
        lastModified:
            DateTime.fromMillisecondsSinceEpoch(row['last_modified'] as int),
        syncState: SyncState.fromName(row['sync_state'] as String?),
        lastPlayed: row['last_played'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['last_played'] as int),
        playCount: row['play_count'] as int,
        spec: AudioSpec(
          codec: AudioCodec.fromName(row['codec'] as String?),
          sampleRate: row['sample_rate'] as int?,
          bitDepth: row['bit_depth'] as int?,
          bitrate: row['bitrate'] as int?,
          channels: row['channels'] as int?,
        ),
        localSpec: row['local_codec'] == null
            ? null
            : AudioSpec(
                codec: AudioCodec.fromName(row['local_codec'] as String?),
                sampleRate: row['local_sample_rate'] as int?,
                bitDepth: row['local_bit_depth'] as int?,
                bitrate: row['local_bitrate'] as int?,
                channels: row['local_channels'] as int?,
              ),
        localProfile: row['local_profile'] as String?,
        localSize: row['local_size'] as int?,
        // The overlay row's mere existence is the answer, so a query that
        // didn't join it reads as "not liked" rather than throwing — same
        // guard, and same reasoning, as the corrections above.
        likedAt: switch (_override(row, 'liked_at')) {
          final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
          _ => null,
        },
      );

  PairedDevice _rowToDevice(Row row) => PairedDevice(
        id: row['id'] as String,
        name: row['name'] as String,
        token: row['token'] as String,
        host: row['host'] as String?,
        port: row['port'] as int?,
        pairedAt: DateTime.fromMillisecondsSinceEpoch(row['paired_at'] as int),
        lastSeen: row['last_seen'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['last_seen'] as int),
      );
}

/// What the database already knows about a file on disk.
class ScannedFileState {
  const ScannedFileState({
    required this.id,
    required this.size,
    required this.modifiedMs,
    required this.hash,
    this.hasSpec = true,
  });

  final String id;
  final int size;
  final int modifiedMs;
  final String hash;

  /// False for rows indexed before quality data was recorded. Those files get
  /// re-read even though they haven't changed, so an existing library fills in
  /// its own numbers on the next scan rather than waiting for a full rebuild.
  final bool hasSpec;

  /// True when the file on disk looks byte-identical to the indexed copy, so
  /// the (expensive) hash and metadata read can be skipped.
  bool matches(FileStat stat) =>
      stat.size == size &&
      stat.modified.millisecondsSinceEpoch == modifiedMs;
}

/// Setting keys, kept in one place so both roles agree on spelling.
abstract final class SettingKeys {
  static const musicFolder = 'music_folder';
  static const libraryVersion = 'library_version';
  static const deviceId = 'device_id';
  static const deviceName = 'device_name';
  static const serverPort = 'server_port';
  static const autoSync = 'auto_sync';
  static const lastSyncAt = 'last_sync_at';

  /// The queue of an unfinished sync, so closing the app pauses it rather than
  /// losing it. Absent whenever the last run finished.
  static const pendingSyncRun = 'pending_sync_run';

  /// Likes made on this phone that the computer has not been told about.
  /// Absent whenever everything has been delivered.
  static const pendingLikes = 'pending_likes';

  /// Set once the phone has been through the "how should this sync" sheet, so
  /// it is offered on the first pairing and never again unasked.
  static const syncSetupDone = 'sync_setup_done';

  /// Whether this phone is still owed the one-time explanation of how music is
  /// fetched by hand. Written only when someone chooses to pick their own songs
  /// rather than take the whole library, and spent the moment the explanation
  /// reaches the screen — so it is shown exactly once, and never at all to a
  /// phone that asked for everything.
  static const manualDownloadIntro = 'manual_download_intro';
  static const pairedServerId = 'paired_server_id';
  static const shuffle = 'player_shuffle';
  static const repeatMode = 'player_repeat';
  static const recentSearches = 'recent_searches';
  static const checkForUpdates = 'check_for_updates';

  /// Whether the desktop may ask MusicBrainz about an album. Off until asked
  /// for, like every other thing in here that reaches the internet.
  static const metadataLookup = 'metadata_lookup';

  /// Whether the desktop may ask Wikipedia and Wikimedia Commons about an
  /// artist. Deliberately its own switch rather than a second use of
  /// [metadataLookup]: they are different organisations receiving different
  /// words, and agreeing to send an album title to one is not agreeing to send
  /// an artist's name to the other. Off until asked for.
  static const artistLookup = 'artist_lookup';

  // What travels to the phone, and how much of the phone it may occupy.
  static const downloadProfile = 'download_profile';
  static const storageBudgetBytes = 'storage_budget_bytes';
  static const autoFreeSpace = 'auto_free_space';

  // Desktop: how large the encoded-copy cache is allowed to grow, and an
  // encoder to use in place of the one shipped beside the app.
  static const transcodeCacheLimitBytes = 'transcode_cache_limit_bytes';
  static const ffmpegPath = 'ffmpeg_path';

  // Sound. One curve is stored per kind of output, so plugging in headphones
  // brings back the curve last used with headphones.
  static const soundEnabled = 'sound_enabled';
  static const soundAdaptive = 'sound_adaptive';
  static const soundPreset = 'sound_preset';
  static const soundMatchSampleRate = 'sound_match_sample_rate';
  static const soundPauseOnUnplug = 'sound_pause_on_unplug';

  /// Curve for one output kind, e.g. `sound_curve_airPods`.
  ///
  /// Superseded by [soundChainFor], and read only once — when a chain is
  /// restored and finds nothing under its own key, it falls back to this so
  /// that a curve somebody set in an earlier version is still there after the
  /// update rather than quietly back at flat.
  static String soundCurveFor(String outputKind) => 'sound_curve_$outputKind';

  /// The whole chain for one output kind, e.g. `sound_chain_airPods`.
  ///
  /// One key per kind rather than one blob for all of them, so plugging in
  /// headphones reads exactly one short string.
  static String soundChainFor(String outputKind) => 'sound_chain_$outputKind';

  /// Set once the listening test has been finished at least once, so it is
  /// offered on first run and never again unasked.
  static const soundTuned = 'sound_tuned';

  /// Which ground the interface is drawn on: `system`, `light` or `dark`.
  ///
  /// Stored as the enum's name rather than its index, so a person reading this
  /// table sees `light` and not `2`, and so that reordering `ThemeMode` — which
  /// is Flutter's decision to make and not this codebase's — cannot silently
  /// repaint somebody's app.
  static const themeMode = 'theme_mode';

  // Where the interface's one accent colour comes from: the record playing, or
  // a colour somebody chose. The chosen colour is kept even while the artwork
  // accent is running, so switching back and forth doesn't lose it.
  static const accentSource = 'accent_source';
  static const accentColor = 'accent_color';

  const SettingKeys._();
}
