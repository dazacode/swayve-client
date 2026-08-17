/// Working out what a merged library is actually missing.
///
/// Music collected from a dozen places over fifteen years arrives with tags
/// that disagree about everything: half the files call the band one thing and
/// half another, a third of them are still named `01_track01`, and the year is
/// anybody's guess. Read one song at a time that is an annoyance. Read as a
/// whole it is the difference between a browsable library and a pile of files,
/// and it is only fixable in bulk — which needs somebody to be told *what*
/// classes of thing are wrong before they can agree to fix a class of them.
///
/// Nothing here writes anything. It reads the library as the rest of the app
/// sees it — corrections already applied, because [AppDatabase] joins the
/// overlay on the way out — and reports. That ordering matters: a song fixed by
/// hand yesterday must not show up in today's list of things to fix.
library;

import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../../core/models/track.dart';

/// One class of thing wrong with a library's tags.
///
/// [weight] is the ordering, and it is a judgement rather than a measurement:
/// it says how much of the *experience* of the library each fault ruins. An
/// album split in two is at the top because it is visible from the album grid
/// without opening anything, and because no amount of scrolling makes it make
/// sense. A missing genre is at the bottom because most people never look.
enum LibraryIssue {
  /// The same record filed under two names, so it appears twice.
  splitAlbum(
    weight: 100,
    title: 'Albums split in two',
    detail: 'The same record filed under more than one spelling, so it shows '
        'up twice in the library.',
  ),

  /// No artist worth the name — the single most damaging missing field, because
  /// artists are how a library is navigated and an unnamed one is unreachable.
  placeholderArtist(
    weight: 90,
    title: 'No artist',
    detail: 'Files whose artist is missing, or a placeholder a tagger wrote '
        'when it had nothing to say.',
  ),

  /// A filename that ended up in the title field.
  filenameTitle(
    weight: 80,
    title: 'Titles that are really filenames',
    detail: 'Titles like `01_track01` or `Track 05` — what the file was '
        'called, not what the song is.',
  ),

  placeholderAlbum(
    weight: 70,
    title: 'No album',
    detail: 'Files with no album to belong to, which strands them outside '
        'every record in the library.',
  ),

  /// The album has an obvious artist and the field is empty anyway. Worth its
  /// own bucket because it is the cheapest fault here to fix and one of the
  /// most disruptive: the album artist is half of an album's identity.
  missingAlbumArtist(
    weight: 60,
    title: 'No album artist',
    detail: 'Albums whose tracks all name the same artist while the album '
        'artist field is empty.',
  ),

  noArtwork(
    weight: 50,
    title: 'No cover',
    detail: 'Songs with nothing to show for themselves.',
  ),

  /// Only counted for songs that share an album with something else, because a
  /// numberless track sitting alone harms nothing, while twelve of them turn a
  /// record into an alphabetical list.
  noTrackNumber(
    weight: 40,
    title: 'No track number',
    detail: 'Albums that will play in alphabetical order because nothing says '
        'what order they go in.',
  ),

  noYear(
    weight: 30,
    title: 'No year',
    detail: 'Songs that cannot be placed in time.',
  ),

  noGenre(
    weight: 20,
    title: 'No genre',
    detail: 'Songs missing the loosest label of the lot.',
  );

  const LibraryIssue({
    required this.weight,
    required this.title,
    required this.detail,
  });

  /// How badly this fault damages the library. Higher is worse.
  final int weight;

  /// A heading somebody reads.
  final String title;

  /// A sentence under it.
  final String detail;
}

/// Why an album is inconsistent with itself.
enum AlbumInconsistency {
  /// Two spellings of the same record, or two spellings of its artist. Either
  /// one splits it, because the grouping key is built from both.
  spelledTwoWays,

  /// Some of the record is tagged and some of it is not.
  mixedTagging,
}

