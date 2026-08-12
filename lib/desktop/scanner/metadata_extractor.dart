import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../core/audio/audio_quality.dart';
import '../../core/audio/audio_spec_reader.dart';

/// Metadata pulled out of an audio file, already normalised and with sensible
/// fallbacks applied.
class ExtractedMetadata {
  const ExtractedMetadata({
    required this.title,
    required this.artist,
    required this.albumArtist,
    required this.album,
    required this.duration,
    this.trackNumber,
    this.discNumber,
    this.year,
    this.genre,
    this.artwork,
    this.artworkMimeType,
    this.usedFallback = false,
    this.spec = AudioSpec.unknown,
  });

  final String title;
  final String artist;
  final String albumArtist;
  final String album;
  final Duration duration;
  final int? trackNumber;
  final int? discNumber;
  final int? year;
  final String? genre;
  final Uint8List? artwork;
  final String? artworkMimeType;

  /// True when tags were missing or unreadable and the filename was used.
  final bool usedFallback;

  /// What the audio stream actually is, read from the file's own headers.
  final AudioSpec spec;

  ExtractedMetadata withSpec(AudioSpec spec) => ExtractedMetadata(
        title: title,
        artist: artist,
        albumArtist: albumArtist,
        album: album,
        duration: duration,
        trackNumber: trackNumber,
        discNumber: discNumber,
        year: year,
        genre: genre,
        artwork: artwork,
        artworkMimeType: artworkMimeType,
        usedFallback: usedFallback,
        spec: spec,
      );
}

const _unknownArtist = 'Unknown Artist';
const _unknownAlbum = 'Unknown Album';

/// Reads embedded tags, falling back to the file and folder names.
///
/// Never throws: an unreadable or tagless file still produces a usable track so
/// the library doesn't silently drop songs.
ExtractedMetadata extractMetadata(
  File file, {
  String? libraryRoot,
  bool readArtwork = true,
}) {
  final fallback = _fromPath(file.path, libraryRoot);

  // `readAllMetadata` returns the package's sealed `ParserTag`, which isn't
  // exported by name — the concrete subtypes are, so pattern matching on
  // `Object` gives us everything we need.
  final Object tag;
  try {
    tag = readAllMetadata(file, getImage: readArtwork);
  } catch (_) {
    // Corrupt, truncated or simply untagged — the filename fallback stands.
    // The audio stream itself is a separate question, and one the container
    // headers can still answer, so an untagged FLAC is still known to be
    // lossless.
    return fallback.withSpec(readAudioSpec(file, duration: fallback.duration));
  }

  final raw = _mapTag(tag);
  final pictures = raw.pictures;
  final cover = _pickCover(pictures);

  final title = _clean(raw.title) ?? fallback.title;
  final artist = _clean(raw.artist) ?? fallback.artist;
  final album = _clean(raw.album) ?? fallback.album;
  final albumArtist = _clean(raw.albumArtist) ?? artist;

  return ExtractedMetadata(
    title: title,
    artist: artist,
    albumArtist: albumArtist,
    album: album,
    duration: raw.duration ?? Duration.zero,
    trackNumber: raw.trackNumber ?? fallback.trackNumber,
    discNumber: raw.discNumber,
    year: raw.year,
    genre: _clean(raw.genre),
    artwork: cover?.bytes,
    artworkMimeType: cover?.mimetype,
    usedFallback: _clean(raw.title) == null,
    // The tags supply a sample rate and bitrate; the container headers supply
    // bit depth and settle whether an `.m4a` is ALAC or AAC. Both are needed
    // before this app is willing to print the word "lossless".
    spec: readAudioSpec(
      file,
      taggedSampleRate: raw.sampleRate,
      taggedBitrate: raw.bitrate,
      duration: raw.duration,
    ),
  );
}

/// Picks the front cover when a file carries several images.
Picture? _pickCover(List<Picture> pictures) {
  if (pictures.isEmpty) return null;
  for (final picture in pictures) {
    if (picture.pictureType == PictureType.coverFront) return picture;
  }
  return pictures.first;
}

