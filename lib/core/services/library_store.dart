import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import '../models/artist_profile.dart';
import '../models/collections.dart';
import '../models/track.dart';
import '../search/search_matching.dart';

/// The in-memory view of whatever library this device holds.
///
/// Both roles use it: on the desktop it reflects the scanned music folder, on
/// the phone it reflects the synced mirror. Albums and artists are derived here
/// rather than stored, so there is exactly one source of truth — the track
/// table — and grouping can never drift out of date.
class LibraryStore extends ChangeNotifier {
  LibraryStore(this._db);

  final AppDatabase _db;

  /// Every row in the table, whether or not this device will show it.
  ///
  /// The sync, the storage budget and the download planner all work from this:
  /// they are about the library as a whole, and hiding a song from a list must
  /// never hide it from the machinery that fetches it.
  List<Track> _allTracks = const [];

  /// What this device is willing to *browse*. On the computer that is the same
  /// list; on the phone it is [_allTracks] with the hidden ones taken out.
  List<Track> _tracks = const [];
  List<Album> _albums = const [];
  List<Artist> _artists = const [];
  Map<String, ArtistProfile> _artistProfiles = const {};

  /// Where a like goes after it has been written down.
  ///
  /// Both roles set it and each does something different with it: the phone
  /// queues the like for the computer, and the computer moves the library
  /// version so that paired phones come and look. What they have in common is
  /// that neither belongs in a store whose job is to hold a library.
  ///
  /// A hook rather than two public methods, one per role, because every screen
  /// would then have to know which half of the app it was running in before it
  /// could fill in a heart. One call — [setLiked] — stores the like and starts
  /// whatever has to happen next.
  void Function(Track track, bool liked)? likeSink;

  /// Decides which songs this device keeps out of its own library listings.
  ///
  /// Null on the computer, which owns every file it knows about and has nothing
  /// to hide. On the phone it is supplied by `MobileController`, and it answers
  /// true for anything this device cannot currently play — see
  /// `TrackAvailability.isHidden` for why a streamable song is not one of them.
  ///
  /// A predicate handed *in* rather than a rule written here, because the
  /// answer depends on which computers happen to be awake, and a store whose
  /// job is to hold a library has no business knowing about the network. It
  /// also keeps the desktop's copy of this class exactly what it was: one null
  /// check, and every listing is the whole library again.
  bool Function(Track track)? _isHidden;

  /// Songs kept out of the browsing lists by a standing choice, not by a fact.
  ///
  /// The difference from [_isHidden] is what the "show music from libraries
  /// that are away" switch is allowed to do. That switch answers a question
  /// about *availability* — list the songs nothing can play right now — and it
  /// has no business overruling somebody who has said they do not want a whole
  /// library in their lists. So this rule survives it, and [_isHidden] does
  /// not.
  ///
  /// Null on the computer, like its neighbour, and for the same reason.
  bool Function(Track track)? _isExcluded;

  /// Whether hidden songs are currently being listed anyway.
  bool _showHidden = false;

  /// Replaces the visibility rules and re-derives every listing under them.
  ///
  /// Called whenever the answer could have moved: the setting is toggled, a
  /// computer is connected or lost, a device is paired, hidden or forgotten.
  /// Cheap enough to call freely — it is one pass over the library and the same
  /// grouping [reload] already does — and deliberately does *not* re-read the
  /// database, because nothing on disk has changed.
  void applyVisibility({
    bool Function(Track track)? isHidden,
    bool Function(Track track)? isExcluded,
    bool showHidden = false,
  }) {
    _isHidden = isHidden;
    _isExcluded = isExcluded;
    _showHidden = showHidden;
    _rederive();
    notifyListeners();
  }

  /// Whether anything is being kept out of the listings right now.
  bool get isFiltering => _isHidden != null && !_showHidden;

  /// True when hidden songs are being listed. What the "Show hidden tracks"
  /// switch reads back.
  bool get showsHidden => _showHidden;

  /// The songs this device is willing to show.
  List<Track> get tracks => _tracks;