/// A record, gathered from the files that are trying to be it.
///
/// Deliberately *not* [Album]. An [Album] is derived from [Track.albumKey],
/// which is an exact match on two strings — which is precisely the thing that
/// fails here, because a record whose twelve files disagree about their own
/// name becomes two albums and nobody is any the wiser. A cluster is the looser
/// grouping: what a person would say is one record, arrived at by normalising
/// the names and forgiving small differences between them.
///
/// The cost of the looser grouping is that it occasionally puts two records
/// together — `Greatest Hits` and `Greatest Hits II` by one artist survive
/// normalisation close enough to merge. That is the right direction to be wrong
/// in: a cluster is only ever a suggestion somebody confirms, and the opposite
/// mistake leaves the split album undetected, which is the whole point of this.
class AlbumCluster {
  AlbumCluster({
    required this.key,
    required this.album,
    required this.artist,
    required this.tracks,
    this.attachedUntagged = 0,
  });

  /// The normalised name this was gathered under. Stable for a given library
  /// but not meant for a screen.
  final String key;

  /// The spelling most of the files agree on — what a lookup should be asked
  /// about, since it is the only vote available.
  final String album;

  /// Likewise for the artist.
  final String artist;

  final List<Track> tracks;

  /// How many of [tracks] arrived here with no album tag at all, gathered in
  /// because they sit in the same folder as the rest.
  final int attachedUntagged;

  /// Whether this cluster names a record at all, as against being the bin that
  /// everything untagged falls into.
  bool get hasName => !isPlaceholderName(album);

  /// The distinct groupings the library will actually build out of this. More
  /// than one means the record appears more than once on screen.
  Set<String> get albumKeys => tracks.map((t) => t.albumKey).toSet();

  /// What is wrong with this record's internal agreement, if anything.
  ///
  /// Only ever answered for a cluster that has a name. A hundred untagged files
  /// gathered under "unknown album" are not a record spelled two ways; they are
  /// a hundred files with no album, which is a different bucket.
  AlbumInconsistency? get inconsistency {
    if (!hasName || tracks.length < 2) return null;

    final albums = tracks
        .map((t) => t.album.trim())
        .where((value) => !isPlaceholderName(value))
        .toSet();
    final albumArtists = tracks
        .map((t) => t.albumArtist.trim())
        .where((value) => !isPlaceholderName(value))
        .toSet();
    if (albums.length > 1 || albumArtists.length > 1) {
      return AlbumInconsistency.spelledTwoWays;
    }

    // Some songs know who played them and some do not. The untagged half lands
    // under a different album artist and the record comes apart, which is the
    // same damage as a misspelling by a different route.
    final placeholders = tracks.where((t) => isPlaceholderName(t.artist)).length;
    if (placeholders > 0 && placeholders < tracks.length) {
      return AlbumInconsistency.mixedTagging;
    }
    if (attachedUntagged > 0) return AlbumInconsistency.mixedTagging;

    return null;
  }

  /// True when this record is showing up in the library more than once, or is
  /// half tagged.
  bool get isInconsistent => inconsistency != null;

  /// Every distinct artist named by the songs, ignoring placeholders. A real
  /// compilation has several; a folder a tagger gave up on has none.
  Set<String> get namedArtists => tracks
      .map((t) => t.artist.trim())
      .where((value) => !isPlaceholderName(value))
      .map((value) => value.toLowerCase())
      .toSet();

  /// True when "Various Artists" here is a description rather than a shrug.
  bool get looksLikeCompilation => namedArtists.length > 1;
}

/// One class of fault, with everything it affects.
class HealthBucket {
  const HealthBucket({
    required this.issue,
    required this.tracks,
    this.albums = const [],
  });

  final LibraryIssue issue;

  /// Every track this fault touches, so the bucket can be handed straight to
  /// the batch runner or listed on screen.
  final List<Track> tracks;

  /// The records involved, for the faults that are about records rather than
  /// about songs. Empty for the rest.
  final List<AlbumCluster> albums;

  int get count => tracks.length;

