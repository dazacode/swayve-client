/// Driving the MusicBrainz lookup across a whole bucket of broken tags.
///
/// ## Why this is not simply a loop
///
/// MusicBrainz asks for one request per second and blocks the addresses that
/// ignore it, so [MusicBrainzClient] serialises everything through a throttle.
/// That makes the number of *requests* the only number that matters here: a
/// track-at-a-time sweep of a 900-song library is a quarter of an hour of
/// sitting still, and the same library asked about by record is closer to two
/// minutes. Grouping is therefore not an optimisation on top of the runner —
/// it is the runner.
///
/// Everything reaches the network through the [MetadataService] it is handed,
/// and never through a client of its own. A second client would have a second
/// throttle, the two would interleave, and the pair would quietly break the
/// one obligation the app has to a service it is given for free.
///
/// ## What it will not do
///
/// It proposes. [run] makes requests and returns what it found; nothing is
/// written until somebody passes proposals back to [apply], which is the same
/// "see the match before it lands" contract the single-album editor has, kept
/// intact at forty times the scale. And a correction somebody typed by hand
/// always wins: see [apply] for how that is held, and what it costs.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/models/track_edit.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import 'library_health.dart';
import 'metadata_service.dart';
import '../../core/metadata/musicbrainz.dart';
import 'track_alignment.dart';

/// The gap every request waits behind.
///
/// A copy of the figure [MusicBrainzClient] enforces privately, kept here only
/// so an estimate can be given before a single request is made. It is a copy,
/// with the cost that goes with copies: if the client's spacing ever changes,
/// this becomes a lie of the most annoying kind — a progress bar that finishes
/// early or late. Exposing the client's own constant would be better and is
/// noted as such.
const kLookupGap = Duration(milliseconds: 1100);

/// One lookup, covering everything it can answer for.
///
/// An album unit is the whole point: twelve files, one question. A track unit
/// exists for the songs that have no record to belong to, where the only thing
/// worth asking about is the song itself.
class TaggingUnit {
  const TaggingUnit({
    required this.key,
    required this.tracks,
    required this.album,
    required this.artist,
    required this.isAlbum,
    required this.requestCount,
  });

  final String key;

  /// Playing order, because that is the order [MetadataService.applyRelease]
  /// pairs them to a release in.
  final List<Track> tracks;

  /// What to ask about. Empty artist means "ask by album alone", which the
  /// client already handles by dropping the term.
  final String album;
  final String artist;

  final bool isAlbum;

  /// How many requests answering this will take.
  final int requestCount;

  /// What to put on a progress line.
  String get label {
    if (!isAlbum) {
      final track = tracks.first;
      return '${track.title} — ${track.artist}';
    }
    return artist.isEmpty ? album : '$album — $artist';
  }
}

/// What a run is going to cost, worked out before any of it is spent.
class TaggingPlan {
  const TaggingPlan({
    required this.units,
    required this.skippedAlreadyLookedUp,
    required this.skippedUnsearchable,
    required this.fetchListings,
  });

  final List<TaggingUnit> units;

  /// Tracks left out because a lookup has already answered for them. This is
  /// the whole of "resumable": a run that died at album thirty does not spend
  /// half an hour asking the first twenty-nine again.
  final List<Track> skippedAlreadyLookedUp;

  /// Tracks with neither a usable album nor a usable title. There is nothing to
  /// search with, and sending `Unknown Artist` as a query wastes a second of a
  /// donated service to be told nothing.
  final List<Track> skippedUnsearchable;

  /// Whether each album's full track listing is fetched as part of the run.
  final bool fetchListings;

  int get albumUnits => units.where((u) => u.isAlbum).length;
  int get trackUnits => units.length - albumUnits;

  int get trackCount =>
      units.fold(0, (total, unit) => total + unit.tracks.length);

  int get requestCount =>
      units.fold(0, (total, unit) => total + unit.requestCount);

  /// How long the run itself will take, at one request per second.
  Duration get estimate => kLookupGap * requestCount;

  /// The cover fetches that follow, if every album proposal is accepted.
  ///
  /// Reported apart from [estimate] rather than folded into it, because how
  /// many of them happen depends on what somebody accepts, and a single number
  /// covering both would be a guess dressed as a forecast.
  Duration get artworkEstimate => kLookupGap * albumUnits;

