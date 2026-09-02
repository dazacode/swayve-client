/// Deciding what a song is called once the sandbox owns it.
///
/// Kept apart from the transfer for one reason: this is the half that is pure.
/// Given an artist, an album and a title it produces a path, and it can be
/// asked awkward questions — a band called `AC/DC`, an album whose title ends
/// in a full stop, a track genuinely tagged `CON` — without a disk being
/// involved. Those are the questions this kind of code fails, and they are
/// cheap to ask here and expensive to ask anywhere else.
///
/// Everything below is Windows' rules rather than the general case. That is
/// deliberate: the sandbox lives on the computer this app runs on, and being
/// merely POSIX-safe would produce names that Windows accepts *differently*
/// from how they were written, which is worse than a name it rejects outright.
library;

import 'dart:math' as math;

import 'package:path/path.dart' as p;

/// What a file is filed under when nothing better is known.
///
/// A real and common answer rather than an error. Somebody with a folder of
/// untagged rips has hundreds of these, and they all belong together under one
/// name they can be found again by — not scattered as `Unknown Artist 1`,
/// `Unknown Artist 2`, which is a mess dressed up as precision.
const unknownArtist = 'Unknown Artist';
const unknownAlbum = 'Unknown Album';
const untitledTrack = 'Untitled';

/// The longest path this will produce, including the drive.
///
/// Windows' `MAX_PATH` is 260 counting the terminating null, so 259 is the
/// true ceiling. The few characters held back are what lets ` (2)` be appended
/// to a name that only just fitted, rather than a disambiguation being the
/// thing that pushes a working path over the edge. Long paths can be opted
/// into per-application on Windows 10 and later, and this deliberately does
/// not: the sandbox is a folder people open in Explorer, copy from, and back
/// up with other tools, and half of those still stop at 260.
const maxPathLength = 255;

/// Characters Windows will not accept in a name, plus the control range.
///
/// The control characters matter more than they look. Tags are written by
/// hundreds of programs and some of them leave stray bytes in a field; a
/// filename containing a `\r` is legal on ext4, unopenable here, and invisible
/// in every listing that would explain why.
final _forbidden = RegExp(r'[<>:"/\\|?*\x00-\x1F\x7F]');

final _whitespace = RegExp(r'\s+');

/// The device names, which are still reserved on a modern Windows and are
/// reserved *as a stem* — `NUL.mp3` is as unusable as `NUL`. Nothing on disk
/// can already be called this, which is exactly why the case is easy to miss:
/// these names can only ever arrive from a tag.
const _deviceNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM0',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT0',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

/// Turns one piece of a tag into one piece of a path.
///
/// Forbidden characters become a space rather than an underscore or nothing at
/// all. `AC/DC` reads as `AC DC`, which is a band name; as `AC_DC` it reads as
/// a filename somebody's script mangled, and as `ACDC` it is a different word.
/// The cost is that two artists who differ only by punctuation collapse into
/// one folder — rare, and the better trade against a library full of
/// underscores.
String tidyComponent(String raw, {required String fallback, int limit = 80}) {
  var value = raw
      .replaceAll(_forbidden, ' ')
      .replaceAll(_whitespace, ' ')
      .trim();

  // Trailing dots and spaces are the quiet one. Windows drops them when it
  // stores a name, so `Album.` and `Album ` both become `Album` — two folders
  // that were meant to be distinct silently become one, and the second import
  // lands on top of the first. Removing them here means the name we chose and
  // the name on disk are the same string.
  value = _stripTrailing(value);

  if (value.isEmpty) value = fallback;

  if (value.length > limit) {
    value = _stripTrailing(value.substring(0, limit));
    if (value.isEmpty) value = fallback;
  }

  return _escapeDeviceName(value);
}

