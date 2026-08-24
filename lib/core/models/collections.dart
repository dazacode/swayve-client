import 'artist_profile.dart';
import 'track.dart';

/// How much of a collection somebody has liked.
///
/// A like is a fact about a *song* — that is what the database keys, what the
/// wire carries and what "Liked songs" is a list of. An album has no like of
/// its own, so liking one means liking the songs on it, and this is what the
/// heart on an album has to be able to say.
///
/// [some] is the state that makes the control safe. Without it, an album where
/// four of twelve songs are liked would draw as unliked, and pressing the heart
/// twice — once to like, once to change your mind — would silently take away
/// four likes somebody had made one at a time. From [some] the heart fills in
/// the rest instead, so the only way to lose a like is to press a heart that is
/// already full, which is what pressing a full heart is supposed to do.
enum LikeState {
  /// Nothing in it is liked.
  none,

  /// Part of it is. Pressing likes the remainder rather than clearing it.
  some,

  /// All of it is. Pressing takes all of them back.
  all;

  /// What a press should ask for.
  bool get nextLiked => this != LikeState.all;

  /// Whether the collection counts as liked outright.
  bool get isComplete => this == LikeState.all;
}

/// What a group of tracks counts as, going purely by how many there are.
///
/// A scanner never learns whether a release was marketed as an EP or an
/// album — that is a business decision, not a fact in the tags — so this is
/// a convention rather than a lookup: short releases read as singles or EPs
/// on every streaming service, and this draws the same lines.
enum ReleaseType {
  single(label: 'Single'),
  ep(label: 'EP'),
  album(label: 'Album');

  const ReleaseType({required this.label});

  final String label;

  /// 1 to 3 tracks is a single, 4 to 6 is an EP, 7 and up is an album.
  static ReleaseType forTrackCount(int count) {
    if (count <= 3) return ReleaseType.single;
    if (count <= 6) return ReleaseType.ep;
    return ReleaseType.album;
  }
}

/// The words a scanner writes when a file names no album at all.
///
/// Kept narrow and local rather than pulled in from the health checker's
/// wider list: this is only ever comparing against what
/// `groupIntoAlbums` itself can produce, which is the literal fallback
/// string the extractor writes, or nothing.
bool _isUnnamedAlbum(String value) {
  final trimmed = value.trim().toLowerCase();
  return trimmed.isEmpty || trimmed == 'unknown album' || trimmed == 'unknown';
}

/// An album, derived from the track list rather than stored separately.
///
/// Grouping is computed on demand: a personal library is small enough that
/// re-deriving albums is cheaper than keeping a second table in sync.
class Album {
  Album({
    required this.key,
    required this.name,
    required this.artist,
    required this.tracks,
  });

  final String key;
  final String name;
  final String artist;
  final List<Track> tracks;

  /// True when [name] is a placeholder rather than something a tagger wrote.
  bool get isUnnamed => _isUnnamedAlbum(name);

  /// What to put on screen in place of [name].
  ///
  /// An untagged group is not really an album that happens to be called
  /// "Unknown Album" — [groupIntoAlbums] only ever puts tracks here because
  /// they share the same artist and the exact same missing-album
  /// placeholder, not because anybody meant them to be one record. There is
  /// no name worth guessing at for that, so the lead track's own title
  /// stands in for it instead — true for one track and still the least
  /// wrong answer for a handful of them, which is why this does not special-
  /// case a group of size one.
  String get displayName {
    if (!isUnnamed) return name;
    if (tracks.isEmpty) return name;
    return tracks.first.title;
  }

  /// Single, EP or album, purely by track count — or null when that count
  /// cannot be trusted. See [ReleaseType].
  ///
  /// The count-from-tracks convention [ReleaseType.forTrackCount] uses is
  /// sound for a scanned folder: every file that names a record is already
  /// in [tracks], so three files really does mean a three-song release.
  /// It is not sound for a plugin track grouped by [Track.albumKeyFor]'s
  /// title-and-artist string rather than a confirmed [Track.albumId] — that
  /// grouping exists because a search or browse result names an album
  /// without naming which release id it is, and [tracks] then holds only
  /// whatever this app has happened to ask that plugin about so far. A
  /// twelve-song record whose lead single somebody searched for would have
  /// exactly one track in that bucket, and reading a release type from that
  /// count would call the record a "Single" on evidence that only proves
  /// one song of it has been seen. Null here is what lets the UI show
  /// nothing rather than a specific, wrong answer.
  ///
  /// A plugin track carrying a confirmed [Track.albumId] — from opening the
  /// release directly, which asks the plugin for its whole track listing —
  /// is not this case: [key] then carries [Track.albumKeyIdPrefix], and the
  /// count is exactly as trustworthy as a local scan's. Nor is a plugin
  /// track that names no album at all: [Track.albumKey] gives that one a
  /// key of its own ([Track.albumKeyForTrack]) rather than folding it into
  /// a title-string bucket with anything else, so its count of one is not
  /// an undercount of some larger record — there is no record to undercount.
  ReleaseType? get releaseType {
    final incomplete = tracks.any(
          (t) => t.isPluginTrack && t.album.trim().isNotEmpty,
        ) &&
        !key.startsWith(Track.albumKeyIdPrefix);
    if (incomplete) return null;
    return ReleaseType.forTrackCount(tracks.length);
  }

