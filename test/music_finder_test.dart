import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/desktop/intake/music_finder.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:path/path.dart' as p;

/// The finder's whole job is judgement: which of the folders it walked past is
/// the one somebody would call a place. These cover the ways that judgement
/// goes wrong — a corridor named instead of a room, a room split into rows
/// nobody asked for, files counted twice or not at all — plus the walk's own
/// limits, which are what stop a sweep of a whole computer from taking all
/// afternoon.
///
/// Every test builds its own tree under the system temp directory and passes
/// it in as an explicit search root. Nothing here may depend on what drives
/// the machine running it happens to have, or on where its owner keeps music.
void main() {
  late Directory sandbox;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('musicsync_find_');
  });

  tearDown(() {
    try {
      sandbox.deleteSync(recursive: true);
    } on FileSystemException {
      // A cancelled sweep's isolate may still have the tree open for a moment.
      // The temp directory is the operating system's problem after that.
    }
  });

  /// A path under the sandbox. Written with forward slashes for readability
  /// and joined properly, so the expectations compare against the separator
  /// the finder actually produces.
  String at(String relative) =>
      p.joinAll([sandbox.path, ...relative.split('/')]);

  /// Writes [count] tiny audio files into [folder], relative to the sandbox.
  void seed(
    String folder,
    int count, {
    String extension = 'mp3',
    int bytes = 8,
  }) {
    final directory = Directory(at(folder))..createSync(recursive: true);
    for (var i = 0; i < count; i++) {
      File(
        p.join(directory.path, 'track $i.$extension'),
      ).writeAsBytesSync(List<int>.filled(bytes, 7));
    }
  }

  Future<List<FindProgress>> sweep(
    List<String> roots, {
    MusicFinder finder = const MusicFinder(),
    String? sandboxPath,
    Set<String> skipPaths = const {},
    List<String> drives = const [],
  }) async {
    final events = <FindProgress>[];
    await for (final progress in finder.sweep(
      searchRoots: roots,
      sweptRoots: drives,
      includeDrives: false,
      sandboxPath: sandboxPath,
      skipPaths: skipPaths,
    )) {
      events.add(progress);
    }
    expect(
      events.last.done,
      isTrue,
      reason: 'a sweep must say when it has finished',
    );
    return events;
  }

  test(
    'a corridor of single folders rolls up to where the music branches',
    () async {
      seed('PC/Media/Music/Radiohead', 6);
      seed('PC/Media/Music/Aphex Twin', 7);

      final events = await sweep([at('PC')]);
      final places = events.last.places;

      expect(places, hasLength(1));
      // Not `PC`, and not one row per artist: the first directory where the
      // answer stops being obvious.
      expect(places.single.path, at('PC/Media/Music'));
      expect(places.single.fileCount, 13);
      expect(places.single.totalBytes, 13 * 8);
      expect(places.single.kind, MusicPlaceKind.known);
      // Biggest first, so the hint names what there is most of.
      expect(places.single.sampleNames, ['Aphex Twin', 'Radiohead']);
    },
  );

  test('the descent stops where music sits directly', () async {
    seed('Downloads', 12);
    seed('Downloads/unsorted', 3);

    final places = (await sweep([at('Downloads')])).last.places;

    expect(places, hasLength(1));
    // A folder of loose songs is the place, however tidy its one subfolder is.
    expect(places.single.path, at('Downloads'));
    expect(places.single.fileCount, 15);
    expect(places.single.sampleNames, ['unsorted']);
  });

  test(
    'a branch too small to name is counted inside the place above it',
    () async {
      seed('Music/Boards of Canada', 12);
      seed('Music/bootlegs', 2);

      final places = (await sweep([at('Music')])).last.places;

      expect(places, hasLength(1));
      expect(places.single.path, at('Music'));
      // The two bootlegs get no row of their own and are not lost either.
      expect(places.single.fileCount, 14);
    },
  );

  test('a known folder is offered however little music it holds', () async {
    seed('Music', 4);

    final events = await sweep([at('Music')]);

    // Windows nominated this folder and somebody will recognise it. Four songs
    // in it is an answer, and an answer they may need to see.
    expect(events.last.places.single.path, at('Music'));
    expect(events.last.places.single.fileCount, 4);
    expect(events.last.looseSongs, isEmpty);
  });

  test('too little music on a drive is a count, not a row', () async {
    seed('Drive/odds', 4);

    final events = await sweep([], drives: [at('Drive')]);

    // Nothing worth a row, and the four songs are still reported: somebody who
    // knows they have more than this can see that the sweep does not.
    expect(events.last.places, isEmpty);
    expect(events.last.filesSoFar, 4);
    expect(events.last.looseSongs, {at('Drive'): 4});
  });

  test('a drive is never offered as a place', () async {
    seed('Drive/Music/Radiohead', 7);
    seed('Drive/Music/Aphex Twin', 6);
    seed('Drive/Rips/2024', 15);
    seed('Drive', 3);
    seed('Drive/bootlegs', 2);

    final events = await sweep([], drives: [at('Drive')]);
    final places = events.last.places;

    // The drive's real folders, named one by one. Never the drive: ticking
    // that row would hand intake every game asset and work file on it.
    expect(places.map((place) => place.path), [
      at('Drive/Rips/2024'),
      at('Drive/Music'),
    ]);
    expect(places.every((place) => place.kind == MusicPlaceKind.swept), isTrue);
    expect(places.first.fileCount, 15);
    expect(places.last.fileCount, 13);

    // The three loose files and the two bootlegs: declined a row, not lost.
    expect(events.last.looseSongs, {at('Drive'): 5});
    expect(events.last.filesSoFar, 33);
  });

  test('a folder holding a known folder is a container, not a place', () async {
    // The shape a real `C:` has: the sweep descends past the drive root, past
    // `Users`, and comes to rest on the profile — which is the drive again
    // under another name, game audio and all.
    seed('Drive/Users/me/Downloads', 12);
    seed('Drive/Users/me/GameAssets/sfx', 20);
    seed('Drive/Users/me/Rips', 15);

    final events = await sweep(
      [at('Drive/Users/me/Downloads')],
      drives: [at('Drive')],
    );
    final byPath = {for (final place in events.last.places) place.path: place};

    expect(
      byPath.keys,
      containsAll([
        at('Drive/Users/me/Downloads'),
        at('Drive/Users/me/GameAssets/sfx'),
        at('Drive/Users/me/Rips'),
      ]),
    );
    // The profile itself is never the row. Somebody can leave the game's
    // audio unticked only if it is a row of its own to leave.
    expect(byPath.keys, isNot(contains(at('Drive/Users/me'))));
    expect(byPath[at('Drive/Users/me/Downloads')]!.kind, MusicPlaceKind.known);
    expect(byPath[at('Drive/Users/me/Rips')]!.kind, MusicPlaceKind.swept);
    expect(events.last.looseSongs, isEmpty);
  });

  test(
    'a drive with one collection on it still rolls up to that folder',
    () async {
      seed('Drive/Media/Music/Artist A', 7);
      seed('Drive/Media/Music/Artist B', 6);

      final events = await sweep([], drives: [at('Drive')]);

      // The split is for drives whose music genuinely branches. This one has a
      // corridor leading to a single room, and the room is the answer.
      expect(events.last.places.single.path, at('Drive/Media/Music'));
      expect(events.last.places.single.fileCount, 13);
      expect(events.last.looseSongs, isEmpty);
    },
  );

  test(
    'a drive counts every song it found in either a place or the residue',
    () async {
      seed('Drive/Big', 40);
      seed('Drive/Also/Deep/Down', 11);
      seed('Drive', 6);
      seed('Drive/one', 1);
      seed('Drive/two', 2);
      seed('Drive/three', 3);

      final events = await sweep([], drives: [at('Drive')]);
      final counted =
          events.last.places.fold<int>(
            0,
            (sum, place) => sum + place.fileCount,
          ) +
          events.last.looseSongs.values.fold<int>(0, (sum, n) => sum + n);

      expect(events.last.filesSoFar, 63);
      expect(counted, 63);
    },
  );

  test('non-audio files are not music', () async {
    seed('Music/Albums', 11);
    seed('Music/Albums', 5, extension: 'txt');
    seed('Music/Albums', 5, extension: 'jpg');

    final events = await sweep([at('Music')]);

    expect(events.last.filesSoFar, 11);
    expect(events.last.places.single.fileCount, 11);
  });

  test('system and tooling directories are never walked into', () async {
    seed('Stuff/Albums', 12);
    seed('Stuff/node_modules/some-package/fixtures', 9);
    seed('Stuff/AppData/Local/App/sounds', 9);
    seed('Stuff/Windows/Media', 9);
    seed('Stuff/Program Files/Game/audio', 9);
    seed('Stuff/steamapps/common/Game', 9);
    seed('Stuff/.cache/thumbs', 9);

    final events = await sweep([at('Stuff')]);

    // Not merely absent from the list — never counted, which is the only
    // version of this that also saves the minutes it exists to save.
    expect(events.last.filesSoFar, 12);
    expect(events.last.places.single.path, at('Stuff/Albums'));
  });

  test('a folder the caller asked to skip is left alone', () async {
    seed('Drive/Keep', 12);
    seed('Drive/Leave', 20);

    final events = await sweep([at('Drive')], skipPaths: {at('Drive/Leave')});

    expect(events.last.filesSoFar, 12);
    expect(events.last.places.single.path, at('Drive/Keep'));
  });

  test('the walk stops at the depth limit', () async {
    seed('Deep/one/two/three', 12);

    // Depth is counted from the root, so at 2 the walk reads `two` and never
    // opens `three`.
    final shallow = await sweep([
      at('Deep'),
    ], finder: const MusicFinder(maxDepth: 2));
    expect(shallow.last.filesSoFar, 0);
    expect(shallow.last.places, isEmpty);

    final deeper = await sweep([
      at('Deep'),
    ], finder: const MusicFinder(maxDepth: 3));
    expect(deeper.last.filesSoFar, 12);
    expect(deeper.last.places.single.path, at('Deep/one/two/three'));
  });

  test('a place already in the library is returned, flagged', () async {
    seed('Library/Artist A', 6);
    seed('Library/Artist B', 6);
    seed('Elsewhere/Rips', 11);

    final places = (await sweep([
      at('Library'),
      at('Elsewhere'),
    ], sandboxPath: at('Library'))).last.places;

    // Both present. Omitting the folder that holds everything would read as a
    // sweep that failed.
    expect(
      places.map((place) => place.path),
      containsAll([at('Library'), at('Elsewhere/Rips')]),
    );

    final library = places.firstWhere((place) => place.path == at('Library'));
    final elsewhere = places.firstWhere(
      (place) => place.path == at('Elsewhere/Rips'),
    );
    expect(library.alreadyInLibrary, isTrue);
    expect(elsewhere.alreadyInLibrary, isFalse);
  });

  test('a place nested inside the library folder is flagged too', () async {
    seed('Library/Music/Artist', 12);

    final places = (await sweep([
      at('Library'),
    ], sandboxPath: at('Library'))).last.places;

    expect(places.single.path, at('Library/Music/Artist'));
    expect(places.single.alreadyInLibrary, isTrue);
  });

  test('the list is best first and cut to length', () async {
    seed('One/Albums', 30);
    seed('Two/Albums', 20);
    seed('Three/Albums', 10);

    final places = (await sweep([
      at('Three'),
      at('One'),
      at('Two'),
    ], finder: const MusicFinder(maxPlaces: 2))).last.places;

    expect(places.map((place) => place.fileCount), [30, 20]);
  });

  test('places fill in as the sweep goes rather than all at the end', () async {
    seed('One/Albums', 12);
    seed('Two/Albums', 12);

    final events = await sweep([at('One'), at('Two')]);
    final counts = events.map((event) => event.places.length).toList();

    // Somewhere before the end the list already held the first root's answer.
    expect(counts.where((count) => count == 1), isNotEmpty);
    expect(counts.last, 2);
  });

  test('progress is throttled rather than reported per file', () async {
    seed('Big/Albums', 400);

    final events = await sweep([at('Big')]);

    expect(events.last.filesSoFar, 400);
    // Four hundred files, and nothing like four hundred notifications: at ten
    // a second a sweep this size cannot honestly produce more than a handful.
    expect(events.length, lessThan(20));
  });

  test('cancelling stops the sweep', () async {
    // Big enough that the sweep has plenty left to do when the cancel lands.
    for (var i = 0; i < 120; i++) {
      seed('Huge/folder $i/nested', 6);
    }

    final events = <FindProgress>[];
    final stopwatch = Stopwatch();
    final cancelled = Completer<void>();
    late StreamSubscription<FindProgress> subscription;

    // Cancelled from inside the first event rather than after a delay: a fixed
    // wait is a race against a sweep that may simply have finished, which
    // would let this test pass without ever cancelling anything.
    subscription = const MusicFinder()
        .sweep(searchRoots: [at('Huge')], includeDrives: false)
        .listen((event) {
          events.add(event);
          if (events.length != 1) return;
          stopwatch.start();
          subscription.cancel().then((_) {
            stopwatch.stop();
            cancelled.complete();
          });
        });

    await cancelled.future;
    expect(
      stopwatch.elapsedMilliseconds,
      lessThan(1000),
      reason: 'a cancel must not wait for the walk to finish',
    );

    await Future<void>.delayed(const Duration(milliseconds: 500));

    // Nothing after the cancel, and in particular never the finished event:
    // the sweep did not run on to completion with nobody listening.
    expect(events, hasLength(1));
    expect(events.single.done, isFalse);
    expect(events.single.filesSoFar, lessThan(720));
  });

  test('cancelling before the first event is delivered stops it too', () async {
    for (var i = 0; i < 40; i++) {
      seed('Huge/folder $i', 6);
    }

    final events = <FindProgress>[];
    final subscription = const MusicFinder()
        .sweep(searchRoots: [at('Huge')], includeDrives: false)
        .listen(events.add);
    // Cancelling this early races the isolate's own startup, which is the case
    // where a stop flag alone would arrive too late to be read.
    await subscription.cancel();

    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(events, isEmpty);
  });

  /// The roots `_buildRoots` derives on a Mac, in the order it derives them.
  ///
  /// `_buildRoots` is private and reads the real environment, so these hand it
  /// the same list it would have built for a home directory and a `/Volumes`
  /// that happen to be inside the sandbox. What that leaves untested is the
  /// two lines that read `HOME` and list `/Volumes`; what it tests is
  /// everything that decides what those paths then mean, which is where the
  /// mistakes are — a library counted twice because it was named twice, or a
  /// volume offered as though somebody would call it a place.
  List<String> macKnownFolders(String home) => [
    for (final name in ['Music', 'Downloads', 'Desktop', 'Documents', 'Videos'])
      p.join(home, name),
    p.join(home, 'Music', 'Music', 'Media.localized'),
    p.join(home, 'Music', 'iTunes', 'iTunes Media'),
  ];

  test('the Music.app library is found once, not once per way in', () async {
    // The modern layout: `~/Music/Music/Media.localized`, which is a root in
    // its own right and also sits under `~/Music`, which is another one.
    seed('Home/Music/Music/Media.localized/Music/Radiohead', 9);
    seed('Home/Music/Music/Media.localized/Music/Aphex Twin', 8);

    final events = await sweep(macKnownFolders(at('Home')));
    final places = events.last.places;

    // One row, and the count is the library rather than twice the library.
    // `~/Music` is listed first, so `Media.localized` under it is dropped as
    // already covered — and the roll-up then walks the corridor back down to
    // where the music actually branches.
    expect(places, hasLength(1));
    expect(places.single.path, at('Home/Music/Music/Media.localized/Music'));
    expect(places.single.fileCount, 17);
    expect(places.single.kind, MusicPlaceKind.known);
    expect(events.last.filesSoFar, 17);
  });

  test('both Mac library layouts are one row, not two', () async {
    // A Mac carried forward from before Catalina has both, and somebody who
    // never finished migrating has music in each.
    seed('Home/Music/Music/Media.localized/Music/Boards of Canada', 11);
    seed('Home/Music/iTunes/iTunes Media/Music/Autechre', 14);
    seed('Home/Downloads', 12);
    seed('Home/Desktop/mixes', 6);
    seed('Home/Documents/notes', 2, extension: 'txt');

    final events = await sweep(macKnownFolders(at('Home')));
    final byPath = {for (final place in events.last.places) place.path: place};

    // `~/Music` covers both libraries, so it is the one root that walks them —
    // and being a known folder rather than a volume it is offered whole. The
    // roll-up splits a *volume* that branches, because nobody would call a
    // disk a place; `~/Music` is a folder the system nominated and the person
    // will recognise, and two rows reading `Music` and `iTunes` under it would
    // be the same answer asked twice.
    expect(byPath.keys, [
      at('Home/Music'),
      at('Home/Downloads'),
      at('Home/Desktop/mixes'),
    ]);
    expect(byPath[at('Home/Music')]!.fileCount, 25);
    expect(byPath[at('Home/Music')]!.sampleNames, ['iTunes', 'Music']);
    // Six songs on the Desktop is under the threshold and offered anyway: a
    // known folder is never turned away for being small.
    expect(byPath[at('Home/Desktop/mixes')]!.fileCount, 6);
    // `Videos` and the two library paths that resolve under `~/Music` cost
    // nothing: the first does not exist and the others are already covered.
    expect(events.last.filesSoFar, 43);
  });

  test('a mounted volume is swept, and is never a place itself', () async {
    // What `/Volumes` looks like on a Mac with a disk plugged in: the boot
    // volume is a symlink and never reaches this list, so every entry that
    // does is a whole volume and gets a volume's treatment.
    seed('Volumes/Field Recorder/Takes/2024', 18);
    seed('Volumes/Field Recorder/Albums/FLAC', 22);
    seed('Volumes/Field Recorder', 4);

    final events = await sweep(
      macKnownFolders(at('Home')),
      drives: [at('Volumes/Field Recorder')],
    );
    final places = events.last.places;

    expect(places.map((place) => place.path), [
      at('Volumes/Field Recorder/Albums/FLAC'),
      at('Volumes/Field Recorder/Takes/2024'),
    ]);
    expect(places.every((place) => place.kind == MusicPlaceKind.swept), isTrue);
    // The volume itself is not a row, and the four loose files on it are
    // reported rather than dropped.
    expect(events.last.looseSongs, {at('Volumes/Field Recorder'): 4});
  });

  test(
    'a home folder met while sweeping a volume is not counted twice',
    () async {
      // The case that matters when somebody plugs in a disk their home
      // directory lives on, or points intake at the volume by hand: the known
      // folders are roots already and the volume walk prunes them.
      seed('Volumes/Data/Home/Music/Albums', 15);
      seed('Volumes/Data/Rips', 20);

      final events = await sweep(
        macKnownFolders(at('Volumes/Data/Home')),
        drives: [at('Volumes/Data')],
      );
      final byPath = {
        for (final place in events.last.places) place.path: place,
      };

      expect(byPath.keys, [
        at('Volumes/Data/Rips'),
        at('Volumes/Data/Home/Music/Albums'),
      ]);
      expect(
        byPath[at('Volumes/Data/Home/Music/Albums')]!.kind,
        MusicPlaceKind.known,
      );
      expect(byPath[at('Volumes/Data/Rips')]!.kind, MusicPlaceKind.swept);
      // Thirty-five songs, each read exactly once.
      expect(events.last.filesSoFar, 35);
      expect(events.last.looseSongs, isEmpty);
    },
  );

  test(
    'an application bundle is an application, not a collection',
    () async {
      seed('Stuff/Albums', 12);
      // A large Mac app ships a directory of interface sounds. Offering them
      // would be worse than finding nothing at all.
      seed('Stuff/Some Editor.app/Contents/Resources/Sounds', 30);

      final events = await sweep([at('Stuff')]);

      expect(events.last.filesSoFar, 12);
      expect(events.last.places.single.path, at('Stuff/Albums'));
    },
    skip: Platform.isMacOS
        ? null
        : 'Application bundles are a macOS shape and only skipped there.',
  );

  test('a root that does not exist is passed over, not fatal', () async {
    seed('Real/Albums', 12);

    final events = await sweep([at('Nowhere'), at('Real')]);

    expect(events.last.places.single.path, at('Real/Albums'));
  });

  test('no roots at all still finishes', () async {
    final events = await sweep([]);

    expect(events.last.places, isEmpty);
    expect(events.last.filesSoFar, 0);
  });
}