  /// `about 4 min` — what goes next to the button.
  ///
  /// Rounded up and hedged on purpose. A run at one request per second is
  /// genuinely a long wait on a large library, and the failure everyone
  /// remembers is the bar that promised two minutes and took twenty.
  String get estimateLabel => 'about ${formatDurationLong(estimate)}';

  /// How many requests a track-at-a-time run would have taken, for the same
  /// tracks. What makes the grouping visible to whoever is about to wait.
  int get ungroupedRequestCount => trackCount;

  bool get isEmpty => units.isEmpty;
}

/// Where a run has got to.
class TaggingProgress {
  const TaggingProgress({
    required this.unitsDone,
    required this.unitsTotal,
    required this.tracksCovered,
    required this.requestsMade,
    required this.remaining,
    this.current,
  });

  final int unitsDone;
  final int unitsTotal;

  /// Songs the finished units account for, which is the number a person cares
  /// about — nobody counts in lookups.
  final int tracksCovered;

  final int requestsMade;

  /// Time left at one request per second.
  final Duration remaining;

  /// What is being asked about right now.
  final String? current;

  double get fraction => unitsTotal == 0 ? 1 : unitsDone / unitsTotal;
}

/// One field a proposal would change on one track.
typedef FieldChange = ({String field, String? from, String? to});

/// What a lookup found for one unit, and what accepting it would do.
///
/// Holds the candidates as well as the choice. The contract this inherits from
/// the single-album editor is that a person sees the matches before anything is
/// applied, and a proposal that carried only a winner would have quietly
/// dropped the other seven pressings somebody might have wanted instead.
class TaggingProposal {
  TaggingProposal({
    required this.unit,
    this.releases = const [],
    this.recordings = const [],
    this.listing,
    this.chosenRecording,
    this.failure,
    this.protectedTracks = const [],
  });

  final TaggingUnit unit;

  /// Every pressing MusicBrainz offered, best first.
  final List<ReleaseMatch> releases;

  /// Every recording it offered, for a track unit.
  final List<RecordingMatch> recordings;

  /// The full track listing of the chosen pressing, when it was fetched. This
  /// is what makes [changes] able to say which title lands on which file rather
  /// than only naming the record.
  final ReleaseMatch? listing;

  final RecordingMatch? chosenRecording;

  /// What went wrong, for the units that got no answer.
  final String? failure;

  /// Tracks in this unit carrying a hand-made correction. Named here so the
  /// screen can say so before anybody accepts, rather than only afterwards.
  final List<Track> protectedTracks;

  bool get hasMatch =>
      failure == null && (listing != null || chosenRecording != null);

  /// The pressing this would apply, if accepted.
  ReleaseMatch? get chosenRelease =>
      listing ?? (releases.isEmpty ? null : releases.first);

  /// Every field this would change, per track, against what the library shows
  /// today. Fields already correct are left out: a preview listing sixty rows
  /// of "Abbey Road → Abbey Road" hides the two that matter.
  Map<Track, List<FieldChange>> get changes {
    final result = <Track, List<FieldChange>>{};

    if (chosenRecording != null) {
      final track = unit.tracks.first;
      final match = chosenRecording!;
      result[track] = [
        ..._diff('title', track.title, match.title),
        if (match.artist.isNotEmpty) ..._diff('artist', track.artist, match.artist),
        if (match.album != null) ..._diff('album', track.album, match.album),
        if (match.year != null)
          ..._diff('year', track.year?.toString(), '${match.year}'),
      ];
      return result;
    }

    final release = listing;
    if (release == null) return result;

    // The same alignment the apply will use, called rather than mirrored.
    //
    // This used to be a private copy of the service's positional pairing, with
    // a comment observing that a copy will drift and take the preview's honesty
    // with it. It drifted the moment the service started matching on the
    // files' own durations, and a preview describing a different pairing from
    // the one about to be written is worse than no preview: it is a promise
    // about somebody's library that the next step does not keep.
    final ours = [...unit.tracks]..sort(_byPosition);
    final aligned = alignTracks(ours, release.tracks);
    final matchFor = {
      for (final pairing in aligned.pairings) pairing.track.id: pairing.match,
    };

    for (final track in ours) {
      // Null where the audio could not be matched to anything on the release,
      // which is exactly the case the apply leaves alone — so the preview shows
      // the album-level changes for it and no rename, which is what happens.
      final theirs = matchFor[track.id];
      result[track] = [
        ..._diff('album', track.album, release.title),
        ..._diff('albumArtist', track.albumArtist, release.artist),
        if (release.year != null)
          ..._diff('year', track.year?.toString(), '${release.year}'),
        if (theirs != null) ...[
          ..._diff('title', track.title, theirs.title),
          if (theirs.artist.isNotEmpty)
            ..._diff('artist', track.artist, theirs.artist),
          ..._diff(
              'trackNumber', track.trackNumber?.toString(), '${theirs.position}'),
        ],
      ];
    }
    return result;
  }

