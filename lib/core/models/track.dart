import 'package:path/path.dart' as p;

import '../audio/audio_quality.dart';
import 'alternate_names.dart';

/// Where a track's audio currently lives from this device's point of view.
enum SyncState {
  /// Known from the desktop library but not stored on this device.
  remote,

  /// Transfer in progress.
  downloading,

  /// Audio is stored locally and verified — playable offline.
  downloaded,

  /// The last transfer attempt failed; retryable.
  failed;

  static SyncState fromName(String? value) => switch (value) {
        'downloading' => SyncState.downloading,
        'downloaded' => SyncState.downloaded,
        'failed' => SyncState.failed,
        _ => SyncState.remote,
      };
}

/// A single audio file.
///
/// The same model is used on both sides of the wire. The desktop populates
/// [sourcePath]; the phone populates [localPath] once the file is downloaded.
/// [hash] is the identity that survives renames and is what synchronisation
/// compares.
class Track {
  const Track({
    required this.id,
    required this.hash,
    required this.title,
    required this.artist,
    required this.albumArtist,
    required this.album,
    required this.duration,
    required this.format,
    required this.fileSize,
    required this.dateAdded,
    required this.lastModified,
    this.trackNumber,
    this.discNumber,
    this.year,
    this.genre,
    this.sourcePath,
    this.localPath,
    this.artworkPath,
    this.originDeviceId,
    this.syncState = SyncState.remote,
    this.lastPlayed,
    this.playCount = 0,
    this.skipCount = 0,
    this.completedCount = 0,
    this.lastPosition,
    this.spec = AudioSpec.unknown,
    this.localSpec,
    this.localProfile,
    this.localSize,
    this.likedAt,
    this.mediaId,
    this.albumId,
    this.artistMediaId,
    this.sourceUrl,
    this.explicit = false,
    this.isVideo = false,
    this.canSeedRadio = false,
    this.alternates = AlternateNames.empty,
  });

  /// Stable identifier. Survives file renames because the scanner re-uses the
  /// id of an existing row with the same [hash].
  final String id;

  /// SHA-256 of the audio file's bytes.
  final String hash;

  final String title;
  final String artist;
  final String albumArtist;
  final String album;
  final int? trackNumber;
  final int? discNumber;

  /// Release year. Stored as a plain integer rather than a date: every
  /// container disagrees about how to write a full date, and no part of this
  /// app has ever wanted the month.
  final int? year;

  /// A single genre. Tags allow a list; a library browser that shows five
  /// overlapping words per song is worse than one that shows the first.
  final String? genre;

  final Duration duration;

  /// Lowercase extension without the dot, e.g. `mp3`.
  final String format;
  final int fileSize;

  /// Absolute path inside the watched music folder (desktop only).
  final String? sourcePath;

  /// Absolute path of the downloaded copy (mobile only).
  final String? localPath;

  /// Absolute path of the cached artwork image, if any.
  final String? artworkPath;

  /// Which registered device holds this track's audio, from this device's point
  /// of view.
  ///
  /// Null on the computer, which owns its files outright, and null on a phone
  /// row that predates multi-device pairing until the next sync stamps it.
  ///
  /// It is the id of a [PairedDevice] rather than an address, because addresses
  /// change every time a router hands out a new lease and this has to survive
  /// that — it is the answer to "whose music is this", not "where do I fetch
  /// it". Where to fetch it from is looked up against the device registry at
  /// the moment somebody presses play.
  ///
  /// This is what makes a phone paired with two computers coherent: without it,
  /// a library refresh from one of them would read every song belonging to the
  /// *other* as a track that had been deleted, and offer to free the space.
  final String? originDeviceId;

  final DateTime dateAdded;
  final DateTime lastModified;
  final SyncState syncState;
  final DateTime? lastPlayed;
  final int playCount;

  /// How many times this song was left before it had really started.
  ///
  /// Counted by the player when the queue moves on from a track that had run
  /// less than a fifth of its length — see `PlayerController`, which is the
  /// only thing that writes it and the only place the threshold is decided.
  ///
  /// Like [playCount] and [lastPlayed] and unlike [likedAt], this is a fact
  /// about a *device* rather than about the song. Somebody who skips a record
  /// past on a phone in the street is not saying anything about the same record
  /// on the computer they play it through at home, and the two counts have no
  /// business being reconciled into one. So it stays here and never crosses the
  /// wire — see [toWireJson], which lists what does.
  final int skipCount;

