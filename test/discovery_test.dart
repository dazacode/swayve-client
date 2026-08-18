import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/features/home/discovery.dart';

/// What "Dig something up" is allowed to say, and what it has to refuse to.
///
/// Two things are being pinned here. The first is that the scorer is a pure
/// function of its arguments: the same library and the same `now` produce the
/// same shelf, twice in a row and after a restart, because a suggestion that
/// rearranges itself under somebody's thumb is not a suggestion. The second is
/// that it declines — a library too thin to have an opinion about gets an empty
/// list rather than a shuffle dressed up as one.
void main() {
  Track song(
    String id, {
    required String album,
    required String artist,
    required DateTime added,
    int index = 0,
    int plays = 0,
    int skips = 0,
    int completions = 0,
    bool liked = false,
    DateTime? lastPlayed,
    String? origin,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: '$album, track ${index + 1}',
      artist: artist,
      albumArtist: artist,
      album: album,
      trackNumber: index + 1,
      duration: const Duration(minutes: 4),
      format: 'flac',
      fileSize: 30 * 1024 * 1024,
      dateAdded: added,
      lastModified: added,
      originDeviceId: origin,
      syncState: SyncState.downloaded,
      playCount: plays,
      skipCount: skips,
      completedCount: completions,
      lastPlayed: lastPlayed,
      likedAt: liked ? DateTime(2026) : null,
    );
  }

  /// One album, with every listening fact loaded onto its first track.
  ///
  /// Built by hand rather than through [groupIntoAlbums] so a test can say
  /// "this record was played ten times and skipped twice" in one line. The key
  /// is minted with [Track.albumKeyFor] all the same, because the day-to-day
  /// jitter is seeded from it and a made-up key would be testing a string this
  /// app never produces.
  Album record(
    String name, {
    String artist = 'Some Artist',
    int plays = 0,
    int skips = 0,
    int completions = 0,
    int likes = 0,
    DateTime? added,
    DateTime? lastPlayed,
    List<String?> origins = const [null],
  }) {
    final when = added ?? DateTime(2024);
    return Album(
      key: Track.albumKeyFor(artist, name),
      name: name,
      artist: artist,
      tracks: [
        for (var i = 0; i < origins.length; i++)
          song(
            '$name-$i',
            album: name,
            artist: artist,
            added: when,
            index: i,
            plays: i == 0 ? plays : 0,
            skips: i == 0 ? skips : 0,
            completions: i == 0 ? completions : 0,
            liked: i < likes,
            lastPlayed: i == 0 ? lastPlayed : null,
            origin: origins[i],
          ),
      ],
    );
  }

  /// Enough albums to clear [minimumAlbumsToDig], each with its own artist.
  ///
  /// [plays] is what separates the two uses. At zero these are ballast: old,
  /// untouched records that score under the baseline and never appear, so a
  /// test can watch one or two interesting albums on their own. Given a few
  /// plays they all score identically, which leaves the jitter as the only
  /// thing ordering them — the state the day-to-day tests need.
  List<Album> filler({int count = minimumAlbumsToDig + 4, int plays = 0}) {
    return [
      for (var i = 0; i < count; i++)
        record(
          'Filler ${i.toString().padLeft(2, '0')}',
          artist: 'Filler Artist ${i.toString().padLeft(2, '0')}',
          plays: plays,
        ),
    ];
  }

  final thisPhone = MusicLibrary.onThisDevice(
    name: 'This iPhone',
    trackCount: 40,
  );
  const alexsLibrary = MusicLibrary(
    id: 'device-alex',
    name: "Alex's Library",
    kind: LibraryKind.sharedLibrary,
    trackCount: 900,
  );
  final youtube = MusicLibrary.forPlugin(
    pluginId: 'youtube',
    name: 'YouTube',
    trackCount: 0,
    grant: LibraryGrant.streamOnly,
  );
  final libraries = [thisPhone, alexsLibrary, youtube];

  List<String> keysOf(List<DiscoveryPick> picks) =>
      [for (final pick in picks) pick.album.key];

  group('the shelf holds still', () {
    test('two calls on the same day return the same order', () {
      final albums = filler(plays: 3);

      final morning = digCandidates(
        albums: albums,
        libraries: libraries,
        now: DateTime(2026, 8, 17, 9, 30),
      );
      final lateThatNight = digCandidates(
        albums: albums,
        libraries: libraries,
        now: DateTime(2026, 8, 17, 23, 5),
      );

      expect(morning, isNotEmpty);
      expect(keysOf(lateThatNight), keysOf(morning));
    });

    test('a second call on identical input is identical, not merely similar',
        () {
      // The one that would fail on an unseeded `Random()`, on `String.hashCode`
      // or on a `DateTime.now()` reached for inside the function. Same
      // arguments, same answer, every time.
      final albums = filler(plays: 3);
      final now = DateTime(2026, 8, 17, 9, 30);

      expect(
        keysOf(digCandidates(albums: albums, libraries: libraries, now: now)),
        keysOf(digCandidates(albums: albums, libraries: libraries, now: now)),
      );
    });

    test('the next day turns it over', () {
      // Every one of these albums scores the same, so the jitter is the only
      // thing separating them and the order is entirely its doing. Nothing
      // about the library changed overnight; the shelf moved because the day
      // did, which is the whole point of the term.
      final albums = filler(plays: 3);

      final today = digCandidates(
        albums: albums,
        libraries: libraries,
        now: DateTime(2026, 8, 17, 9, 30),
      );
      final tomorrow = digCandidates(
        albums: albums,
        libraries: libraries,
        now: DateTime(2026, 8, 18, 9, 30),
      );

      expect(keysOf(tomorrow), isNot(keysOf(today)));
    });
  });

  group('what the formula is for', () {
    test('a record played last night ranks below the same record left alone',
        () {
      final now = DateTime(2026, 8, 17, 20);
      final justPlayed = record(
        'Heard Last Night',
        artist: 'Repeat Offender',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2),
        lastPlayed: now.subtract(const Duration(hours: 14)),
      );
      final restedFor = record(
        'Not Since Spring',
        artist: 'Left Alone',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2),
        lastPlayed: now.subtract(const Duration(days: 60)),
      );

      final picks = digCandidates(
        albums: [...filler(), justPlayed, restedFor],
        libraries: libraries,
        now: now,
      );

      // The ballast scores under the baseline, so these two are the shelf.
      expect(keysOf(picks), [restedFor.key, justPlayed.key]);
    });

    test('a record nobody has touched in a year is not worth suggesting', () {
      // Ballast only: old, unplayed, unliked, unfinished. There is nothing true
      // about any of it, and the jitter alone must never be enough to promote
      // one — otherwise the section is a dice roll with a heading over it.
      expect(
        digCandidates(
          albums: filler(),
          libraries: libraries,
          now: DateTime(2026, 8, 17),
        ),
        isEmpty,
      );
    });

    test('a record whose songs keep getting cut off falls behind one that does '
        'not', () {
      final now = DateTime(2026, 8, 17);
      final skipped = record(
        'Bailed Out Of',
        artist: 'Skipped Act',
        plays: 10,
        skips: 30,
        added: DateTime(2026, 2),
      );
      final heard = record(
        'Played Through',
        artist: 'Finished Act',
        plays: 10,
        completions: 9,
        added: DateTime(2026, 2),
      );

      final picks = digCandidates(
        albums: [...filler(), skipped, heard],
        libraries: libraries,
        now: now,
      );

      expect(keysOf(picks).first, heard.key);
      expect(keysOf(picks).indexOf(skipped.key),
          greaterThan(keysOf(picks).indexOf(heard.key)));
    });

    test('limit is honoured, and asking for nothing gets nothing', () {
      final albums = filler(plays: 3);
      final now = DateTime(2026, 8, 17);

      expect(
        digCandidates(albums: albums, libraries: libraries, now: now, limit: 5),
        hasLength(5),
      );
      expect(
        digCandidates(albums: albums, libraries: libraries, now: now, limit: 0),
        isEmpty,
      );
    });
  });

  group('a library too thin to have an opinion about', () {
    test('six albums get no suggestions however well they score', () {
      // Every one of these would clear the baseline on its own. The refusal is
      // about the size of the shelf being picked from, not about the picks: one
      // of six is not digging anything up.
      final albums = [
        for (var i = 0; i < 6; i++)
          record(
            'Everything I Own ${i + 1}',
            artist: 'Artist ${i + 1}',
            plays: 40,
            completions: 30,
            likes: 4,
            added: DateTime(2026, 8, 10),
          ),
      ];

      expect(
        digCandidates(
          albums: albums,
          libraries: libraries,
          now: DateTime(2026, 8, 17),
        ),
        isEmpty,
      );
    });

    test('one album short of the threshold still refuses', () {
      final albums = filler(count: minimumAlbumsToDig - 1, plays: 20);

      expect(
        digCandidates(
          albums: albums,
          libraries: libraries,
          now: DateTime(2026, 8, 17),
        ),
        isEmpty,
      );
      expect(
        digCandidates(
          albums: filler(count: minimumAlbumsToDig, plays: 20),
          libraries: libraries,
          now: DateTime(2026, 8, 17),
        ),
        isNotEmpty,
      );
    });
  });

  group('every pick says where it came from', () {
    final now = DateTime(2026, 8, 17);

    String provenanceOf(Album album) {
      final picks = digCandidates(
        albums: [...filler(), album],
        libraries: libraries,
        now: now,
      );
      expect(keysOf(picks), [album.key], reason: 'only the loaded album ranks');
      return picks.single.provenance;
    }

    Album held(String name, List<String?> origins) => record(
          name,
          artist: 'Sourced $name',
          plays: 12,
          completions: 9,
          added: DateTime(2026, 6),
          origins: origins,
        );

    test('tracks with no origin are this phone, named as a place not a title',
        () {
      expect(
        provenanceOf(held('Local', const [null, null, null])),
        'On this iPhone',
      );
    });

    test('an origin no library answers to is still this phone', () {
      // A computer somebody unpaired last week. The song is here and listed;
      // there is simply no name left to put on the source, and inventing one —
      // or printing a device id — would be worse than saying where the reader
      // is.
      expect(
        provenanceOf(held('Orphaned', const ['device-long-gone', null])),
        'On this iPhone',
      );
    });

    test("a plugin catalogue reads the same way a person's shelf does", () {
      expect(
        provenanceOf(
          held('Streamed', const ['plugin:youtube', 'plugin:youtube']),
        ),
        'From YouTube',
      );
    });

    test("somebody else's library is named, not described", () {
      expect(
        provenanceOf(held('Borrowed', const ['device-alex', 'device-alex'])),
        "From Alex's Library",
      );
    });

    test('an album split across libraries goes with whoever holds most of it',
        () {
      expect(
        provenanceOf(held('Split', const [
          'device-alex',
          'device-alex',
          'plugin:youtube',
          null,
        ])),
        "From Alex's Library",
      );
    });

    test('an even split reads as this phone', () {
      // Two here, two there. The copy that plays with every machine in the
      // house switched off is the one worth naming.
      expect(
        provenanceOf(
          held('Halved', const ['device-alex', 'device-alex', null, null]),
        ),
        'On this iPhone',
      );
    });
  });
}