  /// How many tracks this would actually alter.
  int get changedTrackCount =>
      changes.values.where((fields) => fields.isNotEmpty).length;

  static List<FieldChange> _diff(String field, String? from, String? to) {
    if (to == null || to.isEmpty) return const [];
    if (from != null && from.trim() == to.trim()) return const [];
    return [(field: field, from: from, to: to)];
  }
}

/// How a run ended.
class TaggingRun {
  const TaggingRun({
    required this.proposals,
    required this.requestsMade,
    required this.elapsed,
    this.cancelled = false,
    this.stoppedOn,
  });

  final List<TaggingProposal> proposals;
  final int requestsMade;
  final Duration elapsed;

  /// True when somebody stopped it. The proposals gathered up to that point are
  /// still here and still valid — stopping a run is not the same as undoing it.
  final bool cancelled;

  /// Why the run gave up early, when it did.
  final String? stoppedOn;

  List<TaggingProposal> get matched =>
      proposals.where((p) => p.hasMatch).toList();

  List<TaggingProposal> get unmatched =>
      proposals.where((p) => !p.hasMatch).toList();
}

/// What an apply actually did.
typedef TaggingApplied = ({
  int albums,
  int tracks,
  int artworkFetched,
  int manualKept,
});

/// Runs the existing lookup across many records, one request at a time.
class TaggingRunner extends ChangeNotifier {
  TaggingRunner({
    required MetadataService metadata,
    required AppDatabase database,
    required LibraryStore library,
  })  : _metadata = metadata,
        _db = database,
        _library = library;

  final MetadataService _metadata;
  final AppDatabase _db;
  final LibraryStore _library;

  bool _running = false;
  bool _cancelled = false;
  TaggingProgress? _progress;

  bool get isRunning => _running;
  TaggingProgress? get progress => _progress;

  /// Stops the run after the request in flight. Nothing is rolled back, because
  /// nothing has been written: a run only ever gathers proposals.
  void cancel() {
    if (!_running) return;
    _cancelled = true;
    notifyListeners();
  }

  // ------------------------------------------------------------------ plan