  /// How many times this song was heard through to the end.
  ///
  /// The other half of [skipCount], and deliberately not `playCount - skipCount`:
  /// most listening is neither, and a figure that pretended otherwise would
  /// count every song somebody wandered away from halfway as a finished play.
  ///
  /// Device-local for the same reason [skipCount] is, and absent from
  /// [toWireJson] for the same reason.
  final int completedCount;

  /// Where this song was left, when it was left part-way through.
  ///
  /// Null is the ordinary answer and it means something specific: nobody has
  /// abandoned this song mid-way. A song that was skipped near its start has
  /// nothing worth resuming, and one that was heard to the end has nowhere to
  /// resume *to* — so `LibraryStore.registerCompletion` clears this as it
  /// counts, rather than leaving a stale offset that would drop somebody back
  /// three minutes into a song they already finished.
  ///
  /// Device-local for the same reason [skipCount] is: a position is a fact
  /// about where one pair of ears got to, not about the recording.
  final Duration? lastPosition;

  /// What the audio stream actually is — codec, sample rate, bit depth,
  /// bitrate — read from the file's own headers at scan time.
  ///
  /// Travels with the track over the wire so the phone can show the same
  /// truthful numbers as the computer without re-reading files it may not have
  /// downloaded yet.
  final AudioSpec spec;

  /// What the copy *on this device* actually is, when that differs from
  /// [spec].
  ///
  /// The computer can hold a 24-bit FLAC while the phone holds 192 kbps AAC of
  /// the same song. Both are true, and neither should be described using the
  /// other's numbers — a phone claiming "Lossless" over a file it converted
  /// would be the one lie this app has gone out of its way not to tell. Null
  /// when the device holds the source unchanged, or holds nothing at all.
  final AudioSpec? localSpec;

  /// Id of the [SyncProfile] that produced the local copy.
  ///
  /// Kept so that changing the quality setting can find everything downloaded
  /// under the old one, instead of leaving a library quietly half at each.
  final String? localProfile;

  /// Size in bytes of the local copy, which is not [fileSize] once a track has
  /// been converted on the way over.
  final int? localSize;

  /// When somebody said they liked this song, or null if nobody has.
  ///
  /// Read off the `track_likes` overlay by the join in `_selectTracks`, never
  /// out of the `tracks` row, so it survives everything a scan does. Nothing
  /// writes it back through this object: [copyWith] can carry it, but the way
  /// to change a like is `LibraryStore.setLiked`, which is what stores it and
  /// tells the computer.
  ///
  /// Unlike [playCount] and [lastPlayed] this is not a fact about a device. The
  /// same song is liked on the phone and on the computer, because it is a fact
  /// about the *song* — which is why it travels over the wire and they do not.
  ///
  /// A moment rather than a flag, and carried on the model rather than left in
  /// the database, because "Liked songs" is ordered by it and the two halves of
  /// the app have to agree on that order. A bare `liked` boolean would have
  /// been smaller and would have left a freshly synced phone listing fifty
  /// hearts in whatever order the library happened to arrive in — every one of
  /// them stamped with the minute the sync ran.
  final DateTime? likedAt;

  /// The plugin's own name for this item, when a plugin is where it came from.
  ///
  /// Stored as the SDK's canonical `swayve://<pluginId>/<value>` form, which is
  /// the one shape that round-trips exactly for any value a provider might mint
  /// — see `SwayveMediaId.uri`. Null for every song that came off a disk or off
  /// a paired computer, which is nearly all of them.
  ///
  /// It is here rather than folded into [id] because the two answer different
  /// questions. [id] is what this device files the row under; this is what the
  /// plugin has to be handed back to resolve playback, fetch artwork or look up
  /// lyrics. They happen to be spelled the same today — see
  /// `plugin_track_mapper.dart` — and a future plugin that needs its own id
  /// space must not have to fight that coincidence.
  ///
  /// Deliberately absent from [toWireJson]: plugin music is not the computer's
  /// to serve, and a phone that sent it would be advertising a library the
  /// desktop cannot open.
  final String? mediaId;

