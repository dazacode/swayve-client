import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import 'music_place.dart';

/// Sweeps this computer for the places that hold somebody's music.
///
/// The premise is that the person setting this up cannot answer "where is your
/// music?". They know they have it; they have three folders they remember and
/// four they don't, a drive they copied off an old machine, and a Downloads
/// folder with two hundred loose songs in it. Asking them to type paths is
/// asking them to already have solved their own problem.
///
/// So the sweep looks in two passes, and the order matters. The folders
/// Windows itself nominates go first — Music, Downloads, Desktop, Documents,
/// Videos, OneDrive — because they are where most music is, they are small
/// enough to finish in seconds, and finishing them early is what puts real
/// rows on the screen before anybody decides the app has hung. Only then does
/// it walk the drives, which is the part that takes minutes.
///
/// What it emits is [MusicPlace]es, not folders. The distinction is the entire
/// design: a real collection lives in hundreds of folders and about four
/// places, and a list of hundreds of folders is the same problem printed out.
/// See [_rollUp] for how the one becomes the other.
///
/// Nothing here reads a tag or hashes a byte. Both are what [LibraryScanner]
/// is for, both cost seconds per hundred files, and neither is needed to
/// answer the only question this stage asks, which is *where*.
class MusicFinder {
  const MusicFinder({
    this.maxDepth = 12,
    this.minFilesPerPlace = 10,
    this.maxPlaces = 30,
  });

  /// How many directories below a search root the walk will go.
  ///
  /// Artist/Album/Disc is three, and the deepest layout anybody actually keeps
  /// — a couple of container folders, then Genre/Artist/Album/Disc — is around
  /// eight. Twelve leaves room for the layouts nobody predicted and still
  /// guarantees the sweep ends: links are never followed so a junction loop
  /// cannot happen, but a merely pathological tree still can, and a sweep that
  /// never finishes is indistinguishable from one that crashed.
  final int maxDepth;

  /// Fewest files worth naming as a place.
  ///
  /// Below this the row costs more attention than it returns — nobody wants to
  /// read "3 files" nine times to find the folder with four thousand in it.
  /// The files are not lost by the threshold: they are already counted inside
  /// whichever place was emitted above them.
  final int minFilesPerPlace;

  /// How many places the list is allowed to grow to, best first.
  final int maxPlaces;