  /// `12 albums, 148 songs` — what a person needs to decide whether to press
  /// the button.
  String get summary {
    if (albums.isEmpty) return '${tracks.length}';
    return '${albums.length} albums, ${tracks.length} songs';
  }
}

/// What is wrong with a library, in the order worth fixing it.
class LibraryHealth {
  LibraryHealth({
    required this.buckets,
    required this.clusters,
    required this.trackCount,
    required Map<String, Set<LibraryIssue>> issuesByTrack,
  }) : _issuesByTrack = issuesByTrack;

  /// Worst first. Never contains an empty bucket: a fault with nothing wrong
  /// is not news, and a list of nine headings reading "0" is how a report stops
  /// being read.
  final List<HealthBucket> buckets;

  /// Every record the library is actually made of, however its files spell it.
  /// Held because the batch runner groups its requests by exactly these.
  final List<AlbumCluster> clusters;

  final int trackCount;

  final Map<String, Set<LibraryIssue>> _issuesByTrack;

  /// Songs with nothing wrong with them at all.
  int get healthyCount => trackCount - _issuesByTrack.length;

  /// Songs with at least one thing wrong.
  int get affectedCount => _issuesByTrack.length;

  HealthBucket? bucket(LibraryIssue issue) {
    for (final bucket in buckets) {
      if (bucket.issue == issue) return bucket;
    }
    return null;
  }

  int countOf(LibraryIssue issue) => bucket(issue)?.count ?? 0;

  /// What is wrong with one song, for a row that wants to say so.
  Set<LibraryIssue> issuesFor(Track track) =>
      _issuesByTrack[track.id] ?? const {};
}

/// Reads a library and says what is wrong with it.
///
/// One pass over the tracks and one clustering, both cheap enough at personal-
/// library scale — a few thousand songs — that this is called on demand rather
/// than cached. A cache would have to be invalidated by every scan, every
/// correction and every intake, and a health report that is quietly out of date
/// is worse than one that takes fifty milliseconds.
LibraryHealth analyseLibrary(Iterable<Track> tracks) {
  // A health report is a report about this computer's files — the tags a
  // scan genuinely left incomplete, and the record of what somebody has
  // taken it on themselves to fix. A plugin row is neither: it is a
  // streaming service's own catalogue entry, supplying its year, genre and
  // artwork on the service's own schedule rather than this app's, and a
  // freshly searched one showing 'Unknown album' with no cover yet is not
  // evidence the library needs work — only evidence nobody has asked the
  // service anything yet. Counting it here would inflate every bucket, and
  // [HealthBucket.tracks] is handed straight to the batch tagging runner,
  // which has no more business touching a plugin row than this report has
  // flagging one.
  final all = tracks.where((t) => !t.isPluginTrack).toList(growable: false);
  final clusters = clusterAlbums(all);

  final clusterOf = <String, AlbumCluster>{};
  for (final cluster in clusters) {
    for (final track in cluster.tracks) {
      clusterOf[track.id] = cluster;
    }
  }

  final found = <LibraryIssue, List<Track>>{};
  final issuesByTrack = <String, Set<LibraryIssue>>{};
  void flag(LibraryIssue issue, Track track) {
    found.putIfAbsent(issue, () => []).add(track);
    issuesByTrack.putIfAbsent(track.id, () => {}).add(issue);
  }

  final splitAlbums = <AlbumCluster>[];
  for (final cluster in clusters) {
    if (!cluster.isInconsistent) continue;
    splitAlbums.add(cluster);
    for (final track in cluster.tracks) {
      flag(LibraryIssue.splitAlbum, track);
    }
  }

  final needsAlbumArtist = <AlbumCluster>[];
  for (final cluster in clusters) {
    if (!cluster.hasName) continue;
    // "Plainly has one" means the songs already answer the question: every
    // named artist among them is the same person. Where they disagree the
    // honest answer is that this needs a lookup, not a guess, and it is already
    // being reported as an inconsistent record.
    if (cluster.namedArtists.length != 1) continue;
    final missing = cluster.tracks
        .where((t) => isPlaceholderName(t.albumArtist))
        .toList();
    if (missing.isEmpty) continue;
    needsAlbumArtist.add(cluster);
    for (final track in missing) {
      flag(LibraryIssue.missingAlbumArtist, track);
    }
  }

  for (final track in all) {
    if (isPlaceholderName(track.artist)) {
      flag(LibraryIssue.placeholderArtist, track);
    }
    if (isPlaceholderName(track.album)) {
      flag(LibraryIssue.placeholderAlbum, track);
    }
    if (titleNeedsWork(track)) {
      flag(LibraryIssue.filenameTitle, track);
    }
    if (track.artworkPath == null) {
      flag(LibraryIssue.noArtwork, track);
    }
    if (track.year == null || track.year! <= 0) {
      flag(LibraryIssue.noYear, track);
    }
    if (track.genre == null || track.genre!.trim().isEmpty) {
      flag(LibraryIssue.noGenre, track);
    }
    // A song alone in its record loses nothing by having no number; a record
    // where they are all missing plays in alphabetical order, which is the
    // actual complaint. So the fault belongs to songs with company.
    final cluster = clusterOf[track.id];
    if (track.trackNumber == null &&
        cluster != null &&
        cluster.tracks.length > 1) {
      flag(LibraryIssue.noTrackNumber, track);
    }
  }

  final buckets = <HealthBucket>[
    for (final issue in LibraryIssue.values)
      if ((found[issue] ?? const []).isNotEmpty)
        HealthBucket(
          issue: issue,
          tracks: found[issue]!,
          albums: switch (issue) {
            LibraryIssue.splitAlbum => splitAlbums,
            LibraryIssue.missingAlbumArtist => needsAlbumArtist,
            _ => const [],
          },
        ),
  ]..sort((a, b) {
      // Severity first, and only then size. Multiplying the two was the
      // obvious alternative and it inverts exactly the case this is meant to
      // get right: three thousand songs with no genre would outrank the one
      // record showing up twice, which is the thing a person can actually see.
      final bySeverity = b.issue.weight.compareTo(a.issue.weight);
      if (bySeverity != 0) return bySeverity;
      return b.count.compareTo(a.count);
    });

  return LibraryHealth(
    buckets: buckets,
    clusters: clusters,
    trackCount: all.length,
    issuesByTrack: issuesByTrack,
  );
}

