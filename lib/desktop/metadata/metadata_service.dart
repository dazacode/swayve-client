/// Correcting what a library says about itself.
///
/// Two ways in, one way out. Someone types a correction, or they accept one
/// from MusicBrainz; either way it lands in the same overlay table and the
/// same library-version bump sends it to every paired phone. Nothing here ever
/// writes to an audio file — see [MetadataService] for why that is deliberate.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/models/track_edit.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/file_hash.dart';
import '../../core/metadata/musicbrainz.dart';
import '../../core/metadata/resolver/metadata_candidate.dart';
import '../../core/metadata/resolver/metadata_query.dart';
import '../../core/metadata/resolver/metadata_resolver.dart';
import '../../core/metadata/resolver/resolved_metadata.dart';
import '../../core/metadata/resolver/sources/local_library_source.dart';
import '../../core/metadata/resolver/sources/musicbrainz_source.dart';
import '../../core/metadata/resolver/sources/plugin_metadata_source.dart';
import '../../core/plugins/plugin_manager.dart';
import 'track_alignment.dart';

/// The fields an edit can set, as a plain bundle the UI fills in.
///
/// Distinct from [TrackEdit] because the editor needs to say "this field is
/// being cleared" as well as "this field is unchanged", and a form is easier to
/// reason about than a pile of `clearX` flags.
class MetadataDraft {
  const MetadataDraft({
    this.title,
    this.artist,
    this.albumArtist,
    this.album,
    this.trackNumber,
    this.discNumber,
    this.year,
    this.genre,
  });

  final String? title;
  final String? artist;
  final String? albumArtist;
  final String? album;
  final int? trackNumber;
  final int? discNumber;
  final int? year;
  final String? genre;
}

/// How an album-wide lookup turned out.
typedef ApplyOutcome = ({
  int tracksChanged,
  bool artworkChanged,
  String? note,
  AlignmentResult? alignment,
});

/// Edits the library's metadata without touching a single audio file.
///
/// **Why the files are left alone.** Rewriting tags means rewriting the file,
/// which changes its hash — and the hash is what tells a phone "you already
/// have this song". Fixing an album's name would otherwise cost a full
/// re-download of that album on every paired device, for a change that alters
/// no audio whatsoever. It also means a mistake here can never damage the one
/// copy of a recording someone owns. The library index is the app's own record
/// of the music; corrections belong in it.
class MetadataService extends ChangeNotifier {
  MetadataService({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    required PluginManager plugins,
    MusicBrainzClient? client,
  }) : _db = database,
       _library = library,
       _paths = paths,
       _plugins = plugins,
       _client = client ?? MusicBrainzClient();

  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final PluginManager _plugins;
  final MusicBrainzClient _client;

  bool _busy = false;
  String? _error;

  bool get isBusy => _busy;
  String? get error => _error;

  /// How many tracks carry a correction.
  int get editedCount => _db.editCount();

  void clearError() {
    _error = null;
    notifyListeners();
  }

  // -------------------------------------------------- what this may touch

  /// Whether [track] came from a plugin rather than from the scanned library.
  ///
  /// Everything in this file exists because a ripper's tags have no authority
  /// behind them — nobody stands over `trakc 03` and says it is correct, so a
  /// second source is an improvement. A plugin's catalogue is the opposite
  /// case: the service *is* the authority for it, and its ids, credits and
  /// numbering are what the plugin then uses to fetch audio, resolve an artist
  /// and open an album. Writing a MusicBrainz answer over that does not merge
  /// two views of one record; it desynchronises the row from the catalogue that
  /// still has to answer for it.
  ///
  /// So this is not a lookup that is merely unhelpful for a plugin row — it is
  /// one that must never run against it, and the guard sits here rather than in
  /// the screens because a service that can be asked is a service that will
  /// eventually be asked by something new.
  static bool _isPlugin(Track track) => track.isPluginTrack;