class _RawTag {
  _RawTag({
    this.title,
    this.artist,
    this.albumArtist,
    this.album,
    this.trackNumber,
    this.discNumber,
    this.duration,
    this.pictures = const [],
    this.sampleRate,
    this.bitrate,
    this.year,
    this.genre,
  });

  final String? title;
  final String? artist;
  final String? albumArtist;
  final String? album;
  final int? trackNumber;
  final int? discNumber;
  final Duration? duration;
  final List<Picture> pictures;

  /// Samples per second, as the container reported it.
  final int? sampleRate;

  /// Bits per second — the package reports this in bits, not kilobits.
  final int? bitrate;

  final int? year;
  final String? genre;
}

/// Containers disagree about how to store a release date: an integer, a full
/// `DateTime`, or a list of them. All anyone wants back is the year.
int? _yearOf(Object? value) => switch (value) {
      final int year => year >= 1 && year <= 9999 ? year : null,
      final DateTime date => date.year,
      final List<DateTime> dates => dates.isEmpty ? null : dates.first.year,
      _ => null,
    };

/// Maps each container's tag model onto the fields this app cares about.
///
/// Done by hand rather than through the package's generic `readMetadata` so
/// that artist (TPE1) and album artist (TPE2) stay distinct — the generic
/// reader collapses them.
_RawTag _mapTag(Object tag) {
  switch (tag) {
    case Mp3Metadata m:
      return _RawTag(
        title: m.songName,
        artist: m.leadPerformer ?? m.originalArtist ?? m.bandOrOrchestra,
        albumArtist: m.bandOrOrchestra,
        album: m.album,
        trackNumber: m.trackNumber,
        discNumber: m.discNumber ?? _leadingInt(m.partOfSet),
        duration: m.duration,
        pictures: m.pictures,
        sampleRate: m.samplerate,
        bitrate: m.bitrate,
        year: _yearOf(m.year),
        genre: m.genres.firstOrNull,
      );
    case Mp4Metadata m:
      return _RawTag(
        title: m.title,
        artist: m.artist,
        albumArtist: m.artist,
        album: m.album,
        trackNumber: m.trackNumber,
        discNumber: m.discNumber,
        duration: m.duration,
        pictures: [if (m.picture != null) m.picture!],
        sampleRate: m.sampleRate,
        bitrate: m.bitrate,
        year: _yearOf(m.year),
        genre: m.genre,
      );
    case VorbisMetadata m:
      return _RawTag(
        title: m.title.firstOrNull,
        artist: m.artist.firstOrNull,
        albumArtist: _vorbisAlbumArtist(m),
        album: m.album.firstOrNull,
        trackNumber: m.trackNumber.firstOrNull,
        discNumber: m.discNumber,
        duration: m.duration,
        pictures: m.pictures,
        sampleRate: m.sampleRate,
        bitrate: m.bitrate,
        year: _yearOf(m.date),
        genre: m.genres.firstOrNull,
      );
    case RiffMetadata m:
      return _RawTag(
        title: m.title,
        artist: m.artist,
        albumArtist: m.artist,
        album: m.album,
        trackNumber: m.trackNumber,
        duration: m.duration,
        pictures: m.pictures,
        sampleRate: m.samplerate,
        bitrate: m.bitrate,
        year: _yearOf(m.year),
        genre: m.genre,
      );
    case ApeMetadata m:
      return _RawTag(
        title: m.title,
        artist: m.artist,
        albumArtist: m.albumArtist,
        album: m.album,
        trackNumber: m.trackNumber,
        discNumber: m.discNumber,
        duration: m.duration,
        pictures: m.pictures,
        sampleRate: m.sampleRate,
        bitrate: m.bitrate,
        year: _yearOf(m.date),
        genre: m.genres.firstOrNull,
      );
    default:
      // A container the package learns to parse in a future version: fall back
      // to the filename rather than dropping the file.
      return _RawTag();
  }
}

/// Vorbis comments have no dedicated album-artist field; the convention is an
/// `ALBUMARTIST` (or `ALBUM ARTIST`) key, which the parser keeps in `unknowns`.
String? _vorbisAlbumArtist(VorbisMetadata m) {
  for (final entry in m.unknowns.entries) {
    final key = entry.key.toUpperCase().replaceAll(RegExp(r'[\s_]'), '');
    if (key == 'ALBUMARTIST') return entry.value;
  }
  return null;
}