  /// Walks the machine and reports what it finds as it finds it.
  ///
  /// The returned stream is single-subscription and does all its work in an
  /// isolate; cancelling the subscription stops the walk and kills the
  /// isolate. A sweep is long enough that somebody will change their mind
  /// halfway through, and a sweep that kept grinding through a 2 TB drive
  /// after the screen it was feeding had gone would be a background process
  /// the app never admitted to having.
  ///
  /// [sandboxPath] is the folder the library already owns. Places inside it
  /// are found and returned flagged, never filtered out — see
  /// [MusicPlace.alreadyInLibrary].
  ///
  /// [searchRoots] and [sweptRoots] replace the folders the environment would
  /// have nominated, and are here for tests, which must not depend on what
  /// drives the machine running them happens to have — nor on being able to
  /// create one. [searchRoots] stand in for the known folders; [sweptRoots]
  /// stand in for whole drives, which are treated differently in one specific
  /// way ([_rollUp]). Production leaves both null and takes the environment's
  /// answer.
  Stream<FindProgress> sweep({
    String? sandboxPath,
    Set<String> skipPaths = const {},
    bool includeDrives = true,
    List<String>? searchRoots,
    List<String>? sweptRoots,
  }) {
    final controller = StreamController<FindProgress>();

    Isolate? isolate;
    ReceivePort? port;
    SendPort? control;
    var cancelled = false;

    void shutDown() {
      isolate?.kill(priority: Isolate.immediate);
      isolate = null;
      port?.close();
      port = null;
    }

    controller.onListen = () async {
      final roots = _buildRoots(
        includeDrives: includeDrives,
        knownOverrides: searchRoots,
        volumeOverrides: sweptRoots,
      );

      final receive = ReceivePort();
      port = receive;

      receive.listen((Object? message) {
        if (message is SendPort) {
          // The isolate's own port, so a cancellation can ask it to stop
          // rather than only shooting it. Arrives after the first work has
          // already started, so a cancel that beats it is remembered here.
          control = message;
          if (cancelled) control!.send(_stopSignal);
          return;
        }

        if (message is _Update) {
          if (!controller.isClosed) {
            controller.add(
              FindProgress(
                currentPath: message.currentPath,
                filesSoFar: message.filesSoFar,
                places: message.places,
                looseSongs: message.looseSongs,
                done: message.done,
              ),
            );
          }
          if (message.done) {
            shutDown();
            if (!controller.isClosed) controller.close();
          }
          return;
        }

        if (message is List) {
          // `onError`: [error, stackTrace], both already strings.
          if (!controller.isClosed) {
            controller.addError(
              StateError('The sweep failed: ${message.first}'),
              StackTrace.current,
            );
            controller.close();
          }
          shutDown();
          return;
        }

        // `onExit`. A finished sweep has already closed the stream above, so
        // reaching here means the isolate went away without saying so.
        shutDown();
        if (!controller.isClosed) controller.close();
      });

      try {
        isolate = await Isolate.spawn(
          _sweepEntryPoint,
          _SweepRequest(
            roots: roots,
            skipPaths: _lowercased({...skipPaths, ..._appStorageRoot()}),
            rootPaths: _lowercased(roots.map((root) => root.path)),
            sandboxPath: sandboxPath == null ? null : p.normalize(sandboxPath),
            maxDepth: maxDepth,
            minFilesPerPlace: minFilesPerPlace,
            maxPlaces: maxPlaces,
            sendPort: receive.sendPort,
          ),
          onError: receive.sendPort,
          onExit: receive.sendPort,
          errorsAreFatal: true,
        );
        if (cancelled) shutDown();
      } catch (error) {
        if (!controller.isClosed) {
          controller.addError(
            StateError('The sweep could not start: $error'),
            StackTrace.current,
          );
          await controller.close();
        }
        shutDown();
      }
    };

    controller.onCancel = () {
      cancelled = true;
      // Asked politely first: the walk checks the flag between directories, so
      // it unwinds at a point where it holds no half-read directory. The kill
      // that follows is the guarantee, not the mechanism.
      control?.send(_stopSignal);
      shutDown();
    };

    return controller.stream;
  }

  /// Every place the sweep will start from, in the order it will start.
  ///
  /// A root is dropped when an earlier root already contains it, which is what
  /// keeps a drive sweep from counting the Music folder a second time — the
  /// walk itself also prunes the known roots out of the drive it finds them
  /// on, and between the two no file is ever counted twice.
  List<_Root> _buildRoots({
    required bool includeDrives,
    required List<String>? knownOverrides,
    required List<String>? volumeOverrides,
  }) {
    final roots = <_Root>[];

    void add(String? path, MusicPlaceKind kind, {bool isVolume = false}) {
      if (path == null || path.trim().isEmpty) return;
      final normal = p.normalize(path);
      if (!Directory(normal).existsSync()) return;
      if (roots.any((root) => _covers(root.path, normal))) return;
      roots.add(_Root(normal, kind, isVolume: isVolume));
    }

    if (knownOverrides != null || volumeOverrides != null) {
      for (final root in knownOverrides ?? const <String>[]) {
        add(root, MusicPlaceKind.known);
      }
      for (final root in volumeOverrides ?? const <String>[]) {
        add(root, MusicPlaceKind.swept, isVolume: true);
      }
    } else {
      final home = Platform.environment['USERPROFILE'];
      if (home != null) {
        for (final name in _knownFolderNames) {
          add(p.join(home, name), MusicPlaceKind.known);
        }
        // Where iTunes puts a library it was never told to move. Almost always
        // redundant — it sits under Music, which is already a root, and the
        // `add` above will drop it for that reason. It stays in the list for
        // the machines where Music has been redirected somewhere iTunes did
        // not follow, which is the only case where it is the sole way in.
        add(
          p.join(home, 'Music', 'iTunes', 'iTunes Media'),
          MusicPlaceKind.known,
        );
      }

      // Both spellings: `OneDrive` is what a signed-in machine sets, and
      // `OneDriveConsumer` is what a machine with both a personal and a work
      // account sets for the personal one — which is the one with the music.
      final oneDrive =
          Platform.environment['OneDrive'] ??
          Platform.environment['OneDriveConsumer'];
      if (oneDrive != null) {
        add(p.join(oneDrive, 'Music'), MusicPlaceKind.known);
        add(
          p.join(oneDrive, 'Music', 'iTunes', 'iTunes Media'),
          MusicPlaceKind.known,
        );
      }
    }

    if (includeDrives) {
      // Dart cannot enumerate volumes, so the letters get probed. C through Z
      // deliberately: A and B are the floppy letters, and asking a machine
      // that still has a card reader or an optical drive mapped there whether
      // they exist can spin the hardware up and stall for seconds on a
      // question whose answer is no.
      for (
        var letter = 'C'.codeUnitAt(0);
        letter <= 'Z'.codeUnitAt(0);
        letter++
      ) {
        add(
          '${String.fromCharCode(letter)}:${p.separator}',
          MusicPlaceKind.swept,
          isVolume: true,
        );
      }
    }

    return roots;
  }

