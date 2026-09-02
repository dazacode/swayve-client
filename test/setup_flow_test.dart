import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/desktop/intake/music_finder.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:music_sync/features/setup/setup_controller.dart';
import 'package:path/path.dart' as p;

/// The whole journey, end to end: music scattered across folders becomes one
/// library, without anybody having to say where it all is.
///
/// The individual parts are tested next door — the sweep, the journal, the
/// transfer, the consent screen. What only this level can catch is the wiring:
/// a consent screen fed the wrong numbers, a transfer that runs before anybody
/// agreed to it, or music that lands on disk and never reaches the library
/// because the one rescan that was owed did not happen.
class _StubFinder implements MusicFinder {
  _StubFinder(this.found);

  final List<MusicPlace> found;

  @override
  int get maxDepth => 12;
  @override
  int get minFilesPerPlace => 10;
  @override
  int get maxPlaces => 30;

  @override
  Stream<FindProgress> sweep({
    String? sandboxPath,
    Set<String> skipPaths = const {},
    bool includeDrives = true,
    List<String>? searchRoots,
    List<String>? sweptRoots,
  }) async* {
    yield FindProgress(
      currentPath: r'D:\',
      filesSoFar: found.fold(0, (sum, place) => sum + place.fileCount),
      places: found,
    );
    yield FindProgress(
      currentPath: r'D:\',
      filesSoFar: found.fold(0, (sum, place) => sum + place.fileCount),
      places: found,
      done: true,
    );
  }
}

/// A sweep that reports the same folder twice, classified differently.
///
/// Not contrived: it is what a real sweep does when a folder is reported on
/// its own and then again as one of the children a container was split into.
class _ReclassifyingFinder implements MusicFinder {
  _ReclassifyingFinder({
    required this.first,
    required this.last,
    this.pauseBetween = false,
  });

  final List<MusicPlace> first;
  final List<MusicPlace> last;

  /// Holds the second event back so a test can act between the two.
  final bool pauseBetween;
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  int get maxDepth => 12;
  @override
  int get minFilesPerPlace => 10;
  @override
  int get maxPlaces => 30;