  /// Works out what asking about [tracks] would cost, without asking anything.
  ///
  /// [expandToAlbums] gathers each selected track's whole record from the
  /// library before grouping. On by default, and it is the reason a bucket of
  /// "no year" tracks turns into a handful of album lookups instead of two
  /// hundred song ones. The cost is real and worth stating: accepting a
  /// proposal then corrects songs that were never in the bucket, because a
  /// release answers for the whole record or it answers for nothing. A caller
  /// who means strictly the selection passes false and pays per track.
  TaggingPlan planFor(
    Iterable<Track> tracks, {
    bool expandToAlbums = true,
    bool fetchListings = true,
    bool redoFinishedLookups = false,
  }) {
    final wanted = {for (final track in tracks) track.id};
    if (wanted.isEmpty) {
      return TaggingPlan(
        units: const [],
        skippedAlreadyLookedUp: const [],
        skippedUnsearchable: const [],
        fetchListings: fetchListings,
      );
    }

    // Plugin rows never enter the scope a cluster is built from. MusicBrainz
    // corrections are for scanned files, whose tags carry no authority — see
    // the doc on [MetadataService] for why a plugin row's fields are not
    // this app's to touch — and a streaming service's catalogue is neither
    // incomplete nor this app's to fix. The filter belongs here, at the
    // plan, rather than only at [apply]: a plan states a request count and a
    // track count somebody decides to wait on, and a plan that counted
    // plugin rows would be stating a cost for work [apply] would then
    // quietly not do, because [MetadataService] refuses to write them.
    final scope = (expandToAlbums ? _library.tracks : tracks)
        .where((track) => !track.isPluginTrack)
        .toList(growable: false);
    final clusters = clusterAlbums(scope)
        .where((cluster) => cluster.tracks.any((t) => wanted.contains(t.id)))
        .toList();

    final units = <TaggingUnit>[];
    final alreadyDone = <Track>[];
    final unsearchable = <Track>[];

    for (final cluster in clusters) {
      // Belt and braces: [scope] above already kept plugin rows out of every
      // cluster, so this can never actually drop anything — but a
      // [TaggingUnit] holding one is exactly the bug worth being unable to
      // reintroduce by accident later.
      final members = (expandToAlbums
              ? cluster.tracks
              : cluster.tracks.where((t) => wanted.contains(t.id)))
          .where((t) => !t.isPluginTrack)
          .toList();
      if (members.isEmpty) continue;

      final fresh = redoFinishedLookups
          ? members
          : members.where((t) => !_alreadyLookedUp(t)).toList();
      if (fresh.isEmpty) {
        alreadyDone.addAll(members);
        continue;
      }
      alreadyDone.addAll(members.where((t) => !fresh.contains(t)));

      if (cluster.hasName) {
        // The whole record goes into the unit, including the tracks a previous
        // run already answered for. A release is applied in playing order, so
        // handing over eight of twelve tracks would pair the eighth file with
        // the eighth song of a record it is not the eighth song of.
        final ordered = [...members]..sort(_byPosition);
        units.add(TaggingUnit(
          key: cluster.key,
          tracks: ordered,
          album: cluster.album,
          artist: cluster.artist,
          isAlbum: true,
          requestCount: fetchListings ? 2 : 1,
        ));
        continue;
      }

      // No record to ask about, so each song is asked about on its own — the
      // expensive shape, and the one grouping exists to avoid.
      for (final track in fresh) {
        if (isPlaceholderName(track.title) ||
            looksLikeFilename(track.title, trackNumber: track.trackNumber)) {
          // A query built from `01_track01` and `Unknown Artist` matches
          // everything and therefore nothing.
          unsearchable.add(track);
          continue;
        }
        units.add(TaggingUnit(
          key: 'track:${track.id}',
          tracks: [track],
          album: isPlaceholderName(track.album) ? '' : track.album,
          artist: isPlaceholderName(track.artist) ? '' : track.artist,
          isAlbum: false,
          requestCount: 1,
        ));
      }
    }

    // Biggest first. At one request per second a run may well be stopped part
    // way through, and the records with the most songs behind them are the ones
    // worth having answered by then.
    units.sort((a, b) {
      final bySize = b.tracks.length.compareTo(a.tracks.length);
      return bySize != 0 ? bySize : a.key.compareTo(b.key);
    });

    return TaggingPlan(
      units: units,
      skippedAlreadyLookedUp: alreadyDone,
      skippedUnsearchable: unsearchable,
      fetchListings: fetchListings,
    );
  }

  /// True when a lookup has already answered for this file.
  ///
  /// Only a lookup counts. A hand-made correction is not a reason to skip the
  /// track — its record may still be missing its year and its cover — it is a
  /// reason not to overwrite the fields somebody typed, which [apply] handles.
  bool _alreadyLookedUp(Track track) =>
      _db.editFor(track.hash)?.source == EditSource.musicBrainz;

  // ------------------------------------------------------------------- run

