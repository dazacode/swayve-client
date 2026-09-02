import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/intake.dart';
import '../../desktop/desktop_controller.dart';
import '../../desktop/intake/intake_service.dart';
import '../../desktop/intake/music_finder.dart';
import '../../desktop/intake/music_place.dart';
import 'intake_consent_view.dart';

/// Which part of setting up a library somebody is looking at.
enum SetupStage {
  /// Finding out where the music is.
  find,

  /// Move or copy, and where to.
  consent,

  /// It is happening.
  working,

  /// It happened, and here is what came of it.
  done,
}

/// Drives "I store it in many places" to "here is your library".
///
/// The flow is four stages and each one is a decision somebody makes rather
/// than a step they are marched through: they can go back, they can stop, and
/// nothing irreversible happens before [begin] is called with a mode they
/// chose themselves.
///
/// It owns the state and none of the work. Sweeping, planning and transferring
/// all belong to services that know nothing about screens, which is what lets
/// the whole flow be driven in a test without a window — and what keeps a
/// forty-minute file transfer out of a widget's lifecycle.
class SetupController extends ChangeNotifier {
  SetupController({
    required DesktopController desktop,
    required AppDatabase database,
    MusicFinder finder = const MusicFinder(),
  }) : _desktop = desktop,
       _db = database,
       _finder = finder {
    // The subscription that makes the progress screen a progress screen.
    //
    // Nothing this controller owns changes during an intake. [begin] is one
    // long `await`, and `_batch` is null until it returns — so a screen
    // watching only this object is built twice, at either end of a transfer
    // that can run for minutes, and every live number it reads off the service
    // is read into a widget nothing will ever repaint. That is not a screen
    // that looks slow; it is a screen that looks broken, and it is what makes
    // somebody force-quit an app half way through moving their music.
    //
    // [DesktopController] is the right thing to listen to rather than
    // [IntakeService] directly, because it forwards the service's own ten-a-
    // second updates *and* owns the scan that follows the transfer. One
    // subscription therefore covers the whole wait, including the part that
    // happens after the last byte has landed.
    _desktop.addListener(_onDesktopChanged);
  }

  final DesktopController _desktop;
  final AppDatabase _db;
  final MusicFinder _finder;

  StreamSubscription<FindProgress>? _sweep;

  SetupStage _stage = SetupStage.find;
  bool _sweeping = false;
  bool _hasSwept = false;
  String? _currentPath;
  int _filesSoFar = 0;
  List<MusicPlace> _places = const [];
  Map<String, int> _looseSongs = const {};
  final Set<String> _selected = <String>{};

  /// Rows somebody has ticked or unticked themselves, which the sweep's
  /// defaults must then leave alone.
  final Set<String> _userTouched = <String>{};

  IntakePlan? _plan;
  IntakeMode? _mode;
  IntakeBatch? _batch;
  String? _error;

  SetupStage get stage => _stage;
  bool get isSweeping => _sweeping;
  bool get hasSwept => _hasSwept;
  String? get currentPath => _currentPath;
  int get filesSoFar => _filesSoFar;
  List<MusicPlace> get places => _places;
  Map<String, int> get looseSongs => _looseSongs;
  Set<String> get selected => _selected;
  IntakeMode? get mode => _mode;
  IntakeBatch? get batch => _batch;
  String? get error => _error;
  IntakeService get intake => _desktop.intake;

  /// Where the library lives, or is about to.
  String get destination => _desktop.musicFolder ?? _suggestedDestination();

  /// Whether the library is being read back after a transfer.
  ///
  /// The last stretch of setting a library up, and for a while the only one
  /// with nothing on screen: the transfer had finished, so the app said so,
  /// and then went on reading tags and artwork for another two minutes behind
  /// a page that claimed to be done.
  ///
  /// Only true during [SetupStage.working]. A scan started by something else
  /// entirely — the folder watcher noticing a change — is not this flow's
  /// business and must not appear in the middle of it.
  bool get isIndexing =>
      _stage == SetupStage.working &&
      !_desktop.intake.isRunning &&
      _desktop.isScanning;