  /// The release this song belongs to, as the source that published it names
  /// it.
  ///
  /// The fix for a problem [albumKey] cannot solve on its own. That key is the
  /// album artist and the title run together, which is the best a scanner can
  /// do for files on a disk — but a service names its releases, and a name is
  /// strictly better than a guess in both directions: two different records
  /// called *Greatest Hits* stop being one, and a record with a guest on two
  /// songs stops becoming three, because the songs no longer disagree about
  /// who the album artist is.
  ///
  /// Null for everything off a disk or a paired computer, which is nearly all
  /// of them, and null for a plugin song seen in a search — a search result
  /// names the album it came from but not always identifiably. It is filled in
  /// when somebody opens the release and the plugin is asked for it properly.
  ///
  /// Deliberately absent from [toWireJson], for the same reason [mediaId] is.
  final String? albumId;

  /// The primary credited artist's own id, as the source names it, in the
  /// SDK's canonical `swayve://<pluginId>/<value>` form.
  ///
  /// Read off the first `SwayveArtistRef` a plugin track carries — see
  /// `plugin_track_mapper.dart` — which is null exactly when the provider
  /// gave a name with no id to browse (`SwayveArtistRef.id`), and always null
  /// for everything off a disk or off a paired computer. It exists so a
  /// screen showing an artist can ask that artist's own plugin for something
  /// only the plugin knows — their public activity, for one — without this
  /// app ever having to resolve a name back to an id itself: [Artist.key] is
  /// a normalised *name*, and two different services' users can share one.
  ///
  /// Deliberately absent from [toWireJson], for the same reason [mediaId] is.
  final String? artistMediaId;

  /// Where a person can view this song on the service that published it —
  /// its page on soundcloud.com, its watch page on music.youtube.com. Not a
  /// playable address; see `PlayerController.ResolvedSource` for that. Null
  /// for everything off a disk or a paired computer, and for a plugin that
  /// does not say.
  ///
  /// Deliberately absent from [toWireJson], for the same reason [mediaId] is:
  /// it is only ever learned by the device that asked the plugin itself, and
  /// nothing about it is the paired computer's to serve.
  final String? sourceUrl;

  /// Whether the source marks this recording as explicit.
  ///
  /// A fact about the recording, not a judgement about it and not a filter.
  /// Services publish clean and explicit versions of the same song as two
  /// separate items with two different ids, and they are genuinely two
  /// recordings — so both are listed, and this is what lets a row say which is
  /// which. Without it they are two rows with identical text and nothing to
  /// choose between them, which reads as a bug in the app rather than as a
  /// choice offered by the service.
  ///
  /// False for everything off a disk: nothing in a file's tags says this
  /// reliably, and defaulting to false claims nothing rather than claiming the
  /// music is clean.
  final bool explicit;

  /// Whether the source published this as a video upload rather than as a
  /// recording from its music catalogue.
  ///
  /// The distinction is the service's own, not this app's, and it is worth
  /// keeping because it is worth *showing*. A service's catalogue holds
  /// licensed releases, with an album and a sleeve behind every row; its
  /// uploads hold the remix, the demo, the live rip and the unreleased track,
  /// very often as the only copy anywhere. Mixed into one list the second
  /// buries the first under nine covers of it; dropped altogether it tells
  /// somebody a song they can hear right now does not exist. So both are kept
  /// and this is what lets a screen draw them apart.
  ///
  /// False for everything off a disk or a paired computer, and false for any
  /// source that does not draw the distinction. It is the absence of a claim
  /// rather than an assertion that a file is not a video — nothing has ever
  /// asked a song in a music folder.
  final bool isVideo;

  /// Whether a station can be started from *this* song.
  ///
  /// A fact about the row rather than about its source, which is the whole
  /// reason it is stored per track instead of being asked of a plugin once.
  /// A service that generates a station out of its own licensed catalogue has
  /// nothing to build one from for a track somebody uploaded, and may simply
  /// have too few neighbours for an obscure recording — so the same source
  /// answers yes for one row and no for the next, and the affordance has to
  /// be able to disable itself per row rather than offer a menu item that
  /// fails when tapped.
  ///
  /// False for everything off a disk or a paired computer, and false for any
  /// source that has not said otherwise. That is the honest reading in both
  /// directions: a file in a music folder has no recommender behind it, and a
  /// source that never mentioned radio has not promised one.
  final bool canSeedRadio;

