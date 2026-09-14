import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../audio/audio_quality.dart';
import '../models/alternate_names.dart';
import '../models/artist_logo.dart';
import '../models/artist_profile.dart';
import '../models/device.dart';
import '../models/installed_plugin.dart';
import '../models/intake.dart';
import '../models/invite.dart';
import '../models/music_library.dart';
import '../models/track.dart';
import '../models/track_edit.dart';

/// SQLite storage shared by both roles.
///
/// The desktop stores the scanned library (rows carry `source_path`); the phone
/// stores a mirror of that library plus its own download state (`local_path`,
/// `sync_state`). Keeping one table means the library UI is identical on both
/// sides and only the fields that are populated differ.
class AppDatabase {
  AppDatabase._(this._db, {this.path});

  final Database _db;

  /// The file this database was opened from, or null for the in-memory
  /// database tests use.
  ///
  /// Kept so [loadLibrarySnapshot] can hand a background isolate somewhere to
  /// open its own connection — a `Database` handle from `package:sqlite3` is
  /// tied to the isolate that opened it and cannot be sent across, but WAL
  /// mode (turned on below) lets a second connection to the same file read
  /// whatever the first has committed.
  final String? path;

  static const _schemaVersion = 25;

  static AppDatabase open(String path) {
    final db = sqlite3.open(path);
    db
      ..execute('PRAGMA journal_mode = WAL')
      ..execute('PRAGMA foreign_keys = ON')
      ..execute('PRAGMA synchronous = NORMAL');
    final database = AppDatabase._(db, path: path);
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
    final current =
        _db.select('PRAGMA user_version').first['user_version'] as int;
    if (current > _schemaVersion) return;
    if (current == _schemaVersion) {
      _reconcileCurrentSchema();
      return;
    }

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
        is_video          INTEGER NOT NULL DEFAULT 0,
        can_seed_radio    INTEGER NOT NULL DEFAULT 0,
        alternates        TEXT
      )
    ''');
    _db
      ..execute('CREATE INDEX IF NOT EXISTS idx_tracks_hash ON tracks(hash)')
      ..execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_source ON tracks(source_path)',
      )
      ..execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album_artist, album)',
      )
      ..execute('''
        CREATE TABLE IF NOT EXISTS settings (
          key   TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''')
      ..execute(_createDevicesTable)
      ..execute(_createRemoteComputersTable)
      ..execute(_createEditsTable)
      ..execute(_createArtistProfilesTable)
      ..execute(_createLikesTable)
      ..execute(_createIntakeBatchesTable)
      ..execute(_createIntakeFilesTable)
      ..execute(_createIntakeFilesIndex)
      ..execute(_createIntakeSourceIndex)
      ..execute(_createInvitesTable)
      ..execute(_createInvitesShortCodeIndex)
      ..execute(_createPluginsTable)
      ..execute(_createLyricsCacheTable)
      ..execute(_createArtistLogosTable)
      ..execute('PRAGMA user_version = $_schemaVersion');
  }

  /// Puts back anything the newest version's steps add, on a database that
  /// already claims to be at that version.
  ///
  /// The version number is a claim about which steps have run, and a claim is
  /// all it is. Two feature branches that both stopped at version 23 is how
  /// that claim comes apart in practice: a library carried between them
  /// arrives stamped 23, having run one branch's step and never the other's,
  /// and [_migrate]'s fast path — correctly, on its own terms — reads that as
  /// nothing left to do. The next statement naming the missing column throws,
  /// and every read of the table it is on goes with it.
  ///
  /// Only the newest version's additions, and only the additive ones. Nothing
  /// here may delete, rewrite or backfill a row: this runs on every open of
  /// an up-to-date database, so anything that is not a no-op the second time
  /// belongs in [_upgrade], where it runs once. Every statement below is
  /// already guarded — the tables by `IF NOT EXISTS`, the columns by
  /// [_addColumns] — which is what makes it safe to run on the overwhelmingly
  /// common case of a database with nothing at all wrong with it.
  ///
  /// Has to be re-pointed when [_schemaVersion] moves: it mirrors the last
  /// version's steps, not a general repair.
  void _reconcileCurrentSchema() {
    // Ahead of the column checks below, and not only for the tables' own
    // sake: `_addColumns` inspects these, and `PRAGMA table_info` on a table
    // that does not exist answers with an empty result rather than an error,
    // which would read as "the column is missing" on a table that cannot have
    // one.
    _db
      ..execute(_createLyricsCacheTable)
      ..execute(_createArtistLogosTable)
      ..execute(_createDevicesTable)
      ..execute(_createRemoteComputersTable);

    // Version 22.
    _addColumns('tracks', const ['can_seed_radio INTEGER NOT NULL DEFAULT 0']);
    _addColumns('lyrics_cache', const ['word_lyrics TEXT']);
    // Version 23.
    _addColumns('artist_logos', const [
      'logo_bg_color TEXT',
      'logo_source TEXT',
    ]);
    // Version 24.
    _addColumns('devices', const ['platform TEXT']);
    // Version 25.
    _addColumns('remote_computers', const [
      "scheme TEXT NOT NULL DEFAULT 'http'",
    ]);
  }

  /// Adds each of [columns] to [table], skipping any that is already there.
  ///
  /// Each entry is a column definition as `ALTER TABLE ... ADD COLUMN` wants
  /// it — `'name TYPE ...'` — with the name read back off the front, so the
  /// check and the statement can never describe two different columns.
  ///
  /// One at a time rather than in a batch, for the reason spelled out at
  /// version 8: SQLite's `ADD COLUMN` has no `IF NOT EXISTS` and throws
  /// rather than shrugging, and a migration must be able to run against a
  /// database that already has some of what it is adding.
  void _addColumns(String table, List<String> columns) {
    for (final column in columns) {
      final name = column.split(' ').first;
      if (_hasColumn(table, name)) continue;
      _db.execute('ALTER TABLE $table ADD COLUMN $column');
    }
  }

  /// Whether [table] already carries [column].
  ///
  /// The check a migration makes before adding one, since SQLite's
  /// `ADD COLUMN` has no `IF NOT EXISTS` and throws rather than shrugging.
  bool _hasColumn(String table, String column) => _db
      .select('PRAGMA table_info($table)')
      .any((row) => row['name'] == column);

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

    if (from < 7) {
      // The intake journal. Nothing existing needs backfilling: a library that
      // predates this arrived one folder at a time through the folder picker,
      // which moved nothing and therefore has nothing to account for.
      _db
        ..execute(_createIntakeBatchesTable)
        ..execute(_createIntakeFilesTable)
        ..execute(_createIntakeFilesIndex)
        ..execute(_createIntakeSourceIndex);
    }

    if (from < 8) {
      // Whose music this is, once a phone can be paired with more than one
      // computer at a time.
      //
      // Asked for rather than assumed. `ALTER TABLE ... ADD COLUMN` has no
      // `IF NOT EXISTS`, and this method is not run inside a transaction — so a
      // process killed between the alter and the `PRAGMA user_version` that
      // follows it comes back to a database holding the column and still
      // claiming to be at version 7. Without the check that phone would fail to
      // open its own library, permanently, with a duplicate-column error.
      if (!_hasColumn('tracks', 'origin_device_id')) {
        _db.execute('ALTER TABLE tracks ADD COLUMN origin_device_id TEXT');
      }

      // Every row an upgrading phone already holds came from the one computer
      // it was allowed to have, so that is what they are stamped with. Doing it
      // here rather than waiting for the next sync matters: until a row knows
      // where it came from it reads as belonging to no device, which is the
      // same shape as "the computer this was on has been forgotten" — so an
      // upgrade would have shown a library of songs claiming to be unreachable
      // until somebody happened to run a sync.
      //
      // The subselect is empty on the desktop, which has no paired server of
      // its own, and the update then sets NULL over NULL and changes nothing.
      // That is the right answer there: the computer owns its files outright.
      _db.execute(
        "UPDATE tracks SET origin_device_id = "
        "(SELECT value FROM settings WHERE key = 'paired_server_id') "
        'WHERE origin_device_id IS NULL',
      );
    }

    if (from < 9) {
      // A paired device stops being "the computer" and becomes a library: one
      // authorised source among several, which may belong to somebody else and
      // may not permit everything.
      //
      // Every default here is chosen to describe what the app already does
      // rather than what it is about to be able to do. A pairing that existed
      // before this migration was, by definition, this person's own computer
      // serving its whole library to anybody holding a valid token, forever —
      // so `myComputer`, both permissions on, and no expiry are not neutral
      // guesses, they are the truth about those rows. Anything stricter would
      // take away downloads that worked before the update.
      //
      // Guarded one column at a time for the reason spelled out at version 8:
      // this runs outside a transaction, so a process killed midway comes back
      // to a database holding some of these columns and still claiming to be
      // at 8.
      for (final column in const [
        "kind TEXT NOT NULL DEFAULT 'myComputer'",
        'allow_streaming INTEGER NOT NULL DEFAULT 1',
        'allow_download INTEGER NOT NULL DEFAULT 1',
        'access_expires_at INTEGER',
        'track_count INTEGER NOT NULL DEFAULT 0',
      ]) {
        final name = column.split(' ').first;
        if (!_hasColumn('devices', name)) {
          _db.execute('ALTER TABLE devices ADD COLUMN $column');
        }
      }

      // What each library holds, taken from the mirror this phone already has.
      // Without it every connected computer would read "0 songs" in Explore
      // until its next sync finished, which is the one screen whose whole job
      // is to say how much music is within reach.
      _db.execute(
        'UPDATE devices SET track_count = ('
        '  SELECT COUNT(*) FROM tracks WHERE tracks.origin_device_id = devices.id'
        ') WHERE track_count = 0',
      );
    }

    if (from < 10) {
      // Whether a library is currently being listed at all.
      //
      // Nothing existing is hidden, which is the only defensible default: a
      // phone that came back from an update with one of its libraries missing
      // from every list would look like it had lost a pairing rather than like
      // it had gained a switch.
      if (!_hasColumn('devices', 'hidden')) {
        _db.execute(
          'ALTER TABLE devices ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0',
        );
      }
    }

    if (from < 11) {
      // Invites: a library can now be handed to somebody who isn't in the
      // room. A new table beside `devices` rather than columns on it, because
      // an invite and a pairing are different lifetimes on the same terms —
      // one is redeemable, the other is redeemed, and a computer upgrading
      // from before this existed has issued none of either.
      _db
        ..execute(_createInvitesTable)
        ..execute(_createInvitesShortCodeIndex);
    }

    if (from < 12) {
      // Plugin management: what has been imported, and whether it is
      // switched on. A dedicated table rather than a `settings` blob, same
      // reasoning as `devices` — this is a list of records, not one value.
      _db.execute(_createPluginsTable);
    }

    if (from < 13) {
      // What a plugin calls this item, for the rows a plugin supplied.
      //
      // Guarded the same way `origin_device_id` is, and for the same reason
      // spelled out there: `ADD COLUMN` has no `IF NOT EXISTS`, and this method
      // does not run in a transaction, so a process killed between the alter
      // and the `PRAGMA user_version` that follows it would otherwise come back
      // to a database that has the column and still claims to be at version 12.
      if (!_hasColumn('tracks', 'media_id')) {
        _db.execute('ALTER TABLE tracks ADD COLUMN media_id TEXT');
      }
    }

    if (from < 14) {
      // Which release a song belongs to, as its source names it, and whether
      // that source marks it explicit.
      //
      // Both default to "nothing claimed", and both read correctly that way on
      // every row already here. A null `album_id` means the release is worked
      // out from the artist and title exactly as it always was — see
      // `Track.albumKey` — so a library that predates this groups after the
      // upgrade precisely as it did before it. `explicit` defaults to 0, which
      // is the absence of a claim rather than an assertion that a song is
      // clean: nothing in a file's tags says this reliably, and no scanned
      // track has ever been asked.
      //
      // Guarded one at a time, for the reason spelled out at version 8.
      for (final column in const [
        'album_id TEXT',
        'explicit INTEGER NOT NULL DEFAULT 0',
      ]) {
        final name = column.split(' ').first;
        if (!_hasColumn('tracks', name)) {
          _db.execute('ALTER TABLE tracks ADD COLUMN $column');
        }
      }
    }

    if (from < 15) {
      // Whether a song came out of a service's music catalogue or out of its
      // uploads.
      //
      // Defaults to 0 — a recording, nothing further claimed — which is the
      // right reading for every row already here. A file in a music folder is
      // not "not a video"; nothing ever asked it, and the column is only ever
      // set by a source that draws the distinction itself.
      //
      // Guarded for the reason spelled out at version 8.
      if (!_hasColumn('tracks', 'is_video')) {
        _db.execute(
          'ALTER TABLE tracks ADD COLUMN is_video INTEGER NOT NULL DEFAULT 0',
        );
      }
    }

    if (from < 16) {
      // The primary credited artist's own id, as the source names it — see
      // `Track.artistMediaId`.
      //
      // Null on every row already here, which is the right reading for all
      // of them: nothing has ever asked a scanned file for this, and a
      // plugin row filed before this column existed genuinely never carried
      // one. It fills in the next time that row is upserted from a fresh
      // `SwayveTrack` — a search, a browse, an album opened — the same way
      // `album_id` already does.
      //
      // Guarded for the reason spelled out at version 8.
      if (!_hasColumn('tracks', 'artist_media_id')) {
        _db.execute('ALTER TABLE tracks ADD COLUMN artist_media_id TEXT');
      }
    }

    if (from < 17) {
      // Where a person can view a plugin song on the service that published
      // it — see `Track.sourceUrl`.
      //
      // Null on every row already here, for the same reason `artist_media_id`
      // is at version 16: nothing has ever asked a plugin for this before,
      // and it fills in the next time that row is upserted from a fresh
      // `SwayveTrack`.
      //
      // Guarded for the reason spelled out at version 8.
      if (!_hasColumn('tracks', 'source_url')) {
        _db.execute('ALTER TABLE tracks ADD COLUMN source_url TEXT');
      }
    }

    if (from < 18) {
      // What actually happened when a song was played, beyond the fact that it
      // started — see `Track.skipCount`, `Track.completedCount` and
      // `Track.lastPosition`.
      //
      // Zero and null on every row already here, and nothing is backfilled from
      // `play_count`. There is no honest way to split a history of plays into
      // songs that were finished and songs that were left after four seconds,
      // and inventing a split would be worse than starting empty: these figures
      // exist to decide what to put in front of somebody, so a guess here is a
      // shelf of recommendations built on a fiction. An empty count reads as
      // "nothing observed yet", which is exactly true.
      //
      // Beside `play_count` rather than in a journal table of their own. What
      // is wanted is the running total per song, not the history that produced
      // it, and a table of one row per skip would be a table that grows without
      // limit to answer a question three integers already answer.
      //
      // Guarded one at a time, for the reason spelled out at version 8.
      for (final column in const [
        'skip_count INTEGER NOT NULL DEFAULT 0',
        'completed_count INTEGER NOT NULL DEFAULT 0',
        'last_position_ms INTEGER',
      ]) {
        final name = column.split(' ').first;
        if (!_hasColumn('tracks', name)) {
          _db.execute('ALTER TABLE tracks ADD COLUMN $column');
        }
      }
    }

    if (from < 19) {
      // The other names a song goes by — romanized, translated, and whatever
      // aliases a source published. See `AlternateNames`, which explains at
      // length why this is one JSON blob rather than eight columns; the short
      // version is that nothing filters in SQL on a romanized album name, so
      // the columns would buy nothing and cost a migration every time a source
      // turns out to publish a ninth kind of name.
      //
      // Null on every row already here, and nothing is backfilled. A
      // romanization this app has not computed is absent rather than guessed —
      // the same rule the model itself is written to — and every English-titled
      // library, which is most of them, stays null forever and stores nothing.
      // Rows fill in as the transliterator and the translation service reach
      // them, and as plugins re-file songs with names their service published.
      //
      // Guarded, and written as a one-element loop matching the shape used at
      // 9, 14 and 18, for the reason spelled out at version 8: this runs
      // outside a transaction, so a process killed between the alter and the
      // `PRAGMA user_version` that follows it comes back to a database that
      // holds the column and still claims to be at 18.
      for (final column in const ['alternates TEXT']) {
        final name = column.split(' ').first;
        if (!_hasColumn('tracks', name)) {
          _db.execute('ALTER TABLE tracks ADD COLUMN $column');
        }
      }
    }

    if (from < 20) {
      // A cache of what was learned the last time this song's lyrics were
      // looked up — see `_createLyricsCacheTable`. A new table beside the
      // others, for the same reason `artist_profiles` is one: there is
      // nowhere on `tracks` this could live that a rescan wouldn't erase, and
      // lyrics are a property of the *song*, not of any one file naming it.
      _db.execute(_createLyricsCacheTable);
    }

    if (from < 21) {
      // A cache of what was learned the last time an artist's wordmark was
      // looked up — see `_createArtistLogosTable`, which explains at length
      // why this is not four columns on `artist_profiles`. The short version
      // is that `artist_profiles` is mirrored from the computer and would
      // overwrite a phone's own answer on the next sync.
      //
      // Nothing is backfilled and nothing needs to be: an empty table reads
      // as "nobody has looked yet", which is exactly true of every artist in
      // every library that predates this.
      _db.execute(_createArtistLogosTable);
    }

    if (from < 22) {
      // Two facts a plugin can now state that nothing could ask about before:
      // whether a row can seed a station, and the word-level timing of a
      // lyric.
      //
      // `can_seed_radio` defaults to 0, which is the SDK's own default and
      // the only reading that cannot mislead: a row nothing has asked about
      // is a row the "Start radio" affordance stays disabled on, rather than
      // one that offers a station and fails when tapped. Every scanned file
      // and every row filed before this stays 0 forever, which is true — a
      // song in a music folder has no service behind it to generate anything.
      //
      // `word_lyrics` is null on every cached lyric already here, which reads
      // as "nobody published word timing for this", and that is exactly what
      // was known: the only two sources that had ever answered were LRCLIB
      // and Genius, and neither carries it.
      //
      // Guarded one at a time, for the reason spelled out at version 8.
      _addColumns('tracks', const [
        'can_seed_radio INTEGER NOT NULL DEFAULT 0',
      ]);
      _addColumns('lyrics_cache', const ['word_lyrics TEXT']);
    }

    if (from < 23) {
      // A wordmark can now come from more than one place, and one of those
      // places publishes the colour the mark was drawn to sit on.
      //
      // `logo_source` is not decoration: it is what makes the negative rows
      // below safe to keep in future. A row saying "no wordmark" is only ever
      // true of the sources that were actually asked, and recording which
      // those were is what lets a later source be added without discarding
      // everything again.
      //
      // Guarded one at a time, for the reason spelled out at version 8.
      _addColumns('artist_logos', const [
        'logo_bg_color TEXT',
        'logo_source TEXT',
      ]);

      // The negative rows have to go, exactly once.
      //
      // Every one of them means "TheAudioDB had nothing", because TheAudioDB
      // was the only source there was. Apple Music is now asked first and its
      // coverage is close to complementary — the pop catalogue it answers for
      // is largely the one TheAudioDB does not — so leaving these in place
      // would permanently hide the new source from precisely the artists it
      // was added for.
      //
      // Only the negatives. A row that found a wordmark keeps it: the file is
      // already on this disk, it is still the artist's mark, and re-fetching
      // it would be a network round-trip to arrive at the same picture.
      _db.execute(
        "DELETE FROM artist_logos WHERE logo_url IS NULL OR trim(logo_url) = ''",
      );
    }

    if (from < 24) {
      // A computer can now be a client of somebody else's library as well as
      // a host of its own, and the two directions of one pairing can no
      // longer share a single `PRIMARY KEY(id)` row — see
      // `_createRemoteComputersTable` for the full reasoning. Nothing is
      // moved out of `devices`: every existing row there is, and remains,
      // whichever direction it always was — a phone's own record of a
      // computer it pairs with, or a computer's own record of a phone that
      // paired with it — and this simply gives the new, opposite direction
      // somewhere of its own to live.
      _db.execute(_createRemoteComputersTable);

      // Guards against a database old enough, or synthetic enough, to
      // predate `devices` entirely — every real one since version 1 already
      // has it, but `ADD COLUMN` on a table that does not exist throws
      // rather than telling `_hasColumn` no, so this has to run before the
      // column check below can be trusted.
      _db.execute(_createDevicesTable);

      // Lets the host side of a pairing label its peers by OS (Mac, Windows,
      // Linux, iPhone, Android) instead of guessing from nothing but a name.
      // Null on every row here already — nobody before this asked a pairing
      // partner what it was running — which reads as "unknown", exactly as
      // true of all of them.
      _addColumns('devices', const ['platform TEXT']);
    }

    if (from < 25) {
      // A computer connecting out to another one can now be told the address
      // it was given was reached over an off-Wi‑Fi relay rather than the LAN
      // — see [PairedDevice.scheme]. `devices`, the inbound table, never
      // dials back out and has no use for this; only `remote_computers`
      // does. Every existing row here was paired over the LAN, which is
      // exactly what the default says.
      _db.execute(_createRemoteComputersTable);
      _addColumns('remote_computers', const [
        "scheme TEXT NOT NULL DEFAULT 'http'",
      ]);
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

  /// What was learned the last time this song's lyrics were looked up.
  ///
  /// Keyed by `cache_key` — a normalized `"artist|title"` string built by
  /// `LyricsService`, deliberately neither [Track.hash] nor [Track.id].
  /// A hash is per-audio-file-bytes and would miss a cache hit across a
  /// re-rip or a plugin-streamed copy of the same recording; an id is
  /// per-device row identity. Lyrics are a property of the *song*, and the
  /// key follows that rather than either device-local identity.
  ///
  /// `synced_lyrics` and `annotations` are JSON-encoded blobs rather than a
  /// column each, for the same reason `tracks.alternates` is one blob:
  /// nothing here is ever filtered on in SQL, so extra columns would buy
  /// nothing and cost a migration every time the shape of an annotation
  /// changes.
  static const _createLyricsCacheTable = '''
    CREATE TABLE IF NOT EXISTS lyrics_cache (
      cache_key         TEXT PRIMARY KEY,
      genius_song_id    TEXT,
      genius_url        TEXT,
      match_tier        TEXT,
      match_confidence  INTEGER,
      plain_lyrics      TEXT,
      synced_lyrics     TEXT,
      word_lyrics       TEXT,
      annotations       TEXT,
      lyrics_source     TEXT,
      explicit_content  INTEGER NOT NULL DEFAULT 0,
      fetched_at        INTEGER NOT NULL
    )
  ''';

  /// What was learned the last time an artist's wordmark was looked up.
  ///
  /// A table of its own rather than four more columns on `artist_profiles`,
  /// and the reason is that the two are owned by different machines.
  /// `artist_profiles` is authored on the computer and *mirrored* onto a
  /// phone: `SyncEngine._syncArtistProfiles` overwrites every row it is told
  /// about and prunes the ones it is not, because "the phone is a reader
  /// here, never an author". A wordmark is the opposite — it is resolved by
  /// whichever device happened to open the artist's page, cached against a
  /// file that only that device holds, and would be wiped by the next sync if
  /// it lived over there. Keeping it apart also keeps a logo-only artist from
  /// being written into a table whose `saveArtistProfile` deletes anything
  /// [ArtistProfile.isEmpty], which a row holding nothing but a logo is.
  ///
  /// Keyed by the normalised artist name, the same key `artist_profiles` and
  /// the groupings use — see [_createArtistProfilesTable] for why that key
  /// and not a track id.
  ///
  /// A row with a null `logo_url` is the negative answer, stored on purpose.
  /// Most artists have no wordmark published anywhere, and without somewhere
  /// to record that, every one of them would go back out to the network on
  /// every single visit to their page. See [ArtistLogo].
  static const _createArtistLogosTable = '''
    CREATE TABLE IF NOT EXISTS artist_logos (
      key           TEXT PRIMARY KEY,
      mbid          TEXT,
      logo_url      TEXT,
      logo_path     TEXT,
      logo_bg_color TEXT,
      logo_source   TEXT,
      checked_at    INTEGER NOT NULL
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

  /// One run of bringing music into the sandbox.
  ///
  /// The fourth table in this file that deliberately sits outside `tracks`,
  /// and the first one that is not about surviving a rescan. This one is a
  /// record of *work done to somebody's files*, which outlives the library
  /// entirely: the tracks it produced can be re-indexed, rebuilt, or thrown
  /// away completely, and it would still be true that four thousand files were
  /// moved off a D: drive one afternoon and that somebody may want them back.
  ///
  /// [roots] is stored rather than derived. Given a few thousand destination
  /// paths you can always compute a common ancestor, and it is routinely the
  /// wrong answer — three places on three drives share no ancestor but `\`,
  /// and one place plus one stray file share the place's parent. What the
  /// person ticked is a fact, and facts are cheaper to store than to infer.
  static const _createIntakeBatchesTable = '''
    CREATE TABLE IF NOT EXISTS intake_batches (
      id          TEXT PRIMARY KEY,
      mode        TEXT NOT NULL,
      state       TEXT NOT NULL,
      roots       TEXT NOT NULL,
      started_at  INTEGER NOT NULL,
      finished_at INTEGER
    )
  ''';

  /// One file's journey, and the row that makes undo possible.
  ///
  /// `source_path` is the whole point. After a successful move it names a
  /// place on disk where nothing is any more, and it is the only surviving
  /// evidence of where that file used to live — the filesystem has forgotten,
  /// and the person certainly has.
  ///
  /// Rows are written *before* the file is touched, with `outcome = pending`,
  /// and updated once it settles. Written afterwards they would be an
  /// optimistic log: a run killed mid-copy would leave a file half in two
  /// places with nothing recording the attempt. Written first, the worst case
  /// on the next launch is a row claiming a move that may not have happened,
  /// which is checkable against the disk — and checking is always possible,
  /// where remembering is not.
  ///
  /// The rows outlive the batch on purpose. They are what "Undo" reverses,
  /// what an interrupted run resumes from, and what lets the sandbox answer
  /// "where did this song come from?" long after the transfer.
  static const _createIntakeFilesTable = '''
    CREATE TABLE IF NOT EXISTS intake_files (
      id          INTEGER PRIMARY KEY AUTOINCREMENT,
      batch       TEXT NOT NULL,
      source_path TEXT NOT NULL,
      dest_path   TEXT,
      hash        TEXT,
      size        INTEGER NOT NULL DEFAULT 0,
      mode        TEXT NOT NULL,
      outcome     TEXT NOT NULL,
      detail      TEXT,
      at          INTEGER NOT NULL
    )
  ''';

  static const _createIntakeFilesIndex =
      'CREATE INDEX IF NOT EXISTS idx_intake_batch ON intake_files(batch)';

  /// Answers "has this file already been brought in?" without a table scan.
  ///
  /// Asked once per candidate file on every intake, which on somebody
  /// re-running a sweep over the same drives is thousands of lookups against
  /// a table holding every file ever taken in.
  static const _createIntakeSourceIndex =
      'CREATE INDEX IF NOT EXISTS idx_intake_source '
      'ON intake_files(source_path)';

  /// A revocable way into this library, made to leave the room.
  ///
  /// `expires_at` is how long the invite itself stays redeemable; the grant's
  /// own `access_expires_at` is how long what it hands out lasts once
  /// redeemed — two different clocks, kept as two different columns for the
  /// same reason [devices] keeps a grant beside a pairing rather than folding
  /// the two together.
  static const _createInvitesTable = '''
    CREATE TABLE IF NOT EXISTS invites (
      id                TEXT PRIMARY KEY,
      short_code        TEXT NOT NULL,
      label             TEXT,
      created_at        INTEGER NOT NULL,
      expires_at        INTEGER,
      max_redemptions   INTEGER,
      redemption_count  INTEGER NOT NULL DEFAULT 0,
      revoked           INTEGER NOT NULL DEFAULT 0,
      allow_streaming   INTEGER NOT NULL DEFAULT 1,
      allow_download    INTEGER NOT NULL DEFAULT 1,
      access_expires_at INTEGER
    )
  ''';

  /// What "Enter Code" looks an invite up by — the one thing about an invite
  /// a person ever types.
  static const _createInvitesShortCodeIndex =
      'CREATE INDEX IF NOT EXISTS idx_invites_short_code '
      'ON invites(short_code)';

  /// What has been imported, and whether it is switched on.
  ///
  /// `manifest_json` carries the whole parsed `plugin.json` verbatim, so the
  /// settings screen can show capabilities and permissions without re-opening
  /// the bundle it came from.
  static const _createPluginsTable = '''
    CREATE TABLE IF NOT EXISTS plugins (
      id            TEXT PRIMARY KEY,
      name          TEXT NOT NULL,
      version       TEXT NOT NULL,
      manifest_json TEXT NOT NULL,
      enabled       INTEGER NOT NULL,
      installed_at  INTEGER NOT NULL
    )
  ''';

  /// A computer or phone that has paired in to this device's own library.
  ///
  /// Pulled out into its own constant, rather than left inline in the
  /// fresh-database path, so an upgrading database can recreate it too:
  /// a database old enough to predate this table entirely (see
  /// [_upgrade]'s `from < 24` step) needs the exact same definition, not a
  /// second, drifting copy of it.
  static const _createDevicesTable = '''
    CREATE TABLE IF NOT EXISTS devices (
      id                TEXT PRIMARY KEY,
      name              TEXT NOT NULL,
      token             TEXT NOT NULL,
      host              TEXT,
      port              INTEGER,
      paired_at         INTEGER NOT NULL,
      last_seen         INTEGER,
      kind              TEXT NOT NULL DEFAULT 'myComputer',
      allow_streaming   INTEGER NOT NULL DEFAULT 1,
      allow_download    INTEGER NOT NULL DEFAULT 1,
      access_expires_at INTEGER,
      track_count       INTEGER NOT NULL DEFAULT 0,
      hidden            INTEGER NOT NULL DEFAULT 0,
      platform          TEXT
    )
  ''';

  /// A computer this device has connected out to, as a client.
  ///
  /// The outbound twin of `devices`. `devices` means "who paired in to me" on
  /// a computer that hosts a library and "who I paired with" on a phone —
  /// which never collided, because a process was always exactly one of
  /// those. Now that a desktop can host its own library **and** connect out
  /// to somebody else's at the same time, the same peer id can need both an
  /// inbound row (their token to me, in `devices`) and an outbound row (my
  /// token to them, here) simultaneously — more than one `PRIMARY KEY(id)`
  /// table can hold.
  ///
  /// Same column shape as `devices`, plus `platform`: what kind of machine
  /// this is, for the icon a connected-computers list draws.
  static const _createRemoteComputersTable = '''
    CREATE TABLE IF NOT EXISTS remote_computers (
      id                TEXT PRIMARY KEY,
      name              TEXT NOT NULL,
      token             TEXT NOT NULL,
      host              TEXT,
      port              INTEGER,
      paired_at         INTEGER NOT NULL,
      last_seen         INTEGER,
      kind              TEXT NOT NULL DEFAULT 'myComputer',
      allow_streaming   INTEGER NOT NULL DEFAULT 1,
      allow_download    INTEGER NOT NULL DEFAULT 1,
      access_expires_at INTEGER,
      track_count       INTEGER NOT NULL DEFAULT 0,
      hidden            INTEGER NOT NULL DEFAULT 0,
      platform          TEXT,
      scheme            TEXT NOT NULL DEFAULT 'http'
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

  /// [allTracks] and [allArtistProfiles], read on a background isolate.
  ///
  /// This is the pair `LibraryStore.reload` needs every time it re-derives
  /// the library, and together they are a full-table join plus a second
  /// table scan — cheap for the library folder a person actually owns, but
  /// the plugin sync path can call this once every ten pages while paging
  /// through a service's whole catalogue, and by the last page that is a
  /// join over everything synced so far. Run on the calling isolate, that
  /// walk blocks whatever frame is in flight; here it runs on a fresh
  /// isolate with its own connection to [path], and the caller only pays for
  /// the copy back.
  ///
  /// Falls back to the ordinary synchronous read when there is no [path] to
  /// hand the isolate — the in-memory database tests use, which a second
  /// connection could not see anyway.
  Future<LibrarySnapshot> loadLibrarySnapshot() {
    final file = path;
    if (file == null) {
      return Future.value(
        LibrarySnapshot(
          tracks: allTracks(),
          artistProfiles: allArtistProfiles(),
        ),
      );
    }
    return Isolate.run(() => _readLibrarySnapshot(file));
  }

  Track? trackById(String id) {
    final rows = _db.select('$_selectTracks WHERE t.id = ?', [id]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  /// The rows for [ids] that exist, keyed by id.
  ///
  /// One statement for the whole set, where the caller would otherwise run
  /// [trackById] in a loop. That is the shape every batch arriving from a
  /// plugin has: fifty search results or a browse page, each of which has to be
  /// checked against what this device already knows before it can be written,
  /// so that a download, its artwork and its play count are carried across
  /// instead of erased. Fifty statements — each of them a join across three
  /// tables — to answer one question about fifty ids is the difference between
  /// a page that appears and a page that arrives.
  ///
  /// Ids absent from the table are absent from the result rather than mapped to
  /// null, so `map[id]` reads the same way `trackById` did.
  ///
  /// Chunked, because SQLite has a hard ceiling on host parameters in one
  /// statement (999 by default) and a caller with more ids than that would
  /// otherwise get a failure rather than an answer.
  Map<String, Track> tracksByIds(Iterable<String> ids) {
    final wanted = ids.toList();
    if (wanted.isEmpty) return const {};

    final found = <String, Track>{};
    const chunk = 500;
    for (var start = 0; start < wanted.length; start += chunk) {
      final slice = wanted.sublist(
        start,
        start + chunk > wanted.length ? wanted.length : start + chunk,
      );
      final holes = List.filled(slice.length, '?').join(',');
      for (final row in _db.select(
        '$_selectTracks WHERE t.id IN ($holes)',
        slice,
      )) {
        final track = _rowToTrack(row);
        found[track.id] = track;
      }
    }
    return found;
  }

  /// Songs whose exact bytes appear at more than one path, grouped by hash.
  ///
  /// The characteristic result of merging folders that grew up apart, and
  /// worth a query of its own rather than a grouping in Dart: cleanup only
  /// wants the tracks that have a twin, and reading the whole library into
  /// memory to discover that most of them do not is the expensive way to
  /// find out. `idx_tracks_hash` already exists, so the inner select is an
  /// index scan.
  ///
  /// Note what this does *not* find: the same recording encoded twice. Those
  /// files have different bytes and therefore different hashes, and matching
  /// them is a judgement about titles and durations rather than a fact about
  /// content — which is why it lives in cleanup and not here.
  Map<String, List<Track>> tracksByDuplicateHash() {
    final grouped = <String, List<Track>>{};
    final rows = _db.select(
      '$_selectTracks WHERE t.hash IN ('
      '  SELECT hash FROM tracks GROUP BY hash HAVING COUNT(*) > 1'
      ') ORDER BY t.hash',
    );
    for (final row in rows) {
      final track = _rowToTrack(row);
      grouped.putIfAbsent(track.hash, () => <Track>[]).add(track);
    }
    return grouped;
  }

  /// Forgets the rows for files that are no longer where they were.
  ///
  /// Keyed by path because that is the identity the caller is holding after a
  /// quarantine: the file has been moved out from under the library and its
  /// path is the thing known to be wrong. Going via [deleteTracks] would mean
  /// first looking up ids for paths, which is the same delete with a lookup
  /// in front of it.
  ///
  /// Deliberately leaves `track_edits` and `track_likes` alone. Those are
  /// keyed by content hash, and the whole reason a duplicate was removed is
  /// that an identical copy of those exact bytes is still in the library —
  /// so the correction and the heart still have a song to belong to.
  void deleteTracksByPath(Iterable<String> paths) {
    if (paths.isEmpty) return;
    final statement = _db.prepare('DELETE FROM tracks WHERE source_path = ?');
    try {
      _db.execute('BEGIN');
      for (final path in paths) {
        statement.execute([path]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      statement.close();
    }
  }

  Track? trackByHash(String hash) {
    final rows = _db.select('$_selectTracks WHERE t.hash = ? LIMIT 1', [hash]);
    return rows.isEmpty ? null : _rowToTrack(rows.first);
  }

  Track? trackBySourcePath(String path) {
    final rows = _db.select('$_selectTracks WHERE t.source_path = ? LIMIT 1', [
      path,
    ]);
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
        origin_device_id,
        date_added, last_modified, sync_state, last_played, play_count,
        skip_count, completed_count, last_position_ms,
        codec, sample_rate, bit_depth, bitrate, channels,
        local_codec, local_sample_rate, local_bit_depth, local_bitrate,
        local_channels, local_profile, local_size,
        media_id, album_id, artist_media_id, source_url, explicit, is_video,
        can_seed_radio,
        alternates
      ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET
        hash = excluded.hash,
        title = excluded.title,
        -- Kept rather than overwritten when what arrives says nothing.
        --
        -- These three are learned in different amounts by different callers.
        -- Opening an album asks a source for the release and gets its credit,
        -- its title and its songs; a search result for one of those same songs
        -- is a thinner description of the same row — often a title, a duration
        -- and nothing else — and it is written over the row afterwards. Taking
        -- its empty string would erase what the fuller answer had already
        -- established, so the album a person opened yesterday goes blank the
        -- next time its songs come back from a search.
        --
        -- Same reasoning as `album_id` below, and the same shape: a caller
        -- that was never told is not a caller saying "nobody". A caller that
        -- *was* told something else still overwrites — a corrected credit
        -- lands normally, because only the empty string is treated as silence.
        artist = CASE
          WHEN TRIM(excluded.artist) = '' THEN tracks.artist
          ELSE excluded.artist
        END,
        album_artist = CASE
          WHEN TRIM(excluded.album_artist) = '' THEN tracks.album_artist
          ELSE excluded.album_artist
        END,
        album = CASE
          WHEN TRIM(excluded.album) = '' THEN tracks.album
          ELSE excluded.album
        END,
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
        -- Coalesced rather than overwritten. A caller that has not been told
        -- which device a row belongs to (the desktop's scanner, a test) passes
        -- null, and taking that null would erase the one fact a multi-device
        -- phone cannot work without.
        origin_device_id = COALESCE(excluded.origin_device_id, tracks.origin_device_id),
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
        local_size = excluded.local_size,
        -- Coalesced for the same reason `origin_device_id` is, and rather more
        -- sharply: a plugin row re-upserted by anything that rebuilt a `Track`
        -- without carrying this field would lose the only handle the plugin can
        -- be asked about it with, and the song would go quietly unplayable.
        media_id = COALESCE(excluded.media_id, tracks.media_id),
        -- Coalesced for the same reason `media_id` is. A release is learned
        -- once, when somebody opens it and the source is asked properly; every
        -- later write of that row — a search result, a download landing, a play
        -- being registered — is rebuilt from a `Track` that may never have been
        -- told, and taking its null would scatter the album back into the
        -- per-song guesses this column exists to replace.
        album_id = COALESCE(excluded.album_id, tracks.album_id),
        -- Coalesced for the same reason `album_id` is: this is learned from a
        -- track a provider actually described, not restated by every caller
        -- that rebuilds a row, and taking a blind null would strand a source
        -- label with nothing to resolve it against.
        artist_media_id = COALESCE(excluded.artist_media_id, tracks.artist_media_id),
        -- Coalesced for the same reason `artist_media_id` is: learned once
        -- from a plugin describing the song properly, not restated by every
        -- caller that rebuilds a row.
        source_url = COALESCE(excluded.source_url, tracks.source_url),
        -- Not coalesced, and deliberately unlike the four above. This is a plain
        -- fact the source restates every time it describes the song, so the
        -- newest answer is the best one — and false has to be able to overwrite
        -- true, or a row mislabelled once could never be corrected.
        explicit = excluded.explicit,
        is_video = excluded.is_video,
        -- Restated by the source every time it describes the song, exactly
        -- like the two above, and overwritable in both directions for the
        -- same reason: a service that has since found neighbours for an
        -- obscure recording has to be able to say so, and one that has run
        -- out has to be able to take the offer back.
        can_seed_radio = excluded.can_seed_radio,
        -- Silence preserves; a statement overwrites. The one clause in here
        -- that had to be argued from both ends.
        --
        -- The play counts below are left out of this SET entirely, and the
        -- tempting move was to treat alternate names the same way: they are
        -- accumulated on this device over days, and a rescan that erased them
        -- would be exactly the silent loss those exclusions exist to prevent.
        -- But they are not the same kind of thing. A play count is a fact about
        -- a *device* and nothing outside it can know better; an alternate name
        -- is a fact about the *song*, like `liked_at` and unlike everything
        -- else here, and the source that published it can genuinely learn a
        -- better answer. Freezing the first romanization a service ever offered
        -- and refusing every correction after it is not caution, it is a
        -- permanent typo.
        --
        -- Nor `excluded.alternates` outright. Almost every caller that upserts
        -- a row is describing a *file* — a scan, a download landing, a wire
        -- payload being mirrored — and rebuilds its `Track` with
        -- `AlternateNames.empty`, which encodes to NULL. Taking that null would
        -- mean the next library rescan wiping every translation the device had
        -- fetched, at the cost of asking a third party all over again for names
        -- it already had. The same shape as `album_id` and `media_id` above: a
        -- caller that was never told is not a caller saying "nobody".
        --
        -- So COALESCE over a NULLIF, which is one step stricter than the
        -- coalesces above. The encoder already writes NULL for an empty set,
        -- but a caller holding a literal `{}` or a blank string is saying
        -- nothing just as plainly, and only the writers that actually carry
        -- names — a plugin re-filing a song, the translation service through
        -- [mergeAlternates] — get to replace what is stored.
        alternates = COALESCE(
          NULLIF(NULLIF(TRIM(excluded.alternates), ''), '{}'),
          tracks.alternates
        )
        -- `last_played`, `play_count`, `skip_count`, `completed_count` and
        -- `last_position_ms` are conspicuously not here, and that is the point.
        -- They are written by the player, one increment at a time, and every
        -- other caller upserting a row is describing a *file* — a scan, a
        -- download landing, a search result being filed. Letting those writes
        -- through would hand the row whatever the in-memory copy happened to be
        -- holding, which for anything rebuilt from a wire payload or a plugin
        -- answer is zero: a library refresh would quietly reset everybody's
        -- listening history. The counts move through [markPlayed],
        -- [markSkipped], [markCompleted] and [markPosition] and nowhere else.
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
          track.originDeviceId,
          track.dateAdded.millisecondsSinceEpoch,
          track.lastModified.millisecondsSinceEpoch,
          track.syncState.name,
          track.lastPlayed?.millisecondsSinceEpoch,
          track.playCount,
          track.skipCount,
          track.completedCount,
          track.lastPosition?.inMilliseconds,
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
          track.mediaId,
          track.albumId,
          track.artistMediaId,
          track.sourceUrl,
          track.explicit ? 1 : 0,
          track.isVideo ? 1 : 0,
          track.canSeedRadio ? 1 : 0,
          track.alternates.encode(),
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

  /// Every song a given library supplied.
  ///
  /// Written as a query rather than a filter over [allTracks] because the two
  /// callers want it at moments when walking the whole table would be the
  /// expensive part: a plugin being switched off, and a plugin library counting
  /// itself for a row in Explore.
  List<Track> tracksFromOrigin(String originDeviceId) => _db
      .select('$_selectTracks WHERE t.origin_device_id = ?', [originDeviceId])
      .map(_rowToTrack)
      .toList();

  /// Every song filed under one release, as its source identified it.
  ///
  /// By `album_id` rather than by title and artist, which is the difference
  /// between the songs of one record and the songs of every record that happens
  /// to share its name. Only a source that named a release fills that column in,
  /// so this returns nothing for anything scanned off a disk — which is correct:
  /// a release worked out from tags is a grouping, not an identity.
  List<Track> tracksFromAlbum(String albumId) => _db
      .select('$_selectTracks WHERE t.album_id = ?', [albumId])
      .map(_rowToTrack)
      .toList();

  /// How many songs a given library supplied, without building any of them.
  int trackCountForOrigin(String originDeviceId) =>
      _db.select(
            'SELECT COUNT(*) AS c FROM tracks WHERE origin_device_id = ?',
            [originDeviceId],
          ).first['c']
          as int;

  /// Forgets every row a given library supplied.
  ///
  /// One statement rather than [deleteTracks] over a list of ids, because the
  /// caller — a plugin being disabled or deleted — has the origin and would
  /// otherwise have to read the whole library back to turn it into ids.
  ///
  /// Deliberately leaves `track_likes` alone, exactly as [deleteTracks] does:
  /// likes are keyed by content hash and outlive any one row. Re-enabling a
  /// plugin re-mints the same hashes — see `plugin_track_mapper.dart` — so the
  /// hearts come back with the music.
  int deleteTracksFromOrigin(String originDeviceId) {
    _db.execute('DELETE FROM tracks WHERE origin_device_id = ?', [
      originDeviceId,
    ]);
    return _db.updatedRows;
  }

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
      _db.execute('UPDATE tracks SET sync_state = ? WHERE id = ?', [
        state.name,
        id,
      ]);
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

  // ------------------------------------------------------ alternate names

  /// The other names stored against one song, or [AlternateNames.empty].
  ///
  /// Read straight off `tracks` rather than through [trackById], because the
  /// caller asking this — the translation service, deciding whether it has
  /// anything left to fetch — asks it once per song in a library and does not
  /// want the three-table join a whole [Track] costs.
  AlternateNames alternatesFor(String id) {
    final rows = _db.select('SELECT alternates FROM tracks WHERE id = ?', [id]);
    if (rows.isEmpty) return AlternateNames.empty;
    return AlternateNames.decode(rows.first['alternates'] as String?);
  }

  /// Adds names to what is already stored, and takes nothing away.
  ///
  /// Read-merge-write rather than an `UPDATE ... SET alternates = ?`, and the
  /// merge runs in the direction [AlternateNames.mergedWith] documents: what is
  /// already on the row wins every contested field. That is what makes this
  /// safe to hand to a machine translator. A name a plugin's own service
  /// published is authoritative and has to survive a background pass that
  /// happens to have an opinion about the same title; a translation can fill a
  /// hole and can never paper over an answer somebody was actually told.
  ///
  /// Whole thing in one transaction, because the caller is a batch — a page of
  /// songs finishing together — and because the read and the write of one row
  /// have to be the same instant or two passes racing would each merge onto a
  /// copy the other had already replaced.
  void mergeAlternates(Map<String, AlternateNames> byTrackId) {
    if (byTrackId.isEmpty) return;
    final read = _db.prepare('SELECT alternates FROM tracks WHERE id = ?');
    final write = _db.prepare('UPDATE tracks SET alternates = ? WHERE id = ?');
    try {
      _db.execute('BEGIN');
      byTrackId.forEach((id, incoming) {
        if (incoming.isEmpty) return;
        final rows = read.select([id]);
        // A song deleted between the pass starting and finishing. Writing it
        // back would insert nothing (this is an UPDATE) but reading it as an
        // empty set and merging onto that would waste the work; skipping says
        // the same thing and is honest about why.
        if (rows.isEmpty) return;
        final stored = AlternateNames.decode(
          rows.first['alternates'] as String?,
        );
        final merged = stored.mergedWith(incoming);
        final encoded = merged.encode();
        // Compared as the stored text rather than with `==`, which is written
        // to ignore [AlternateNames.origins] — a merge that only learned *who
        // said* a name it already had is still a change worth keeping, and
        // comparing the objects would throw it away.
        if (encoded == rows.first['alternates']) return;
        write.execute([encoded, id]);
      });
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      read.close();
      write.close();
    }
  }

  // ----------------------------------------------------------------- edits

  /// The correction stored against [hash], or null when there isn't one.
  TrackEdit? editFor(String hash) {
    final rows = _db.select('SELECT * FROM track_edits WHERE hash = ?', [hash]);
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

  int editCount() =>
      _db.select('SELECT COUNT(*) AS c FROM track_edits').first['c'] as int;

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
  bool isLiked(String hash) => _db.select(
    'SELECT 1 FROM track_likes WHERE hash = ? LIMIT 1',
    [hash],
  ).isNotEmpty;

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

  // ---------------------------------------------------------------- intake

  /// Opens a batch and writes down every file it intends to touch.
  ///
  /// The whole plan is committed in one transaction before a single byte
  /// moves. That ordering is the entire safety property: at any instant from
  /// here on, the database's account of what should have happened is at least
  /// as complete as what actually has, so a crash can only ever leave work
  /// *unrecorded as finished* — never work finished with no record of it.
  void beginIntake({
    required String batch,
    required IntakeMode mode,
    required List<String> roots,
    required List<({String path, int size})> files,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final insert = _db.prepare(
      'INSERT INTO intake_files '
      '(batch, source_path, size, mode, outcome, at) VALUES (?,?,?,?,?,?)',
    );
    try {
      _db
        ..execute('BEGIN')
        ..execute(
          'INSERT INTO intake_batches (id, mode, state, roots, started_at) '
          'VALUES (?,?,?,?,?)',
          [batch, mode.name, IntakeState.running.name, roots.join('\n'), now],
        );
      for (final file in files) {
        insert.execute([
          batch,
          file.path,
          file.size,
          mode.name,
          IntakeOutcome.pending.name,
          now,
        ]);
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    } finally {
      insert.close();
    }
  }

  /// Writes down where a file is *about* to go, before it goes there.
  ///
  /// The row stays `pending` — nothing has happened yet — but it now names a
  /// destination and the hash of the bytes headed for it.
  ///
  /// This closes the one hole [beginIntake]'s ordering could not. A run that
  /// dies mid-move leaves a pending row whose source file is gone, and the
  /// question on the next launch is whether those bytes reached the sandbox or
  /// were lost. Without a claim it is unanswerable: the hash that would find
  /// them could only have come from the file that is no longer there, so the
  /// safest available answer was to record a failure for a song that is in
  /// fact sitting safely in the library. With one, the resumed run looks at
  /// the claimed path, checks the bytes against the claimed hash, and knows.
  ///
  /// A claim is a statement of intent and never of fact. A row carrying one is
  /// still pending, and a claimed destination that holds nothing means the
  /// move did not happen — which is the ordinary case, not an error.
  void claimIntakeFile(int id, {required String destPath, String? hash}) =>
      _db.execute(
        'UPDATE intake_files SET dest_path = ?, hash = ?, at = ? '
        'WHERE id = ? AND outcome = ?',
        [
          destPath,
          hash,
          DateTime.now().millisecondsSinceEpoch,
          id,
          IntakeOutcome.pending.name,
        ],
      );

  /// Records what became of one file.
  void settleIntakeFile(
    int id, {
    required IntakeOutcome outcome,
    String? destPath,
    String? hash,
    String? detail,
  }) {
    _db.execute(
      'UPDATE intake_files SET outcome = ?, dest_path = ?, hash = ?, '
      'detail = ?, at = ? WHERE id = ?',
      [
        outcome.name,
        destPath,
        hash,
        detail,
        DateTime.now().millisecondsSinceEpoch,
        id,
      ],
    );
  }

  /// Everything in [batch] still waiting to be attempted, oldest first.
  ///
  /// This is what a resumed run reads, and the reason resuming never moves a
  /// file twice: a row leaves this list the moment it settles.
  List<IntakeRecord> pendingIntakeFiles(String batch) => _db
      .select(
        'SELECT * FROM intake_files WHERE batch = ? AND outcome = ? '
        'ORDER BY id',
        [batch, IntakeOutcome.pending.name],
      )
      .map(_rowToIntakeRecord)
      .toList();

  List<IntakeRecord> intakeFiles(String batch, {IntakeOutcome? outcome}) => _db
      .select(
        outcome == null
            ? 'SELECT * FROM intake_files WHERE batch = ? ORDER BY id'
            : 'SELECT * FROM intake_files WHERE batch = ? AND outcome = ? '
                  'ORDER BY id',
        outcome == null ? [batch] : [batch, outcome.name],
      )
      .map(_rowToIntakeRecord)
      .toList();

  /// The source paths already taken in, so a second sweep over the same drives
  /// does not offer to move what is already in the sandbox.
  ///
  /// Deliberately includes duplicates and failures. A file rejected as a
  /// duplicate is genuinely already represented in the sandbox, and a file
  /// that failed will fail again for the same reason — offering either of them
  /// a second time is offering the user work that has already been decided.
  Set<String> knownIntakeSources() => _db
      .select(
        'SELECT DISTINCT source_path FROM intake_files WHERE outcome != ?',
        [IntakeOutcome.pending.name],
      )
      .map((row) => row['source_path'] as String)
      .toSet();

  void finishIntake(String batch, IntakeState state) => _db.execute(
    'UPDATE intake_batches SET state = ?, finished_at = ? WHERE id = ?',
    [state.name, DateTime.now().millisecondsSinceEpoch, batch],
  );

  /// The batch that was running when the app last closed, if there was one.
  IntakeBatch? unfinishedIntake() {
    final rows = _db.select(
      'SELECT * FROM intake_batches WHERE state = ? ORDER BY started_at DESC '
      'LIMIT 1',
      [IntakeState.running.name],
    );
    return rows.isEmpty ? null : _rowToBatch(rows.first);
  }

  List<IntakeBatch> intakeBatches({int limit = 20}) => _db
      .select('SELECT * FROM intake_batches ORDER BY started_at DESC LIMIT ?', [
        limit,
      ])
      .map(_rowToBatch)
      .toList();

  IntakeBatch? intakeBatch(String id) {
    final rows = _db.select('SELECT * FROM intake_batches WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToBatch(rows.first);
  }

  /// Forgets a batch and its files, once there is nothing left to undo.
  void deleteIntakeBatch(String id) {
    try {
      _db
        ..execute('BEGIN')
        ..execute('DELETE FROM intake_files WHERE batch = ?', [id])
        ..execute('DELETE FROM intake_batches WHERE id = ?', [id])
        ..execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  IntakeRecord _rowToIntakeRecord(Row row) => IntakeRecord(
    id: row['id'] as int,
    batch: row['batch'] as String,
    sourcePath: row['source_path'] as String,
    destPath: row['dest_path'] as String?,
    hash: row['hash'] as String?,
    size: row['size'] as int? ?? 0,
    mode: _intakeMode(row['mode'] as String?),
    outcome: IntakeOutcome.values.firstWhere(
      (value) => value.name == row['outcome'],
      orElse: () => IntakeOutcome.pending,
    ),
    detail: row['detail'] as String?,
    at: DateTime.fromMillisecondsSinceEpoch(row['at'] as int),
  );

  /// Reads a batch and its tallies in one pass.
  ///
  /// The counts are computed rather than kept on the batch row. A stored
  /// counter has to be right after every crash, every resume and every undo,
  /// and there is no version of that which stays true — where counting the
  /// rows is true by construction, at the cost of one aggregate over a few
  /// thousand rows on a screen nobody opens in a loop.
  IntakeBatch _rowToBatch(Row row) {
    final id = row['id'] as String;
    final tally = _db.select(
      'SELECT outcome, COUNT(*) AS files, SUM(size) AS bytes '
      'FROM intake_files WHERE batch = ? GROUP BY outcome',
      [id],
    );

    var totalFiles = 0;
    var totalBytes = 0;
    var doneFiles = 0;
    var doneBytes = 0;
    var duplicates = 0;
    var failed = 0;

    for (final line in tally) {
      final files = line['files'] as int? ?? 0;
      final bytes = (line['bytes'] as int?) ?? 0;
      totalFiles += files;
      totalBytes += bytes;
      switch (line['outcome']) {
        case 'done':
          doneFiles = files;
          doneBytes = bytes;
        case 'duplicate':
          duplicates = files;
        case 'failed':
          failed = files;
      }
    }

    final finished = row['finished_at'] as int?;
    final roots = (row['roots'] as String? ?? '')
        .split('\n')
        .where((value) => value.isNotEmpty)
        .toList();

    return IntakeBatch(
      id: id,
      mode: _intakeMode(row['mode'] as String?),
      state: IntakeState.values.firstWhere(
        (value) => value.name == row['state'],
        orElse: () => IntakeState.done,
      ),
      roots: roots,
      startedAt: DateTime.fromMillisecondsSinceEpoch(row['started_at'] as int),
      finishedAt: finished == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(finished),
      totalFiles: totalFiles,
      totalBytes: totalBytes,
      doneFiles: doneFiles,
      doneBytes: doneBytes,
      duplicateFiles: duplicates,
      failedFiles: failed,
    );
  }

  /// Defaults to [IntakeMode.copy] for anything unreadable.
  ///
  /// The safe direction: a row whose mode cannot be parsed is one whose files
  /// might still be sitting at their source, and treating a move as a copy
  /// declines to offer an undo. Treating a copy as a move would offer to put
  /// files "back" on top of the originals that never left.
  static IntakeMode _intakeMode(String? name) => IntakeMode.values.firstWhere(
    (value) => value.name == name,
    orElse: () => IntakeMode.copy,
  );

  // -------------------------------------------------------- artist profiles

  /// The profile stored against [key], or null when nobody has filled one in.
  ArtistProfile? artistProfile(String key) {
    final rows = _db.select('SELECT * FROM artist_profiles WHERE key = ?', [
      key.trim().toLowerCase(),
    ]);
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

  int artistProfileCount() =>
      _db.select('SELECT COUNT(*) AS c FROM artist_profiles').first['c'] as int;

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

  // ----------------------------------------------------------- artist logos

  /// What the last wordmark lookup for [key] concluded, or null when nobody
  /// has looked yet.
  ///
  /// A returned row whose [ArtistLogo.hasLogo] is false is an answer, not an
  /// absence — see [_createArtistLogosTable].
  ArtistLogo? artistLogo(String key) {
    final rows = _db.select('SELECT * FROM artist_logos WHERE key = ?', [
      key.trim().toLowerCase(),
    ]);
    return rows.isEmpty ? null : ArtistLogo.fromRow(rows.first);
  }

  /// Records what a wordmark lookup concluded, replacing whatever was there.
  ///
  /// Unlike [saveArtistProfile], a row with nothing in it is *kept*: "there
  /// is no wordmark for this artist" is the answer this table exists to
  /// remember, and deleting it would send the next visit back to the network.
  void saveArtistLogo(ArtistLogo logo) {
    _db.execute(
      'INSERT INTO artist_logos '
      '(key, mbid, logo_url, logo_path, logo_bg_color, logo_source, '
      'checked_at) '
      'VALUES (?,?,?,?,?,?,?) '
      'ON CONFLICT(key) DO UPDATE SET '
      'mbid = excluded.mbid, logo_url = excluded.logo_url, '
      'logo_path = excluded.logo_path, '
      'logo_bg_color = excluded.logo_bg_color, '
      'logo_source = excluded.logo_source, '
      'checked_at = excluded.checked_at',
      [
        logo.key.trim().toLowerCase(),
        logo.mbid,
        logo.logoUrl,
        logo.logoPath,
        logo.backgroundColor,
        logo.source,
        logo.checkedAt.millisecondsSinceEpoch,
      ],
    );
  }

  /// Forgets what was concluded about [key], so the next visit looks again.
  ///
  /// The one way a wrong answer is corrected — see [ArtistLogo.checkedAt] for
  /// why nothing expires on a timer.
  void deleteArtistLogo(String key) => _db.execute(
    'DELETE FROM artist_logos WHERE key = ?',
    [key.trim().toLowerCase()],
  );

  // ---------------------------------------------------------- lyrics cache

  /// What was cached for [cacheKey], or null when nothing has been looked
  /// up yet.
  LyricsCacheEntry? lyricsCacheEntry(String cacheKey) {
    final rows = _db.select('SELECT * FROM lyrics_cache WHERE cache_key = ?', [
      cacheKey.trim().toLowerCase(),
    ]);
    return rows.isEmpty ? null : LyricsCacheEntry.fromRow(rows.first);
  }

  /// Stores [entry], replacing whatever was cached under the same key.
  void saveLyricsCacheEntry(LyricsCacheEntry entry) {
    _db.execute(
      'INSERT INTO lyrics_cache (cache_key, genius_song_id, genius_url, '
      'match_tier, match_confidence, plain_lyrics, synced_lyrics, '
      'word_lyrics, annotations, lyrics_source, explicit_content, fetched_at) '
      'VALUES (?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(cache_key) DO UPDATE SET '
      'genius_song_id = excluded.genius_song_id, '
      'genius_url = excluded.genius_url, '
      'match_tier = excluded.match_tier, '
      'match_confidence = excluded.match_confidence, '
      'plain_lyrics = excluded.plain_lyrics, '
      'synced_lyrics = excluded.synced_lyrics, '
      'word_lyrics = excluded.word_lyrics, '
      'annotations = excluded.annotations, '
      'lyrics_source = excluded.lyrics_source, '
      'explicit_content = excluded.explicit_content, '
      'fetched_at = excluded.fetched_at',
      [
        entry.cacheKey.trim().toLowerCase(),
        entry.geniusSongId,
        entry.geniusUrl,
        entry.matchTier,
        entry.matchConfidence,
        entry.plainLyrics,
        entry.syncedLyrics,
        entry.wordLyrics,
        entry.annotations,
        entry.lyricsSource,
        entry.explicitContent ? 1 : 0,
        entry.fetchedAt.millisecondsSinceEpoch,
      ],
    );
  }

  void deleteLyricsCacheEntry(String cacheKey) => _db.execute(
    'DELETE FROM lyrics_cache WHERE cache_key = ?',
    [cacheKey.trim().toLowerCase()],
  );

  void updateArtworkPath(String id, String? artworkPath) => _db.execute(
    'UPDATE tracks SET artwork_path = ? WHERE id = ?',
    [artworkPath, id],
  );

  /// Every row whose cover is the file at [artworkPath].
  ///
  /// More than one is the norm rather than the exception — a scanned cover is
  /// keyed by album, so twelve songs share one file — which is why the
  /// missing-artwork repair works from the path rather than from the one row
  /// that happened to be on screen when the miss was noticed.
  List<Track> tracksWithArtwork(String artworkPath) => _db
      .select('$_selectTracks WHERE t.artwork_path = ?', [artworkPath])
      .map(_rowToTrack)
      .toList();

  /// Re-points every stored path this app owns at [root], and answers how
  /// many rows moved.
  ///
  /// See `AppPaths.rebase` for why a path stored yesterday can name a
  /// directory that does not exist today: on iOS the container's UUID changes
  /// on every install, the contents come across, and the absolute paths
  /// written into those contents do not.
  ///
  /// Done in SQL rather than by reading every row into Dart and writing it
  /// back. The correction is a prefix swap and nothing else — [anchor] is the
  /// `MusicSync/<role>` segment that marks the seam between the container and
  /// the layout this app chose — so SQLite can do the whole library in three
  /// statements, on a launch path where the alternative is a full table read
  /// before the first frame.
  ///
  /// `source_path` is deliberately untouched. It points into somebody's own
  /// music folder on a desktop, which is not under [root] and is not this
  /// app's to move.
  int repairStoragePaths({required String root, required String anchor}) {
    var moved = 0;
    for (final (table, column) in const [
      ('tracks', 'artwork_path'),
      ('tracks', 'local_path'),
      ('track_edits', 'artwork_path'),
    ]) {
      _db.execute(
        'UPDATE $table '
        "SET $column = ? || substr($column, instr($column, ?) + length(?)) "
        'WHERE $column IS NOT NULL '
        '  AND instr($column, ?) > 0 '
        '  AND substr($column, 1, length(?)) <> ?',
        [root, anchor, anchor, anchor, root, root],
      );
      moved += _db.updatedRows;
    }
    return moved;
  }

  void markPlayed(String id, DateTime when) => _db.execute(
    'UPDATE tracks SET last_played = ?, play_count = play_count + 1 WHERE id = ?',
    [when.millisecondsSinceEpoch, id],
  );

  /// Counts a song that was left before it had really started.
  ///
  /// An increment computed by SQLite rather than a figure worked out in Dart
  /// and written back, exactly as [markPlayed] does it. The player is not the
  /// only writer of a row and it never holds the whole one — reading a count,
  /// adding one and storing the result would lose any increment that landed in
  /// between, and would need the row read back first for no reason.
  void markSkipped(String id) => _db.execute(
    'UPDATE tracks SET skip_count = skip_count + 1 WHERE id = ?',
    [id],
  );

  /// Counts a song that was heard through to the end, and forgets where it was
  /// left.
  ///
  /// One statement rather than an increment followed by a clear, because the
  /// two are one fact: a song that finished has no resume point, and a process
  /// that died between two statements would leave one saying otherwise.
  void markCompleted(String id) => _db.execute(
    'UPDATE tracks SET completed_count = completed_count + 1, '
    'last_position_ms = NULL WHERE id = ?',
    [id],
  );

  /// Remembers where a song was left, for the ones abandoned in the middle.
  ///
  /// Overwrites rather than accumulates: there is one place a song was last
  /// left, and the newest answer is the only interesting one.
  void markPosition(String id, Duration position) => _db.execute(
    'UPDATE tracks SET last_position_ms = ? WHERE id = ?',
    [position.inMilliseconds, id],
  );

  int trackCount() =>
      _db.select('SELECT COUNT(*) AS c FROM tracks').first['c'] as int;

  /// How many distinct albums the library holds — grouped the same way every
  /// other album grouping in this app is, by album artist and album title
  /// together, so a various-artists compilation and a same-named solo album
  /// don't collapse into one.
  int albumCount() =>
      _db
              .select(
                'SELECT COUNT(*) AS c FROM '
                '(SELECT DISTINCT album_artist, album FROM tracks)',
              )
              .first['c']
          as int;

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
    'INSERT INTO devices (id, name, token, host, port, paired_at, last_seen, '
    'kind, allow_streaming, allow_download, access_expires_at, track_count, '
    'hidden, platform) '
    'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
    'ON CONFLICT(id) DO UPDATE SET name = excluded.name, token = excluded.token, '
    'host = excluded.host, port = excluded.port, last_seen = excluded.last_seen, '
    'kind = excluded.kind, allow_streaming = excluded.allow_streaming, '
    'allow_download = excluded.allow_download, '
    'access_expires_at = excluded.access_expires_at, '
    // Re-pairing is exactly when a peer's platform becomes knowable, for
    // every row paired before this column existed — so, unlike `hidden`
    // below, this one *does* take the fresh value rather than keeping
    // whatever was stored (null) before.
    'platform = excluded.platform, '
    // The count a library reports is the one thing here a re-pairing must
    // not be allowed to zero. Re-pairing writes a fresh token before any
    // sync has run, and `excluded.track_count` at that moment is whatever
    // the caller happened to know — which for the pairing path is nothing.
    'track_count = CASE WHEN excluded.track_count > 0 '
    'THEN excluded.track_count ELSE devices.track_count END, '
    // Left alone by a re-pairing, deliberately. Reconnecting to a library
    // is not a statement about whether you want it in your lists, and
    // un-hiding one behind somebody's back would undo a choice they made
    // on purpose.
    'hidden = devices.hidden',
    [
      device.id,
      device.name,
      device.token,
      device.host,
      device.port,
      device.pairedAt.millisecondsSinceEpoch,
      device.lastSeen?.millisecondsSinceEpoch,
      device.kind.name,
      device.grant.allowStreaming ? 1 : 0,
      device.grant.allowDownload ? 1 : 0,
      device.grant.expiresAt?.millisecondsSinceEpoch,
      device.trackCount,
      device.hidden ? 1 : 0,
      device.platform,
    ],
  );

  void deleteDevice(String id) =>
      _db.execute('DELETE FROM devices WHERE id = ?', [id]);

  /// Records how big a library said it was.
  ///
  /// Its own statement, not a count of the mirror. The two differ while a
  /// first sync is still running, and during that window the honest number is
  /// the one the computer gave — a library that reads "12 songs" halfway
  /// through arriving looks like a library that has lost most of itself.
  void setDeviceTrackCount(String id, int count) => _db.execute(
    'UPDATE devices SET track_count = ? WHERE id = ?',
    [count, id],
  );

  /// Takes a library out of the browsing lists, or puts it back.
  ///
  /// Its own statement rather than part of [upsertDevice], because this is the
  /// one field on a library that the person holding the phone sets — everything
  /// else there is something the far end said about itself.
  void setDeviceHidden(String id, bool hidden) => _db.execute(
    'UPDATE devices SET hidden = ? WHERE id = ?',
    [hidden ? 1 : 0, id],
  );

  /// Replaces what a library is permitted to do.
  ///
  /// Separate from [upsertDevice] because a grant changes for a different
  /// reason than an address does: one is the far end changing its mind, the
  /// other is a laptop getting a new DHCP lease.
  void setDeviceGrant(String id, LibraryGrant grant) => _db.execute(
    'UPDATE devices SET allow_streaming = ?, allow_download = ?, '
    'access_expires_at = ? WHERE id = ?',
    [
      grant.allowStreaming ? 1 : 0,
      grant.allowDownload ? 1 : 0,
      grant.expiresAt?.millisecondsSinceEpoch,
      id,
    ],
  );

  // --------------------------------------------------------------- plugins

  List<InstalledPlugin> plugins() => _db
      .select('SELECT * FROM plugins ORDER BY installed_at DESC')
      .map(_rowToInstalledPlugin)
      .toList();

  InstalledPlugin? pluginById(String id) {
    final rows = _db.select('SELECT * FROM plugins WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToInstalledPlugin(rows.first);
  }

  void upsertPlugin(InstalledPlugin plugin) => _db.execute(
    'INSERT INTO plugins (id, name, version, manifest_json, enabled, '
    'installed_at) '
    'VALUES (?,?,?,?,?,?) '
    'ON CONFLICT(id) DO UPDATE SET name = excluded.name, '
    'version = excluded.version, manifest_json = excluded.manifest_json, '
    'enabled = excluded.enabled',
    [
      plugin.id,
      plugin.name,
      plugin.version,
      jsonEncode(plugin.manifestJson),
      plugin.enabled ? 1 : 0,
      plugin.installedAt.millisecondsSinceEpoch,
    ],
  );

  void setPluginEnabled(String id, bool enabled) => _db.execute(
    'UPDATE plugins SET enabled = ? WHERE id = ?',
    [enabled ? 1 : 0, id],
  );

  void deletePlugin(String id) =>
      _db.execute('DELETE FROM plugins WHERE id = ?', [id]);

  InstalledPlugin _rowToInstalledPlugin(Row row) {
    final rawManifest = jsonDecode(row['manifest_json'] as String);
    return InstalledPlugin(
      id: row['id'] as String,
      name: row['name'] as String,
      version: row['version'] as String,
      manifestJson: rawManifest is Map<String, Object?>
          ? rawManifest
          : const <String, Object?>{},
      enabled: (row['enabled'] as int) == 1,
      installedAt: DateTime.fromMillisecondsSinceEpoch(
        row['installed_at'] as int,
      ),
    );
  }

  // --------------------------------------------------------------- invites

  List<Invite> invites() => _db
      .select('SELECT * FROM invites ORDER BY created_at DESC')
      .map(_rowToInvite)
      .toList();

  Invite? inviteById(String id) {
    final rows = _db.select('SELECT * FROM invites WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToInvite(rows.first);
  }

  Invite? inviteByShortCode(String shortCode) {
    final rows = _db.select('SELECT * FROM invites WHERE short_code = ?', [
      shortCode,
    ]);
    return rows.isEmpty ? null : _rowToInvite(rows.first);
  }

  void insertInvite(Invite invite) => _db.execute(
    'INSERT INTO invites (id, short_code, label, created_at, expires_at, '
    'max_redemptions, redemption_count, revoked, allow_streaming, '
    'allow_download, access_expires_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
    [
      invite.id,
      invite.shortCode,
      invite.label,
      invite.createdAt.millisecondsSinceEpoch,
      invite.expiresAt?.millisecondsSinceEpoch,
      invite.maxRedemptions,
      invite.redemptionCount,
      invite.revoked ? 1 : 0,
      invite.grant.allowStreaming ? 1 : 0,
      invite.grant.allowDownload ? 1 : 0,
      invite.grant.expiresAt?.millisecondsSinceEpoch,
    ],
  );

  /// Records one more redemption. Never rejected here — [InviteManager] is
  /// what decides whether an invite is still good before this is called, so
  /// by the time a row is touched the answer was already yes.
  void markInviteRedeemed(String id) => _db.execute(
    'UPDATE invites SET redemption_count = redemption_count + 1 '
    'WHERE id = ?',
    [id],
  );

  /// Turns this one invite off, without touching the library identity it
  /// points at or anybody else's invite to the same library.
  void revokeInvite(String id) =>
      _db.execute('UPDATE invites SET revoked = 1 WHERE id = ?', [id]);

  Invite _rowToInvite(Row row) => Invite(
    id: row['id'] as String,
    shortCode: row['short_code'] as String,
    label: row['label'] as String?,
    createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
    expiresAt: switch (row['expires_at']) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    },
    maxRedemptions: row['max_redemptions'] as int?,
    redemptionCount: row['redemption_count'] as int,
    revoked: (row['revoked'] as int) == 1,
    grant: LibraryGrant(
      allowStreaming: (row['allow_streaming'] as int) != 0,
      allowDownload: (row['allow_download'] as int) != 0,
      expiresAt: switch (row['access_expires_at']) {
        final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      },
    ),
  );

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

  static Track _rowToTrack(Row row) => Track(
    id: row['id'] as String,
    hash: row['hash'] as String,
    title: (_override(row, 'edit_title') as String?) ?? row['title'] as String,
    artist:
        (_override(row, 'edit_artist') as String?) ?? row['artist'] as String,
    albumArtist:
        (_override(row, 'edit_album_artist') as String?) ??
        row['album_artist'] as String,
    album: (_override(row, 'edit_album') as String?) ?? row['album'] as String,
    trackNumber:
        (_override(row, 'edit_track_number') as int?) ??
        row['track_number'] as int?,
    discNumber:
        (_override(row, 'edit_disc_number') as int?) ??
        row['disc_number'] as int?,
    year: (_override(row, 'edit_year') as int?) ?? row['year'] as int?,
    genre: (_override(row, 'edit_genre') as String?) ?? row['genre'] as String?,
    duration: Duration(milliseconds: row['duration_ms'] as int),
    format: row['format'] as String,
    fileSize: row['file_size'] as int,
    sourcePath: row['source_path'] as String?,
    localPath: row['local_path'] as String?,
    artworkPath:
        (_override(row, 'edit_artwork_path') as String?) ??
        row['artwork_path'] as String?,
    // Guarded like the joined columns above, for the same reason: an ad-hoc
    // query that selected a few named columns rather than `t.*` should read
    // as "no answer" instead of throwing.
    originDeviceId: _override(row, 'origin_device_id') as String?,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(row['date_added'] as int),
    lastModified: DateTime.fromMillisecondsSinceEpoch(
      row['last_modified'] as int,
    ),
    syncState: SyncState.fromName(row['sync_state'] as String?),
    lastPlayed: row['last_played'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(row['last_played'] as int),
    playCount: row['play_count'] as int,
    // Guarded like the columns above rather than read straight off the row:
    // they arrived at schema 18, so a query written before they existed
    // reads as "nothing observed yet" — which is what every row in an
    // upgrading database is, and what the migration deliberately leaves
    // them as.
    skipCount: (_override(row, 'skip_count') as int?) ?? 0,
    completedCount: (_override(row, 'completed_count') as int?) ?? 0,
    lastPosition: switch (_override(row, 'last_position_ms')) {
      final int ms => Duration(milliseconds: ms),
      _ => null,
    },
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
    // Guarded like `origin_device_id` above, and additionally because this
    // column arrived at schema 13: a row read through a query written
    // before it existed should read as "not from a plugin", which is what
    // every row in an upgrading database is.
    mediaId: _override(row, 'media_id') as String?,
    // Both guarded like `media_id` above, and for the same reason one step
    // later: they arrived at schema 14, so a query written before they
    // existed reads as "no release named, nothing claimed" — which is what
    // every row in an upgrading database is.
    albumId: _override(row, 'album_id') as String?,
    // Guarded like `album_id` above, and for the same reason one step
    // later: it arrived at schema 16, so a query written before it
    // existed reads as "nothing to resolve this artist's own plugin
    // activity with" — which is what every row in an upgrading database
    // is.
    artistMediaId: _override(row, 'artist_media_id') as String?,
    // Guarded like `artist_media_id` above, and for the same reason one
    // step later: it arrived at schema 17, so a query written before it
    // existed reads as "nowhere to view this" — which is what every row
    // in an upgrading database is.
    sourceUrl: _override(row, 'source_url') as String?,
    explicit: (_override(row, 'explicit') as int? ?? 0) != 0,
    isVideo: (_override(row, 'is_video') as int? ?? 0) != 0,
    // Guarded like every column added after the first query in this file
    // was written: it arrived at schema 22, so a row read through a
    // statement that predates it reads as "this row cannot seed a
    // station" — which is what every row in an upgrading database is.
    canSeedRadio: (_override(row, 'can_seed_radio') as int? ?? 0) != 0,
    // Guarded like `source_url` above, and for the same reason one step
    // later: it arrived at schema 19, so a query written before it existed
    // reads as "no other names known" — which is what every row in an
    // upgrading database is. [AlternateNames.decode] is forgiving beyond
    // that: a blob some future writer manages to mangle degrades to the
    // same empty answer rather than taking a library load down with it.
    alternates: AlternateNames.decode(_override(row, 'alternates') as String?),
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
    // Guarded through [_override] rather than read straight off the row:
    // the desktop's pairing manager selects specific columns in places, and
    // a missing column here should read as "the old behaviour" rather than
    // throw. Absent means unrestricted, exactly as it does on the wire.
    kind: LibraryKind.fromName(_override(row, 'kind') as String?),
    grant: LibraryGrant(
      allowStreaming: (_override(row, 'allow_streaming') as int?) != 0,
      allowDownload: (_override(row, 'allow_download') as int?) != 0,
      expiresAt: switch (_override(row, 'access_expires_at')) {
        final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      },
    ),
    trackCount: (_override(row, 'track_count') as int?) ?? 0,
    hidden: (_override(row, 'hidden') as int?) == 1,
    // Absent on every row paired before schema 24 asked, which reads as
    // "unknown" — exactly true of all of them.
    platform: _override(row, 'platform') as String?,
  );

  // ------------------------------------------------------- remote computers

  List<PairedDevice> remoteComputers() => _db
      .select('SELECT * FROM remote_computers ORDER BY paired_at DESC')
      .map(_rowToRemoteComputer)
      .toList();

  PairedDevice? remoteComputerById(String id) {
    final rows = _db.select('SELECT * FROM remote_computers WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : _rowToRemoteComputer(rows.first);
  }

  /// See [upsertDevice] — same shape, same reasoning, the outbound table.
  void upsertRemoteComputer(PairedDevice device) => _db.execute(
    'INSERT INTO remote_computers (id, name, token, host, port, paired_at, '
    'last_seen, kind, allow_streaming, allow_download, access_expires_at, '
    'track_count, hidden, platform, scheme) '
    'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
    'ON CONFLICT(id) DO UPDATE SET name = excluded.name, token = excluded.token, '
    'host = excluded.host, port = excluded.port, last_seen = excluded.last_seen, '
    'kind = excluded.kind, allow_streaming = excluded.allow_streaming, '
    'allow_download = excluded.allow_download, '
    'access_expires_at = excluded.access_expires_at, '
    'platform = excluded.platform, '
    'scheme = excluded.scheme, '
    'track_count = CASE WHEN excluded.track_count > 0 '
    'THEN excluded.track_count ELSE remote_computers.track_count END, '
    'hidden = remote_computers.hidden',
    [
      device.id,
      device.name,
      device.token,
      device.host,
      device.port,
      device.pairedAt.millisecondsSinceEpoch,
      device.lastSeen?.millisecondsSinceEpoch,
      device.kind.name,
      device.grant.allowStreaming ? 1 : 0,
      device.grant.allowDownload ? 1 : 0,
      device.grant.expiresAt?.millisecondsSinceEpoch,
      device.trackCount,
      device.hidden ? 1 : 0,
      device.platform,
      device.scheme,
    ],
  );

  void deleteRemoteComputer(String id) =>
      _db.execute('DELETE FROM remote_computers WHERE id = ?', [id]);

  void setRemoteComputerTrackCount(String id, int count) => _db.execute(
    'UPDATE remote_computers SET track_count = ? WHERE id = ?',
    [count, id],
  );

  void setRemoteComputerHidden(String id, bool hidden) => _db.execute(
    'UPDATE remote_computers SET hidden = ? WHERE id = ?',
    [hidden ? 1 : 0, id],
  );

  void setRemoteComputerGrant(String id, LibraryGrant grant) => _db.execute(
    'UPDATE remote_computers SET allow_streaming = ?, allow_download = ?, '
    'access_expires_at = ? WHERE id = ?',
    [
      grant.allowStreaming ? 1 : 0,
      grant.allowDownload ? 1 : 0,
      grant.expiresAt?.millisecondsSinceEpoch,
      id,
    ],
  );

  PairedDevice _rowToRemoteComputer(Row row) => PairedDevice(
    id: row['id'] as String,
    name: row['name'] as String,
    token: row['token'] as String,
    host: row['host'] as String?,
    port: row['port'] as int?,
    pairedAt: DateTime.fromMillisecondsSinceEpoch(row['paired_at'] as int),
    lastSeen: row['last_seen'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(row['last_seen'] as int),
    kind: LibraryKind.fromName(row['kind'] as String?),
    grant: LibraryGrant(
      allowStreaming: (row['allow_streaming'] as int?) != 0,
      allowDownload: (row['allow_download'] as int?) != 0,
      expiresAt: switch (row['access_expires_at']) {
        final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      },
    ),
    trackCount: (row['track_count'] as int?) ?? 0,
    hidden: (row['hidden'] as int?) == 1,
    platform: row['platform'] as String?,
    // Absent on every row paired before schema 25 asked, which was always
    // over the LAN — exactly what the default says.
    scheme: row['scheme'] as String? ?? 'http',
  );
}

/// What [AppDatabase.loadLibrarySnapshot] hands back — everything
/// `LibraryStore.reload` needs from disk, read together so the caller gets
/// one consistent moment rather than a library and a set of artist profiles
/// that were each true at slightly different times.
class LibrarySnapshot {
  const LibrarySnapshot({required this.tracks, required this.artistProfiles});

  final List<Track> tracks;
  final Map<String, ArtistProfile> artistProfiles;
}

/// The [Isolate.run] entry point behind [AppDatabase.loadLibrarySnapshot].
///
/// Top-level rather than a method, and taking a path rather than a
/// `Database`, because a `Database` handle cannot cross an isolate boundary —
/// it is a native connection tied to the isolate that opened it. This opens
/// its own, read-only, and closes it before returning: nothing here is meant
/// to outlive the one query it exists to run. Read-only also keeps it out of
/// the way of whatever the main isolate's own connection is doing at the
/// same moment — this never blocks on, or is blocked by, a write.
LibrarySnapshot _readLibrarySnapshot(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final tracks = db
        .select(AppDatabase._selectTracks)
        .map(AppDatabase._rowToTrack)
        .toList();
    final artistProfiles = <String, ArtistProfile>{};
    for (final row in db.select('SELECT * FROM artist_profiles')) {
      final profile = ArtistProfile.fromRow(row);
      artistProfiles[profile.key] = profile;
    }
    return LibrarySnapshot(tracks: tracks, artistProfiles: artistProfiles);
  } finally {
    db.close();
  }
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
      stat.size == size && stat.modified.millisecondsSinceEpoch == modifiedMs;
}

/// One row of `lyrics_cache`, as raw column values.
///
/// Deliberately not [SwayveLyrics] or `LyricsDocument` — this is the
/// database's own idea of what it stores, and assembling it into the
/// higher-level lyrics model is `LyricsService`'s job, in
/// `lib/core/lyrics/lyrics_service.dart`, not this file's. Keeping the split
/// is what lets the database layer stay ignorant of a package
/// (`swayve_plugin_sdk`) it otherwise has no reason to import.
class LyricsCacheEntry {
  const LyricsCacheEntry({
    required this.cacheKey,
    required this.fetchedAt,
    this.geniusSongId,
    this.geniusUrl,
    this.matchTier,
    this.matchConfidence,
    this.plainLyrics,
    this.syncedLyrics,
    this.wordLyrics,
    this.annotations,
    this.lyricsSource,
    this.explicitContent = false,
  });

  /// Normalized `"artist|title"` — see `_createLyricsCacheTable`'s doc
  /// comment for why this and neither [Track.hash] nor [Track.id].
  final String cacheKey;

  /// Genius's id for the verified match, when there was one good enough to
  /// trust — null whenever only LRCLIB answered.
  final String? geniusSongId;
  final String? geniusUrl;

  /// [MatchTier.name] of the Genius match, when there was one.
  final String? matchTier;

  /// The Genius match's 0-100 confidence, alongside [matchTier].
  final int? matchConfidence;

  final String? plainLyrics;

  /// Raw LRC text, or a JSON-encoded list of `SwayveLyricLine.toJson()` —
  /// whichever `LyricsService` chose to store; either way this row is
  /// opaque about it and only `LyricsService` decodes it.
  final String? syncedLyrics;

  /// A JSON-encoded list of lines, each a list of `SwayveLyricWord.toJson()`,
  /// or null when whoever answered published no word-level timing.
  ///
  /// Beside [syncedLyrics] rather than replacing it, because the SDK models
  /// the two as independent facts about the same lyric rather than as two
  /// rungs of one ladder — a document may carry either, both or neither, and
  /// a surface that scrolls lines wants the first while a surface that lights
  /// words wants the second.
  final String? wordLyrics;

  /// JSON-encoded `List<MappedAnnotation>`-shaped data, or null when no
  /// annotations were ever fetched for this song.
  final String? annotations;

  /// Attribution string for the lyric text, e.g. `'LRCLIB'`.
  final String? lyricsSource;

  final bool explicitContent;

  final DateTime fetchedAt;

  static LyricsCacheEntry fromRow(Row row) => LyricsCacheEntry(
    cacheKey: row['cache_key'] as String,
    geniusSongId: row['genius_song_id'] as String?,
    geniusUrl: row['genius_url'] as String?,
    matchTier: row['match_tier'] as String?,
    matchConfidence: row['match_confidence'] as int?,
    plainLyrics: row['plain_lyrics'] as String?,
    syncedLyrics: row['synced_lyrics'] as String?,
    // Read defensively rather than by index: a `SELECT *` against a
    // database still being stepped up to schema 22 has no such column,
    // and sqlite3 throws for a name a result set does not carry.
    wordLyrics: row.containsKey('word_lyrics')
        ? row['word_lyrics'] as String?
        : null,
    annotations: row['annotations'] as String?,
    lyricsSource: row['lyrics_source'] as String?,
    explicitContent: (row['explicit_content'] as int? ?? 0) != 0,
    fetchedAt: DateTime.fromMillisecondsSinceEpoch(
      row['fetched_at'] as int? ?? 0,
    ),
  );
}

/// Setting keys, kept in one place so both roles agree on spelling.
abstract final class SettingKeys {
  /// The sandbox: the one folder the library lives in.
  ///
  /// Still `music_folder` on disk, and staying that way. Renaming a settings
  /// key is a data migration wearing a vocabulary costume, and the cost of
  /// getting it wrong is somebody's library going missing on upgrade — the
  /// same argument that kept `music_sync` in every identifier when the app
  /// became Swayve. What changed is what the folder *means*, not where the
  /// string is filed.
  static const musicFolder = 'music_folder';

  /// Move or copy, remembered from last time so a second intake does not
  /// re-ask a question already answered.
  static const intakeMode = 'intake_mode';

  /// Whether somebody has been through setting up the library.
  ///
  /// Distinct from having a folder. An upgrading user has a folder and has
  /// never seen the flow, and must not be dropped into first-run setup for a
  /// library that is already working.
  static const librarySetupDone = 'library_setup_done';

  /// Where this app's storage was the last time it launched.
  ///
  /// Recorded so the container-relocation repair (`AppDatabase
  /// .repairStoragePaths`) can be skipped outright on the overwhelmingly
  /// common launch where nothing moved, rather than running three `UPDATE`s
  /// over the whole library before every first frame.
  static const storageRoot = 'storage_root';

  static const libraryVersion = 'library_version';
  static const deviceId = 'device_id';
  static const deviceName = 'device_name';
  static const serverPort = 'server_port';
  static const autoSync = 'auto_sync';
  static const lastSyncAt = 'last_sync_at';

  /// Whether this computer also answers WebDAV requests at `/dav`, so a
  /// general WebDAV client can browse and stream the library without
  /// installing this app's own phone client.
  static const webdavEnabled = 'webdav_enabled';

  /// WebDAV's own credential pair, generated once the first time sharing is
  /// turned on. Separate settings from anything the pairing flow writes —
  /// see `WebDavCredentials` for why the two are kept apart.
  static const webdavUsername = 'webdav_username';
  static const webdavPassword = 'webdav_password';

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

  /// Which registered device the phone's sync controls act on.
  ///
  /// Kept under its original name, which is now slightly narrower than what it
  /// means: since a phone can be paired with several computers this is the
  /// *active* one, not the only one. Renaming it would be a data migration for
  /// the sake of a word — the same trade [musicFolder] declines to make — and
  /// the whole registry lives in the `devices` table either way.
  static const pairedServerId = 'paired_server_id';

  /// Whether the phone lists songs it is not holding.
  ///
  /// Off by default, which is the rule the phone's library is built on: what
  /// you see is what this device can play with everything else switched off.
  /// Turning it on adds the rest of every paired computer's library —
  /// streamable while that computer is awake, and plainly marked as
  /// unreachable when it is not.
  static const showHiddenTracks = 'show_hidden_tracks';

  /// The library version last seen from one paired computer.
  ///
  /// Per device rather than the single [libraryVersion] the computer keeps for
  /// its own library: two computers count their own revisions and neither
  /// knows the other exists, so one shared number would have each sync
  /// overwrite the other's and the phone would never be able to tell whether
  /// anything had actually changed.
  static String libraryVersionFor(String deviceId) =>
      'library_version_$deviceId';
  static const shuffle = 'player_shuffle';
  static const repeatMode = 'player_repeat';

  /// On by default, and written only when somebody uses the switch — so an
  /// absent row means "never asked" rather than "off", and the two are read
  /// differently on purpose (see `PlayerController._restorePreferences`).
  ///
  /// It used to default off, on the reasoning that a crossfade is a taste
  /// rather than a correction and should not be sitting between a duration bug
  /// and a listener deciding the fix hadn't landed. The bug it was guarding
  /// against is fixed; what is left is that two songs running into each other
  /// is what an album already does and what most people expect from a player,
  /// and the switch is still there for anybody who disagrees.
  static const crossfadeEnabled = 'player_crossfade_enabled';

  /// Whether the player refills the queue with more music once it runs out,
  /// rather than stopping cold.
  ///
  /// On by default, and written only when somebody uses the switch — the same
  /// "absent means never asked" rule [crossfadeEnabled] documents, and read
  /// back the same way in `PlayerController._restorePreferences`.
  static const nonstopEnabled = 'player_nonstop_enabled';

  /// The length a crossfade used to be set to, in milliseconds.
  ///
  /// No longer read or written: there is one length now
  /// (`PlayerController.crossfadeLength`) and it is not a preference. The key
  /// stays named here so nothing accidentally reuses the string for something
  /// else, and so an install that still holds the row can be recognised for
  /// what it is.
  static const legacyCrossfadeDurationMs = 'player_crossfade_duration_ms';

  static const recentSearches = 'recent_searches';
  static const checkForUpdates = 'check_for_updates';

  /// The last version this install was *told by GitHub* was the newest one
  /// published.
  ///
  /// Written only when an update check answers "up to date", and read at
  /// launch to decide whether that answer is news. Absent, or holding an older
  /// string than the running build, means this is the first launch on which
  /// this version has been confirmed as current — which is the moment the app
  /// celebrates, and the one visible proof that the whole update path
  /// (published release, unauthenticated check, version comparison) works end
  /// to end rather than merely compiling.
  ///
  /// A version string rather than a flag on purpose: a flag would have to be
  /// cleared by whatever installed the new build, and nothing does — the
  /// installer is a person with an APK. Comparing the string is what makes the
  /// celebration happen once per version with no cooperation from anyone.
  static const confirmedLatestVersion = 'update_confirmed_latest_version';

  /// Whether the desktop may ask MusicBrainz about an album. Off until asked
  /// for, like every other thing in here that reaches the internet.
  static const metadataLookup = 'metadata_lookup';

  /// Whether the desktop may ask Wikipedia and Wikimedia Commons about an
  /// artist. Deliberately its own switch rather than a second use of
  /// [metadataLookup]: they are different organisations receiving different
  /// words, and agreeing to send an album title to one is not agreeing to send
  /// an artist's name to the other. Off until asked for.
  static const artistLookup = 'artist_lookup';

  /// Whether this device may go looking for an artist's wordmark — the
  /// transparent PNG of their name set in their own lettering.
  ///
  /// What leaves the device is an artist's name, and it goes to two
  /// organisations rather than one: MusicBrainz, to turn the name into an id,
  /// and then TheAudioDB, to turn that id into a picture. Neither hop is
  /// covered by anything already in here. [metadataLookup] is the desktop
  /// asking MusicBrainz about an *album* — a different question about a
  /// different thing — and [artistLookup] is Wikipedia and Wikimedia Commons,
  /// who are not TheAudioDB. Agreeing to send an artist's name to an
  /// encyclopaedia is not agreeing to send it to a metadata service that
  /// hosts brand assets, which is the same argument [artistLookup] itself
  /// makes about [metadataLookup].
  ///
  /// It is also the first of these that is not a desktop lookup. A wordmark
  /// is drawn on the artist page, which exists on every device, so this
  /// switch governs a phone as much as a computer.
  ///
  /// The reason it is gated at all, when LRCLIB is not: what comes back is
  /// **kept**. LRCLIB answers a question and the answer is text in a cache;
  /// this writes an image file into the library and leaves it there, next to
  /// the artist photographs that [artistLookup] gates for exactly that
  /// reason. Off until asked for, like everything else in here.
  static const artistWordmarks = 'artist_wordmarks';

  /// Whether this device may send song titles to a translation service.
  ///
  /// Off until asked for, like [metadataLookup] and [artistLookup] above and
  /// rather more pointedly than either: those two send an album or an artist
  /// name, which are published facts about a record. This one works through a
  /// *library* — the specific set of songs one person chose to keep — and a
  /// list of those titles arriving at a third party is a description of that
  /// person. Nothing here turns it on by inference, and nothing turns it on
  /// because a title happened to be in another script.
  ///
  /// Its own key rather than a third use of [metadataLookup], for the reason
  /// [artistLookup] gives: agreeing to send an album title to MusicBrainz is
  /// not agreeing to send every title in the library to somebody else.
  static const translateTitles = 'translate_titles';

  /// Whether this device may ask Genius to verify a playing song and fetch
  /// its crowd-sourced annotations. Off until asked for, like every other
  /// lookup in here. Deliberately its own switch: agreeing to send a title
  /// and artist to MusicBrainz is not agreeing to send the same to Genius.
  /// Lyric *text* itself comes from LRCLIB, which needs no consent gate or
  /// key — this switch and the token below only govern the annotations half.
  static const lyricsLookup = 'lyrics_lookup';

  /// The user's own free Genius Client Access Token (genius.com/api-clients).
  /// Stored the same way `webdavUsername`/`webdavPassword` are — see those
  /// for why this app keeps user-entered service credentials in the plain
  /// settings table rather than `SecretStore` (which is Android-pairing-token
  /// -only and a documented no-op on desktop).
  static const geniusApiToken = 'genius_api_token';

  /// Whether a synced or plain lyric line also gets an English translation
  /// underneath it. Its own switch rather than a reuse of [translateTitles]:
  /// a whole lyric line is a great deal more text than a title, and agreeing
  /// to send titles is not agreeing to send lyrics.
  static const translateLyrics = 'translate_lyrics';

  /// Whether a lyric line also gets a romanization underneath it. Needs no
  /// consent of its own — see `transliterations`, which this reads from: it
  /// is a pure, offline, deterministic function of the text, nothing leaves
  /// the device, and there is nothing here to ask permission for.
  static const lyricsPronunciation = 'lyrics_pronunciation';

  /// Which of a song's names the interface shows — original, translated, or
  /// both. See `TitleDisplay`.
  ///
  /// Filed beside [translateTitles] because the two read as a pair and are set
  /// on the same screen, but they are genuinely independent and the ordering
  /// here should not suggest otherwise: this one decides what is *drawn* and
  /// costs nothing, while [translateTitles] decides whether anything leaves
  /// the device. A library whose plugins publish their own translations
  /// honours this key with that one switched off and never asked.
  static const titleDisplay = 'title_display';

  // What travels to the phone, and how much of the phone it may occupy.
  static const downloadProfile = 'download_profile';
  static const storageBudgetBytes = 'storage_budget_bytes';
  static const autoFreeSpace = 'auto_free_space';

  // Desktop: how large the encoded-copy cache is allowed to grow, and an
  // encoder to use in place of the one shipped beside the app.
  static const transcodeCacheLimitBytes = 'transcode_cache_limit_bytes';
  static const ffmpegPath = 'ffmpeg_path';

  // Desktop: sharing a library outside this Wi-Fi network, over a Cloudflare
  // Tunnel. `relayMode` is stored as the enum's name, the same convention
  // [themeMode] documents. The rest are only meaningful once it is `named` —
  // a quick tunnel keeps nothing here worth remembering, since it mints a new
  // URL on every start.
  static const relayMode = 'relay_mode';
  static const relayNamedHostname = 'relay_named_hostname';
  static const relayNamedTunnelId = 'relay_named_tunnel_id';
  static const relayNamedCredentialsPath = 'relay_named_credentials_path';

  /// Points at a cloudflared build to use in place of the one shipped beside
  /// the app. Mirrors [ffmpegPath]'s override.
  static const relayCloudflaredPath = 'relay_cloudflared_path';

  /// The last quick-tunnel URL cloudflared assigned. Display-only, in
  /// Advanced — never treated as currently reachable, since a fresh quick
  /// tunnel mints a new one on every start.
  static const relayLastQuickUrl = 'relay_last_quick_url';

  // Sound. One curve is stored per kind of output, so plugging in headphones
  // brings back the curve last used with headphones.
  static const soundEnabled = 'sound_enabled';
  static const soundAdaptive = 'sound_adaptive';
  static const soundPreset = 'sound_preset';
  static const soundMatchSampleRate = 'sound_match_sample_rate';
  static const soundPauseOnUnplug = 'sound_pause_on_unplug';

  /// Retired. It held "whether the record on Now Playing breathes with the
  /// music", and there is no longer a record: Now Playing draws the cover as a
  /// clean square, so the only thing that ever read a live level on that
  /// screen has gone. Nothing writes this key and nothing reads it.
  ///
  /// Named here rather than deleted so that a row left in somebody's settings
  /// table has an explanation attached to it, and so the string is not
  /// reachable for reuse under a different meaning — the one way a retired
  /// setting can still cause a bug.
  static const soundAmbientVisualizerRetired = 'sound_ambient_visualizer';

  /// Which of `VisualizerStyle.values` the full-screen visualiser stage was
  /// last left on, by index — so swiping to one and coming back later finds
  /// it again rather than always reopening on the first style.
  static const soundVisualizerStyle = 'sound_visualizer_style';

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

  /// Whether the splash makes a sound. Defaults to on, and is the one setting
  /// in this table that is read before the interface exists — `main()` asks for
  /// it so the sting can be decoded and waiting by the time the first frame
  /// draws. Turning it off therefore takes effect on the *next* launch, which
  /// is the only launch it could possibly affect.
  static const launchSound = 'launch_sound';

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

  /// Whether Now Playing plays a moving cover behind the record when a plugin
  /// has one for the song.
  ///
  /// **On by default**, and that is worth an explanation, because almost
  /// everything else in this file that governs a *feature* rather than a
  /// *taste* defaults off. [metadataLookup], [artistLookup],
  /// [artistWordmarks], [translateTitles] and [lyricsLookup] are consents:
  /// each one sends something about somebody's music to an organisation that
  /// is not us, and [artistWordmarks] additionally writes what comes back into
  /// the library and leaves it there. That is the category "off until asked
  /// for" exists to protect, and none of it describes this key.
  ///
  /// Nothing here reaches the network on this switch's account. The lookup
  /// that finds a canvas is `PluginCatalog.visualFor`, which is already gated
  /// twice over by facts that have nothing to do with this row — a visuals
  /// plugin has to be installed, and it has to have been given credentials —
  /// and it is the same call the player's "Show moving visual" row has made
  /// since visuals existed. Nothing this switch controls is kept: the video is
  /// streamed into a surface and forgotten, and no file lands on disk. What is
  /// left when the consent question is taken away is a *rendering preference*
  /// — whether a few seconds of square video loops behind the artwork, or the
  /// blurred still of the same artwork does — and that is the same kind of
  /// question as [themeMode] or [accentSource], both of which arrive already
  /// answered.
  ///
  /// There is deliberately no data-saver interlock. Both reference clients
  /// force their canvas off under one, and this app has no such preference for
  /// this to defer to; inventing a whole new setting so that this one could
  /// honour it would be manufacturing the dependency rather than respecting
  /// it. If a data-saver preference is ever added, this is the first key that
  /// should read it.
  ///
  /// Read with `getBoolSetting(..., fallback: true)` rather than seeded by a
  /// migration, so an absent row means "never touched the switch" and stays
  /// distinguishable from a deliberate off — the same reading [crossfadeEnabled]
  /// and [nonstopEnabled] already document for themselves.
  static const movingVisuals = 'moving_visuals';

  /// Whether somebody has been through the first-launch introduction.
  ///
  /// Absent means "never seen it", which is the only reading that can be taken
  /// from a missing row — and deliberately *not* inferred from anything else.
  /// An upgrading install has a library, a pairing and possibly a plugin, and
  /// would sail past an introduction it has never been shown; a fresh install
  /// with a library restored from a backup has the same shape. The question
  /// "has this person been introduced to the app" has one honest answer and it
  /// is this row.
  ///
  /// Written the moment the flow is left, however it is left. Skipping is an
  /// answer: an introduction that returns tomorrow because somebody chose
  /// "I'll do this later" is not an introduction, it is a nag.
  static const introDone = 'intro_done';

  /// Which introduction they saw, so a later one can be offered again.
  ///
  /// Stored beside [introDone] rather than folded into it because the two
  /// answer different questions. A build that adds a whole new source type has
  /// something to say to somebody who was introduced before it existed, and
  /// the alternative — clearing [introDone] on upgrade — cannot tell that
  /// person apart from a stranger.
  static const introVersion = 'intro_version';

  /// Whether the log keeps [LogLevel.debug] events.
  ///
  /// Off by default, and the only thing in the diagnostics feature that is a
  /// preference at all. Debug events are the ones written on the assumption
  /// nobody is reading — a position poll, a frame decision — and a beta tester
  /// carrying them for a week would be carrying a log rotated past every event
  /// worth having.
  static const verboseLogging = 'verbose_logging';

  const SettingKeys._();
}