  /// Where this app keeps its own files, so the sweep does not offer somebody
  /// their own library back as a discovery. Null before bootstrap has run,
  /// which is the case in tests and means there is nothing on disk to avoid.
  Set<String> _appStorageRoot() {
    try {
      return {AppPaths.instance.root.path};
    } on StateError {
      return const {};
    }
  }
}

/// A directory the sweep starts from, and what kind of place it will produce.
class _Root {
  const _Root(this.path, this.kind, {this.isVolume = false});

  final String path;
  final MusicPlaceKind kind;

  /// True when this root is a whole drive rather than a folder somebody
  /// chose. Drives are the one root that is never itself a place — see
  /// [_Sweeper._rollUp].
  final bool isVolume;
}

/// Names never worth walking into, matched case-insensitively.
///
/// System trees hold no music and cost minutes; `AppData` and `node_modules`
/// hold sound effects and test fixtures, which is worse than nothing because
/// they would be offered as somebody's collection. `steamapps` is here for the
/// same reason and because it is routinely the largest tree on the drive.
const _skippedDirNames = <String>{
  'windows',
  'program files',
  'program files (x86)',
  'programdata',
  r'$recycle.bin',
  'system volume information',
  'appdata',
  'node_modules',
  'steamapps',
  '.git',
};

const _knownFolderNames = <String>[
  'Music',
  'Downloads',
  'Desktop',
  'Documents',
  'Videos',
];

/// How often the walk hands the event loop back, in directories read.
///
/// The walk is synchronous per directory because `listSync` is markedly faster
/// than the stream over a tree of this size, so this is what makes a cancel
/// land promptly and what lets the isolate hear the stop signal at all. Every
/// directory would be tidier and measurably slower; thirty-two bounds the
/// worst-case stop at a few milliseconds.
const _yieldEveryDirectories = 32;

/// The floor on the gap between progress messages.
///
/// The scanner learned this the hard way and it is written up on
/// `DesktopController._startProgressTicker`: a notification per file rebuilds
/// the window faster than it can paint and floods the Windows accessibility
/// bridge, at which point the thing looks frozen precisely while it is
/// working hardest. Throttling here rather than at the far end also keeps the
/// port itself quiet, which matters when a drive sweep reads tens of
/// thousands of directories.
const _minSendGapMs = 100;

/// How many child folder names to carry as a hint on a place.
const _sampleNameCount = 3;

const _stopSignal = 'stop';