  /// The other names this song goes by — romanized, translated, and whatever
  /// aliases the source published. See [AlternateNames], which is where the
  /// whole argument for keeping them beside the canonical title rather than
  /// instead of it lives.
  ///
  /// Never null and defaulting to [AlternateNames.empty], which is a `const`
  /// singleton rather than a per-row object: an English-titled library — most
  /// of them — carries one instance for the whole thing and every caller can
  /// reach `.aliases` without a null check.
  ///
  /// Nothing here is ever shown in place of [title], [artist] or [album]
  /// without somebody having asked for it. `displayTitle` and its two
  /// neighbours in `lib/core/localization/title_display.dart` are the only
  /// things that choose; search reads both without asking anybody's
  /// preference, because a person typing the English of a Japanese title is
  /// still looking for that song.
  final AlternateNames alternates;

  /// Whether somebody has said they like this song. What a heart draws itself
  /// from.
  bool get liked => likedAt != null;

  /// Whether this song came from a plugin rather than from a disk or a paired
  /// computer.
  bool get isPluginTrack => mediaId != null;

  /// Which plugin holds it, or null when no plugin does.
  ///
  /// Read off [originDeviceId], which carries `plugin:<id>` for these rows —
  /// the same field that names a paired computer for everything else, because
  /// it is the same question: whose music is this.
  String? get pluginId {
    final origin = originDeviceId;
    if (origin == null || !origin.startsWith(pluginOriginPrefix)) return null;
    return origin.substring(pluginOriginPrefix.length);
  }

  /// What an [originDeviceId] belonging to a plugin starts with.
  ///
  /// A prefix rather than a separate column, because "which library holds this"
  /// already has a home and a plugin is a library. Reverse-DNS plugin ids
  /// contain no colon, so the prefix can never be ambiguous, and a paired
  /// device id is a UUID, which cannot start with one either.
  static const pluginOriginPrefix = 'plugin:';

  /// The [originDeviceId] a track from [pluginId] carries.
  static String originForPlugin(String pluginId) =>
      '$pluginOriginPrefix$pluginId';

  /// The spec that describes what this device would play — the local copy if
  /// there is one, otherwise the source.
  AudioSpec get heldSpec => localSpec ?? spec;

  /// Bytes this track occupies on this device. Zero when nothing is stored.
  int get heldSize {
    if (syncState != SyncState.downloaded) return 0;
    return localSize ?? fileSize;
  }

  /// True when the local copy came out of an encoder rather than off the wire
  /// unchanged.
  ///
  /// Compares the two descriptions rather than trusting [localProfile]. A file
  /// downloaded under a converting profile that declined to touch it — an MP3
  /// under "Balanced" — has a profile recorded and was not converted, and
  /// claiming otherwise would put "converted to fit this device" under a song
  /// that is byte-for-byte what the computer holds.
  bool get wasConverted {
    final local = localSpec;
    if (local == null || localProfile == null) return false;
    return local != spec;
  }

  /// Key used to group tracks into albums. Album names alone collide, so the
  /// album artist is part of the key.
  /// The release this song groups under.
  ///
  /// [albumId] when the source named one, and the artist-and-title key
  /// otherwise. Both spellings live in the same value space on purpose: every
  /// screen that groups, looks up or likes an album holds one of these strings
  /// and must not have to know which kind it is holding.
  ///
  /// The identified form wins because it is the only one that can be right.
  /// Deriving a release from its songs' credits is the best a scanner can do
  /// for a folder of files, and it is strictly worse than being told: it merges
  /// two different records that share a name, and it splits one record whose
  /// songs credit different guests. A service knows the answer, so when it says
  /// so, that is what is used.
  String get albumKey {
    final id = albumId;
    if (id != null) return albumKeyForId(id);
    // A plugin track that names no release has nothing to group by — and
    // unlike a local scan's "Unknown Album", where the same missing-album
    // placeholder really does mean "whatever this device holds with no album
    // tag" for a bounded, known set of files, a plugin track arrives one
    // search result at a time into a table that keeps every track any query
    // has ever surfaced. The artist-and-title key would fold every such
    // track from that artist — every video upload, every un-albumed single,
    // from every search anybody has ever run — into one key, so opening any
    // one of them would open a shelf of unrelated songs rather than the one
    // that was tapped. Each gets a key of its own instead.
    if (isPluginTrack && album.trim().isEmpty) return albumKeyForTrack(this.id);
    return albumKeyFor(albumArtist, album);
  }