// --------------------------------------------------------------- placeholders

/// The words taggers write when they have nothing to say.
///
/// Matched against the whole trimmed value rather than searched for inside it,
/// so a band called Unknown Mortal Orchestra is left alone.
const _placeholderNames = <String>{
  'unknown',
  'unknown artist',
  'unknown album',
  'unknown title',
  'unknown album artist',
  'no artist',
  'no album',
  'artist',
  'album',
  'title',
  'untitled',
  'untitled album',
  'untitled artist',
  'none',
  'n/a',
  'na',
  'null',
  'nil',
  'misc',
  'miscellaneous',
  'other',
  'unsorted',
  'new folder',
  '-',
  '--',
  '?',
  // The scene's abbreviation for a compilation, and — like the words below —
  // never a fact about the song in front of you. Whether a *record* is really a
  // compilation is a question about the record, answered by
  // [AlbumCluster.looksLikeCompilation]; the performing artist of one track is
  // never literally "Various Artists", so in that field it is always a shrug.
  'va',
  'various',
  'various artists',
};

/// True when this value tells you nothing about the music.
bool isPlaceholderName(String? value) {
  if (value == null) return true;
  final trimmed = value.trim().toLowerCase();
  if (trimmed.isEmpty) return true;
  // `<unknown>` and `[unknown]` are both common; the brackets are the tagger's
  // punctuation, not part of a name.
  final bare = trimmed.replaceAll(RegExp(r'^[\[<({]+|[\]>)}]+$'), '').trim();
  return _placeholderNames.contains(bare);
}

// ------------------------------------------------------------------- titles