  String? get artworkPath {
    for (final track in tracks) {
      if (track.artworkPath != null) return track.artworkPath;
    }
    return null;
  }

  Duration get duration =>
      tracks.fold(Duration.zero, (total, t) => total + t.duration);

  int get downloadedCount =>
      tracks.where((t) => t.syncState == SyncState.downloaded).length;

  bool get isFullyDownloaded =>
      tracks.isNotEmpty && downloadedCount == tracks.length;

  DateTime get dateAdded => tracks
      .map((t) => t.dateAdded)
      .reduce((a, b) => a.isAfter(b) ? a : b);
}

/// An artist, derived from the track list, plus whatever has been written
/// about them.
class Artist {
  Artist({
    required this.key,
    required this.taggedName,
    required this.tracks,
    this.profile,
  });

  /// Stable identity: the normalised name every song's tags agree on.
  ///
  /// Held rather than derived from [name], because [name] is what should
  /// appear on screen and a profile is allowed to correct it. Deriving the key
  /// from the corrected name would move the artist the moment they were
  /// renamed, and the profile keyed under the old name would come unstuck from
  /// the songs that produced it.
  final String key;

  /// What the songs' own tags call them.
  final String taggedName;

  final List<Track> tracks;

  /// The editable details, when someone has filled them in. Null for the
  /// overwhelming majority of a library, which is only ever songs.
  final ArtistProfile? profile;

  /// The name to put on screen: the corrected one when there is one.
  String get name {
    final corrected = profile?.name?.trim();
    return corrected == null || corrected.isEmpty ? taggedName : corrected;
  }

  /// True when the picture below is genuinely of the artist rather than a
  /// record sleeve standing in for one.
  bool get hasPhoto => profile?.hasImage ?? false;

  /// The picture to show. A real photograph wins; otherwise one of their
  /// covers, which is better than a blank circle and is what this showed
  /// before profiles existed.
  String? get artworkPath {
    final photo = profile?.imagePath;
    if (photo != null && photo.isNotEmpty) return photo;
    for (final track in tracks) {
      if (track.artworkPath != null) return track.artworkPath;
    }
    return null;
  }

  int get albumCount => tracks.map((t) => t.albumKey).toSet().length;

  int get downloadedCount =>
      tracks.where((t) => t.syncState == SyncState.downloaded).length;
}

/// Groups tracks into albums, ordered by disc then track number.
List<Album> groupIntoAlbums(List<Track> tracks) {
  final buckets = <String, List<Track>>{};
  for (final track in tracks) {
    buckets.putIfAbsent(track.albumKey, () => []).add(track);
  }

  final albums = buckets.entries.map((entry) {
    final items = entry.value..sort(compareTracksInAlbum);
    return Album(
      key: entry.key,
      name: items.first.album,
      artist: items.first.albumArtist,
      tracks: items,
    );
  }).toList();

  albums.sort((a, b) {
    final byArtist = a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
    if (byArtist != 0) return byArtist;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return albums;
}

/// Groups tracks by album artist, falling back to the track artist.
///
/// [profiles] is keyed the same way the groups are, so an artist with details
/// filled in carries them out of here without any caller having to look them
/// up a second time.
List<Artist> groupIntoArtists(
  List<Track> tracks, {
  Map<String, ArtistProfile> profiles = const {},
}) {
  final buckets = <String, List<Track>>{};
  final names = <String, String>{};
  for (final track in tracks) {
    final name = track.albumArtist.trim().isEmpty
        ? track.artist
        : track.albumArtist;
    // A song nothing credited belongs to no artist, and that is a different
    // statement from belonging to one whose name happens to be blank. Bucketed,
    // every uncredited song in the library lands in a single artist with an
    // empty name — a row with nothing written on it, a page whose headline is
    // blank, and a heading that sorts above the As because the empty string
    // does. There is no name worth guessing at here and, unlike an album, no
    // lead track to borrow one from: an album is a group of songs and can be
    // named after the first of them, but an artist is a person and the songs
    // are not evidence of who. So the song stays in the library, in its album,
    // in search, and simply has no artist page to open.
    if (name.trim().isEmpty) continue;
    final key = name.trim().toLowerCase();
    names[key] = name;
    buckets.putIfAbsent(key, () => []).add(track);
  }

  final artists = buckets.entries
      .map((e) => Artist(
            key: e.key,
            taggedName: names[e.key]!,
            tracks: e.value..sort(compareTracksByTitle),
            profile: profiles[e.key],
          ))
      .toList();
  artists.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return artists;
}

/// Album ordering: disc number, then track number, then title.
int compareTracksInAlbum(Track a, Track b) {
  final discA = a.discNumber ?? 1;
  final discB = b.discNumber ?? 1;
  if (discA != discB) return discA.compareTo(discB);

  final numA = a.trackNumber ?? 1 << 30;
  final numB = b.trackNumber ?? 1 << 30;
  if (numA != numB) return numA.compareTo(numB);

  return compareTracksByTitle(a, b);
}

int compareTracksByTitle(Track a, Track b) =>
    a.title.toLowerCase().compareTo(b.title.toLowerCase());

int compareTracksByDateAddedDesc(Track a, Track b) =>
    b.dateAdded.compareTo(a.dateAdded);