String? _clean(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  // Some taggers pad fields with NUL bytes.
  final stripped = trimmed.replaceAll(String.fromCharCode(0), '').trim();
  return stripped.isEmpty ? null : stripped;
}

int? _leadingInt(String? value) {
  if (value == null) return null;
  final match = RegExp(r'^\s*(\d+)').firstMatch(value);
  return match == null ? null : int.tryParse(match.group(1)!);
}

final _leadingTrackNumber = RegExp(r'^\s*(\d{1,3})\s*[-._)\]]?\s+');
final _artistTitleSplit = RegExp(r'\s+-\s+');

/// Derives everything we can from `…/Artist/Album/01 - Title.mp3`.
///
/// Folder names are only trusted *below* [libraryRoot]. A song sitting loose in
/// the music folder has no album folder above it, so guessing one from the root
/// directory would label it after the user's folder rather than admitting the
/// tag is missing.
ExtractedMetadata _fromPath(String path, String? libraryRoot) {
  final basename = p.basenameWithoutExtension(path);
  final (albumDir, artistDir) = _folderContext(path, libraryRoot);

  var working = basename.trim();
  int? trackNumber;

  final numberMatch = _leadingTrackNumber.firstMatch(working);
  if (numberMatch != null) {
    trackNumber = int.tryParse(numberMatch.group(1)!);
    working = working.substring(numberMatch.end).trim();
  }

  var title = working.isEmpty ? basename : working;
  String? artist;

  // "Artist - Title" is the most common untagged layout.
  final parts = title.split(_artistTitleSplit);
  if (parts.length >= 2 && parts.first.trim().isNotEmpty) {
    artist = parts.first.trim();
    title = parts.sublist(1).join(' - ').trim();
  }

  // "Artist - Album" folder names are common too.
  var album = albumDir;
  var folderArtist = artistDir;
  if (albumDir != null) {
    final albumParts = albumDir.split(_artistTitleSplit);
    if (albumParts.length >= 2) {
      folderArtist = albumParts.first.trim();
      album = albumParts.sublist(1).join(' - ').trim();
    }
  }

  final resolvedArtist = artist ?? _plausibleName(folderArtist) ?? _unknownArtist;

  return ExtractedMetadata(
    title: title.isEmpty ? basename : title,
    artist: resolvedArtist,
    albumArtist: resolvedArtist,
    album: _plausibleName(album) ?? _unknownAlbum,
    duration: Duration.zero,
    trackNumber: trackNumber,
    usedFallback: true,
  );
}

/// The album and artist folders above a file, if they exist inside the library.
///
/// Returns `(album, artist)`; either can be null when the file isn't nested
/// deeply enough for that folder to mean anything.
(String?, String?) _folderContext(String path, String? libraryRoot) {
  final parent = p.dirname(path);

  if (libraryRoot == null) {
    return (p.basename(parent), p.basename(p.dirname(parent)));
  }

  final relative = p.relative(parent, from: libraryRoot);
  if (relative == '.' || relative.startsWith('..')) {
    // Directly in the music folder (or outside it entirely).
    return (null, null);
  }

  final segments = p.split(relative).where((s) => s.isNotEmpty).toList();
  return (
    segments.isNotEmpty ? segments.last : null,
    segments.length >= 2 ? segments[segments.length - 2] : null,
  );
}

/// Rejects folder names that are drive roots or obvious library roots so we
/// don't label a song's album "Music" or "C:".
String? _plausibleName(String? name) {
  final value = name?.trim();
  if (value == null || value.isEmpty) return null;
  if (value == '.' || value == p.separator) return null;
  if (value.startsWith('.')) return null;
  if (RegExp(r'^[A-Za-z]:[\\/]?$').hasMatch(value)) return null;
  const generic = {'music', 'musik', 'my music', 'downloads', 'itunes'};
  if (generic.contains(value.toLowerCase())) return null;
  return value;
}