  static String albumKeyFor(String albumArtist, String album) =>
      '${albumArtist.trim().toLowerCase()} ${album.trim().toLowerCase()}';

  /// The grouping key for a plugin track that named no release at all.
  ///
  /// Unique to [trackId] rather than shared with anything, so a track with
  /// nothing to group by never merges with another track that also has
  /// nothing to group by. See [albumKey].
  static String albumKeyForTrack(String trackId) => '$soloAlbumKeyPrefix$trackId';

  /// What an [albumKey] built from [albumKeyForTrack] starts with.
  static const soloAlbumKeyPrefix = 'single:';

  /// The grouping key for a release the source identified by [albumId].
  ///
  /// Prefixed so it can never collide with an artist-and-title key. A release
  /// id is opaque and a title is arbitrary, so without one a service whose
  /// album ids happen to look like `"artist title"` would silently merge two
  /// unrelated records.
  static String albumKeyForId(String albumId) => '$albumKeyIdPrefix$albumId';

  /// What an [albumKey] built from an [albumId] starts with.
  static const albumKeyIdPrefix = 'album:';

  /// Key used to group tracks into artists: [albumArtist], falling back to
  /// [artist] for the tracks that don't carry one. Matches [groupIntoArtists],
  /// which is what actually builds the artist this key is meant to find.
  String get artistKey =>
      (albumArtist.trim().isEmpty ? artist : albumArtist).trim().toLowerCase();

  /// True when this device can play the track without any network.
  bool get isPlayableOffline =>
      syncState == SyncState.downloaded && (localPath ?? sourcePath) != null;

  /// The file this device should play, preferring the local copy.
  String? get playablePath => localPath ?? sourcePath;

  Track copyWith({
    String? id,
    String? hash,
    String? title,
    String? artist,
    String? albumArtist,
    String? album,
    int? trackNumber,
    int? discNumber,
    int? year,
    String? genre,
    Duration? duration,
    String? format,
    int? fileSize,
    String? sourcePath,
    String? localPath,
    String? artworkPath,
    String? originDeviceId,
    DateTime? dateAdded,
    DateTime? lastModified,
    SyncState? syncState,
    DateTime? lastPlayed,
    int? playCount,
    int? skipCount,
    int? completedCount,
    Duration? lastPosition,
    AudioSpec? spec,
    AudioSpec? localSpec,
    String? localProfile,
    int? localSize,
    DateTime? likedAt,
    String? mediaId,
    String? albumId,
    String? artistMediaId,
    String? sourceUrl,
    bool? explicit,
    bool? isVideo,
    bool? canSeedRadio,
    AlternateNames? alternates,
    bool clearLocalPath = false,
    bool clearArtworkPath = false,
    bool clearLocalSpec = false,
    bool clearLiked = false,
    bool clearLastPosition = false,
  }) {
    return Track(
      id: id ?? this.id,
      hash: hash ?? this.hash,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      albumArtist: albumArtist ?? this.albumArtist,
      album: album ?? this.album,
      trackNumber: trackNumber ?? this.trackNumber,
      discNumber: discNumber ?? this.discNumber,
      year: year ?? this.year,
      genre: genre ?? this.genre,
      duration: duration ?? this.duration,
      format: format ?? this.format,
      fileSize: fileSize ?? this.fileSize,
      sourcePath: sourcePath ?? this.sourcePath,
      localPath: clearLocalPath ? null : (localPath ?? this.localPath),
      artworkPath: clearArtworkPath ? null : (artworkPath ?? this.artworkPath),
      originDeviceId: originDeviceId ?? this.originDeviceId,
      dateAdded: dateAdded ?? this.dateAdded,
      lastModified: lastModified ?? this.lastModified,
      syncState: syncState ?? this.syncState,
      lastPlayed: lastPlayed ?? this.lastPlayed,
      playCount: playCount ?? this.playCount,
      skipCount: skipCount ?? this.skipCount,
      completedCount: completedCount ?? this.completedCount,
      // Finishing a song has to be expressible as "there is nowhere left to
      // resume", and a null argument here already means "leave it alone" — the
      // same problem [clearLiked] solves the same way, one field down.
      lastPosition:
          clearLastPosition ? null : (lastPosition ?? this.lastPosition),
      spec: spec ?? this.spec,
      localSpec: clearLocalSpec ? null : (localSpec ?? this.localSpec),
      localProfile: clearLocalSpec ? null : (localProfile ?? this.localProfile),
      localSize: clearLocalSpec ? null : (localSize ?? this.localSize),
      albumId: albumId ?? this.albumId,
      artistMediaId: artistMediaId ?? this.artistMediaId,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      explicit: explicit ?? this.explicit,
      isVideo: isVideo ?? this.isVideo,
      canSeedRadio: canSeedRadio ?? this.canSeedRadio,
      // No `clearAlternates` beside the four flags below, and deliberately.
      // Emptying this set is not something any screen offers and not something
      // any sync does: names accumulate, and the way to correct a wrong one is
      // to hand over a better one, which merging already does. A door that
      // exists only to throw away work a background pass spent quota on is a
      // door worth not fitting.
      alternates: alternates ?? this.alternates,
      // Unliking has to be expressible, and a null argument here already means
      // "leave it alone" — the same problem [TrackEdit.copyWith] solves the
      // same way.
      likedAt: clearLiked ? null : (likedAt ?? this.likedAt),
      mediaId: mediaId ?? this.mediaId,
    );
  }