  int get indexedFiles => _desktop.scanProgress?.processed ?? 0;
  int get indexTotal => _desktop.scanProgress?.total ?? 0;

  /// The intake service and the scanner both publish through here, and the
  /// screen is watching this object. Passed straight on: this controller has
  /// nothing to add to the news, it only has to stop swallowing it.
  void _onDesktopChanged() => notifyListeners();

  /// The places somebody has actually ticked.
  List<MusicPlace> get chosen => [
    for (final place in _places)
      if (!place.alreadyInLibrary && _selected.contains(place.path)) place,
  ];

  /// What the consent screen needs, once [plan] has measured it.
  IntakeFacts? get facts {
    final plan = _plan;
    if (plan == null) return null;
    return IntakeFacts(
      songs: plan.files,
      bytes: plan.bytes,
      destination: plan.sandboxPath,
      freeBytesAtDestination: plan.freeBytes,
      // What a move would *not* have to write. Everything the plan says a move
      // must transfer is on another drive; the remainder is renames, which is
      // the number that makes "instant" a true thing to say.
      bytesOnSameVolume: plan.bytes - plan.moveCostBytes,
      alreadyKnown: plan.knownFiles,
      destinationWritable: plan.sandboxWritable,
    );
  }

  // -------------------------------------------------------------------- find

  /// Looks around this computer.
  ///
  /// Everything found is ticked by default *except* what was swept up off a
  /// drive. A folder Windows nominates is a suggestion worth making; a folder
  /// four levels down an external disk is a presumption, and presuming on
  /// somebody's behalf is how a backup drive full of somebody else's music
  /// ends up in the library.
  Future<void> sweep() async {
    if (_sweeping) return;

    await _sweep?.cancel();
    _sweeping = true;
    _error = null;
    _currentPath = null;
    _filesSoFar = 0;
    _places = const [];
    notifyListeners();

    _sweep = _finder
        .sweep(sandboxPath: _desktop.musicFolder)
        .listen(_onProgress, onError: _onSweepError, onDone: _onSweepDone);
  }

  void _onProgress(FindProgress progress) {
    _currentPath = progress.currentPath;
    _filesSoFar = progress.filesSoFar;
    _places = progress.places;
    _looseSongs = progress.looseSongs;

    // Re-derived on every event rather than accumulated. A place can change
    // its mind mid-sweep: a folder first reported on its own is re-reported as
    // part of a container split, and can arrive the second time classified
    // differently. Only ever adding would leave the first answer's tick behind
    // — which is how a game's audio folder ends up ticked and somebody's
    // Downloads folder does not.
    //
    // A tick somebody set themselves is never re-derived. Once a person has
    // touched a row they own it, and having the sweep quietly untick it two
    // seconds later would be the app arguing with them.
    for (final place in progress.places) {
      if (_userTouched.contains(place.path)) continue;
      if (!place.alreadyInLibrary && _wantedByDefault(place)) {
        _selected.add(place.path);
      } else {
        _selected.remove(place.path);
      }
    }

    if (progress.done) {
      _sweeping = false;
      _hasSwept = true;
    }
    notifyListeners();
  }

  void _onSweepError(Object error, StackTrace stack) {
    _sweeping = false;
    _hasSwept = true;
    // The sweep having stopped early does not make what it already found
    // useless, and the sentence says so rather than reading as a dead end: the
    // list on screen is real, and adding the rest by hand still works.
    Log.error(
      LogSubsystem.scanner,
      'Sweep for music folders failed',
      error: error,
      stack: stack,
    );
    _error =
        'The search for music on this computer stopped early. What it '
        'found is listed below, and you can add any folder it missed.';
    notifyListeners();
  }

  void _onSweepDone() {
    // A stream that ends without a `done` progress event is a sweep that was
    // cancelled or died. Either way it is over, and leaving the spinner
    // running would be the one failure this screen cannot recover from.
    if (!_sweeping) return;
    _sweeping = false;
    _hasSwept = true;
    notifyListeners();
  }

  Future<void> stopSweep() async {
    await _sweep?.cancel();
    _sweep = null;
    _sweeping = false;
    _hasSwept = true;
    notifyListeners();
  }