class _SweepRequest {
  const _SweepRequest({
    required this.roots,
    required this.skipPaths,
    required this.rootPaths,
    required this.sandboxPath,
    required this.maxDepth,
    required this.minFilesPerPlace,
    required this.maxPlaces,
    required this.sendPort,
  });

  final List<_Root> roots;

  /// Lowercased absolute paths the caller asked to be left alone.
  final Set<String> skipPaths;

  /// Lowercased paths of every root, so a root met partway through another
  /// root's walk is pruned instead of counted twice.
  final Set<String> rootPaths;

  final String? sandboxPath;
  final int maxDepth;
  final int minFilesPerPlace;
  final int maxPlaces;
  final SendPort sendPort;
}

class _Update {
  const _Update({
    required this.currentPath,
    required this.filesSoFar,
    required this.places,
    required this.looseSongs,
    required this.done,
  });

  final String currentPath;
  final int filesSoFar;
  final List<MusicPlace> places;
  final Map<String, int> looseSongs;
  final bool done;
}

/// What one search root came to: the places worth naming under it, and the
/// songs beneath it that none of those places cover.
class _RootOutcome {
  const _RootOutcome(this.places, this.residual);

  final List<MusicPlace> places;
  final int residual;
}

Future<void> _sweepEntryPoint(_SweepRequest request) async {
  final sweeper = _Sweeper(request);
  final control = ReceivePort();
  control.listen((Object? message) {
    if (message == _stopSignal) sweeper.stop();
  });
  request.sendPort.send(control.sendPort);

  try {
    await sweeper.run();
  } finally {
    control.close();
  }
}

/// The walk itself, living entirely inside the isolate.
class _Sweeper {
  _Sweeper(this.request);

  final _SweepRequest request;

  /// Every directory that holds a search root somewhere below it, lowercased.
  ///
  /// Precomputed rather than tested per directory: this is asked about every
  /// folder the sweep finishes, and the alternative is a `p.isWithin` against
  /// thirty roots each time, tens of thousands of times over. The set is a
  /// couple of dozen strings — the ancestors of a handful of known folders.
  late final Set<String> _containers = () {
    final containers = <String>{};
    for (final root in request.rootPaths) {
      var dir = p.dirname(root);
      // Stops early on an ancestor already seen: everything above it is in.
      while (containers.add(dir.toLowerCase())) {
        final parent = p.dirname(dir);
        if (parent == dir) break;
        dir = parent;
      }
    }
    return containers;
  }();

  final List<MusicPlace> _found = [];

  /// Songs on a swept drive that no place accounts for, by drive.
  final Map<String, int> _loose = {};

  int _filesSoFar = 0;
  int _lastSentMs = 0;
  bool _stopped = false;

  void stop() => _stopped = true;

  Future<void> run() async {
    for (final root in request.roots) {
      if (_stopped) break;
      final node = await _walk(root);
      if (_stopped) break;

      if (node != null) {
        final outcome = _rollUp(node, root);
        _found.addAll(outcome.places);
        // Only worth saying about a drive. Everywhere else the residual is
        // zero by construction, and a known folder is never turned away for
        // being small in the first place.
        if (root.isVolume && outcome.residual > 0) {
          _loose[root.path] = outcome.residual;
        }
      }
      // Forced: a root finishing is the moment the list changes, and the list
      // filling in is the only thing on screen that says the sweep is getting
      // somewhere rather than merely moving.
      _send(root.path, force: true);
    }

    if (!_stopped) _send('', done: true);
  }