  /// Every song the library knows about, hidden ones included.
  ///
  /// For the sync, the storage screen and anything else that has to reason
  /// about music this device does not hold. A screen that lists songs wants
  /// [tracks]; anything planning a transfer with a computer wants
  /// [syncableTracks].
  List<Track> get allTracks => _allTracks;

  /// Every song a paired computer could be asked for.
  ///
  /// The whole library minus what came from a plugin. Syncing is a
  /// conversation with a machine that holds files, and a plugin's catalogue is
  /// neither — a plan built over the unfiltered list would count a hundred
  /// streamed songs as "still to download", offer to fetch them from a laptop
  /// that has never heard of them, and then report a hundred failures.
  ///
  /// Held rather than filtered on demand for the reason [likedTracks] is: the
  /// sync screen selects it, and a getter composing a fresh list would compare
  /// unequal to its own previous answer on every notification.
  List<Track> get syncableTracks => _syncableTracks;
  List<Track> _syncableTracks = const [];

  /// How many songs are being kept out of the listings because nothing can
  /// play them right now.
  ///
  /// Zero on the computer and zero whenever the switch is on. Non-zero is what
  /// the phone's library says out loud rather than quietly dropping the rows —
  /// a library that is missing songs without saying so is indistinguishable
  /// from a sync that went wrong.
  ///
  /// It moves as computers wake and sleep, because what it counts is what
  /// cannot be played rather than what is not stored here.
  ///
  /// Counted during [_rederive] rather than as `_allTracks.length -
  /// _tracks.length`, which stopped being the same number the moment a second
  /// reason to keep a song back existed: that subtraction would fold songs from
  /// a hidden library into the figure behind "N songs in libraries that are
  /// away", and offer a switch that does not bring them back.
  int get hiddenCount => _awayCount;
  int _awayCount = 0;

  /// How many songs are being kept out of the listings because their library is
  /// hidden.
  ///
  /// The way back from this figure is to un-hide that library, which is why it
  /// is counted apart from [hiddenCount] rather than added to it.
  int get hiddenLibraryTrackCount => _excludedCount;
  int _excludedCount = 0;

  List<Album> get albums => _albums;
  List<Artist> get artists => _artists;

  /// Artist details, by the same key the groupings use. Read here rather than
  /// per screen so a profile that changed shows up everywhere at once.
  Map<String, ArtistProfile> get artistProfiles => _artistProfiles;

  ArtistProfile? artistProfile(String key) =>
      _artistProfiles[key.trim().toLowerCase()];

  bool get isEmpty => _tracks.isEmpty;

  /// How many songs the library holds, hidden ones included.
  ///
  /// Deliberately the whole library rather than what is on screen. It is what
  /// "In library" and "To sync" are counted from, and both of those are
  /// statements about the collection, not about the current filter.
  int get trackCount => _allTracks.length;

  /// How many distinct albums the library holds, hidden ones included — the
  /// same grouping [groupIntoAlbums] would produce, without building the
  /// albums themselves for a screen that only wants the count.
  int get albumCount => _allTracks.map((t) => t.albumKey).toSet().length;

  /// How many songs this device is showing. What a list's own heading counts.
  int get visibleCount => _tracks.length;

  /// Tracks whose audio is stored on this device.
  List<Track> get downloadedTracks =>
      _allTracks.where((t) => t.syncState == SyncState.downloaded).toList();

  /// How many songs this device is holding.
  ///
  /// Held rather than counted on demand. It is read inside the build of every
  /// row on any screen that names a song's source — through
  /// `MobileController.thisDeviceLibrary` — and a walk of the whole library per
  /// row, per rebuild, to produce one integer is the kind of cost that does not
  /// show up until somebody has ten thousand songs and a sync running.
  int get downloadedCount => _downloadedCount;
  int _downloadedCount = 0;

  /// Bytes of audio this device is holding.
  ///
  /// Counted from the size of the *local* file, not the computer's. Once a
  /// track can arrive converted the two differ by a factor of five, and adding
  /// up the wrong one would put a storage figure on screen that no amount of
  /// deleting could ever make true.
  int get storageUsedBytes => _allTracks
      .where((t) => t.syncState == SyncState.downloaded && t.localPath != null)
      .fold(0, (total, t) => total + t.heldSize);