  /// Whether to tick this place without being asked.
  ///
  /// A folder Windows itself nominates — Music, Downloads, Desktop — is a
  /// suggestion worth making: the person will recognise it, and it is where
  /// music genuinely tends to land. A folder found by walking a drive is not.
  /// It could be a collection, and it could equally be a game's sound effects,
  /// an audiobook shelf or the sample library that came with somebody's DAW —
  /// and the cost of guessing wrong is asymmetric, because a place left
  /// unticked is one tap away from being ticked, while a place ticked in error
  /// is somebody's project assets moved into their music library.
  bool _wantedByDefault(MusicPlace place) => place.kind != MusicPlaceKind.swept;

  void toggle(MusicPlace place) {
    if (place.alreadyInLibrary) return;
    // Remembered so the sweep's own bookkeeping stops speaking for this row.
    _userTouched.add(place.path);
    if (!_selected.remove(place.path)) _selected.add(place.path);
    notifyListeners();
  }

  /// Adds a folder by hand, for somebody who already knows where it is.
  Future<void> addFolder() async {
    final String? picked;
    try {
      picked = await getDirectoryPath(confirmButtonText: 'Add this folder');
    } catch (error, stack) {
      Log.error(
        LogSubsystem.ui,
        'Folder picker would not open',
        data: {'for': 'add a music folder'},
        error: error,
        stack: stack,
      );
      _error = "This computer wouldn't open its folder browser. Try again.";
      notifyListeners();
      return;
    }
    if (picked == null) return;
    if (_places.any((place) => p.equals(place.path, picked!))) {
      _selected.add(picked);
      notifyListeners();
      return;
    }

    // Counted rather than guessed. The row is about to sit beside places whose
    // numbers came from a real walk, and a blank where their count is would
    // read as an empty folder.
    var files = 0;
    var bytes = 0;
    try {
      await for (final entity in Directory(
        picked,
      ).list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!_isAudio(entity.path)) continue;
        files++;
        bytes += entity.statSync().size;
      }
    } catch (error, stack) {
      Log.error(
        LogSubsystem.scanner,
        'Could not walk a chosen folder',
        error: error,
        stack: stack,
      );
      _error =
          "That folder couldn't be read. Pick another one, or check "
          'this computer still has access to it.';
      notifyListeners();
      return;
    }