  /// Walks one root and returns its music-bearing tree, or null when the root
  /// holds no music at all.
  ///
  /// An explicit stack rather than `Directory.list(recursive: true)`, because
  /// the recursive listing cannot be told to stop descending: it would walk
  /// every one of the sixty thousand directories under `node_modules` and
  /// `Windows` and then be filtered afterwards, which is most of the cost of a
  /// sweep spent on directories that were never candidates.
  Future<_DirNode?> _walk(_Root root) async {
    final stack = <_Frame>[_read(root.path, 0)];
    var sinceYield = 0;

    while (stack.isNotEmpty) {
      if (_stopped) return null;

      final frame = stack.last;
      if (frame.next < frame.subdirs.length) {
        stack.add(_read(frame.subdirs[frame.next++], frame.depth + 1));
      } else {
        stack.removeLast();
        final node = frame.finish(
          retainChildren:
              frame.depth == 0 ||
              _containers.contains(frame.path.toLowerCase()),
        );
        if (stack.isEmpty) return node;
        if (node != null) stack.last.musicChildren.add(node);
      }

      if (++sinceYield >= _yieldEveryDirectories) {
        sinceYield = 0;
        await Future<void>.delayed(Duration.zero);
      }
    }

    return null;
  }

  /// Reads one directory: counts the audio in it, and lists the subdirectories
  /// worth descending into.
  ///
  /// A directory that cannot be read comes back empty rather than throwing.
  /// One folder somebody's installer left locked must never cost them the
  /// sweep, and there is nothing to tell them about it either — they did not
  /// ask about that folder, they asked where their music is.
  _Frame _read(String path, int depth) {
    final frame = _Frame(path, depth);

    final List<FileSystemEntity> entries;
    try {
      // followLinks: false is load-bearing twice over. It keeps a junction
      // loop — `Documents\My Music` pointing back at `Music` is a stock
      // Windows one — from walking forever, and it keeps a link's target from
      // being counted under two different paths.
      entries = Directory(path).listSync(followLinks: false);
    } on FileSystemException {
      return frame;
    }

    for (final entity in entries) {
      final name = p.basename(entity.path);

      if (entity is File) {
        if (!isSupportedAudioFile(entity.path)) continue;
        if (name.startsWith('.')) continue;
        frame.directFiles++;
        _filesSoFar++;
        try {
          frame.directBytes += entity.statSync().size;
        } catch (_) {
          // The count is what the screen shows and the size is a nicety; a
          // file that will not stat still counts as a file.
        }
      } else if (entity is Directory) {
        if (depth >= request.maxDepth) continue;
        if (_skip(entity.path, name)) continue;
        frame.subdirs.add(entity.path);
        if (frame.otherNames.length < _sampleNameCount) {
          frame.otherNames.add(name);
        }
      }
      // Anything else is a link or a socket. With followLinks off, a directory
      // symlink or junction arrives here as a Link and is passed over, which
      // is the whole loop protection.
    }

    _send(path);
    return frame;
  }

  bool _skip(String path, String name) {
    final lowerName = name.toLowerCase();
    if (_skippedDirNames.contains(lowerName)) return true;
    // Dot-directories are somebody's tooling, never their record collection.
    if (name.startsWith('.')) return true;

    final lowerPath = path.toLowerCase();
    if (request.skipPaths.contains(lowerPath)) return true;
    // A known folder met while sweeping the drive it lives on. It has its own
    // root and has already been counted there.
    if (request.rootPaths.contains(lowerPath)) return true;
    return false;
  }