  /// Asks about every unit in [plan], one request at a time.
  ///
  /// Writes nothing. What comes back goes to [apply], or is thrown away.
  Future<TaggingRun> run(
    TaggingPlan plan, {
    void Function(TaggingProgress)? onProgress,
  }) async {
    if (_running) {
      return const TaggingRun(
        proposals: [],
        requestsMade: 0,
        elapsed: Duration.zero,
        stoppedOn: 'A lookup is already running.',
      );
    }

    _running = true;
    _cancelled = false;
    final started = DateTime.now();
    final proposals = <TaggingProposal>[];
    var requests = 0;
    var covered = 0;
    var consecutiveFailures = 0;
    String? stoppedOn;

    void report(int done, String? current) {
      final left = plan.requestCount - requests;
      _progress = TaggingProgress(
        unitsDone: done,
        unitsTotal: plan.units.length,
        tracksCovered: covered,
        requestsMade: requests,
        remaining: kLookupGap * (left < 0 ? 0 : left),
        current: current,
      );
      onProgress?.call(_progress!);
      notifyListeners();
    }

    try {
      for (var i = 0; i < plan.units.length; i++) {
        if (_cancelled) break;
        final unit = plan.units[i];
        report(i, unit.label);

        final proposal = unit.isAlbum
            ? await _askAboutAlbum(unit, fetchListing: plan.fetchListings)
            : await _askAboutTrack(unit);
        requests += unit.requestCount;
        covered += unit.tracks.length;
        proposals.add(proposal);

        // A dead network answers every question identically and instantly, and
        // burning through four hundred units to collect four hundred copies of
        // the same message helps nobody. Three in a row is the signal; a single
        // record MusicBrainz has never heard of is not.
        if (proposal.failure != null) {
          consecutiveFailures++;
          if (consecutiveFailures >= 3) {
            stoppedOn = proposal.failure;
            break;
          }
        } else {
          consecutiveFailures = 0;
        }
      }
    } finally {
      _running = false;
      report(proposals.length, null);
    }

    return TaggingRun(
      proposals: proposals,
      requestsMade: requests,
      elapsed: DateTime.now().difference(started),
      cancelled: _cancelled,
      stoppedOn: stoppedOn,
    );
  }

  Future<TaggingProposal> _askAboutAlbum(
    TaggingUnit unit, {
    required bool fetchListing,
  }) async {
    _metadata.clearError();
    final releases = await _metadata.search(_albumFor(unit));
    final searchError = _metadata.error;
    if (releases.isEmpty) {
      return TaggingProposal(
        unit: unit,
        failure: searchError ?? 'Nothing in MusicBrainz matches this record.',
        protectedTracks: _protectedIn(unit),
      );
    }

    if (!fetchListing || _cancelled) {
      return TaggingProposal(
        unit: unit,
        releases: releases,
        protectedTracks: _protectedIn(unit),
      );
    }

    // The second request per record, and the one that earns its second. Without
    // the listing a proposal can only say "this looks like Abbey Road", which
    // is not something anybody can sensibly accept for twelve files at once;
    // with it, every title is on screen beside the file it would land on.
    _metadata.clearError();
    final listing = await _metadata.preview(releases.first);
    return TaggingProposal(
      unit: unit,
      releases: releases,
      listing: listing,
      failure: listing == null ? _metadata.error : null,
      protectedTracks: _protectedIn(unit),
    );
  }

  Future<TaggingProposal> _askAboutTrack(TaggingUnit unit) async {
    _metadata.clearError();
    final track = unit.tracks.first;
    final recordings = await _metadata.searchTrack(track);
    if (recordings.isEmpty) {
      return TaggingProposal(
        unit: unit,
        failure: _metadata.error ?? 'Nothing in MusicBrainz matches this song.',
        protectedTracks: _protectedIn(unit),
      );
    }
    return TaggingProposal(
      unit: unit,
      recordings: recordings,
      chosenRecording: recordings.first,
      protectedTracks: _protectedIn(unit),
    );
  }

  List<Track> _protectedIn(TaggingUnit unit) => unit.tracks
      .where((t) => _db.editFor(t.hash)?.source == EditSource.manual)
      .toList();

  // ----------------------------------------------------------------- apply