    _places = [
      MusicPlace(
        path: picked,
        fileCount: files,
        totalBytes: bytes,
        kind: MusicPlaceKind.chosen,
      ),
      ..._places,
    ];
    // Ticked without asking: somebody who navigated to a folder has already
    // said what they mean by choosing it.
    _selected.add(picked);
    notifyListeners();
  }

  static bool _isAudio(String path) {
    final ext = p.extension(path).toLowerCase();
    return ext.isNotEmpty && _audioExtensions.contains(ext.substring(1));
  }

  static const _audioExtensions = {'mp3', 'm4a', 'aac', 'flac', 'wav'};

  // ----------------------------------------------------------------- consent

  /// Measures what the chosen places would cost, and moves to the question.
  Future<void> review() async {
    if (chosen.isEmpty) return;
    _error = null;

    // The sandbox has to exist as a path before anything can be measured
    // against it, and an upgrading user already has one — this only invents a
    // location for somebody who has never chosen.
    final sandbox = _desktop.musicFolder ?? _suggestedDestination();

    try {
      _plan = await intake.plan(chosen, sandboxPath: sandbox);
      _mode = null;
      _stage = SetupStage.consent;
    } catch (error, stack) {
      Log.error(
        LogSubsystem.storage,
        'Intake planning failed',
        error: error,
        stack: stack,
      );
      _error =
          "Swayve couldn't work out what bringing these folders in "
          'would take. Try again, or leave one of them out.';
    }
    notifyListeners();
  }

  void chooseMode(IntakeMode mode) {
    _mode = mode;
    notifyListeners();
  }

  /// Puts the library somewhere else, and re-measures against it.
  Future<void> changeDestination() async {
    final String? picked;
    try {
      picked = await getDirectoryPath(
        confirmButtonText: 'Keep my library here',
        initialDirectory: _plan?.sandboxPath,
      );
    } catch (error, stack) {
      Log.error(
        LogSubsystem.ui,
        'Folder picker would not open',
        data: {'for': 'choose where the library lives'},
        error: error,
        stack: stack,
      );
      _error = "This computer wouldn't open its folder browser. Try again.";
      notifyListeners();
      return;
    }
    if (picked == null) return;

    try {
      _plan = await intake.plan(chosen, sandboxPath: picked);
      // The choice is deliberately cleared. "Copy" was answered about a drive
      // with 300 GB free; re-applying it to one with 12 GB would be treating
      // an answer to a different question as consent to this one.
      _mode = null;
    } catch (error, stack) {
      Log.error(
        LogSubsystem.storage,
        'Re-planning against a new destination failed',
        error: error,
        stack: stack,
      );
      _error =
          "That folder couldn't be used for your library. Pick another "
          'one.';
    }
    notifyListeners();
  }

  void backToFind() {
    _stage = SetupStage.find;
    _plan = null;
    _mode = null;
    notifyListeners();
  }

  // ------------------------------------------------------------------ intake

  /// The point of no return, and the only one.
  Future<void> begin() async {
    final mode = _mode;
    final plan = _plan;
    if (mode == null || plan == null) return;

    _stage = SetupStage.working;
    _error = null;
    notifyListeners();

    // Adopting the folder before the transfer, not after: the sandbox is where
    // the files are going, and a run interrupted half way must come back to a
    // library that already knows where its music lives.
    await _desktop.adoptSandbox(plan.sandboxPath);

    _batch = await _desktop.bringIn(places: chosen, mode: mode);
    _db.setSetting(SettingKeys.intakeMode, mode.name);
    _db.setSetting(SettingKeys.librarySetupDone, 'true');

    _stage = SetupStage.done;
    notifyListeners();
  }

  void stop() => intake.cancel();

  Future<void> undo() async {
    final batch = _batch;
    if (batch == null) return;
    await _desktop.undoIntake(batch.id);
    _batch = _db.intakeBatch(batch.id);
    _stage = SetupStage.find;
    _selected.clear();
    notifyListeners();
  }

  // --------------------------------------------------------------- location

  /// Where to suggest putting the library, for somebody who has never chosen.
  ///
  /// The drive holding the most music already found, because that is what
  /// makes moving free: a move within one volume is a rename, so suggesting
  /// the drive the music is already on turns a forty-minute transfer into an
  /// instant one.
  ///
  /// With one exception, and it is not a detail. The root of the *system*
  /// drive is not a place a library can live: Windows has protected `C:\`
  /// against ordinary writes since Vista, so `C:\Swayve` is a folder that
  /// cannot be created without a prompt for administrator rights — and the
  /// failure would arrive at the worst possible moment, immediately after
  /// somebody agreed to move four thousand files. So music that mostly lives
  /// on C: is offered a home under the user's own profile instead, which is on
  /// the same volume and therefore just as instant.
  ///
  /// Every other drive keeps its root. `D:\Swayve` is exactly where somebody
  /// with a music drive would put it themselves.
  String _suggestedDestination() {
    final home =
        Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '.';
    final systemRoot = p.rootPrefix(home);
    final underProfile = p.join(home, 'Music', 'Swayve');

    final byDrive = <String, int>{};
    for (final place in _places) {
      if (place.alreadyInLibrary) continue;
      final root = p.rootPrefix(place.path);
      if (root.isEmpty) continue;
      byDrive[root] = (byDrive[root] ?? 0) + place.totalBytes;
    }

    if (byDrive.isEmpty) return underProfile;

    final best = byDrive.entries.reduce((a, b) => b.value > a.value ? b : a);
    if (p.equals(best.key, systemRoot)) return underProfile;
    return p.join(best.key, 'Swayve');
  }

  @override
  void dispose() {
    _desktop.removeListener(_onDesktopChanged);
    unawaited(_sweep?.cancel());
    super.dispose();
  }
}
