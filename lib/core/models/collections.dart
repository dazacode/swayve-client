import 'track.dart';

/// An album, derived from the track list rather than stored separately.
///
/// Grouping is computed on demand: a personal library is small enough that
/// re-deriving albums is cheaper than keeping a second table in sync.
class Album {
  Album({
    required this.key,
    required this.name,
    required this.artist,
    required this.tracks,
  });

  final String key;
  final String name;
  final String artist;
  final List<Track> tracks;

  String? get artworkPath {
    for (final track in tracks) {
      if (track.artworkPath != null) return track.artworkPath;
    }
    return null;
  }

  Duration get duration =>
      tracks.fold(Duration.zero, (total, t) => total + t.duration);

  int get downloadedCount =>
      tracks.where((t) => t.syncState == SyncState.downloaded).length;

  bool get isFullyDownloaded =>
      tracks.isNotEmpty && downloadedCount == tracks.length;

  DateTime get dateAdded => tracks
      .map((t) => t.dateAdded)
      .reduce((a, b) => a.isAfter(b) ? a : b);
}

/// An artist, derived from the track list.
class Artist {
  Artist({required this.name, required this.tracks});

  final String name;
  final List<Track> tracks;

  String get key => name.trim().toLowerCase();

  String? get artworkPath {
    for (final track in tracks) {
      if (track.artworkPath != null) return track.artworkPath;
    }
    return null;
  }

  int get albumCount => tracks.map((t) => t.albumKey).toSet().length;

  int get downloadedCount =>
      tracks.where((t) => t.syncState == SyncState.downloaded).length;
}

/// Groups tracks into albums, ordered by disc then track number.
List<Album> groupIntoAlbums(List<Track> tracks) {
  final buckets = <String, List<Track>>{};
  for (final track in tracks) {
    buckets.putIfAbsent(track.albumKey, () => []).add(track);
  }

  final albums = buckets.entries.map((entry) {
    final items = entry.value..sort(compareTracksInAlbum);
    return Album(
      key: entry.key,
      name: items.first.album,
      artist: items.first.albumArtist,
      tracks: items,
    );
  }).toList();

  albums.sort((a, b) {
    final byArtist = a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
    if (byArtist != 0) return byArtist;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return albums;
}

/// Groups tracks by album artist, falling back to the track artist.
List<Artist> groupIntoArtists(List<Track> tracks) {
  final buckets = <String, List<Track>>{};
  final names = <String, String>{};
  for (final track in tracks) {
    final name = track.albumArtist.trim().isEmpty
        ? track.artist
        : track.albumArtist;
    final key = name.trim().toLowerCase();
    names[key] = name;
    buckets.putIfAbsent(key, () => []).add(track);
  }

  final artists = buckets.entries
      .map((e) => Artist(name: names[e.key]!, tracks: e.value..sort(compareTracksByTitle)))
      .toList();
  artists.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return artists;
}

/// Album ordering: disc number, then track number, then title.
int compareTracksInAlbum(Track a, Track b) {
  final discA = a.discNumber ?? 1;
  final discB = b.discNumber ?? 1;
  if (discA != discB) return discA.compareTo(discB);

  final numA = a.trackNumber ?? 1 << 30;
  final numB = b.trackNumber ?? 1 << 30;
  if (numA != numB) return numA.compareTo(numB);

  return compareTracksByTitle(a, b);
}

int compareTracksByTitle(Track a, Track b) =>
    a.title.toLowerCase().compareTo(b.title.toLowerCase());

int compareTracksByDateAddedDesc(Track a, Track b) =>
    b.dateAdded.compareTo(a.dateAdded);
