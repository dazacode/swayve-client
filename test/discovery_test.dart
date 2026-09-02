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
    String? genre,
    int? year,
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
      genre: genre,
      year: year,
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
    String? genre,
    int? year,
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
            genre: genre,
            year: year,
          ),
      ],
    );
  }

  /// An album with a play count set individually per track, for the tests
  /// that need to control exactly how many tracks are played versus untouched
  /// rather than only how many total plays the album has.
  ///
  /// [playsPerTrack] fixes both the track count and each track's play count;
  /// a track only gets a [lastPlayed] stamp when it has actually been played,
  /// same as a real library would report.
  Album multiTrackAlbum(
    String name, {
    required String artist,
    required List<int> playsPerTrack,
    DateTime? added,
    DateTime? lastPlayed,
    int completions = 0,
    int skips = 0,
    int likes = 0,
    String? genre,
    int? year,
  }) {
    final when = added ?? DateTime(2024);
    return Album(
      key: Track.albumKeyFor(artist, name),
      name: name,
      artist: artist,
      tracks: [
        for (var i = 0; i < playsPerTrack.length; i++)
          song(
            '$name-$i',
            album: name,
            artist: artist,
            added: when,
            index: i,
            plays: playsPerTrack[i],
            skips: i == 0 ? skips : 0,
            completions: i == 0 ? completions : 0,
            liked: i < likes,
            lastPlayed: playsPerTrack[i] > 0 ? lastPlayed : null,
            genre: genre,
            year: year,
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

  List<String> keysOf(List<DiscoveryPick> picks) => [
    for (final pick in picks)
      switch (pick) {
        AlbumPick(:final album) => album.key,
        TrackPick(:final album) => album.key,
      },
  ];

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

    test('a second call on identical input is identical, not merely similar', () {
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
    test(
      'a record played last night ranks below the same record left alone',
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
      },
    );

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
      expect(
        keysOf(picks).indexOf(skipped.key),
        greaterThan(keysOf(picks).indexOf(heard.key)),
      );
    });

    test('shelfSize governs how many picks come back, and asking for none gets '
        'none', () {
      final albums = filler(plays: 3);
      final now = DateTime(2026, 8, 17);

      expect(
        digCandidates(
          albums: albums,
          libraries: libraries,
          now: now,
          shelfSize: 5,
        ),
        hasLength(5),
      );
      expect(
        digCandidates(
          albums: albums,
          libraries: libraries,
          now: now,
          shelfSize: 0,
        ),
        isEmpty,
      );
    });

    test('limit caps the ranking pool independently of shelfSize', () {
      // A pool of four candidates asked for a shelf of six: there is nowhere
      // near enough ranked to fill it, so the shelf comes back short rather
      // than reaching past the pool it was drawn from.
      final albums = filler(plays: 3);
      final now = DateTime(2026, 8, 17);

      expect(
        digCandidates(
          albums: albums,
          libraries: libraries,
          now: now,
          limit: 4,
          shelfSize: 6,
        ),
        hasLength(4),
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

    test(
      'tracks with no origin are this phone, named as a place not a title',
      () {
        expect(
          provenanceOf(held('Local', const [null, null, null])),
          'On this iPhone',
        );
      },
    );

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

    test(
      'an album split across libraries goes with whoever holds most of it',
      () {
        expect(
          provenanceOf(
            held('Split', const [
              'device-alex',
              'device-alex',
              'plugin:youtube',
              null,
            ]),
          ),
          "From Alex's Library",
        );
      },
    );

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

  group(
    'a weak, mostly-unplayed record surfaces a track instead of an album',
    () {
      final now = DateTime(2026, 8, 17);

      test('a record that only clears baseline through the density term names '
          'its first unplayed track', () {
        // Two plays and four skips give this just enough affinity to clear the
        // baseline once the density term is added, and nowhere near enough
        // without it — see the calibration note below for the exact numbers.
        final album = multiTrackAlbum(
          'Half Explored',
          artist: 'Stalled Act',
          playsPerTrack: const [1, 2, 0, 0, 0],
          skips: 4,
          added: DateTime(2020, 1, 1),
        );

        final picks = digCandidates(
          albums: [...filler(), album],
          libraries: libraries,
          now: now,
        );

        expect(picks, hasLength(1));
        final pick = picks.single;
        expect(pick, isA<TrackPick>());
        // Track index 2 is the first by disc-then-track order with a zero play
        // count — indices 0 and 1 are the two played tracks.
        expect((pick as TrackPick).track.id, album.tracks[2].id);
        expect(pick.album.key, album.key);
      });

      test('an otherwise-strong record with plenty unplayed still surfaces the '
          'whole album', () {
        // Fifteen and ten plays on the first two tracks alone clear the
        // baseline on affinity terms before the density term is ever added, so
        // however much of the rest sits untouched, this is not the "only
        // reason it qualifies" case.
        final album = multiTrackAlbum(
          'Deep Cuts Wait',
          artist: 'Strong Act',
          playsPerTrack: const [15, 10, 0, 0, 0, 0, 0],
          completions: 10,
          likes: 1,
          added: DateTime(2026, 2, 1),
        );

        final picks = digCandidates(
          albums: [...filler(), album],
          libraries: libraries,
          now: now,
        );

        expect(picks, hasLength(1));
        expect(picks.single, isA<AlbumPick>());
      });

      test('the unplayed-fraction threshold is inclusive at one half', () {
        // Two played tracks, two unplayed: exactly the boundary
        // [_trackPickUnplayedFractionThreshold] draws the line at, on the same
        // weak-affinity calibration as the first test in this group.
        final atThreshold = multiTrackAlbum(
          'Even Split',
          artist: 'Stalled Act Two',
          playsPerTrack: const [1, 2, 0, 0],
          skips: 4,
          added: DateTime(2020, 1, 1),
        );

        final picks = digCandidates(
          albums: [...filler(), atThreshold],
          libraries: libraries,
          now: now,
        );

        expect(picks, hasLength(1));
        expect(picks.single, isA<TrackPick>());
      });

      test('just under one half unplayed is still an album, whatever else is '
          'true', () {
        // One unplayed track out of three is a third, short of the half the
        // threshold requires — and on the same strong-affinity setup as the
        // "otherwise-strong" test above, so there is no ambiguity about which
        // rule is deciding the outcome.
        final belowThreshold = multiTrackAlbum(
          'Two Thirds In',
          artist: 'Strong Act Two',
          playsPerTrack: const [15, 10, 0],
          completions: 10,
          likes: 1,
          added: DateTime(2026, 2, 1),
        );

        final picks = digCandidates(
          albums: [...filler(), belowThreshold],
          libraries: libraries,
          now: now,
        );

        expect(picks, hasLength(1));
        expect(picks.single, isA<AlbumPick>());
      });
    },
  );

  group('the genre/era gap favours a corner of the library left quiet', () {
    test('a genre nothing has touched outranks one played moments ago, all '
        'else equal', () {
      final now = DateTime(2026, 8, 17);

      // A separate, otherwise-unremarkable record that keeps the "jazz"
      // bucket's most recent play pinned to right now, without being the
      // record under test itself — so the jazz record below is penalised by
      // the bucket, not by its own play history.
      final jazzWitness = record(
        'Kept The Bucket Warm',
        artist: 'Witness Act',
        plays: 1,
        added: DateTime(2020, 1, 1),
        lastPlayed: now,
        genre: 'Jazz',
      );

      // Identical plays, completions, likes and arrival date to the jazz
      // record below — the only difference between the two is which genre
      // bucket they fall in, and only one of those buckets has ever been
      // played.
      final ambient = record(
        'Ambient Space',
        artist: 'Ambient Act',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2, 1),
        genre: 'Ambient',
      );
      final jazz = record(
        'Jazz Return',
        artist: 'Jazz Act',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2, 1),
        genre: 'Jazz',
      );

      final picks = digCandidates(
        albums: [...filler(), jazzWitness, ambient, jazz],
        libraries: libraries,
        now: now,
      );

      // The witness record never clears baseline on its own (one play, just
      // played, deep in repetition penalty) — only the two genre-tied
      // records do, and the untouched genre comes first.
      expect(keysOf(picks), [ambient.key, jazz.key]);
    });
  });

  group('source variety on near-ties', () {
    Album tieAlbum(String name, String artist, {String? origin}) => record(
      name,
      artist: artist,
      plays: 15,
      completions: 10,
      likes: 1,
      added: DateTime(2026, 1, 1),
      origins: [origin],
    );

    test('a back-to-back repeat is swapped out when a near-tied alternative '
        'from a different source exists', () {
      final phoneOne = tieAlbum('Tied One', 'Tied Artist One');
      final phoneTwo = tieAlbum('Tied Two', 'Tied Artist Two');
      final alex = tieAlbum(
        'Tied Three',
        'Tied Artist Three',
        origin: 'device-alex',
      );

      final picks = digCandidates(
        albums: [...filler(), phoneOne, phoneTwo, alex],
        libraries: libraries,
        now: DateTime(2026, 8, 17),
        shelfSize: 2,
      );

      // Whichever two of the three near-tied records rank highest, the
      // near-tie pass never leaves the Alex's-Library record out and never
      // leaves both slots reading "On this iPhone" — nothing is dropped,
      // and the repeat is broken.
      expect(picks, hasLength(2));
      expect(picks[0].provenance, isNot(picks[1].provenance));
      expect(keysOf(picks), contains(alex.key));
    });

    test('nothing is reordered when every near-tied candidate shares the '
        'same source', () {
      final phoneA = tieAlbum('Same Source A', 'Same Artist A');
      final phoneB = tieAlbum('Same Source B', 'Same Artist B');
      final phoneC = tieAlbum('Same Source C', 'Same Artist C');
      final albums = [...filler(), phoneA, phoneB, phoneC];
      final now = DateTime(2026, 8, 17);

      final picks = digCandidates(
        albums: albums,
        libraries: libraries,
        now: now,
        shelfSize: 2,
      );

      // No alternative source exists to swap in, so both slots are still
      // filled — nothing gets dropped just because they repeat — and a
      // second call agrees exactly with the first.
      expect(picks, hasLength(2));
      expect(picks[0].provenance, 'On this iPhone');
      expect(picks[1].provenance, 'On this iPhone');
      expect(
        keysOf(
          digCandidates(
            albums: albums,
            libraries: libraries,
            now: now,
            shelfSize: 2,
          ),
        ),
        keysOf(picks),
      );
    });
  });

  group('digCandidatesForArtist has its own, smaller floor', () {
    final now = DateTime(2026, 8, 17);

    Album playedAlbum(String name) => record(
      name,
      artist: 'Solo Act',
      plays: 12,
      completions: 9,
      likes: 1,
      added: DateTime(2026, 2),
    );

    Album albumWithUnplayedTrack(String name) => record(
      name,
      artist: 'Solo Act',
      plays: 12,
      completions: 9,
      likes: 1,
      added: DateTime(2026, 2),
      origins: const [null, null],
    );

    test('one album, however well it scores, is below the floor', () {
      expect(
        digCandidatesForArtist(
          albums: [albumWithUnplayedTrack('Solo Debut')],
          libraries: libraries,
          now: now,
        ),
        isEmpty,
      );
    });

    test('two albums with nothing left unplayed is still below the floor', () {
      expect(
        digCandidatesForArtist(
          albums: [playedAlbum('Solo One'), playedAlbum('Solo Two')],
          libraries: libraries,
          now: now,
        ),
        isEmpty,
      );
    });

    test(
      'two albums, one still holding an unplayed track, clears the floor',
      () {
        expect(
          digCandidatesForArtist(
            albums: [
              playedAlbum('Solo One'),
              albumWithUnplayedTrack('Solo Two'),
            ],
            libraries: libraries,
            now: now,
          ),
          isNotEmpty,
        );
      },
    );
  });

  group('determinism survives all of the above', () {
    test('two identical calls exercising every new code path at once agree '
        'exactly', () {
      final now = DateTime(2026, 8, 17);
      final weak = multiTrackAlbum(
        'Determinism Weak',
        artist: 'Determinism Weak Act',
        playsPerTrack: const [1, 2, 0, 0, 0],
        skips: 4,
        added: DateTime(2020, 1, 1),
      );
      final jazzWitness = record(
        'Determinism Witness',
        artist: 'Determinism Witness Act',
        plays: 1,
        added: DateTime(2020, 1, 1),
        lastPlayed: now,
        genre: 'Jazz',
      );
      final jazz = record(
        'Determinism Jazz',
        artist: 'Determinism Jazz Act',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2, 1),
        genre: 'Jazz',
      );
      final ambient = record(
        'Determinism Ambient',
        artist: 'Determinism Ambient Act',
        plays: 10,
        completions: 8,
        likes: 2,
        added: DateTime(2026, 2, 1),
        genre: 'Ambient',
      );
      final tiedAlex = record(
        'Determinism Tied',
        artist: 'Determinism Tied Act',
        plays: 15,
        completions: 10,
        likes: 1,
        added: DateTime(2026, 1, 1),
        origins: const ['device-alex'],
      );
      final albums = [...filler(), weak, jazzWitness, jazz, ambient, tiedAlex];

      final first = digCandidates(
        albums: albums,
        libraries: libraries,
        now: now,
      );
      final second = digCandidates(
        albums: albums,
        libraries: libraries,
        now: now,
      );

      expect(keysOf(first), keysOf(second));
      expect(first.map((p) => p.provenance), second.map((p) => p.provenance));
      expect(first.map((p) => p.runtimeType), second.map((p) => p.runtimeType));
    });
  });
}