  /// Writes the accepted proposals, and only those.
  ///
  /// ### How a hand-made correction survives this
  ///
  /// `track_edits` records one source per row, not one per field, so there is
  /// no way to write "this album came from MusicBrainz and this title was
  /// typed" as a single fact. Refusing to touch a hand-edited row at all was
  /// the simpler reading of "manual wins" and it is the wrong one: somebody who
  /// fixed one title would find that song left out of its own record, missing
  /// the year and the cover the other eleven just gained.
  ///
  /// So the fields are held rather than the row. What was typed by hand is read
  /// first, the lookup is applied over the top, and the typed fields are put
  /// back — leaving the row marked `manual`, which is true of it, since it
  /// still contains work somebody did themselves.
  ///
  /// The apply itself goes through [MetadataService.applyRelease] rather than
  /// writing edits here, because that is the path with the cover fetch on it
  /// and the cover fetch has to share the one throttle.
  Future<TaggingApplied> apply(
    Iterable<TaggingProposal> proposals, {
    bool includeArtwork = true,
  }) async {
    var albums = 0;
    var tracks = 0;
    var artwork = 0;
    var manualKept = 0;

    for (final proposal in proposals) {
      if (!proposal.hasMatch) continue;

      if (proposal.chosenRecording != null) {
        final track = proposal.unit.tracks.first;
        final manual = _manualSnapshot([track]);
        _metadata.applyRecording(
          track: track,
          match: proposal.chosenRecording!,
        );
        manualKept += _restoreManual(manual);
        tracks++;
        continue;
      }

      final release = proposal.chosenRelease;
      if (release == null) continue;

      final manual = _manualSnapshot(proposal.unit.tracks);
      final outcome = await _metadata.applyRelease(
        album: _albumFor(proposal.unit),
        release: release,
        includeArtwork: includeArtwork,
      );
      manualKept += _restoreManual(manual);

      if (outcome.tracksChanged > 0) {
        albums++;
        tracks += outcome.tracksChanged;
      }
      if (outcome.artworkChanged) artwork++;
    }

    return (
      albums: albums,
      tracks: tracks,
      artworkFetched: artwork,
      manualKept: manualKept,
    );
  }

  Map<String, TrackEdit> _manualSnapshot(Iterable<Track> tracks) {
    final result = <String, TrackEdit>{};
    for (final track in tracks) {
      final edit = _db.editFor(track.hash);
      if (edit != null && edit.source == EditSource.manual) {
        result[track.hash] = edit;
      }
    }
    return result;
  }

  /// Puts the hand-typed fields back on top of what the lookup wrote.
  ///
  /// Returns how many rows had to be defended, which is worth showing: it is
  /// the honest version of "some of this was already yours and stayed that way".
  int _restoreManual(Map<String, TrackEdit> snapshot) {
    if (snapshot.isEmpty) return 0;

    final restored = <TrackEdit>[];
    snapshot.forEach((hash, manual) {
      final current = _db.editFor(hash);
      if (current == null) {
        restored.add(manual);
        return;
      }
      restored.add(current.copyWith(
        title: manual.title,
        artist: manual.artist,
        albumArtist: manual.albumArtist,
        album: manual.album,
        trackNumber: manual.trackNumber,
        discNumber: manual.discNumber,
        year: manual.year,
        genre: manual.genre,
        artworkPath: manual.artworkPath,
        source: EditSource.manual,
      ));
    });

    _db.saveEdits(restored);
    // The service bumped the version and reloaded on its way out, before these
    // rows went back. Doing it again is the only way the library on screen and
    // the phones waiting on it see the restored fields rather than the ones
    // that briefly overwrote them.
    _db.setIntSetting(
      SettingKeys.libraryVersion,
      _db.getIntSetting(SettingKeys.libraryVersion) + 1,
    );
    _library.reload();
    return restored.length;
  }

  /// A unit as the metadata service wants it.
  ///
  /// Built here rather than looked up in the library, because a unit is
  /// deliberately not always an [Album]: the records this fixes are exactly the
  /// ones whose files disagree about their own name, and the library has them
  /// filed as two albums or as none.
  Album _albumFor(TaggingUnit unit) => Album(
        key: unit.key,
        name: unit.album,
        artist: unit.artist,
        tracks: [...unit.tracks]..sort(_byPosition),
      );
}

/// Playing order, mirroring [MetadataService]'s private ordering.
///
/// Not [compareTracksInAlbum], which puts numberless tracks last where the
/// service puts them first. The difference is invisible on a well-tagged record
/// and decides which file gets which title on a badly tagged one, which is the
/// only kind this runner ever sees.
int _byPosition(Track a, Track b) {
  final disc = (a.discNumber ?? 1).compareTo(b.discNumber ?? 1);
  if (disc != 0) return disc;
  final number = (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
  if (number != 0) return number;
  return a.title.compareTo(b.title);
}