  /// Wire format sent from the desktop to paired phones.
  ///
  /// Device-local fields (paths, sync state, play counts, and the skip,
  /// completion and resume figures beside them) are deliberately omitted: they
  /// mean different things on each device.
  Map<String, Object?> toWireJson({required bool hasArtwork}) => {
        'id': id,
        'hash': hash,
        'title': title,
        'artist': artist,
        'albumArtist': albumArtist,
        'album': album,
        'trackNumber': trackNumber,
        'discNumber': discNumber,
        'year': year,
        'genre': genre,
        'durationMs': duration.inMilliseconds,
        'format': format,
        'fileSize': fileSize,
        'hasArtwork': hasArtwork,
        'dateAdded': dateAdded.millisecondsSinceEpoch,
        'lastModified': lastModified.millisecondsSinceEpoch,
        // Added after the first release. Older phones ignore the key, and a
        // newer phone talking to an older computer simply sees it missing and
        // shows nothing rather than guessing — so neither side needs a
        // protocol bump.
        'spec': spec.toJson(),
        // The one piece of user-authored state that is *not* device-local, so
        // the one that belongs here. The computer owns the library and
        // therefore owns the answer; a phone that hearts a song sends it back
        // over `ApiRoutes.trackLike` and hears it again on the next refresh.
        //
        // Sent as the moment rather than as a flag so that the phone's liked
        // list comes out in the same order as the computer's. Null for the
        // vast majority of a library, which costs four characters a track.
        'likedAt': likedAt?.millisecondsSinceEpoch,
        // Here for the same reason [likedAt] is, and it is the same reason
        // stated one field over: this is a fact about the *song*, not about
        // this device. おやすみがこわい is called *I'm Afraid to Sleep* in
        // English on the computer and on the phone alike, so a translation
        // fetched once on the machine that has the network belongs to both —
        // where a play count or a resume position describes one pair of ears
        // and is left out.
        //
        // Sent as the sparse map rather than the encoded string so that a
        // reader can see what it is holding, and null for the empty set so
        // that a library of English-titled files — most of them — pays
        // nothing per track for a feature it never uses.
        'alternates': alternates.isEmpty ? null : alternates.toJson(),
      };

