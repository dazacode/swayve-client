import 'library_store.dart';

/// The honest shape of a library, for the one moment that gets to say so out
/// loud: right after it has just been set up.
///
/// [topArtist] and [oldestYear] are null below [minimumSongsForFacts] rather
/// than a guess dressed as an observation — the same rule
/// `discovery.dart`'s `minimumAlbumsToDig` holds the Dig shelf to, applied
/// here to the two claims a library reveal can get away with making about a
/// handful of songs. A three-song test library gets counts and nothing else.
class LibraryFacts {
  const LibraryFacts({
    required this.songs,
    required this.albums,
    required this.artists,
    this.topArtist,
    this.oldestYear,
  });

  final int songs;
  final int albums;
  final int artists;

  /// The most-represented artist by track count, or null when the library is
  /// too small for "most of it" to mean anything, or when there is a tie for
  /// first and no honest way to name one of them.
  final String? topArtist;

  /// The earliest release year carried by any track, or null when nothing in
  /// the library names one, or the library is too small to trust the answer.
  final int? oldestYear;

  /// Below this many songs, "most of it is X" or "the oldest is from Y" reads
  /// as a guess dressed as an insight rather than as a fact about a real
  /// collection.
  static const int minimumSongsForFacts = 20;

  static LibraryFacts of(LibraryStore library) {
    final songs = library.trackCount;
    final albums = library.albumCount;
    final artistList = library.artists;

    String? topArtist;
    int? oldestYear;

    if (songs >= minimumSongsForFacts) {
      if (artistList.isNotEmpty) {
        final mostTracks = artistList
            .map((artist) => artist.tracks.length)
            .reduce((a, b) => a > b ? a : b);
        final leaders = artistList.where(
          (artist) => artist.tracks.length == mostTracks,
        );
        // A single song each, or a tie for first, says nothing true about
        // "most of it" — silence is the honest answer then too.
        if (mostTracks > 1 && leaders.length == 1) {
          topArtist = leaders.first.name;
        }
      }

      final now = DateTime.now().year;
      final years = library.allTracks
          .map((track) => track.year)
          .whereType<int>()
          .where((year) => year > 1900 && year <= now)
          .toList();
      if (years.isNotEmpty) {
        oldestYear = years.reduce((a, b) => a < b ? a : b);
      }
    }

    return LibraryFacts(
      songs: songs,
      albums: albums,
      artists: artistList.length,
      topArtist: topArtist,
      oldestYear: oldestYear,
    );
  }

  /// One quiet sentence built from whichever facts cleared the threshold, or
  /// null when neither did. Never forces both into one sentence if only one
  /// is true.
  String? get sentence {
    final artistPart = topArtist == null ? null : 'Most of it is $topArtist.';
    final yearPart = oldestYear == null
        ? null
        : 'The oldest track is from $oldestYear.';
    if (artistPart == null && yearPart == null) return null;
    return [artistPart, yearPart].whereType<String>().join(' ');
  }
}