  /// Whether any part of [album] belongs to a plugin.
  ///
  /// `any` rather than `every` on purpose: a cluster that mixes a plugin's rows
  /// with scanned files is exactly the case where a bulk write does the most
  /// damage, and there is no version of "correct half of it" worth having.
  static bool _albumIsPlugin(Album album) => album.tracks.any(_isPlugin);

  // ------------------------------------------------------------ hand edits

  /// Applies [draft] to one track.
  ///
  /// A field left null in the draft is untouched; a field set to the empty
  /// string stops being overridden and the file's own value comes back. That
  /// second rule is what makes the editor's "clear this box to use the tag"
  /// behaviour work without a separate revert button per field.
  void editTrack(Track track, MetadataDraft draft) {
    if (_isPlugin(track)) return;
    final existing = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
    _db.saveEdit(_merge(existing, draft, scanned: track));
    _refresh();
  }

  /// Applies [draft] to every track on an album.
  ///
  /// Only the fields the draft actually sets, so an album-wide change of artist
  /// or year leaves twelve distinct titles alone.
  void editAlbum(Album album, MetadataDraft draft) =>
      applyEdits(album: album, albumWide: draft);

  /// One save for a whole editor screen.
  ///
  /// [albumWide] lands on every track; [perTrack] is keyed by track id and
  /// lands on that one. Done together deliberately: each save bumps the
  /// library version, and doing it once per song would tell every paired phone
  /// twelve times that something changed when the honest answer is once.
  void applyEdits({
    required Album album,
    MetadataDraft? albumWide,
    Map<String, MetadataDraft> perTrack = const {},
  }) {
    if (albumWide == null && perTrack.isEmpty) return;
    if (_albumIsPlugin(album)) return;

    final edits = <TrackEdit>[];
    for (final track in album.tracks) {
      var edit = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
      if (albumWide != null) {
        edit = _merge(edit, albumWide, scanned: track);
      }
      final own = perTrack[track.id];
      if (own != null) {
        edit = _merge(edit, own, scanned: track);
      }
      edits.add(edit);
    }

    _db.saveEdits(edits);
    _refresh();
  }

  /// Renames an artist everywhere it appears.
  void renameArtist(String from, String to) {
    final target = to.trim();
    if (target.isEmpty) return;

    final edits = <TrackEdit>[];
    for (final track in _library.tracks) {
      // A rename sweeps the whole library by name, which is precisely how a
      // scanned artist's correction would reach a plugin's rows that merely
      // spell the name the same way.
      if (_isPlugin(track)) continue;
      final matchesArtist = track.artist == from;
      final matchesAlbumArtist = track.albumArtist == from;
      if (!matchesArtist && !matchesAlbumArtist) continue;

      final existing = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
      edits.add(
        existing.copyWith(
          artist: matchesArtist ? target : null,
          albumArtist: matchesAlbumArtist ? target : null,
        ),
      );
    }
    if (edits.isEmpty) return;
    _db.saveEdits(edits);
    _refresh();
  }

  /// Puts tracks back to whatever their files say.
  void revert(Iterable<Track> tracks) {
    final hashes = tracks.map((t) => t.hash).toList();
    if (hashes.isEmpty) return;
    _db.clearEdits(hashes);
    _refresh();
  }

  /// True when this track is showing something other than its own tags.
  TrackEdit? editFor(Track track) => _db.editFor(track.hash);

  TrackEdit _merge(
    TrackEdit existing,
    MetadataDraft draft, {
    required Track scanned,
  }) {
    // An empty string means "stop overriding this". A value equal to what the
    // file already says means the same thing — storing it would mark the track
    // as edited forever over a correction that corrects nothing.
    String? text(String? value, String scannedValue) {
      if (value == null) return null;
      final trimmed = value.trim();
      if (trimmed.isEmpty || trimmed == scannedValue) return null;
      return trimmed;
    }

    return TrackEdit(
      hash: existing.hash,
      title: draft.title == null
          ? existing.title
          : text(draft.title, scanned.title),
      artist: draft.artist == null
          ? existing.artist
          : text(draft.artist, scanned.artist),
      albumArtist: draft.albumArtist == null
          ? existing.albumArtist
          : text(draft.albumArtist, scanned.albumArtist),
      album: draft.album == null
          ? existing.album
          : text(draft.album, scanned.album),
      trackNumber: draft.trackNumber ?? existing.trackNumber,
      discNumber: draft.discNumber ?? existing.discNumber,
      year: draft.year ?? existing.year,
      genre: draft.genre == null
          ? existing.genre
          : text(draft.genre, scanned.genre ?? ''),
      artworkPath: existing.artworkPath,
      source: EditSource.manual,
    );
  }