/// A container extension that survived into the title field.
final _extension =
    RegExp(r'\.(mp3|m4a|mp4|aac|flac|wav|wma|ogg|opus|aiff?)$', caseSensitive: false);

/// `Track 05`, `audio_1234`, `untitled 3` — a word that means "a song" and a
/// number that means "the fifth one".
final _genericAndNumber = RegExp(
  r'^(track|audio|song|title|untitled|recording|new recording|file|pista|'
  r'unknown|sound)[\s._#-]*\d+$',
  caseSensitive: false,
);

/// A leading index the title should never have been carrying.
///
/// The separator has to be explicit — an underscore, a dash, or a full stop
/// followed by a space. A bare space is deliberately not enough, because
/// `99 Problems` and `50 Ways to Leave Your Lover` are titles and there is no
/// way to tell them from `05 Some Song` by shape alone. Requiring the separator
/// costs the odd `05 Some Song`, which is the cheaper mistake: a song wrongly
/// left alone can still be fixed by hand, where a song wrongly renamed by a
/// bulk run is somebody's library quietly damaged.
final _leadingIndex = RegExp(r'^\d{1,3}(?:_|\s*[-–—]\s*|\.\s+)(.+)$');

/// True when a title is really a filename, an index, or a shrug.
bool titleNeedsWork(Track track) =>
    isPlaceholderName(track.title) ||
    looksLikeFilename(track.title, trackNumber: track.trackNumber);

/// The shape test on its own, without the placeholder words.
///
/// Every rule here is a claim that no real song is named this way, and the ones
/// that could not make that claim honestly were left out. In particular a bare
/// number is *not* enough: `1901`, `99`, `7` and `2112` are all real records,
/// so a number is only condemned when it is padded like an index (`01`), when
/// it is longer than any year (a timestamp), or when it repeats the file's own
/// track number — which is a filename talking, not a title.
bool looksLikeFilename(String title, {int? trackNumber}) {
  final value = title.trim();
  if (value.isEmpty) return false;

  if (_extension.hasMatch(value)) return true;

  // Underscores are what a filesystem uses where a title would use a space, so
  // a title with underscores and no spaces at all was never typed by a person.
  // A title containing both is left alone: those exist on purpose.
  if (value.contains('_') && !value.contains(' ')) return true;

  if (RegExp(r'^\d+$').hasMatch(value)) {
    if (value.length >= 5) return true;
    if (value.startsWith('0')) return true;
    final number = int.tryParse(value);
    return number != null && trackNumber != null && number == trackNumber;
  }

  // `Untitled 3` is caught here, and Sigur Rós genuinely released songs by that
  // name. That is the accepted cost: a library where every track reads
  // `Untitled 1..12` is overwhelmingly a rip that lost its tags, and the
  // proposal it produces is shown before anything is applied.
  if (_genericAndNumber.hasMatch(value)) return true;

  final indexed = _leadingIndex.firstMatch(value);
  if (indexed != null) {
    final rest = indexed.group(1)!.trim();
    // `1-800-273-8255` is a title and `01 - So What` is a filename. What
    // separates them is what follows the separator: more digits mean the number
    // was the point.
    if (rest.isNotEmpty && !rest.startsWith(RegExp(r'\d'))) return true;
  }

  return false;
}

// ----------------------------------------------------------------- clustering