  /// Turns a root's tree into the folders worth naming, and a count of what
  /// none of them cover.
  ///
  /// The rule: while a directory holds no audio of its own and exactly one of
  /// its children contains any music, that directory is a corridor rather than
  /// a room, so step through it. `D:\` whose music is all under `D:\Music`
  /// yields `D:\Music`, and `D:\Music\FLAC\Rips` yields the rips.
  ///
  /// The descent stops the moment the answer becomes ambiguous — where music
  /// sits directly, or where it branches — and that directory is emitted with
  /// the count of *everything* beneath it. That is what happens to the small
  /// branches too: a folder with four songs in it never earns a row of its
  /// own, and its four songs are already inside the count of the place above
  /// it, so the arithmetic on screen still adds up to the library somebody
  /// has. Since the descent only ever passes through directories holding
  /// nothing directly, that count is the same at every step of it.
  ///
  /// One place per root — except that **a drive is never a place**. Nobody
  /// asked where their music is answers "D:". Worse, the row would be
  /// ticked: intake would then be handed the whole volume, and
  /// `D:\Projects\app\assets\click.wav`, a shelf of audiobooks and every game
  /// asset directory on the drive would arrive in somebody's library. The
  /// exclusion list catches Windows and Program Files; it cannot catch a
  /// person's own work. Over-inclusion here is destructive in a way that
  /// under-inclusion is not.
  ///
  /// So when the descent stops on a drive at a directory that is a *container*
  /// rather than a collection, its music-bearing children are named
  /// individually instead. They are siblings, so they do not nest and their
  /// counts cannot overlap — the property that made one-place-per-root worth
  /// having in the first place, kept without the row that made it dangerous.
  /// What is left over at that level — loose files, children too small to
  /// name — is returned as a residual count rather than dropped, because a
  /// sweep is allowed to decline to name something and is not allowed to lose
  /// it.
  ///
  /// A container is the drive root, and anything holding one of the folders
  /// Windows itself nominates: see [_containers]. Stopping at the drive root
  /// alone turned out not to be enough. Sweeping a real `C:` descends straight
  /// past it — one music-bearing child, then another — and comes to rest on
  /// the user profile, which is `C:\` with a different name on it: a single
  /// row reading `C:\Users\norin`, 1,106 songs, which on the machine this was
  /// measured on quietly included a game's audio directory. The profile is not
  /// where somebody keeps music. It is where everything they have happens to
  /// live.
  _RootOutcome _rollUp(_DirNode root, _Root spec) {
    final places = <MusicPlace>[];
    var accounted = 0;

    void expand(_DirNode node) {
      var cursor = node;
      while (cursor.directFiles == 0 && cursor.onlyChild != null) {
        cursor = cursor.onlyChild!;
      }

      // Only ever on a drive. A folder somebody named themselves is a folder
      // they meant, however many known folders happen to sit under it.
      if (spec.isVolume && _isContainer(cursor.path, spec)) {
        cursor.children.forEach(expand);
        return;
      }

      final place = _place(cursor, spec.kind);
      if (place == null) return;
      places.add(place);
      accounted += place.fileCount;
    }

    expand(root);
    return _RootOutcome(places, root.files - accounted);
  }

  bool _isContainer(String path, _Root spec) =>
      p.equals(path, spec.path) || _containers.contains(path.toLowerCase());

  /// Descends [node] to the folder worth naming and makes a place of it, or
  /// returns null when there is too little music there to be worth a row.
  ///
  /// The threshold does not apply to a known folder. Somebody's actual Music
  /// folder is offered even when it holds four songs: Windows nominated it,
  /// they will recognise it, and how little is in it is itself the answer to a
  /// question they may be about to ask.
  MusicPlace? _place(_DirNode node, MusicPlaceKind kind) {
    var cursor = node;
    while (cursor.directFiles == 0 && cursor.onlyChild != null) {
      cursor = cursor.onlyChild!;
    }

    if (kind != MusicPlaceKind.known &&
        cursor.files < request.minFilesPerPlace) {
      return null;
    }

    return MusicPlace(
      path: cursor.path,
      fileCount: cursor.files,
      totalBytes: cursor.bytes,
      kind: kind,
      sampleNames: cursor.sampleNames,
      alreadyInLibrary: _insideSandbox(cursor.path),
    );
  }

  bool _insideSandbox(String path) {
    final sandbox = request.sandboxPath;
    if (sandbox == null) return false;
    return p.equals(sandbox, path) || p.isWithin(sandbox, path);
  }

  /// The list as it should be shown: best first, and cut to length.
  ///
  /// By file count, because that is the closest thing to "which of these is
  /// your collection" that a walk without tags can know. A known folder wins a
  /// tie, since it is the one the person can be expected to recognise.
  List<MusicPlace> _visiblePlaces() {
    final ordered = [..._found]
      ..sort((a, b) {
        final byCount = b.fileCount.compareTo(a.fileCount);
        if (byCount != 0) return byCount;
        if (a.kind != b.kind) {
          return a.kind == MusicPlaceKind.known ? -1 : 1;
        }
        return a.path.compareTo(b.path);
      });
    if (ordered.length <= request.maxPlaces) return ordered;
    return ordered.sublist(0, request.maxPlaces);
  }