  /// Newest first, by the time the file appeared in the library.
  List<Track> get recentlyAdded {
    final sorted = [..._tracks]..sort(compareTracksByDateAddedDesc);
    return sorted.take(40).toList();
  }

  /// The twenty newest albums, held rather than derived on demand.
  ///
  /// Cached because two things now *select* it — the desktop sidebar's rail and
  /// the phone's Home — and a getter that builds a fresh list on every call
  /// compares unequal to its own previous answer, which turns every selector
  /// watching it into an unconditional rebuild. The store notifies on every
  /// play, so that is a sidebar rebuilding once per song rather than once per
  /// library reload.
  List<Album> get recentlyAddedAlbums => _recentlyAddedAlbums;
  List<Album> _recentlyAddedAlbums = const [];

  /// Liked songs, most recently hearted first.
  ///
  /// Held rather than filtered on demand, for exactly the reason spelled out
  /// above [recentlyAddedAlbums] and rather more sharply: this one is destined
  /// for a shelf on Home and a screen of its own, both of which will `select`
  /// it. A getter returning `_tracks.where(...).toList()` compares unequal to
  /// its own previous answer every time it is called, so every notification —
  /// including one per song played — would rebuild both of them.
  ///
  /// Recomputed in [reload] and in [setLiked], which between them are the only
  /// two things that can change it.
  List<Track> get likedTracks => _likedTracks;
  List<Track> _likedTracks = const [];

  int get likedCount => _likedTracks.length;

  /// Every liked recording, by content hash.
  ///
  /// The index every heart on screen is answered from. A list of songs asks
  /// this question once per visible row and an album grid once per tile, so it
  /// has to be O(1) — the alternative, scanning [likedTracks] per row, is the
  /// whole library walked once per row on every notification, which is once per
  /// song played.
  ///
  /// Keyed by hash rather than by id because that is what a like *is*: the same
  /// recording filed twice under different names is one like, and both copies
  /// of it wear a filled heart.
  Set<String> _likedHashes = const {};

  /// Whether this exact audio is liked. What a row's heart reads.
  bool isLikedHash(String hash) => _likedHashes.contains(hash);

  /// Whether [trackId] is liked, without a database read.
  bool isLiked(String trackId) => trackById(trackId)?.liked ?? false;

  /// How much of [album] is liked.
  ///
  /// Computed from hashes rather than from the `Track` objects the album is
  /// holding, and that is not incidental. [setLiked] replaces entries in the
  /// track lists without regrouping — regrouping the whole library on every
  /// heart tap is exactly the cost this store goes out of its way to avoid — so
  /// the objects inside an [Album] are the ones it was grouped with and their
  /// like state goes stale the moment anything is hearted. Their hashes do not.
  LikeState albumLike(Album album) => likeStateOf(album.tracks);

  /// How much of an arbitrary run of songs is liked.
  LikeState likeStateOf(List<Track> tracks) {
    if (tracks.isEmpty) return LikeState.none;
    var liked = 0;
    for (final track in tracks) {
      if (_likedHashes.contains(track.hash)) liked++;
    }
    if (liked == 0) return LikeState.none;
    return liked == tracks.length ? LikeState.all : LikeState.some;
  }

  List<Track> get recentlyPlayed {
    final played = _tracks.where((t) => t.lastPlayed != null).toList()
      ..sort((a, b) => b.lastPlayed!.compareTo(a.lastPlayed!));
    return played.take(20).toList();
  }

  /// Re-reads the table and re-derives every grouping.
  void reload() {
    _allTracks = _db.allTracks()..sort(compareTracksByTitle);
    _artistProfiles = _db.allArtistProfiles();
    _rederive();
    notifyListeners();
  }