/// Where a song belongs under [sandboxPath].
///
/// `Artist\Album\NN Title.ext`, with the number dropped when the tags do not
/// have one — an invented `00` would sort a tagless file to the top of an album
/// it is not part of.
String vaultPath({
  required String sandboxPath,
  required String artist,
  required String album,
  required String title,
  int? trackNumber,
  int? discNumber,
  required String extension,
}) {
  final ext = _tidyExtension(extension);
  final prefix = _numberPrefix(trackNumber, discNumber);

  var artistDir = tidyComponent(artist, fallback: unknownArtist);
  var albumDir = tidyComponent(album, fallback: unknownAlbum);
  var stem = tidyComponent(title, fallback: untitledTrack, limit: 120);

  // Three separators, plus whatever the prefix and extension cost, are fixed;
  // the three names are what can give. Shrinking rather than failing is the
  // point: a path that is four characters too long is still a song somebody
  // wants, and refusing it would leave that song outside the library forever
  // with a reason nobody can act on.
  var over =
      sandboxPath.length +
      3 +
      artistDir.length +
      albumDir.length +
      prefix.length +
      stem.length +
      ext.length -
      maxPathLength;

  if (over > 0) {
    // The title goes first. It is the one component that is not shared — every
    // track in the album pays for a shortened album name, and only this file
    // pays for a shortened title.
    final (shorterStem, afterStem) = _shrink(stem, over, floor: 12);
    stem = shorterStem;
    over = afterStem;
  }
  if (over > 0) {
    final (shorterAlbum, afterAlbum) = _shrink(albumDir, over, floor: 12);
    albumDir = shorterAlbum;
    over = afterAlbum;
  }
  if (over > 0) {
    final (shorterArtist, afterArtist) = _shrink(artistDir, over, floor: 12);
    artistDir = shorterArtist;
    over = afterArtist;
  }
  if (over > 0) {
    // A sandbox nested absurdly deep. Everything is already at its floor, so
    // the title takes the rest and the path may still be over — at which point
    // the transfer fails and says so, which is honest, where a silent skip
    // would not be.
    final (last, _) = _shrink(stem, over, floor: 1);
    stem = last;
  }

  return p.join(sandboxPath, artistDir, albumDir, '$prefix$stem$ext');
}

/// The same path with ` (2)`, ` (3)` before the extension.
///
/// Used when the destination is taken by different bytes: two live versions of
/// the same song, or two rips of one album that disagree. Both are kept. The
/// alternative — overwriting — would destroy a file the person still has a use
/// for, on the strength of the two of them having the same title.
String withCopySuffix(String path, int attempt) {
  final dir = p.dirname(path);
  final ext = p.extension(path);
  final suffix = ' ($attempt)';
  var stem = p.basenameWithoutExtension(path);

  final room = maxPathLength - dir.length - 1 - suffix.length - ext.length;
  if (stem.length > room) {
    stem = _stripTrailing(stem.substring(0, math.max(1, room)));
    if (stem.isEmpty) stem = untitledTrack;
  }

  return p.join(dir, '$stem$suffix$ext');
}

/// `07 ` for an ordinary track, `2-07 ` on the second disc of a set.
///
/// The disc appears only when there is more than one, because otherwise every
/// filename in the library would carry a `1-` that distinguishes nothing. When
/// it does appear it is load-bearing: without it the two `07`s of a double
/// album collide in one folder and the second is filed as ` (2)`, which reads
/// as a duplicate rather than as a different song.
String _numberPrefix(int? trackNumber, int? discNumber) {
  if (trackNumber == null || trackNumber <= 0) return '';
  final track = trackNumber.toString().padLeft(2, '0');
  if (discNumber != null && discNumber > 1) return '$discNumber-$track ';
  return '$track ';
}

/// Lowercased, because `.MP3` and `.mp3` are the same file to Windows and
/// different files to everything the library is later compared against.
String _tidyExtension(String raw) {
  final value = raw.replaceAll(_forbidden, '').replaceAll(_whitespace, '');
  if (value.isEmpty) return '';
  return value.startsWith('.')
      ? value.toLowerCase()
      : '.${value.toLowerCase()}';
}

/// Takes up to [by] characters off [value], never going below [floor].
/// Returns what is left of the name and how much still has to come from
/// somewhere else.
(String, int) _shrink(String value, int by, {required int floor}) {
  final available = value.length - floor;
  if (available <= 0) return (value, by);
  final taken = math.min(by, available);
  final shortened = _stripTrailing(value.substring(0, value.length - taken));
  return (shortened.isEmpty ? value : shortened, by - taken);
}

/// Drops trailing dots and spaces, and any leading space a truncation left
/// behind. Windows tolerates a leading space where it silently eats a trailing
/// one, but a name that begins with a space is still something no one can type.
String _stripTrailing(String value) {
  var end = value.length;
  while (end > 0) {
    final unit = value[end - 1];
    if (unit == '.' || unit == ' ') {
      end--;
    } else {
      break;
    }
  }
  return value.substring(0, end).trimLeft();
}

/// `CON` becomes `CON_`, and so does `CON.live` — Windows matches a device
/// name against everything before the first dot, so leaving the stem alone and
/// trusting the suffix to save it does not work.
String _escapeDeviceName(String value) {
  final stem = value.split('.').first;
  if (!_deviceNames.contains(stem.toUpperCase())) return value;
  return value.replaceFirst(stem, '${stem}_');
}