  /// Builds a track from the desktop's wire format. The result is [SyncState.remote]
  /// until the phone downloads the audio.
  static Track fromWireJson(Map<String, Object?> json) {
    return Track(
      id: json['id']! as String,
      hash: json['hash']! as String,
      // Title case, matching what the scanner writes on the computer these
      // arrive from (`_unknownArtist` in `desktop/scanner/metadata_extractor
      // .dart`) and what the vault names a folder. They used to be sentence
      // case here and title case there, which is a difference that survives
      // into the library: `albumKey` and `artistKey` both lower-case before
      // they compare, so the two spellings group together correctly and then
      // display as whichever row happened to be read first. One library, two
      // spellings of the same non-answer, appearing at random.
      //
      // These only fire for a field the wire omitted entirely — a current
      // server always sends all four — so this is a floor under an older or
      // partial peer rather than the usual path. The usual path is the
      // scanner's, and the honest fix for both is the one `plugin_track_mapper`
      // already makes: parse to empty and let `groupIntoArtists` drop the song
      // from the artist list rather than filing it under a person called
      // Unknown. That is a change to what the *scanner* writes and to the four
      // desktop features that key off the literal, which is more than Beta 1
      // should take on; aligning the spelling costs nothing and removes the
      // visible half of the problem.
      title: (json['title'] as String?) ?? 'Unknown Title',
      artist: (json['artist'] as String?) ?? 'Unknown Artist',
      albumArtist: (json['albumArtist'] as String?) ?? 'Unknown Artist',
      album: (json['album'] as String?) ?? 'Unknown Album',
      trackNumber: json['trackNumber'] as int?,
      discNumber: json['discNumber'] as int?,
      year: json['year'] as int?,
      genre: json['genre'] as String?,
      duration: Duration(milliseconds: (json['durationMs'] as int?) ?? 0),
      format: (json['format'] as String?) ?? 'mp3',
      fileSize: (json['fileSize'] as int?) ?? 0,
      dateAdded: DateTime.fromMillisecondsSinceEpoch(
        (json['dateAdded'] as int?) ?? 0,
      ),
      lastModified: DateTime.fromMillisecondsSinceEpoch(
        (json['lastModified'] as int?) ?? 0,
      ),
      // A computer too old to have the key says nothing at all about likes,
      // and this reads that silence as "not liked". Safe only because the
      // sync engine refuses to write likes back from a computer that old —
      // see `RemoteLibrary.keepsLikes`, which is where the difference between
      // "said no" and "said nothing" is actually kept.
      likedAt: switch (json['likedAt']) {
        final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
        _ => null,
      },
      // Absent from anything a computer built before schema 19, and that is
      // read as "no other names known" rather than as an error. There is no
      // `RemoteLibrary.keepsLikes` equivalent needed here and none wanted: a
      // silent peer costs a phone a romanization it can compute itself and a
      // translation it can fetch itself, where a silent peer on likes would
      // have cost somebody their hearts. Anything that is not a JSON object —
      // a null, a string, a list some future writer got wrong — reads the same
      // way, because a malformed name must never be able to stop a library
      // arriving.
      alternates: switch (json['alternates']) {
        final Map<String, Object?> names => AlternateNames.fromJson(names),
        _ => AlternateNames.empty,
      },
      spec: switch (json['spec']) {
        final Map<String, Object?> spec => AudioSpec.fromJson(spec),
        // An older computer that doesn't send it. The codec can still be
        // inferred from the container, which is honest about everything except
        // whether an `.m4a` is ALAC.
        _ => AudioSpec(
            codec: AudioCodec.fromExtension(
              (json['format'] as String?) ?? '',
            ),
          ),
      },
    );
  }

  /// True when the wire payload advertises embedded artwork.
  static bool wireHasArtwork(Map<String, Object?> json) =>
      json['hasArtwork'] == true;

  @override
  String toString() {
    // Taken defensively rather than sliced. Every hash this app mints is 64 hex
    // characters, so the eight are always there in practice — but `toString` is
    // what a failed `expect`, an assertion message and a crash report all reach
    // for, and one that throws turns a legible failure into a RangeError from
    // inside the reporter. A diagnostic must not be able to fail.
    final short = hash.length <= 8 ? hash : hash.substring(0, 8);
    return 'Track($title — $artist, $short)';
  }
}

/// Audio containers the app will import.
const supportedAudioExtensions = <String>{'mp3', 'm4a', 'aac', 'flac', 'wav'};

/// True when [path] looks like a music file this app can handle.
bool isSupportedAudioFile(String path) {
  final ext = p.extension(path).toLowerCase();
  if (ext.isEmpty) return false;
  return supportedAudioExtensions.contains(ext.substring(1));
}
