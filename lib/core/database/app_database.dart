import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../audio/audio_quality.dart';
import '../models/device.dart';
import '../models/track.dart';

/// SQLite storage shared by both roles.
///
/// The desktop stores the scanned library (rows carry `source_path`); the phone
/// stores a mirror of that library plus its own download state (`local_path`,
/// `sync_state`). Keeping one table means the library UI is identical on both
/// sides and only the fields that are populated differ.
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  static const _schemaVersion = 2;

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
        channels      INTEGER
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
  }

  void dispose() => _db.close();

  // ---------------------------------------------------------------- tracks

  List<Track> allTracks() =>
      _db.select('SELECT * FROM tracks').map(_rowToTrack).toList();

  Track? trackById(String id) {
    final rows = _db.select('SELECT * FROM tracks WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  Track? trackByHash(String hash) {
    final rows = _db.select('SELECT * FROM tracks WHERE hash = ? LIMIT 1', [hash]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  Track? trackBySourcePath(String path) {
    final rows =
        _db.select('SELECT * FROM tracks WHERE source_path = ? LIMIT 1', [path]);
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
        duration_ms, format, file_size, source_path, local_path, artwork_path,
        date_added, last_modified, sync_state, last_played, play_count,
        codec, sample_rate, bit_depth, bitrate, channels
      ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET
        hash = excluded.hash,
        title = excluded.title,
        artist = excluded.artist,
        album_artist = excluded.album_artist,
        album = excluded.album,
        track_number = excluded.track_number,
        disc_number = excluded.disc_number,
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
        channels = excluded.channels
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
      _db.execute(
        'UPDATE tracks SET sync_state = ?, local_path = NULL WHERE id = ?',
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

  Track _rowToTrack(Row row) => Track(
        id: row['id'] as String,
        hash: row['hash'] as String,
        title: row['title'] as String,
        artist: row['artist'] as String,
        albumArtist: row['album_artist'] as String,
        album: row['album'] as String,
        trackNumber: row['track_number'] as int?,
        discNumber: row['disc_number'] as int?,
        duration: Duration(milliseconds: row['duration_ms'] as int),
        format: row['format'] as String,
        fileSize: row['file_size'] as int,
        sourcePath: row['source_path'] as String?,
        localPath: row['local_path'] as String?,
        artworkPath: row['artwork_path'] as String?,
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
  static const pairedServerId = 'paired_server_id';
  static const shuffle = 'player_shuffle';
  static const repeatMode = 'player_repeat';
  static const recentSearches = 'recent_searches';
  static const checkForUpdates = 'check_for_updates';

  // Sound. One curve is stored per kind of output, so plugging in headphones
  // brings back the curve last used with headphones.
  static const soundEnabled = 'sound_enabled';
  static const soundAdaptive = 'sound_adaptive';
  static const soundPreset = 'sound_preset';
  static const soundMatchSampleRate = 'sound_match_sample_rate';
  static const soundPauseOnUnplug = 'sound_pause_on_unplug';

  /// Curve for one output kind, e.g. `sound_curve_airPods`.
  static String soundCurveFor(String outputKind) => 'sound_curve_$outputKind';

  const SettingKeys._();
}
