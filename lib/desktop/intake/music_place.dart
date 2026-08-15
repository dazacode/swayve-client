import 'package:path/path.dart' as p;

/// A place on this computer that holds music.
///
/// The unit the whole setup flow is built on, and deliberately not "a folder
/// containing an audio file". Somebody with a real collection has music in
/// four *places* and four hundred *folders*, and a list of four hundred
/// folders is not a question anybody can answer — it is the same problem they
/// already have, printed out. A place is the folder worth naming: the one a
/// person would point at if you asked them where their music is.
///
/// Which folder that is gets decided by [MusicFinder]; this type is only the
/// answer, and the shared vocabulary between finding music and taking it in.
class MusicPlace {
  const MusicPlace({
    required this.path,
    required this.fileCount,
    required this.totalBytes,
    required this.kind,
    this.sampleNames = const [],
    this.alreadyInLibrary = false,
  });

  /// The folder itself. Everything beneath it counts as this place, including
  /// music nested many folders deep.
  final String path;

  /// How many playable files are underneath, at any depth.
  final int fileCount;

  final int totalBytes;

  final MusicPlaceKind kind;

  /// A few folder names from inside, so the row means something before it is
  /// opened. `D:\Music` says nothing; "Radiohead, Boards of Canada, Aphex
  /// Twin" says whose music this is.
  ///
  /// Folder names rather than tags, and the distinction is the point: reading
  /// tags means opening every file, which is the expensive operation the whole
  /// sweep is designed to avoid. These are free — the walk already knows them.
  /// They are a hint and are labelled as one, because a folder called `New
  /// folder (2)` is a perfectly ordinary thing to find in a collection.
  final List<String> sampleNames;

  /// True when this place is already inside the sandbox.
  ///
  /// Found and shown rather than filtered out, because a sweep that silently
  /// omits the folder holding all your music reads as a sweep that failed.
  /// Shown as already handled, and not offered for intake.
  final bool alreadyInLibrary;

  /// The last two segments — what the row is titled, with the full path under
  /// it. `Music` alone does not tell `C:\Users\norin\Music` from `D:\Music`,
  /// which on this screen is the single most likely pair to be looking at.
  String get shortName {
    final parts = p.split(path);
    if (parts.length <= 2) return path;
    return p.join(parts[parts.length - 2], parts.last);
  }

  MusicPlace copyWith({bool? alreadyInLibrary}) => MusicPlace(
        path: path,
        fileCount: fileCount,
        totalBytes: totalBytes,
        kind: kind,
        sampleNames: sampleNames,
        alreadyInLibrary: alreadyInLibrary ?? this.alreadyInLibrary,
      );
}

/// How a place came to be on the list.
///
/// Carried because it decides the default. A ticked box next to somebody's
/// Downloads folder is a suggestion; a ticked box next to a folder found four
/// levels down an external drive is a presumption. The finder proposes, and
/// what it proposes confidently is a fact worth keeping.
enum MusicPlaceKind {
  /// Somewhere Windows itself nominates: Music, Downloads, Desktop,
  /// Documents, OneDrive, an iTunes media folder.
  known,

  /// Turned up by sweeping the drives.
  swept,

  /// Added by hand through the folder picker. Never unticked by default —
  /// somebody who navigated to a folder has already said what they mean.
  chosen,
}

/// Live progress while the sweep runs.
///
/// A sweep of a whole computer is long enough that silence reads as a hang, so
/// this exists to be shown rather than merely to be logged: [currentPath] is
/// what makes it obviously *working*, and [filesSoFar] is what makes it
/// obviously *finding something*.
class FindProgress {
  const FindProgress({
    required this.currentPath,
    required this.filesSoFar,
    required this.places,
    this.looseSongs = const {},
    this.done = false,
  });

  /// The directory being read right now.
  final String currentPath;

  /// Playable files seen anywhere so far.
  final int filesSoFar;

  /// What has been settled on so far, best first. Grows as the sweep goes, so
  /// the list can be shown filling in rather than appearing at the end.
  final List<MusicPlace> places;

  /// Songs found on a swept drive that none of the [places] account for,
  /// counted per drive: `{'D:\\': 34}`.
  ///
  /// A drive is never offered as a place of its own, because ticking `D:\`
  /// would hand over `D:\Projects\app\assets\click.wav` and a shelf of
  /// audiobooks along with the music. So the drive's real folders are named
  /// individually, and whatever is left at that level — loose files in the
  /// drive root, folders too small to name — has nowhere to go but here.
  ///
  /// A count and a drive, never a list of paths: it exists to be read as a
  /// line under the list ("plus 34 songs in smaller folders on D:"), so that
  /// somebody who knows they have more than this can say so, rather than
  /// discovering the shortfall after the import. Nothing here is tickable.
  final Map<String, int> looseSongs;

  final bool done;
}