  @override
  Stream<FindProgress> sweep({
    String? sandboxPath,
    Set<String> skipPaths = const {},
    bool includeDrives = true,
    List<String>? searchRoots,
    List<String>? sweptRoots,
  }) async* {
    yield FindProgress(currentPath: r'C:\', filesSoFar: 15, places: first);
    if (pauseBetween) await _gate.future;
    yield FindProgress(
      currentPath: r'C:\',
      filesSoFar: 15,
      places: last,
      done: true,
    );
  }
}

void main() {
  late Directory root;
  late Directory vault;
  late AppDatabase db;
  late LibraryStore library;
  late DesktopController desktop;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('musicsync_setup_');
    vault = Directory(p.join(root.path, 'Swayve'));
    final paths = await AppPaths.forRoot(
      Directory(p.join(root.path, 'storage')),
    );

    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    desktop = DesktopController(
      database: db,
      library: library,
      identity: const DeviceIdentity(id: 'pc', name: 'Test PC'),
      paths: paths,
    );
  });

  tearDown(() {
    desktop.dispose();
    root.deleteSync(recursive: true);
  });

  /// A folder of songs, of the kind somebody actually has lying around.
  Directory seed(String name, int count, {int bytes = 2048}) {
    final folder = Directory(p.join(root.path, name))..createSync();
    for (var i = 0; i < count; i++) {
      File(
        p.join(folder.path, 'song $i.mp3'),
      ).writeAsBytesSync(List<int>.filled(bytes, (name.hashCode + i) & 0xff));
    }
    return folder;
  }

  MusicPlace placeFor(Directory folder, {MusicPlaceKind? kind}) {
    final files = folder.listSync().whereType<File>().toList();
    return MusicPlace(
      path: folder.path,
      fileCount: files.length,
      totalBytes: files.fold(0, (sum, file) => sum + file.lengthSync()),
      kind: kind ?? MusicPlaceKind.known,
    );
  }

  /// A controller whose library folder is pinned inside the temp directory.
  ///
  /// Not a convenience. Left to suggest a location itself the controller would
  /// pick a real one on this machine — the drive holding the most music — and
  /// a test that moves files there is a test that writes to somebody's actual
  /// disk and leaves the debris behind. Adopting the sandbox up front is also
  /// exactly what an upgrading user's state looks like, so this is the more
  /// realistic path as well as the safer one.
  SetupController controllerFor(List<MusicPlace> found) {
    desktop.adoptSandbox(vault.path);
    return SetupController(
      desktop: desktop,
      database: db,
      finder: _StubFinder(found),
    );
  }

  /// Starts a sweep and waits for it to finish.
  ///
  /// `sweep()` returns the moment it has subscribed, which is what the screen
  /// wants — the list fills in while somebody watches it. A test reading the
  /// result immediately is reading the state before the first event.
  Future<void> sweepFully(SetupController setup) async {
    await setup.sweep();
    for (var turn = 0; turn < 1000 && setup.isSweeping; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(setup.isSweeping, isFalse, reason: 'the sweep never finished');
  }

  test('music in three folders becomes one library', () async {
    final a = seed('Downloads', 4);
    final b = seed('Old Music', 3);
    final c = seed('From Phone', 2);
    final setup = controllerFor([placeFor(a), placeFor(b), placeFor(c)]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    expect(setup.hasSwept, isTrue);
    // Places Windows nominates are ticked; nothing had to be hunted for.
    expect(setup.chosen, hasLength(3));

    await setup.review();
    expect(setup.stage, SetupStage.consent);
    expect(setup.facts!.songs, 9);

    setup.chooseMode(IntakeMode.move);
    await setup.begin();

    expect(setup.stage, SetupStage.done);
    expect(setup.batch!.doneFiles, 9);

    // The point of the whole exercise: nine songs from three folders, in one
    // library, indexed and ready to sync.
    expect(library.trackCount, 9);
    expect(a.listSync(), isEmpty, reason: 'a move leaves the folder empty');
  });

  test('nothing moves until a mode is chosen', () async {
    final a = seed('Downloads', 3);
    final setup = controllerFor([placeFor(a)]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    await setup.review();

    // Sitting on the consent screen with no answer given. The files are all
    // still exactly where they were, and there is no batch to speak of.
    expect(setup.mode, isNull);
    expect(setup.batch, isNull);
    expect(a.listSync(), hasLength(3));
    expect(db.intakeBatches(), isEmpty);
  });

  test('a copy leaves every original where it was', () async {
    final a = seed('Downloads', 3);
    final setup = controllerFor([placeFor(a)]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    await setup.review();
    setup.chooseMode(IntakeMode.copy);
    await setup.begin();

    expect(a.listSync(), hasLength(3), reason: 'originals are untouched');
    expect(library.trackCount, 3);
    // And so it is not offered an undo, because undoing a copy would be
    // deleting from the library while the originals sit there.
    expect(setup.batch!.canUndo, isFalse);
  });

  test('the same song in two folders arrives once', () async {
    // The characteristic case, and the one that made this whole feature
    // necessary: two folders that grew up apart holding the same file.
    final a = Directory(p.join(root.path, 'A'))..createSync();
    final b = Directory(p.join(root.path, 'B'))..createSync();
    final bytes = List<int>.filled(4096, 7);
    File(p.join(a.path, 'song.mp3')).writeAsBytesSync(bytes);
    File(p.join(b.path, 'song.mp3')).writeAsBytesSync(bytes);

    final setup = controllerFor([
      MusicPlace(
        path: a.path,
        fileCount: 1,
        totalBytes: 4096,
        kind: MusicPlaceKind.known,
      ),
      MusicPlace(
        path: b.path,
        fileCount: 1,
        totalBytes: 4096,
        kind: MusicPlaceKind.known,
      ),
    ]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    await setup.review();
    setup.chooseMode(IntakeMode.move);
    await setup.begin();

    expect(setup.batch!.doneFiles, 1);
    expect(setup.batch!.duplicateFiles, 1);
    expect(library.trackCount, 1, reason: 'one song, not two identical rows');

    // The loser was left exactly where it was rather than deleted. Nothing in
    // this flow destroys a file the person still owns.
    final survivors = [...a.listSync(), ...b.listSync()];
    expect(survivors, hasLength(1));
  });

  test('undo puts a move back and empties the library again', () async {
    final a = seed('Downloads', 3);
    final setup = controllerFor([placeFor(a)]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    await setup.review();
    setup.chooseMode(IntakeMode.move);
    await setup.begin();
    expect(a.listSync(), isEmpty);

    await setup.undo();

    expect(a.listSync(), hasLength(3), reason: 'back where they came from');
    expect(library.trackCount, 0);
    expect(setup.stage, SetupStage.find);
  });

  test('a second run does not offer what it already took', () async {
    final a = seed('Downloads', 3);
    final setup = controllerFor([placeFor(a)]);
    addTearDown(setup.dispose);

    await sweepFully(setup);
    await setup.review();
    setup.chooseMode(IntakeMode.copy);
    await setup.begin();

    // Sweeping again finds the same folder, because the copies are still in
    // it. Planning against it must find nothing left to do.
    final second = controllerFor([placeFor(a)]);
    addTearDown(second.dispose);
    await sweepFully(second);
    await second.review();

    expect(second.facts!.songs, 0);
    expect(second.facts!.alreadyKnown, 3);
  });

  test(
    'the library folder is remembered, so setup is not asked for twice',
    () async {
      final a = seed('Downloads', 2);
      final setup = controllerFor([placeFor(a)]);
      addTearDown(setup.dispose);

      await sweepFully(setup);
      await setup.review();
      setup.chooseMode(IntakeMode.move);
      await setup.begin();

      expect(desktop.musicFolder, isNotNull);
      expect(db.getSetting(SettingKeys.librarySetupDone), 'true');
      expect(db.getSetting(SettingKeys.intakeMode), IntakeMode.move.name);
    },
  );

  group('what is ticked without being asked', () {
    MusicPlace at(String path, MusicPlaceKind kind, {int files = 100}) =>
        MusicPlace(path: path, fileCount: files, totalBytes: 1000, kind: kind);

    test('a folder Windows nominates is ticked; a swept one is not', () async {
      // Measured on a real machine: the C: sweep turns up the user's Downloads
      // folder, their OneDrive, and a game's audio directory. Only the first
      // is somewhere a person keeps music on purpose.
      final setup = controllerFor([
        at(r'C:\Users\x\OneDrive', MusicPlaceKind.swept, files: 1091),
        at(r'C:\Users\x\Downloads', MusicPlaceKind.known, files: 431),
        at(r'C:\Users\x\TheoTown\music', MusicPlaceKind.swept, files: 15),
      ]);
      addTearDown(setup.dispose);

      await sweepFully(setup);

      expect(setup.selected, {r'C:\Users\x\Downloads'});
      expect(
        setup.selected,
        isNot(contains(r'C:\Users\x\TheoTown\music')),
        reason: 'a game\'s sound effects are not somebody\'s music library',
      );
    });

    test('a place reclassified mid-sweep does not keep its old tick', () async {
      // The defect this caught: a folder emitted first on its own and then
      // again as part of a container split can arrive the second time with a
      // different kind. Selection that only ever added would keep the first
      // answer, leaving the wrong rows ticked at the end.
      final finder = _ReclassifyingFinder(
        first: [at(r'C:\Users\x\Game\music', MusicPlaceKind.known, files: 15)],
        last: [at(r'C:\Users\x\Game\music', MusicPlaceKind.swept, files: 15)],
      );
      final setup = SetupController(
        desktop: desktop,
        database: db,
        finder: finder,
      );
      addTearDown(setup.dispose);

      await sweepFully(setup);

      expect(setup.selected, isEmpty);
    });

    test(
      'a tick somebody set themselves survives the sweep changing its mind',
      () async {
        final finder = _ReclassifyingFinder(
          first: [
            at(r'C:\Users\x\Game\music', MusicPlaceKind.known, files: 15),
          ],
          last: [at(r'C:\Users\x\Game\music', MusicPlaceKind.swept, files: 15)],
          pauseBetween: true,
        );
        final setup = SetupController(
          desktop: desktop,
          database: db,
          finder: finder,
        );
        addTearDown(setup.dispose);

        await setup.sweep();
        // After the first event, before the reclassification: untick it on
        // purpose, then let the rest of the sweep arrive.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        setup.toggle(setup.places.single);
        finder.release();
        for (var turn = 0; turn < 1000 && setup.isSweeping; turn++) {
          await Future<void>.delayed(Duration.zero);
        }

        expect(setup.selected, isEmpty);

        // And the reverse: a deliberate tick is not removed either.
        setup.toggle(setup.places.single);
        expect(setup.selected, hasLength(1));
      },
    );
  });

  group('where to suggest putting the library', () {
    /// A controller with no folder adopted, which is a first run.
    SetupController fresh(List<MusicPlace> found) => SetupController(
      desktop: desktop,
      database: db,
      finder: _StubFinder(found),
    );

    MusicPlace on(String path, {int bytes = 1000}) => MusicPlace(
      path: path,
      fileCount: 1,
      totalBytes: bytes,
      kind: MusicPlaceKind.swept,
    );

    test('never the root of the system drive', () async {
      // `C:\Swayve` cannot be created without administrator rights, and the
      // failure would land immediately after somebody agreed to move four
      // thousand files. The profile folder is on the same volume, so a move
      // there is just as instant.
      final home =
          Platform.environment['USERPROFILE'] ??
          Platform.environment['HOME'] ??
          '.';
      final systemRoot = p.rootPrefix(home);

      final setup = fresh([on(p.join(systemRoot, 'Users', 'x', 'Music'))]);
      addTearDown(setup.dispose);
      await sweepFully(setup);

      expect(setup.destination, p.join(home, 'Music', 'Swayve'));
      expect(setup.destination, isNot(p.join(systemRoot, 'Swayve')));
    });

    // The next two describe a filesystem with more than one root, which is a
    // Windows shape. On a single-root system `D:\Music` is not a drive — it is
    // a folder that happens to be called `D:` — so every place sweeps up under
    // the same root as the home directory and the answer is correctly the one
    // the test above already checks. There is nothing left for these to assert
    // there that that test does not assert better.
    final onlyOnWindows = Platform.isWindows
        ? null
        : 'needs a filesystem with more than one root';

    test('the root of any other drive is exactly right', () async {
      final setup = fresh([on(r'D:\Music', bytes: 90000)]);
      addTearDown(setup.dispose);
      await sweepFully(setup);

      expect(setup.destination, p.join(r'D:\', 'Swayve'));
    }, skip: onlyOnWindows);

    test(
      'the drive holding the most music wins, so moves are renames',
      () async {
        final setup = fresh([
          on(r'D:\Music', bytes: 90000),
          on(r'E:\bits', bytes: 100),
        ]);
        addTearDown(setup.dispose);
        await sweepFully(setup);

        expect(setup.destination, p.join(r'D:\', 'Swayve'));
      },
      skip: onlyOnWindows,
    );

    test('a folder already chosen is never second-guessed', () async {
      await desktop.adoptSandbox(vault.path);
      final setup = fresh([on(r'D:\Music', bytes: 90000)]);
      addTearDown(setup.dispose);
      await sweepFully(setup);

      expect(setup.destination, vault.path);
    });
  });

  test('a place already in the library is shown but never taken in', () async {
    vault.createSync(recursive: true);
    await desktop.adoptSandbox(vault.path);

    final inside = MusicPlace(
      path: vault.path,
      fileCount: 40,
      totalBytes: 4000,
      kind: MusicPlaceKind.swept,
      alreadyInLibrary: true,
    );
    final setup = controllerFor([inside]);
    addTearDown(setup.dispose);

    await sweepFully(setup);

    expect(setup.places, hasLength(1));
    expect(setup.chosen, isEmpty);
    setup.toggle(inside);
    expect(setup.chosen, isEmpty, reason: 'it cannot be ticked at all');
  });
}
