/// A correction to what a file's tags say.
///
/// Every field is nullable and null means "no opinion" — the scanned value
/// stands. That is what makes an album-wide edit possible without flattening
/// the songs inside it: setting only [album] and [year] across twelve tracks
/// leaves twelve different titles and twelve track numbers exactly as they were.
///
/// Identified by the file's content hash rather than a track id, so a
/// correction survives renaming the file, moving it, and the "Rebuild library"
/// button that throws away every id in the database.
library;

import 'package:sqlite3/sqlite3.dart';

/// Where a correction came from. Shown in the editor so an accepted lookup can
/// be told apart from something typed by hand.
abstract final class EditSource {
  static const manual = 'manual';
  static const musicBrainz = 'musicbrainz';

  /// Copied from another track already in this library, via the metadata
  /// resolver's local-library source — not somebody typing.
  static const local = 'local';

  static const _pluginPrefix = 'plugin:';

  /// The source string for a correction accepted from [pluginId]'s metadata
  /// search — `plugin:<id>` rather than one enum member per plugin, since the
  /// set of plugins that can answer a metadata lookup is open-ended and this
  /// model has no business knowing what any of them are called.
  static String plugin(String pluginId) => '$_pluginPrefix$pluginId';

  /// The plugin id a `plugin:<id>` source names, or null for every other
  /// source.
  static String? pluginIdOf(String? source) =>
      source != null && source.startsWith(_pluginPrefix)
          ? source.substring(_pluginPrefix.length)
          : null;

  /// A sentence naming where [source] came from.
  ///
  /// [pluginName] resolves a plugin id to what a person calls it — this
  /// model has no access to the plugin registry, so the caller supplies it.
  /// Falls back to the bare id when the caller has none to offer, or when
  /// the plugin that made the correction has since been removed.
  static String label(String? source, {String Function(String pluginId)? pluginName}) {
    final pluginId = pluginIdOf(source);
    if (pluginId != null) {
      return 'From ${pluginName?.call(pluginId) ?? pluginId}';
    }
    return switch (source) {
      musicBrainz => 'From MusicBrainz',
      local => 'From your library',
      manual => 'Edited here',
      _ => 'Edited here',
    };
  }

  const EditSource._();
}

class TrackEdit {
  TrackEdit({
    required this.hash,
    this.title,
    this.artist,
    this.albumArtist,
    this.album,
    this.trackNumber,
    this.discNumber,
    this.year,
    this.genre,
    this.artworkPath,
    this.source = EditSource.manual,
    DateTime? editedAt,
  }) : editedAt = editedAt ?? DateTime.now();

  /// SHA-256 of the file this corrects.
  final String hash;

  final String? title;
  final String? artist;
  final String? albumArtist;
  final String? album;
  final int? trackNumber;
  final int? discNumber;
  final int? year;
  final String? genre;

  /// A replacement cover, when one was chosen or fetched.
  final String? artworkPath;

  final String source;
  final DateTime editedAt;

  /// True when nothing is actually overridden.
  bool get isEmpty =>
      title == null &&
      artist == null &&
      albumArtist == null &&
      album == null &&
      trackNumber == null &&
      discNumber == null &&
      year == null &&
      genre == null &&
      artworkPath == null;

  bool get isNotEmpty => !isEmpty;

  /// The names of the fields this actually changes, for the editor to mark.
  Set<String> get changedFields => {
        if (title != null) 'title',
        if (artist != null) 'artist',
        if (albumArtist != null) 'albumArtist',
        if (album != null) 'album',
        if (trackNumber != null) 'trackNumber',
        if (discNumber != null) 'discNumber',
        if (year != null) 'year',
        if (genre != null) 'genre',
        if (artworkPath != null) 'artwork',
      };

  /// Copies with `clear*` flags, because a null argument here means "leave it
  /// alone" and there has to be some way to say "stop overriding this".
  TrackEdit copyWith({
    String? title,
    String? artist,
    String? albumArtist,
    String? album,
    int? trackNumber,
    int? discNumber,
    int? year,
    String? genre,
    String? artworkPath,
    String? source,
    bool clearTitle = false,
    bool clearArtist = false,
    bool clearAlbumArtist = false,
    bool clearAlbum = false,
    bool clearTrackNumber = false,
    bool clearDiscNumber = false,
    bool clearYear = false,
    bool clearGenre = false,
    bool clearArtwork = false,
  }) {
    return TrackEdit(
      hash: hash,
      title: clearTitle ? null : (title ?? this.title),
      artist: clearArtist ? null : (artist ?? this.artist),
      albumArtist: clearAlbumArtist ? null : (albumArtist ?? this.albumArtist),
      album: clearAlbum ? null : (album ?? this.album),
      trackNumber: clearTrackNumber ? null : (trackNumber ?? this.trackNumber),
      discNumber: clearDiscNumber ? null : (discNumber ?? this.discNumber),
      year: clearYear ? null : (year ?? this.year),
      genre: clearGenre ? null : (genre ?? this.genre),
      artworkPath: clearArtwork ? null : (artworkPath ?? this.artworkPath),
      source: source ?? this.source,
    );
  }

  static TrackEdit fromRow(Row row) => TrackEdit(
        hash: row['hash'] as String,
        title: row['title'] as String?,
        artist: row['artist'] as String?,
        albumArtist: row['album_artist'] as String?,
        album: row['album'] as String?,
        trackNumber: row['track_number'] as int?,
        discNumber: row['disc_number'] as int?,
        year: row['year'] as int?,
        genre: row['genre'] as String?,
        artworkPath: row['artwork_path'] as String?,
        source: (row['source'] as String?) ?? EditSource.manual,
        editedAt:
            DateTime.fromMillisecondsSinceEpoch(row['edited_at'] as int? ?? 0),
      );

  @override
  String toString() =>
      'TrackEdit(${hash.substring(0, 8)}: ${changedFields.join(', ')})';
}