/// Gathers tracks into the records they are trying to be.
///
/// Three passes. First an exact grouping on the normalised artist and album,
/// which catches everything that differs only by case, punctuation or a
/// `(Deluxe Edition)` suffix. Then a merge of groups that are near-identical,
/// which is what catches an actual typo — `Frist Album` beside `First Album`.
/// Finally the untagged files are attached to a record when they sit in the
/// same folder as it, which is the only evidence available that a file with no
/// album tag belongs to the record whose other eleven songs surround it.
List<AlbumCluster> clusterAlbums(Iterable<Track> tracks) {
  final seeds = <String, List<Track>>{};
  final untagged = <Track>[];

  for (final track in tracks) {
    if (isPlaceholderName(track.album)) {
      untagged.add(track);
      continue;
    }
    // A placeholder artist is left out of the key rather than normalised into
    // it. Otherwise the four songs of a record whose artist tag went missing
    // sit under `unknown artist` and never meet the eight that kept theirs,
    // which is the exact split this is here to find.
    final artist = _artistOf(track);
    final key = _clusterKey(
      isPlaceholderName(artist) ? '' : artist,
      track.album,
    );
    seeds.putIfAbsent(key, () => []).add(track);
  }

  final keys = seeds.keys.toList();
  final parent = List<int>.generate(keys.length, (i) => i);
  final folders = [
    for (final key in keys)
      seeds[key]!
          .map(_directoryOf)
          .whereType<String>()
          .toSet(),
  ];

  int find(int i) {
    var root = i;
    while (parent[root] != root) {
      root = parent[root];
    }
    while (parent[i] != root) {
      final next = parent[i];
      parent[i] = root;
      i = next;
    }
    return root;
  }

  // Quadratic over distinct records, not over tracks. A personal library has
  // hundreds of records and thousands of songs, so this is a few tens of
  // thousands of short string comparisons — cheap enough that the alternative
  // (blocking on a shared prefix, and missing every typo in the first letter)
  // is not worth the loss of accuracy.
  for (var i = 0; i < keys.length; i++) {
    for (var j = i + 1; j < keys.length; j++) {
      if (find(i) == find(j)) continue;
      final left = keys[i].split(_keySeparator);
      final right = keys[j].split(_keySeparator);
      // An absent artist agrees with everybody. The album name is doing all the
      // work in that case, and it has to be a close match on its own — which is
      // why an unnamed `Greatest Hits` will attach itself to somebody's
      // `Greatest Hits` rather than sit alone. That is usually right and is
      // always only a proposal.
      final artistsAgree = left[0].isEmpty ||
          right[0].isEmpty ||
          _near(left[0], right[0]);
      // Named by different people and sitting in the same folder is what a
      // compilation with no album artist looks like from here — twelve songs by
      // twelve performers that are unmistakably one record. Requiring the
      // folder as well as the album name is what stops two unrelated
      // `Greatest Hits` from being taken for each other.
      if (!artistsAgree &&
          folders[i].intersection(folders[j]).isEmpty) {
        continue;
      }
      if (!_near(left[1], right[1], allowPrefix: true)) continue;
      parent[find(i)] = find(j);
    }
  }

  final merged = <int, List<Track>>{};
  for (var i = 0; i < keys.length; i++) {
    merged.putIfAbsent(find(i), () => []).addAll(seeds[keys[i]]!);
  }

  // Where a folder holds exactly one record and some files in it have no album
  // tag, those files are that record's. Requiring the folder to be unanimous is
  // what keeps a "downloads" directory holding forty unrelated songs from
  // swallowing whichever record happens to share it.
  final byDirectory = <String, Set<int>>{};
  for (final entry in merged.entries) {
    for (final track in entry.value) {
      final dir = _directoryOf(track);
      if (dir == null) continue;
      byDirectory.putIfAbsent(dir, () => {}).add(entry.key);
    }
  }
  final attached = <int, int>{};
  final claimed = <String>{};
  for (final track in untagged) {
    final dir = _directoryOf(track);
    if (dir == null) continue;
    final owners = byDirectory[dir];
    if (owners == null || owners.length != 1) continue;
    final owner = owners.single;
    merged[owner]!.add(track);
    claimed.add(track.id);
    attached[owner] = (attached[owner] ?? 0) + 1;
  }

  final clusters = <AlbumCluster>[
    for (final entry in merged.entries)
      _buildCluster(entry.value, attachedUntagged: attached[entry.key] ?? 0),
  ];

  // Everything still untagged is one bin. It is not a record and never claims
  // to be — [AlbumCluster.hasName] is false for it — but the batch runner needs
  // these tracks somewhere, and losing them silently would be worse than a bin.
  final leftovers =
      untagged.where((track) => !claimed.contains(track.id)).toList();
  if (leftovers.isNotEmpty) {
    clusters.add(AlbumCluster(
      key: 'unknown-album',
      album: '',
      artist: '',
      tracks: leftovers,
    ));
  }

  clusters.sort((a, b) => a.key.compareTo(b.key));
  return clusters;
}

