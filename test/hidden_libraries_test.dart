import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';

/// Tidying a library out of the way, and what that is not allowed to touch.
///
/// Hiding exists because three libraries at once is three shelves of somebody
/// else's music mixed into yours. It is a browsing choice, and the whole risk
/// in it is that it starts behaving like a disconnection — greying out songs
/// that play perfectly well, emptying the collection somebody built, or losing
/// a pairing that only ever went quiet. These are the tests that hold the line
/// between "not listed" and "not available".
void main() {
  Track song(
    String id, {
    required String title,
    String? origin,
    String? localPath,
    DateTime? likedAt,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: 'Artist',
      albumArtist: 'Artist',
      album: 'Album',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: localPath,
      originDeviceId: origin,
      syncState: localPath == null ? SyncState.remote : SyncState.downloaded,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      likedAt: likedAt,
    );
  }

  group('the flag on disk', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    PairedDevice pc({bool hidden = false}) => PairedDevice(
      id: 'alex',
      name: "Alex's Library",
      token: 'token',
      pairedAt: DateTime(2026),
      hidden: hidden,
    );

    test('a library arrives visible', () {
      db.upsertDevice(pc());

      expect(db.deviceById('alex')!.hidden, isFalse);
    });

    test('hiding and showing survive a round trip', () {
      db.upsertDevice(pc());

      db.setDeviceHidden('alex', true);
      expect(db.deviceById('alex')!.hidden, isTrue);

      db.setDeviceHidden('alex', false);
      expect(db.deviceById('alex')!.hidden, isFalse);
    });

    test('re-pairing does not quietly un-hide it', () {
      // Reconnecting to a library says nothing about whether you want it in
      // your lists. Un-hiding it behind somebody's back would undo a choice
      // they made on purpose, at the exact moment they were doing something
      // else.
      db.upsertDevice(pc());
      db.setDeviceHidden('alex', true);

      db.upsertDevice(pc().copyWith(token: 'reissued'));

      final loaded = db.deviceById('alex')!;
      expect(loaded.token, 'reissued');
      expect(loaded.hidden, isTrue);
    });
  });

  group('what hiding keeps out of the lists', () {
    late AppDatabase db;
    late LibraryStore library;

    /// The rule the phone applies: songs from `hidden` are excluded by choice,
    /// songs with no reachable library are excluded because nothing can play
    /// them.
    void apply({
      required Set<String> hidden,
      Set<String> reachable = const {},
      bool showAway = false,
    }) {
      library.applyVisibility(
        isExcluded: (t) => hidden.contains(t.originDeviceId),
        isHidden: (t) =>
            !t.isPlayableOffline && !reachable.contains(t.originDeviceId),
        showHidden: showAway,
      );
    }

    setUp(() {
      db = AppDatabase.openInMemory();
      db.upsertTracks([
        song('mine', title: 'Held Here', localPath: '/phone/a.flac'),
        song('alex-1', title: 'On Alex One', origin: 'alex'),
        song('alex-2', title: 'On Alex Two', origin: 'alex'),
        song(
          'alex-kept',
          title: 'Downloaded From Alex',
          origin: 'alex',
          localPath: '/phone/b.flac',
        ),
        song('sean-1', title: 'On Sean', origin: 'sean'),
      ]);
      library = LibraryStore(db)..reload();
    });

    tearDown(() => db.dispose());

    List<String> titles() => library.tracks.map((t) => t.title).toList();

    test('takes that library out and leaves the others alone', () {
      apply(hidden: {'alex'}, reachable: {'alex', 'sean'});

      expect(titles(), contains('On Sean'));
      expect(titles(), contains('Held Here'));
      expect(titles(), isNot(contains('On Alex One')));
      expect(titles(), isNot(contains('On Alex Two')));
    });

    test('counts the two reasons separately', () {
      // "Songs in libraries that are away" offers a switch that brings them
      // back. Songs from a hidden library are not that, and a single figure
      // covering both would offer a way back that does not work.
      apply(hidden: {'alex'}, reachable: {'alex'});

      expect(library.hiddenLibraryTrackCount, 3);
      expect(library.hiddenCount, 1, reason: 'only Sean is out of reach');
    });

    test(
      'survives the switch that lists music from libraries that are away',
      () {
        // The switch answers a question about availability. It has no business
        // overruling somebody who said they did not want a whole library in
        // their lists.
        apply(hidden: {'alex'}, reachable: {'alex'}, showAway: true);

        expect(
          titles(),
          contains('On Sean'),
          reason: 'the away switch is on, so unreachable songs are listed',
        );
        expect(
          titles(),
          isNot(contains('On Alex One')),
          reason: 'hiding is a choice, and that switch is about something else',
        );
      },
    );

    test('un-hiding puts everything straight back', () {
      apply(hidden: {'alex'}, reachable: {'alex', 'sean'});
      expect(titles(), isNot(contains('On Alex One')));

      apply(hidden: const {}, reachable: {'alex', 'sean'});

      expect(titles(), contains('On Alex One'));
      expect(titles(), contains('On Alex Two'));
      expect(library.hiddenLibraryTrackCount, 0);
    });
  });

  group('what hiding is not allowed to touch', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      db.upsertTracks([
        song('alex-liked', title: 'Liked From Alex', origin: 'alex'),
        song(
          'alex-kept',
          title: 'Downloaded From Alex',
          origin: 'alex',
          localPath: '/phone/b.flac',
        ),
        song('alex-plain', title: 'Just Listed', origin: 'alex'),
      ]);
      db.setLiked('hash-alex-liked', true, at: DateTime(2026));
      library = LibraryStore(db)..reload();
      library.applyVisibility(
        isExcluded: (t) => t.originDeviceId == 'alex',
        isHidden: (t) => !t.isPlayableOffline,
      );
    });

    tearDown(() => db.dispose());

    test('a song you saved stays saved', () {
      // Liked is the collection somebody built. Hiding tidies the shelves you
      // browse; it does not reach into what you kept.
      expect(library.likedCount, 1);
      expect(library.likedTracks.single.title, 'Liked From Alex');
      expect(library.tracks.map((t) => t.title), contains('Liked From Alex'));
    });

    test('a song on this phone is still on this phone', () {
      // The product's one unconditional promise. A file that is here plays
      // with everything switched off, and no browsing preference changes that.
      expect(library.downloadedCount, 1);
      expect(library.downloadedTracks.single.title, 'Downloaded From Alex');
    });

    test('the library itself is untouched', () {
      expect(library.allTracks.length, 3);
      expect(library.trackCount, 3);
    });
  });

  group('deleting a download', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      db.upsertTracks([
        song('kept', title: 'Kept', origin: 'alex', localPath: '/phone/b.flac'),
      ]);
      library = LibraryStore(db)..reload();
    });

    tearDown(() => db.dispose());

    test('turns a file back into a song in a library', () {
      // What the row keeps, and what it loses. The song does not leave the
      // library — it stops being here, which is the state its origin can undo
      // and nothing else can.
      db.updateSyncState('kept', SyncState.remote, clearLocalPath: true);
      library.reload();

      final track = library.trackById('kept')!;
      expect(track.syncState, SyncState.remote);
      expect(track.localPath, isNull);
      expect(track.isPlayableOffline, isFalse);
      expect(
        track.originDeviceId,
        'alex',
        reason: 'it still belongs to the library it came from',
      );
      expect(library.allTracks.length, 1, reason: 'the row survives');
      expect(library.downloadedCount, 0);
    });
  });
}