  /// [reload], with the table read done on a background isolate.
  ///
  /// The regrouping itself still runs here — [_isHidden] and [_isExcluded]
  /// are closures a caller handed in, over state (which computers are awake,
  /// which libraries are hidden) that has no meaning off this isolate, so
  /// there is nothing to send. What moves is the expensive, closure-free
  /// half: the join over the whole table and the artist-profile scan behind
  /// it. For [PluginCatalog], paging through a big library one page at a
  /// time, that is the half that would otherwise grow with every page and
  /// block a frame on its way past.
  Future<void> reloadAsync() async {
    final snapshot = await _db.loadLibrarySnapshot();
    _allTracks = snapshot.tracks..sort(compareTracksByTitle);
    _artistProfiles = snapshot.artistProfiles;
    _rederive();
    notifyListeners();
  }

  /// Rebuilds the visible list and everything grouped out of it.
  ///
  /// Split out of [reload] because the two halves change for different
  /// reasons. What is *in* the library moves when a sync runs; what is
  /// *showable* moves when a computer wakes up or a switch is flipped, and
  /// that must not cost a read of the whole table.
  ///
  /// [_tracks] is always a list of its own, never [_allTracks] itself, even
  /// when nothing is hidden. [registerPlay] edits both lists in place to keep
  /// the album groupings identity-stable, and one shared list would have it
  /// counting every play twice.
  void _rederive() {
    final hidden = _isHidden;
    final excluded = _isExcluded;

    // Rebuilt in one pass, counting as it goes, because the two reasons a song
    // can be kept back have to stay tellable apart afterwards — each has its
    // own way back and its own sentence in the interface.
    var away = 0;
    var tidiedAway = 0;
    final visible = <Track>[];
    for (final track in _allTracks) {
      // A liked song is never filtered out, for either reason.
      //
      // The rules are about what can be played this second and about which
      // shelves somebody wants to browse; a like is a statement that this song
      // is part of their collection, and none of the three may cancel the
      // others out. Liking a track from a friend's library and watching it
      // disappear when they shut their laptop — or when you tidied their
      // library out of Explore — would make the heart feel like it had not
      // saved anything, which is the fastest way to teach somebody never to
      // like remote music again.
      //
      // It stays listed and it stays honest: the row still draws dimmed when
      // it cannot play, still says which library holds it, and still explains
      // itself on a tap. What changes is only that it is *there* to say so.
      if (track.liked) {
        visible.add(track);
        continue;
      }
      if (excluded != null && excluded(track)) {
        tidiedAway++;
        continue;
      }
      if (hidden != null && !_showHidden && hidden(track)) {
        away++;
        continue;
      }
      visible.add(track);
    }

    _tracks = visible;
    _awayCount = away;
    _excludedCount = tidiedAway;
    _syncableTracks = _allTracks.where((t) => !t.isPluginTrack).toList();
    _downloadedCount =
        _allTracks.where((t) => t.syncState == SyncState.downloaded).length;
    _albums = groupIntoAlbums(_tracks);
    _artists = groupIntoArtists(_tracks, profiles: _artistProfiles);
    _recentlyAddedAlbums = ([..._albums]
          ..sort((a, b) => b.dateAdded.compareTo(a.dateAdded)))
        .take(20)
        .toList();
    _rebuildLiked();
  }

  /// Puts the liked list back in the order the likes were made.
  ///
  /// Most recently hearted first, which is the order every other music app
  /// uses and the only one anybody can predict. Two rows can share a hash — the
  /// same audio filed twice under different names — and both appear, because
  /// the like is about the recording rather than about either copy of it.
  void _rebuildLiked() {
    // Over the whole library, not the visible half. A hidden song can be liked
    // — from the player, or before its computer went to sleep — and an index
    // built from what happens to be on screen would draw its heart hollow the
    // moment it came back into range.
    _likedHashes = {
      for (final track in _allTracks)
        if (track.liked) track.hash,
    };
    _likedTracks = _tracks.where((t) => t.liked).toList()
      ..sort((a, b) {
        final byRecency = b.likedAt!.compareTo(a.likedAt!);
        // Two likes can land in the same millisecond — a whole library
        // arriving from the computer in one sync does exactly that. `sort` is
        // not stable, so without a tie-break those songs would swap places
        // every time the library was reloaded.
        return byRecency != 0 ? byRecency : compareTracksByTitle(a, b);
      });
  }

