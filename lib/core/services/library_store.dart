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

  /// Where a like goes after it has been written down.
  ///
  /// Both roles set it and each does something different with it: the phone
  /// queues the like for the computer, and the computer moves the library
  /// version so that paired phones come and look. What they have in common is
  /// that neither belongs in a store whose job is to hold a library.
  ///
  /// A hook rather than two public methods, one per role, because every screen
  /// would then have to know which half of the app it was running in before it
  /// could fill in a heart. One call — [setLiked] — stores the like and starts
  /// whatever has to happen next.
  void Function(Track track, bool liked)? likeSink;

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

  /// The twenty newest albums, held rather than derived on demand.
  ///
  /// Cached because two things now *select* it — the desktop sidebar's rail and
  /// the phone's Home — and a getter that builds a fresh list on every call
  /// compares unequal to its own previous answer, which turns every selector
  /// watching it into an unconditional rebuild. The store notifies on every
  /// play, so that is a sidebar rebuilding once per song rather than once per
  /// library reload.
  List<Album> get recentlyAddedAlbums => _recentlyAddedAlbums;
  List<Album> _recentlyAddedAlbums = const [];

  /// Liked songs, most recently hearted first.
  ///
  /// Held rather than filtered on demand, for exactly the reason spelled out
  /// above [recentlyAddedAlbums] and rather more sharply: this one is destined
  /// for a shelf on Home and a screen of its own, both of which will `select`
  /// it. A getter returning `_tracks.where(...).toList()` compares unequal to
  /// its own previous answer every time it is called, so every notification —
  /// including one per song played — would rebuild both of them.
  ///
  /// Recomputed in [reload] and in [setLiked], which between them are the only
  /// two things that can change it.
  List<Track> get likedTracks => _likedTracks;
  List<Track> _likedTracks = const [];

  int get likedCount => _likedTracks.length;

  /// Whether [trackId] is liked, without a database read.
  bool isLiked(String trackId) => trackById(trackId)?.liked ?? false;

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
    _recentlyAddedAlbums = ([..._albums]
          ..sort((a, b) => b.dateAdded.compareTo(a.dateAdded)))
        .take(20)
        .toList();
    _rebuildLiked();
    notifyListeners();
  }

  /// Puts the liked list back in the order the likes were made.
  ///
  /// Most recently hearted first, which is the order every other music app
  /// uses and the only one anybody can predict. Two rows can share a hash — the
  /// same audio filed twice under different names — and both appear, because
  /// the like is about the recording rather than about either copy of it.
  void _rebuildLiked() {
    _likedTracks = _tracks.where((t) => t.liked).toList()
      ..sort((a, b) {
        final byRecency = b.likedAt!.compareTo(a.likedAt!);
        // Two likes can land in the same millisecond — a whole library
        // arriving from the computer in one sync does exactly that. `sort` is
        // not stable, so without a tie-break those songs would swap places
        // every time the library was reloaded.
        return byRecency != 0 ? byRecency : compareTracksByTitle(a, b);
      });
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

  /// Likes or unlikes a song, and starts telling the computer about it.
  ///
  /// Written to the overlay first and sent second, in that order and never the
  /// other way round. The heart has to be true the instant it is tapped —
  /// including on a phone with no computer in sight — and a like that reached
  /// the network but not the disk would vanish on the next launch of the app
  /// that made it.
  ///
  /// Does nothing at all when the answer is already what was asked for, so a
  /// screen that calls this on every rebuild cannot fill the outbox with
  /// repetitions of a fact the computer already has.
  void setLiked(String trackId, bool liked) {
    final index = _tracks.indexWhere((t) => t.id == trackId);
    if (index == -1) return;
    final current = _tracks[index];
    if (current.liked == liked) return;

    final at = DateTime.now();
    _db.setLiked(current.hash, liked, at: liked ? at : null);

    // Every row with the same audio, not only the one that was tapped. The
    // like is keyed by hash, so a second copy of the song filed elsewhere in
    // the library is already liked in the database — leaving the in-memory
    // list disagreeing would show one of them hollow until the next reload.
    for (var i = 0; i < _tracks.length; i++) {
      if (_tracks[i].hash == current.hash) {
        _tracks[i] = _tracks[i].copyWith(
          likedAt: liked ? at : null,
          clearLiked: !liked,
        );
      }
    }
    _rebuildLiked();

    likeSink?.call(_tracks[index], liked);
    notifyListeners();
  }

  /// Flips a like. What a heart button actually does.
  void toggleLiked(String trackId) =>
      setLiked(trackId, !(trackById(trackId)?.liked ?? false));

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
    // The liked list holds the same objects this just replaced, so a liked
    // song played now would otherwise keep the count it had before until
    // something else reloaded the library.
    if (current.liked) _rebuildLiked();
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
