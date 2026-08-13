import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import '../models/artist_profile.dart';
import '../models/collections.dart';
import '../models/track.dart';

/// The in-memory view of whatever library this device holds.
///
/// Both roles use it: on the desktop it reflects the scanned music folder, on
/// the phone it reflects the synced mirror. Albums and artists are derived here
/// rather than stored, so there is exactly one source of truth — the track
/// table — and grouping can never drift out of date.
class LibraryStore extends ChangeNotifier {
  LibraryStore(this._db);

  final AppDatabase _db;

  List<Track> _tracks = const [];
  List<Album> _albums = const [];
  List<Artist> _artists = const [];
  Map<String, ArtistProfile> _artistProfiles = const {};

  List<Track> get tracks => _tracks;
  List<Album> get albums => _albums;
  List<Artist> get artists => _artists;

  /// Artist details, by the same key the groupings use. Read here rather than
  /// per screen so a profile that changed shows up everywhere at once.
  Map<String, ArtistProfile> get artistProfiles => _artistProfiles;

  ArtistProfile? artistProfile(String key) =>
      _artistProfiles[key.trim().toLowerCase()];

  bool get isEmpty => _tracks.isEmpty;
  int get trackCount => _tracks.length;

  /// Tracks whose audio is stored on this device.
  List<Track> get downloadedTracks =>
      _tracks.where((t) => t.syncState == SyncState.downloaded).toList();

  int get downloadedCount =>
      _tracks.where((t) => t.syncState == SyncState.downloaded).length;

  /// Bytes of audio this device is holding.
  ///
  /// Counted from the size of the *local* file, not the computer's. Once a
  /// track can arrive converted the two differ by a factor of five, and adding
  /// up the wrong one would put a storage figure on screen that no amount of
  /// deleting could ever make true.
  int get storageUsedBytes => _tracks
      .where((t) => t.syncState == SyncState.downloaded && t.localPath != null)
      .fold(0, (total, t) => total + t.heldSize);

  /// Newest first, by the time the file appeared in the library.
  List<Track> get recentlyAdded {
    final sorted = [..._tracks]..sort(compareTracksByDateAddedDesc);
    return sorted.take(40).toList();
  }

  List<Album> get recentlyAddedAlbums {
    final sorted = [..._albums]
      ..sort((a, b) => b.dateAdded.compareTo(a.dateAdded));
    return sorted.take(20).toList();
  }

  List<Track> get recentlyPlayed {
    final played = _tracks.where((t) => t.lastPlayed != null).toList()
      ..sort((a, b) => b.lastPlayed!.compareTo(a.lastPlayed!));
    return played.take(20).toList();
  }

  /// Re-reads the table and re-derives every grouping.
  void reload() {
    _tracks = _db.allTracks()..sort(compareTracksByTitle);
    _albums = groupIntoAlbums(_tracks);
    _artistProfiles = _db.allArtistProfiles();
    _artists = groupIntoArtists(_tracks, profiles: _artistProfiles);
    notifyListeners();
  }

  Track? trackById(String id) {
    for (final track in _tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  Album? albumByKey(String key) {
    for (final album in _albums) {
      if (album.key == key) return album;
    }
    return null;
  }

  Artist? artistByKey(String key) {
    for (final artist in _artists) {
      if (artist.key == key) return artist;
    }
    return null;
  }

  /// Local, offline substring search across titles, artists and albums.
  SearchResults search(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const SearchResults.empty();

    bool matches(String value) => value.toLowerCase().contains(needle);

    final tracks = _tracks
        .where((t) => matches(t.title) || matches(t.artist) || matches(t.album))
        .take(60)
        .toList();
    final albums =
        _albums.where((a) => matches(a.name) || matches(a.artist)).take(24).toList();
    final artists = _artists.where((a) => matches(a.name)).take(24).toList();

    return SearchResults(tracks: tracks, albums: albums, artists: artists);
  }

  /// Records a play so the home screen can show "Recently played".
  void registerPlay(String trackId) {
    _db.markPlayed(trackId, DateTime.now());
    final index = _tracks.indexWhere((t) => t.id == trackId);
    if (index == -1) return;
    final current = _tracks[index];
    _tracks[index] = current.copyWith(
      lastPlayed: DateTime.now(),
      playCount: current.playCount + 1,
    );
    notifyListeners();
  }
}

class SearchResults {
  const SearchResults({
    required this.tracks,
    required this.albums,
    required this.artists,
  });

  const SearchResults.empty()
      : tracks = const [],
        albums = const [],
        artists = const [];

  final List<Track> tracks;
  final List<Album> albums;
  final List<Artist> artists;

  bool get isEmpty => tracks.isEmpty && albums.isEmpty && artists.isEmpty;
  int get total => tracks.length + albums.length + artists.length;
}