AlbumCluster _buildCluster(List<Track> tracks, {required int attachedUntagged}) {
  final album = _mostCommon(tracks.map((t) => t.album)) ?? '';
  final artist = _mostCommon(tracks.map(_artistOf)) ?? '';
  return AlbumCluster(
    key: _clusterKey(artist, album),
    album: album,
    artist: artist,
    tracks: tracks,
    attachedUntagged: attachedUntagged,
  );
}

/// The album artist when there is one, falling back to the performer — the same
/// fallback [groupIntoArtists] uses, so a cluster's idea of who made a record
/// matches what the library will show.
String _artistOf(Track track) =>
    isPlaceholderName(track.albumArtist) ? track.artist : track.albumArtist;

String? _directoryOf(Track track) {
  final path = track.sourcePath;
  if (path == null || path.isEmpty) return null;
  return p.dirname(path).toLowerCase();
}

/// The spelling the most files agree on, ties broken by the fullest one.
///
/// Placeholders never win, however many files carry them: nine songs saying
/// "Unknown Artist" and three naming the band should be looked up as the band.
String? _mostCommon(Iterable<String> values) {
  final counts = <String, int>{};
  for (final value in values) {
    final trimmed = value.trim();
    if (isPlaceholderName(trimmed)) continue;
    counts[trimmed] = (counts[trimmed] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;

  var best = counts.keys.first;
  for (final entry in counts.entries) {
    final bestCount = counts[best]!;
    if (entry.value > bestCount) {
      best = entry.key;
    } else if (entry.value == bestCount) {
      // Deterministic, and biased towards the longer spelling: given `Beatles`
      // and `The Beatles` on six files each, the one with the article is the
      // one a search will do better with.
      final byLength = entry.key.length.compareTo(best.length);
      if (byLength > 0 || (byLength == 0 && entry.key.compareTo(best) < 0)) {
        best = entry.key;
      }
    }
  }
  return best;
}

/// Separates the two halves of a cluster key.
///
/// Normalisation leaves nothing but letters, digits and single spaces, so a
/// colon cannot occur inside either half and the key can be taken apart again
/// without ambiguity. Joining them with a plain space would have been shorter
/// and would have made `the band :: rain` indistinguishable from
/// `the :: band rain`.
const _keySeparator = ' :: ';

String _clusterKey(String artist, String album) =>
    '${_normalise(artist)}$_keySeparator${_normalise(album)}';

/// Strips everything that is punctuation, pressing or politeness.
///
/// `Abbey Road` and `abbey road!`, `Kid A` and `Kid A [Disc 1]` all come out
/// the same.
///
/// The leading article is deliberately *not* dropped here, only in [_near].
/// Dropping it at this stage looked tidier and quietly broke the case this is
/// all for: `The Band` becomes `band` while the typo `Teh Band` stays eight
/// characters long, so the two end up too far apart to recognise each other.
String _normalise(String value) {
  var result = value.trim().toLowerCase();
  result = result.replaceAll(
    RegExp(r'[\(\[][^\)\]]*\b(deluxe|remaster(ed)?|edition|version|reissue|'
        r'anniversary|expanded|bonus|disc|disk|cd)\b[^\)\]]*[\)\]]'),
    ' ',
  );
  result = result.replaceAll(RegExp(r'\b(disc|disk|cd)\s*\d+\b'), ' ');
  result = result.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
  return result.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _withoutArticle(String value) =>
    value.replaceFirst(RegExp(r'^(the|a|an) '), '');

/// Whether two normalised names are close enough to be the same thing.
///
/// The budget grows with length because a one-character difference means much
/// more in `war` than in `automatic for the people`. [allowPrefix] is granted to
/// album names only: `abbey road` inside `abbey road remastered 2009` is one
/// record, while `band` inside `bandits` is two very different groups.
///
/// Two things are never forgiven, however small the difference looks to an edit
/// distance. Names whose numbers differ are different things — `Record 1` and
/// `Record 2`, `Volume 3` and `Volume 4` — and so are names ending in different
/// roman numerals, which is `Led Zeppelin II` beside `Led Zeppelin III`. Both
/// are one character apart and neither is the same record, and merging them
/// would produce a proposal that renames one album to another.
bool _near(String a, String b, {bool allowPrefix = false}) {
  if (a == b) return true;
  if (a.isEmpty || b.isEmpty) return false;
  if (_numbersIn(a) != _numbersIn(b)) return false;
  if (_numeralTail(a) != _numeralTail(b)) return false;

  if (_close(a, b, allowPrefix: allowPrefix)) return true;

  // `Beatles` and `The Beatles` are one band, and only look like two before the
  // article comes off. Tried second so that a typo *in* the article — the whole
  // reason [_normalise] leaves it on — still has a full-length pair to compare.
  final bareA = _withoutArticle(a);
  final bareB = _withoutArticle(b);
  if (bareA == a && bareB == b) return false;
  return _close(bareA, bareB, allowPrefix: allowPrefix);
}

bool _close(String a, String b, {required bool allowPrefix}) {
  if (a == b) return true;
  if (a.isEmpty || b.isEmpty) return false;

  final longer = a.length >= b.length ? a : b;
  final shorter = a.length >= b.length ? b : a;
  if (allowPrefix && shorter.length >= 5 && longer.startsWith('$shorter ')) {
    return true;
  }

  final budget = longer.length < 6 ? 0 : (longer.length < 12 ? 1 : 2);
  if (budget == 0) return false;
  if (longer.length - shorter.length > budget) return false;
  return _editDistance(a, b) <= budget;
}

/// Every run of digits, in order. Two names carrying different numbers are two
/// different things, whatever the letters around them say.
String _numbersIn(String value) =>
    RegExp(r'\d+').allMatches(value).map((match) => match[0]!).join(',');

/// A trailing roman numeral, when the last word is one.
///
/// Words made entirely of `i`, `v`, `x` and their friends that are not numerals
/// at all — `mix`, `civil` — are treated as numerals here, which occasionally
/// declines to merge two spellings that should have merged. Failing to gather
/// is recoverable; gathering two different records is a rename.
String? _numeralTail(String value) {
  final last = value.split(' ').last;
  if (last.isEmpty) return null;
  return RegExp(r'^[ivxlcdm]+$').hasMatch(last) ? last : null;
}

/// Damerau-Levenshtein: edit distance that counts a swapped pair of letters as
/// one mistake rather than two.
///
/// Plain Levenshtein was the first version and it missed the commonest typo
/// there is. `First` and `Frist` are two substitutions apart by that measure,
/// which put them outside the budget for a name of that length — so the exact
/// case this clustering exists for, an album whose files disagree by one
/// transposed pair, went undetected.
int _editDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;

  final width = b.length + 1;
  var twoBack = List<int>.filled(width, 0);
  var previous = List<int>.generate(width, (i) => i);
  var current = List<int>.filled(width, 0);

  for (var i = 0; i < a.length; i++) {
    current[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      var best = math.min(
        math.min(previous[j + 1] + 1, current[j] + 1),
        previous[j] + cost,
      );
      if (i > 0 &&
          j > 0 &&
          a.codeUnitAt(i) == b.codeUnitAt(j - 1) &&
          a.codeUnitAt(i - 1) == b.codeUnitAt(j)) {
        best = math.min(best, twoBack[j - 1] + 1);
      }
      current[j + 1] = best;
    }
    final spare = twoBack;
    twoBack = previous;
    previous = current;
    current = spare;
  }
  return previous[b.length];
}