  // ------------------------------------------------------------- lookups

  /// Asks MusicBrainz which releases look like [album].
  Future<List<ReleaseMatch>> search(Album album) async {
    if (_albumIsPlugin(album)) return const [];
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await _client.searchReleases(
        album: album.name,
        artist: album.artist,
      );
    } on MusicBrainzException catch (error) {
      _error = error.message;
      return const [];
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Asks MusicBrainz which recordings look like [track].
  ///
  /// The album goes into the query alongside the title and artist, because one
  /// song out of context matches half the covers ever recorded. It is only a
  /// hint, though — the client drops it when the file has no real album tag.
  Future<List<RecordingMatch>> searchTrack(Track track) async {
    if (_isPlugin(track)) return const [];
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await _client.searchRecordings(
        title: track.title,
        artist: track.artist,
        album: track.album,
      );
    } on MusicBrainzException catch (error) {
      _error = error.message;
      return const [];
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Writes [match] over one track's metadata.
  ///
  /// Only the four things a recording can honestly speak for: the title, the
  /// performing artist, the release it was found on and that release's year.
  /// Track and disc numbers are left alone on purpose — a recording appears on
  /// a dozen releases at a different position on each, so the number here would
  /// be a guess about someone else's pressing rather than a fact about this
  /// file. The album artist is left alone for the same reason, and because
  /// changing it would move one song out of the album it sits in.
  ///
  /// Unlike [applyRelease] this needs no further request: everything came back
  /// with the search, and no cover is fetched, because one song is no reason to
  /// replace the artwork of the album around it.
  void applyRecording({required Track track, required RecordingMatch match}) {
    if (_isPlugin(track)) return;
    final existing = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
    _db.saveEdit(
      existing.copyWith(
        title: match.title,
        artist: match.artist.isEmpty ? null : match.artist,
        album: match.album,
        year: match.year,
        source: EditSource.musicBrainz,
      ),
    );
    _refresh();
  }

  // --------------------------------------------------- multi-source lookups

  /// Asks every available source what [track] might be — the local library,
  /// MusicBrainz, and every running plugin that can search its own
  /// catalogue — and hands back a ranked, provenance-tagged answer.
  ///
  /// Unlike [searchTrack], this never assumes MusicBrainz is the only place
  /// worth asking (spec §1, §3): an extended mix, a bootleg or an
  /// unreleased track that MusicBrainz has nothing for may still turn up
  /// through a plugin's own index.
  Future<ResolvedMetadata> resolve(Track track) async {
    if (_isPlugin(track)) {
      return ResolvedMetadata(
        query: MetadataQuery.fromTrack(track),
        candidates: const [],
        sourceOutcomes: const {},
      );
    }
    final resolver = MetadataResolver([
      LocalLibrarySource(_library, excludeTrackId: track.id),
      MusicBrainzSource(_client),
      ...pluginMetadataSources(_plugins),
    ]);
    return resolver.resolve(MetadataQuery.fromTrack(track));
  }

  /// Routes a pasted URL (spec §15) to whichever plugin declared it.
  Future<MetadataUrlResolution> resolveUrl(Uri url) =>
      resolveMetadataUrl(url, _plugins);

  /// Writes a resolver [candidate] over one track's metadata.
  ///
  /// Same shape as [applyRecording] — title, artist and album-level facts
  /// only, track/disc number left alone for the same reason. Artwork is
  /// deliberately not written here yet: a candidate's artwork is a plain
  /// URL from whichever source found it, and turning that into a cached
  /// local file needs the same download-and-hash treatment
  /// [_fetchArtwork] gives MusicBrainz's cover art, generalised beyond one
  /// source. Left for a later pass rather than half-built here.
  ///
  /// Takes the bare [candidate] rather than a [ScoredCandidate] — nothing
  /// here reads a confidence score, and a candidate resolved from a pasted
  /// URL (spec §15) never had one to begin with.
  void applyResolved({
    required Track track,
    required MetadataCandidate candidate,
  }) {
    if (_isPlugin(track)) return;
    final existing = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
    _db.saveEdit(
      existing.copyWith(
        title: candidate.title,
        artist: candidate.artists.isEmpty ? null : candidate.artists.join(', '),
        album: candidate.album,
        year: candidate.year,
        source: switch (candidate.sourceId) {
          'musicbrainz' => EditSource.musicBrainz,
          'local' => EditSource.local,
          final pluginId => EditSource.plugin(pluginId),
        },
      ),
    );
    _refresh();
  }

  /// Fetches a release's full track listing so it can be previewed before it
  /// is applied. Nothing is written by this.
  Future<ReleaseMatch?> preview(ReleaseMatch match) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await _client.release(match.id);
    } on MusicBrainzException catch (error) {
      _error = error.message;
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Works out what [release] would do to [album] without writing anything.
  ///
  /// Separated from [applyRelease] so the answer can be looked at first. The
  /// pairing is the part worth looking at: which file turns out to be which
  /// song, and on what evidence.
  Future<AlignmentResult> alignRelease(
    Album album,
    ReleaseMatch release,
  ) async {
    if (_albumIsPlugin(album)) return alignTracks(const [], const []);
    final full = release.tracks.isEmpty
        ? await _client.release(release.id)
        : release;
    return alignTracks([...album.tracks]..sort(_byPosition), full.tracks);
  }

  /// Writes [release] over [album]'s metadata, for the songs it can prove.
  ///
  /// **Files are matched by what the files say, not by their position.** The
  /// old rule here paired `ours[i]` with `theirs[i]` after sorting our side by
  /// its own track numbers — which is circular, because a rip that lost its
  /// titles lost its numbering in the same accident, and that is precisely the
  /// library this feature exists for. See [alignTracks]: durations come off the
  /// audio itself and are the one thing no tagger can have got wrong.
  ///
  /// **Album-level facts are written for every song; track-level facts only for
  /// the songs that were actually identified.** A file nothing on the release
  /// matches keeps its title. That is the difference between fixing eleven
  /// songs and damaging twelve, and it is why a rip missing track four no
  /// longer renames everything after the gap.
  ///
  /// [acceptUnverified] is the deliberate override, for when somebody has
  /// looked at the pairing and wants it anyway — a release that carries no
  /// track lengths, say. It defaults to false: the point of this method is that
  /// it does not guess.
  Future<ApplyOutcome> applyRelease({
    required Album album,
    required ReleaseMatch release,
    bool includeArtwork = true,
    bool acceptUnverified = false,
    AlignmentResult? alignment,
  }) async {
    if (_albumIsPlugin(album)) {
      return (
        tracksChanged: 0,
        artworkChanged: false,
        note:
            'This album belongs to a plugin, and the plugin is the authority '
            'for it.',
        alignment: null,
      );
    }
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final full = release.tracks.isEmpty
          ? await _client.release(release.id)
          : release;

      final ours = [...album.tracks]..sort(_byPosition);

      // Reuse the pairing that was reviewed, when there was one, so what gets
      // written is exactly what was on screen rather than a second run that
      // could in principle answer differently.
      final aligned = alignment ?? alignTracks(ours, full.tracks);

      // Nothing was proved, and nobody has said to go ahead anyway. The album's
      // own details are still worth writing — they do not depend on which file
      // is which — but no song is renamed on a guess.
      final trustTitles = aligned.isTrustworthy || acceptUnverified;

      String? artworkPath;
      if (includeArtwork) {
        artworkPath = await _fetchArtwork(release.id, full);
      }

      final byId = {
        for (final pairing in aligned.pairings) pairing.track.id: pairing,
      };
      final edits = <TrackEdit>[];
      var renamed = 0;

      for (final track in ours) {
        final existing = _db.editFor(track.hash) ?? TrackEdit(hash: track.hash);
        final match = trustTitles ? byId[track.id]?.match : null;
        if (match != null) renamed++;

        edits.add(
          existing.copyWith(
            // Album-level facts apply to every track, including any this
            // release does not account for — they are still on this album.
            album: full.title,
            albumArtist: full.artist,
            year: full.year,
            artworkPath: artworkPath,
            // Track-level facts only where there is a song we can name.
            title: match?.title,
            artist: match?.artist.isNotEmpty == true ? match!.artist : null,
            trackNumber: match?.position,
            discNumber: match?.discNumber,
            source: EditSource.musicBrainz,
          ),
        );
      }

      _db.saveEdits(edits);
      _refresh();

      return (
        tracksChanged: edits.length,
        artworkChanged: artworkPath != null,
        note: _applyNote(aligned, renamed: renamed, trusted: trustTitles),
        alignment: aligned,
      );
    } on MusicBrainzException catch (error) {
      _error = error.message;
      return (
        tracksChanged: 0,
        artworkChanged: false,
        note: error.message,
        alignment: null,
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Downloads the cover and files it under the album it belongs to.
  ///
  /// Named by the hash of the image rather than the album, so two albums that
  /// happen to share a cover share one file, and a replaced cover never has to
  /// overwrite one that something else is still pointing at.
  Future<String?> _fetchArtwork(String releaseId, ReleaseMatch release) async {
    final bytes = await _client.frontCover(releaseId);
    if (bytes == null || bytes.isEmpty) return null;

    try {
      await _paths.artworkDir.create(recursive: true);
      final file = File(_paths.artworkFile(cacheKeyFor(hashBytes(bytes))));
      if (!file.existsSync()) {
        await file.writeAsBytes(bytes, flush: true);
      }
      return file.path;
    } catch (_) {
      // Artwork is a nicety. A disk that will not take it must not fail the
      // rest of the correction, which is the part that was asked for.
      return null;
    }
  }

  /// What actually happened, in a sentence somebody can act on.
  ///
  /// The old note only ever mentioned a difference in track counts, which meant
  /// the most damaging case of all — the same count paired the wrong way round
  /// — reported nothing whatsoever.
  static String? _applyNote(
    AlignmentResult aligned, {
    required int renamed,
    required bool trusted,
  }) {
    if (!trusted) {
      return '${aligned.summary} The album details were updated, but no song '
          'was renamed — nothing here is certain enough to write over what you '
          'already have.';
    }
    if (aligned.confidence == AlignmentConfidence.certain) return null;

    final unnamed = aligned.pairings.length - renamed;
    if (unnamed == 0) return aligned.summary;
    return '${aligned.summary} '
        '${unnamed == 1 ? 'One song' : '$unnamed songs'} kept '
        '${unnamed == 1 ? 'its' : 'their'} existing '
        '${unnamed == 1 ? 'title' : 'titles'}.';
  }

  static int _byPosition(Track a, Track b) {
    final disc = (a.discNumber ?? 1).compareTo(b.discNumber ?? 1);
    if (disc != 0) return disc;
    final number = (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
    if (number != 0) return number;
    return a.title.compareTo(b.title);
  }

  /// Re-reads the library and tells every paired phone something moved.
  ///
  /// The version bump is the whole sync mechanism for corrections: phones ask
  /// "has anything changed?" and pull fresh metadata when the answer is yes.
  /// No audio moves, because no audio file was touched.
  void _refresh() {
    _db.setIntSetting(
      SettingKeys.libraryVersion,
      _db.getIntSetting(SettingKeys.libraryVersion) + 1,
    );
    _library.reload();
    notifyListeners();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}
