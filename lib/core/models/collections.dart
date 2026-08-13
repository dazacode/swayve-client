import 'artist_profile.dart';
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

/// An artist, derived from the track list, plus whatever has been written
/// about them.
class Artist {
  Artist({
    required this.key,
    required this.taggedName,
    required this.tracks,
    this.profile,
  });

  /// Stable identity: the normalised name every song's tags agree on.
  ///
  /// Held rather than derived from [name], because [name] is what should
  /// appear on screen and a profile is allowed to correct it. Deriving the key
  /// from the corrected name would move the artist the moment they were
  /// renamed, and the profile keyed under the old name would come unstuck from
  /// the songs that produced it.
  final String key;

  /// What the songs' own tags call them.
  final String taggedName;

  final List<Track> tracks;

  /// The editable details, when someone has filled them in. Null for the
  /// overwhelming majority of a library, which is only ever songs.
  final ArtistProfile? profile;

  /// The name to put on screen: the corrected one when there is one.
  String get name {
    final corrected = profile?.name?.trim();
    return corrected == null || corrected.isEmpty ? taggedName : corrected;
  }

  /// True when the picture below is genuinely of the artist rather than a
  /// record sleeve standing in for one.
  bool get hasPhoto => profile?.hasImage ?? false;

  /// The picture to show. A real photograph wins; otherwise one of their
  /// covers, which is better than a blank circle and is what this showed
  /// before profiles existed.
  String? get artworkPath {
    final photo = profile?.imagePath;
    if (photo != null && photo.isNotEmpty) return photo;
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
///
/// [profiles] is keyed the same way the groups are, so an artist with details
/// filled in carries them out of here without any caller having to look them
/// up a second time.
List<Artist> groupIntoArtists(
  List<Track> tracks, {
  Map<String, ArtistProfile> profiles = const {},
}) {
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
      .map((e) => Artist(
            key: e.key,
            taggedName: names[e.key]!,
            tracks: e.value..sort(compareTracksByTitle),
            profile: profiles[e.key],
          ))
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