  /// Looks a song up by id, hidden or not.
  ///
  /// Over the whole library deliberately. The queue, the player and the "why
  /// can't I play this" sheet all resolve tracks through here, and every one of
  /// them can be holding a song the listings are currently keeping back —
  /// answering null for those would make a visible row's own menu unable to
  /// find it.
  Track? trackById(String id) {
    for (final track in _allTracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  Album? albumByKey(String key) {
    for (final album in _albums) {
      if (album.key == key) return album;
    }
    return null;
  }

  Artist? artistByKey(String key) {
    for (final artist in _artists) {
      if (artist.key == key) return artist;
    }
    return null;
  }

  /// Local, offline search across titles, artists and albums.
  ///
  /// ## Every word, anywhere, rather than the whole phrase in one field
  ///
  /// This used to ask whether the title, the artist or the album *contained the
  /// query as one unbroken string*, and both halves of that were too strict.
  ///
  /// The phrase half quietly threw away most of what a plugin had just been
  /// asked for. Search "nine vicious type beat" and YouTube Music answers with
  /// twenty uploads it considers matches; three of them happen to carry those
  /// four words with nothing in between, and the rest are "nine vicious
  /// **sample** type beat", "nine vicious **+ patrick +** emotions type beat"
  /// and so on. Every one of those was filed in the table and then dropped on
  /// the way to the screen — so the service ranked twenty results and the app
  /// re-judged them with a stricter rule and showed three. The section did not
  /// look filtered, it looked empty, and the natural conclusion was that the
  /// service had nothing.
  ///
  /// The per-field half fails a different way: "kanye graduation" is a
  /// perfectly ordinary thing to type and no single field ever contains it,
  /// because the artist is in one and the record is in another.
  ///
  /// So a query is split into words, and a song matches when *all* of them
  /// appear somewhere across its title, artist and album. That is what
  /// somebody typing several words means — narrow it with each one — and it is
  /// only ever more permissive than what it replaces: a one-word query behaves
  /// exactly as before, and a phrase that did match still does.
  ///
  /// Ranking is still the library's own order, which for a search that just ran
  /// puts the newly filed rows where the service put them.
  ///
  /// ## Every name a song has, not only the one printed on the row
  ///
  /// The haystack is built from `searchableNamesFor`, which is the canonical
  /// title, the credits, and every romanization, translation and alias known
  /// for them — see `lib/core/search/search_matching.dart`. Before that it was
  /// `'${t.title} ${t.artist} ${t.album}'`, and the consequence was quiet and
  /// bad: somebody typing *Oyasumi ga Kowai* or *I'm Afraid to Sleep* was told
  /// おやすみがこわい did not exist, while it sat in their library with the
  /// heart already filled in.
  ///
  /// This is strictly more permissive than what it replaces — the three fields
  /// are still in the set, so every query that matched before matches now —
  /// which is what makes it safe to change under the desktop's Search screen
  /// and the library detail page without touching either of them. The
  /// normalization also folds accents, so *Beyonce* now finds *Beyoncé*.
  ///
  /// It remains this store's own single-library search. The federated one that
  /// spans plugins and paired computers is `SearchCoordinator`, and this is one
  /// of the sources it reads rather than something it replaced: the desktop has
  /// exactly one library, and a phone's Explore has several.
  SearchResults search(String query) {
    final parsed = SearchQuery(query);
    if (parsed.isEmpty) return const SearchResults.empty();
    final terms = parsed.terms;

    // One haystack per candidate rather than one per field, so a query can
    // spread its words across all of them — "kanye graduation" is one of them
    // and one of the other, and no single field ever contains it. The spaces
    // between are what stop a word from matching across a join: "…Nine" and
    // "Vicious…" must not add up to "ninevicious".
    bool matchesAll(String haystack) {
      for (final term in terms) {
        if (!haystack.contains(term)) return false;
      }
      return true;
    }

    bool matches(String raw) => matchesAll(normalizeForMatching(raw));

    final matched =
        _tracks.where((t) => matchesAll(searchableNamesFor(t).join(' ')));

    // Uncapped, and the caps that were here are worth saying goodbye to
    // properly. Songs stopped at sixty, uploads at forty and each of the other
    // two at twenty-four, on the reasoning that a phone screen cannot show more
    // than that before somebody stops reading.
    //
    // That reasoning describes a *page* and was applied as a *limit*, which are
    // not the same thing and fail in opposite directions. The results below are
    // drawn by `SliverList.builder`, which builds only the rows on screen — so
    // the ceiling never saved any of the work it was defending against. What it
    // did do was decide, on the reader's behalf, that the answer was over. And
    // the search that most needs this app is the one hunting for something the
    // catalogue does not have, where the wanted result is very often not in the
    // first sixty.
    //
    // What is left is a cheap walk of the table and a list of references to
    // rows that already exist. The expensive half — how much a plugin was
    // willing to say — is paged rather than truncated now; see
    // `PluginCatalog.searchMore`.
    //
    // Songs and uploads are still separated, which is the half of the old
    // arrangement that was doing real work: one popular song can carry thirty
    // covers of itself, and mixing them into the releases buries the record
    // under them.
    final tracks = matched.where((t) => !t.isVideo).toList();
    final videos = matched.where((t) => t.isVideo).toList();
    // A record is its name and who made it, joined for the same reason a song's
    // three fields are: "kanye graduation" is one of them and one of the other.
    //
    // An unnamed group is excluded here specifically — not from `_albums`
    // itself, which the Albums grid still shows it in — because a search
    // result offering to open "the album" of a single with no album is a tap
    // that lands on a page holding the exact song already sitting in the
    // results above it.
    final albums = _albums
        .where((a) => !a.isUnnamed && matches('${a.name} ${a.artist}'))
        .toList();
    final artists = _artists.where((a) => matches(a.name)).toList();

    return SearchResults(
      tracks: tracks,
      videos: videos,
      albums: albums,
      artists: artists,
    );
  }

  /// Likes or unlikes a song, and starts telling the computer about it.
  ///
  /// Written to the overlay first and sent second, in that order and never the
  /// other way round. The heart has to be true the instant it is tapped —
  /// including on a phone with no computer in sight — and a like that reached
  /// the network but not the disk would vanish on the next launch of the app
  /// that made it.
  ///
  /// Does nothing at all when the answer is already what was asked for, so a
  /// screen that calls this on every rebuild cannot fill the outbox with
  /// repetitions of a fact the computer already has.
  void setLiked(String trackId, bool liked) {
    final current = trackById(trackId);
    if (current == null) return;
    if (current.liked == liked) return;

    final at = DateTime.now();
    _db.setLiked(current.hash, liked, at: liked ? at : null);

    // Every row with the same audio, not only the one that was tapped. The
    // like is keyed by hash, so a second copy of the song filed elsewhere in
    // the library is already liked in the database — leaving the in-memory
    // list disagreeing would show one of them hollow until the next reload.
    //
    // Both lists, because they hold different objects since the visible one
    // became a copy. A hidden song can be hearted from the player, and a
    // library that only updated what was on screen would forget it the moment
    // the filter was lifted.
    Track relike(Track track) => track.copyWith(
          likedAt: liked ? at : null,
          clearLiked: !liked,
        );
    for (var i = 0; i < _allTracks.length; i++) {
      if (_allTracks[i].hash == current.hash) _allTracks[i] = relike(_allTracks[i]);
    }
    for (var i = 0; i < _tracks.length; i++) {
      if (_tracks[i].hash == current.hash) _tracks[i] = relike(_tracks[i]);
    }

    if (_changesVisibility(current)) {
      // Liking something out of reach is what puts it *into* the list, and
      // unliking it is what takes it out again — patching the rows in place
      // would leave the library one heart-tap out of date until something else
      // happened to re-derive it.
      _rederive();
    } else {
      _rebuildLiked();
    }

    likeSink?.call(relike(current), liked);
    notifyListeners();
  }

  /// Whether changing this track's like would change whether it is listed.
  ///
  /// True only for the songs the visibility rule would otherwise hide, since
  /// those are the only ones whose presence depends on the heart — see
  /// [_rederive]. Asked before re-deriving rather than re-deriving always,
  /// because grouping the whole library into albums and artists on every tap of
  /// a heart would rebuild every list in the app for a change that, almost
  /// always, moves nothing.
  bool _changesVisibility(Track track) {
    if (!isFiltering) return false;
    return _isHidden?.call(track) ?? false;
  }

  /// Flips a like. What a heart button actually does.
  void toggleLiked(String trackId) =>
      setLiked(trackId, !(trackById(trackId)?.liked ?? false));

  /// Likes or unlikes every song on an album at once.
  ///
  /// An album has no like of its own to store — the database, the wire and
  /// "Liked songs" are all about recordings — so liking one is liking its
  /// songs, and this is the single call that does it. Written to disk first and
  /// published afterwards, exactly as [setLiked] is, because the heart has to
  /// be true under the finger before anything is sent anywhere.
  ///
  /// Only the songs that would actually change are touched. That is what makes
  /// [LikeState.some] safe to press: a half-liked album fills in the rest
  /// without disturbing the likes already there, and nothing arrives at the
  /// outbox describing a fact the computer already holds.
  ///
  /// One notification for the whole album rather than one per song, so a
  /// twelve-track record does not rebuild every list in the app twelve times.
  void setAlbumLiked(String albumKey, bool liked) {
    final at = DateTime.now();

    // By hash, because that is the unit a like is stored in. Two rows of the
    // same recording inside one album — a library that has the song twice —
    // are one like and must not be written twice.
    final changing = <String>{};
    for (final track in _allTracks) {
      if (track.albumKey != albumKey) continue;
      if (track.liked == liked) continue;
      changing.add(track.hash);
    }
    if (changing.isEmpty) return;

    for (final hash in changing) {
      _db.setLiked(hash, liked, at: liked ? at : null);
    }

    Track apply(Track track) => changing.contains(track.hash)
        ? track.copyWith(likedAt: liked ? at : null, clearLiked: !liked)
        : track;

    // Every row carrying one of those hashes, including copies filed under a
    // different album — the same reasoning as [setLiked], and both lists for
    // the same reason it edits both.
    final published = <String, Track>{};
    for (var i = 0; i < _allTracks.length; i++) {
      _allTracks[i] = apply(_allTracks[i]);
      if (changing.contains(_allTracks[i].hash)) {
        published.putIfAbsent(_allTracks[i].hash, () => _allTracks[i]);
      }
    }
    for (var i = 0; i < _tracks.length; i++) {
      _tracks[i] = apply(_tracks[i]);
    }

    // One re-derive for the whole record if any of its songs were out of
    // reach, rather than one per song — which is the same economy the rest of
    // this method is written for.
    if (published.values.any(_changesVisibility)) {
      _rederive();
    } else {
      _rebuildLiked();
    }

    final sink = likeSink;
    if (sink != null) {
      for (final track in published.values) {
        sink(track, liked);
      }
    }
    notifyListeners();
  }

  /// Flips an album's like, filling in a partly-liked one rather than clearing
  /// it. What the heart on an album tile does.
  void toggleAlbumLiked(Album album) =>
      setAlbumLiked(album.key, albumLike(album).nextLiked);

  /// Puts [edit]'s answer over this store's copies of [trackId], in place.
  ///
  /// The shape every listening-history method below is built on, and the whole
  /// reason none of them is a `reload()`. Re-reading the table would hand
  /// [tracks] a brand new list and regroup the albums, the artists and the
  /// facets out of it — so every screen holding a cached search result or a
  /// genre list would rebuild, for a change that moves one integer on one row.
  /// These writes happen once a song, which is the most frequent write this app
  /// makes; they have to cost nothing.
  ///
  /// Both lists are patched because [_tracks] is a list of its own even when
  /// nothing is hidden — see [_rederive] — and the song being played can be one
  /// the listings are currently keeping back.
  ///
  /// Returns the patched track, or null when the library has never heard of it.
  /// That happens honestly: the player can be holding a plugin song that was
  /// filed and then dropped by a refresh, and the row update has already been
  /// made either way.
  Track? _editInPlace(String trackId, Track Function(Track track) edit) {
    Track? patched;
    final all = _allTracks.indexWhere((t) => t.id == trackId);
    if (all != -1) _allTracks[all] = patched = edit(_allTracks[all]);
    final visible = _tracks.indexWhere((t) => t.id == trackId);
    if (visible != -1) _tracks[visible] = patched = edit(_tracks[visible]);
    return patched;
  }

  /// Republishes the liked list when the song just edited is on it.
  ///
  /// [_likedTracks] holds the very objects [_editInPlace] has just replaced, so
  /// a liked song played or skipped now would otherwise go on showing the
  /// figures it had before until something else reloaded the library. Only the
  /// liked list is rebuilt, never the groupings: the albums and artists are
  /// identity-stable on purpose and nothing here changes who is on them.
  void _publish(Track patched) {
    if (patched.liked) _rebuildLiked();
    notifyListeners();
  }

  /// Records a play so the home screen can show "Recently played".
  void registerPlay(String trackId) {
    final at = DateTime.now();
    _db.markPlayed(trackId, at);

    final patched = _editInPlace(
      trackId,
      (track) =>
          track.copyWith(lastPlayed: at, playCount: track.playCount + 1),
    );
    if (patched == null) return;
    _publish(patched);
  }

  /// Records that a song was left almost as soon as it started.
  ///
  /// A count rather than a judgement. Nothing here decides what a skip *means*
  /// — whether it was the wrong song, the wrong moment or a phone in a pocket —
  /// and nothing here decides how long a song has to run before it stops being
  /// one. That threshold belongs to the thing watching the audio, which is
  /// `PlayerController`; this only writes down what it was told.
  void registerSkip(String trackId) {
    _db.markSkipped(trackId);

    final patched = _editInPlace(
      trackId,
      (track) => track.copyWith(skipCount: track.skipCount + 1),
    );
    if (patched == null) return;
    _publish(patched);
  }

  /// Records that a song was heard to the end, and forgets where it was left.
  ///
  /// The two go together and neither is optional. A song that finished has
  /// nowhere left to resume to, and a resume point that outlived its song would
  /// drop somebody three minutes in the next time they pressed play on it — the
  /// one thing a resume point exists to prevent.
  void registerCompletion(String trackId) {
    _db.markCompleted(trackId);

    final patched = _editInPlace(
      trackId,
      (track) => track.copyWith(
        completedCount: track.completedCount + 1,
        clearLastPosition: true,
      ),
    );
    if (patched == null) return;
    _publish(patched);
  }

  /// Remembers where a song was abandoned, for the ones left in the middle.
  ///
  /// Written when the queue moves off a song rather than as it plays. A
  /// position stream ticks several times a second and this both writes to the
  /// database and notifies every listener in the app; doing it per tick would
  /// be a library-wide rebuild five times a second for the whole length of
  /// every song.
  void registerResumePoint(String trackId, Duration position) {
    _db.markPosition(trackId, position);

    final patched = _editInPlace(
      trackId,
      (track) => track.copyWith(lastPosition: position),
    );
    if (patched == null) return;
    _publish(patched);
  }
}

class SearchResults {
  const SearchResults({
    required this.tracks,
    required this.albums,
    required this.artists,
    this.videos = const [],
  });

  const SearchResults.empty()
      : tracks = const [],
        videos = const [],
        albums = const [],
        artists = const [];

  final List<Track> tracks;

  /// Matches a source published as video uploads rather than as catalogue
  /// releases. See [Track.isVideo].
  ///
  /// A separate list rather than a flag to filter on, because the screen draws
  /// them as a separate section and every caller that does not care can simply
  /// ignore this one — which is what every caller predating it does.
  final List<Track> videos;

  final List<Album> albums;
  final List<Artist> artists;

  bool get isEmpty =>
      tracks.isEmpty && videos.isEmpty && albums.isEmpty && artists.isEmpty;
  int get total =>
      tracks.length + videos.length + albums.length + artists.length;
}