  void _send(String currentPath, {bool force = false, bool done = false}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && !done && now - _lastSentMs < _minSendGapMs) return;
    _lastSentMs = now;
    request.sendPort.send(
      _Update(
        currentPath: currentPath,
        filesSoFar: _filesSoFar,
        places: _visiblePlaces(),
        looseSongs: Map.of(_loose),
        done: done,
      ),
    );
  }
}

/// A directory being read, held on the walk's stack until its children are in.
class _Frame {
  _Frame(this.path, this.depth);

  final String path;
  final int depth;

  final List<String> subdirs = [];
  int next = 0;

  int directFiles = 0;
  int directBytes = 0;

  /// Only the children that turned out to contain music. Dropped by [finish],
  /// so this list exists for exactly as long as this directory is open.
  final List<_DirNode> musicChildren = [];

  /// Subfolder names kept for the case where none of the children hold music —
  /// a folder of loose songs still deserves a hint on its row.
  final List<String> otherNames = [];

  _DirNode? finish({required bool retainChildren}) {
    var files = directFiles;
    var bytes = directBytes;
    for (final child in musicChildren) {
      files += child.files;
      bytes += child.bytes;
    }
    if (files == 0) return null;

    // Biggest first, so the hint names the artists somebody has a lot of
    // rather than the three that happen to sort early.
    musicChildren.sort((a, b) => b.files.compareTo(a.files));
    final samples = <String>[
      for (final child in musicChildren.take(_sampleNameCount))
        p.basename(child.path),
    ];
    if (samples.isEmpty) samples.addAll(otherNames.take(_sampleNameCount));

    return _DirNode(
      path: path,
      files: files,
      bytes: bytes,
      directFiles: directFiles,
      // The tree is thrown away as it is built. The roll-up only ever walks
      // down a chain of single-music-child directories, so a directory where
      // music branches keeps its counts and its sample names and lets its
      // children go on the spot. Over a real library that is the difference
      // between holding a node per album and holding a dozen in total.
      //
      // The exception is a search root or a container, whose children get
      // named individually rather than rolled into it, and so have to survive
      // the walk that found them.
      children: retainChildren || musicChildren.length == 1
          ? List.of(musicChildren)
          : const [],
      sampleNames: samples,
    );
  }
}

/// A finished directory: what is under it, and — where the shape of the answer
/// still depends on them — its music-bearing children.
class _DirNode {
  const _DirNode({
    required this.path,
    required this.files,
    required this.bytes,
    required this.directFiles,
    required this.children,
    required this.sampleNames,
  });

  final String path;

  /// Audio files anywhere beneath, including in this directory itself.
  final int files;
  final int bytes;

  /// Audio files sitting in this directory rather than under it. What tells a
  /// corridor from a room.
  final int directFiles;

  /// The children that contain music — kept only for a search root, and for a
  /// directory with exactly one of them. Empty everywhere else, which is not
  /// the same as having none.
  final List<_DirNode> children;

  final List<String> sampleNames;

  /// The one child to step into, when stepping into a child is unambiguous.
  ///
  /// Safe to read off [children] even where they were dropped: they are only
  /// ever dropped when there were two or more, which is the case this is
  /// asking about.
  _DirNode? get onlyChild => children.length == 1 ? children.single : null;
}

/// True when [candidate] is [ancestor] or sits underneath it.
bool _covers(String ancestor, String candidate) =>
    p.equals(ancestor, candidate) || p.isWithin(ancestor, candidate);

/// Paths lowercased for set membership.
///
/// Right on Windows, where the filesystem does not care about case and this
/// feature only exists; a case-sensitive filesystem would occasionally fail to
/// prune something it should have, which costs a duplicate row and never a
/// wrong count.
Set<String> _lowercased(Iterable<String> paths) => {
  for (final path in paths) p.normalize(path).toLowerCase(),
};
