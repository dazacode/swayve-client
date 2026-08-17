/// Better covers and cleaner metadata for plugin releases, from the open
/// music encyclopaedia.
///
/// ## What this is for
///
/// A streaming service publishes the artwork it needs for its own interface: a
/// square render, sized for a list on a phone, compressed for a feed. It is the
/// right image for the row it was made for and it is not the record's sleeve —
/// it is a thumbnail of it. Drawn full-screen behind a now-playing panel, the
/// difference is the whole picture.
///
/// The Cover Art Archive has the sleeve. It is the artwork the MusicBrainz
/// community scanned and uploaded, it is keyed by release, it is served at a
/// size worth filling a screen with, and it needs no key and no account. For a
/// personal library that is exactly the right trade: the picture belongs to the
/// people who scanned it rather than to whoever is currently licensing the
/// song.
///
/// The same lookup that finds the sleeve also finds the release's own account
/// of itself — its title, its credited artist, its year, and the position and
/// name of every track on it. A service's search index is tuned to be found,
/// not to be read: it will spell an artist's name in caps to sort next to a
/// hundred others, or hand every track the album's title with a number
/// appended. MusicBrainz's copy is what the community that documents pressings
/// actually agreed the record is called, which is [applyReleaseMetadata]'s
/// whole reason to exist — see it for the rule that keeps this a strict
/// upgrade, never a rewrite.
///
/// ## Why only official releases
///
/// A lookup needs something to look up. A release has a title, a credited
/// artist and a year, and those three are enough for MusicBrainz to find it. A
/// video upload has a title somebody typed, no album and no credit — there is
/// nothing to search with, and a search built out of a filename would return a
/// confident wrong answer rather than nothing. So this only ever runs for a
/// track that arrived carrying a release id, which is the host's own signal
/// that the source identified a record rather than a file.
///
/// Uploads keep the frame from their video, which is the honest picture of what
/// they are, and `MusicArtwork` draws every slot with `BoxFit.cover` — so a
/// 16:9 frame is centre-cropped into a square where a sleeve would go, without
/// anything here having to decode an image.
///
/// ## The rules of the road
///
/// MusicBrainz is a donated service and asks for one request per second and a
/// User-Agent that identifies the caller. Both are honoured by
/// [MusicBrainzClient] itself rather than by anything here — see its own
/// documentation — which is why this file talks to that client rather than
/// opening its own connection. What this file is responsible for is asking
/// *less*: one lookup per release rather than one per song, nothing at all for
/// a release already answered, and no lookup at all until the results somebody
/// searched for are already on screen.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../metadata/musicbrainz.dart';
import '../models/track.dart';
import '../services/app_paths.dart';

/// One release worth looking a cover up for.
@immutable
class CoverRequest {
  const CoverRequest({
    required this.albumId,
    required this.album,
    required this.artist,
  });

  /// The release's own id, as `Track.albumId` carries it. The cache key.
  final String albumId;

  /// The release title, as the source spells it.
  final String album;

  /// The credited artist, as the source spells it.
  final String artist;

  @override
  bool operator ==(Object other) =>
      other is CoverRequest && other.albumId == albumId;

  @override
  int get hashCode => albumId.hashCode;
}

/// One release's answer from MusicBrainz: the sleeve, and the release's own
/// account of itself.
///
/// The two halves come from the same lookup but are used independently by
/// whoever receives one — a release the archive has no picture for can still
/// have a year worth correcting, and one MusicBrainz has never heard the full
/// listing for can still have a better cover.
@immutable
class ReleaseUpgrade {
  const ReleaseUpgrade({this.coverPath, this.release});

  /// The sleeve on disk, or null when the archive has none, or it could not
  /// be fetched.
  final String? coverPath;

  /// The release's own title, artist, year and track listing, as
  /// [MusicBrainzClient.release] returns it — or null when that lookup did
  /// not come back. Never applied directly: see [applyReleaseMetadata] for
  /// the rule that keeps a missing answer from overwriting a good one.
  final ReleaseMatch? release;
}

/// Finds sleeves for plugin releases and caches them on disk.
///
/// Stateful across a session on purpose: the two sets below are what stop the
/// same release being asked about twice, which matters more than it sounds when
/// every question costs a second of somebody else's rate limit.
class PluginCoverArt {
  PluginCoverArt({required AppPaths paths, MusicBrainzClient? client})
      : _paths = paths,
        _client = client ?? MusicBrainzClient(),
        _enabled = true;

  /// One that never asks anybody anything.
  ///
  /// For tests, which must not reach a donated public service — a suite that
  /// quietly sent a request per release to MusicBrainz every time it ran would
  /// be both slow and rude, and it would pass or fail depending on the network.
  /// The plugin's own artwork is what those tests are about anyway.
  PluginCoverArt.disabled()
      : _paths = null,
        _client = null,
        _enabled = false;

  final AppPaths? _paths;
  final MusicBrainzClient? _client;
  final bool _enabled;

  /// Releases already looked up this session, whether or not one was found.
  ///
  /// A release with no artwork in the archive is the ordinary case — most of
  /// MusicBrainz has none — and it is a fact worth remembering. Without this,
  /// every scroll past the same album would re-ask a question already answered
  /// "no", at a second a time.
  final Set<String> _asked = <String>{};

  /// The size asked of the archive.
  ///
  /// 1200 is what the archive publishes as its large rendition and is enough to
  /// fill a phone screen without being upscaled. The full-size original is
  /// frequently a multi-megabyte scan of a physical sleeve, which is a great
  /// deal of somebody's data allowance for a picture that will be drawn at a
  /// fifth of it.
  static const int _size = 1200;

  /// How many releases are asked about at once.
  ///
  /// One. The client serialises and spaces its own requests anyway, so parallel
  /// callers would only queue behind each other — and doing it deliberately
  /// keeps the order the same as the order somebody is scrolling in.
  static const int _atATime = 1;

  /// Looks up covers and metadata for [requests] and reports each release
  /// that turned up anything.
  ///
  /// [onFound] is called per release, as each arrives, rather than once at the
  /// end: a sweep of eight releases takes eight seconds by the rate limit
  /// alone, and holding all eight back until the last one would mean nothing
  /// improving for eight seconds and then everything at once.
  ///
  /// [isCancelled] is consulted between releases, so a screen somebody has
  /// navigated away from stops costing requests.
  Future<void> fetch(
    Iterable<CoverRequest> requests, {
    required void Function(String albumId, ReleaseUpgrade upgrade) onFound,
    bool Function()? isCancelled,
  }) async {
    if (!_enabled) return;

    final pending = <CoverRequest>[];
    for (final request in requests) {
      if (request.album.trim().isEmpty) continue;
      if (!_asked.add(request.albumId)) continue;
      pending.add(request);
    }
    if (pending.isEmpty) return;

    for (var start = 0; start < pending.length; start += _atATime) {
      if (isCancelled?.call() ?? false) return;
      final slice = pending.skip(start).take(_atATime);
      await Future.wait([
        for (final request in slice)
          _one(request).then((upgrade) {
            if (upgrade != null) onFound(request.albumId, upgrade);
          }),
      ]);
    }
  }

  /// One release's sleeve and metadata, or null when there is neither to be
  /// had.
  ///
  /// Every failure is silent and every failure is the same answer: whatever
  /// the plugin already supplied stays where it is. This is an improvement on
  /// something that already works, so nothing about it is worth an error
  /// message, and certainly not worth failing a search over.
  ///
  /// The cover and the metadata fail independently of one another — a release
  /// the detail lookup could not parse can still hand back a sleeve, and one
  /// the archive has no picture for can still hand back a year. Only when
  /// neither half produced anything does this report nothing at all.
  Future<ReleaseUpgrade?> _one(CoverRequest request) async {
    // Both non-null whenever this runs: `fetch` returns before reaching here on
    // a disabled instance, which is the only one that has neither.
    final client = _client!;
    final coverPath = _paths!.artworkFile('release-${_key(request.albumId)}');
    final coverFile = File(coverPath);

    String matchedId;
    try {
      final matches = await client.searchReleases(
        album: request.album,
        artist: request.artist,
        // Only the front runner is wanted. Picking a pressing out of eleven
        // reissues is a judgement, and it is one the desktop's own metadata
        // screen asks a person to make — but a cover, a title and a year are
        // not a pressing: the reissues of a record overwhelmingly share all
        // three, so the best match's answer is the right one even when the
        // exact edition is not the one somebody owns.
        limit: 1,
      );
      if (matches.isEmpty) return null;
      matchedId = matches.first.id;
    } catch (_) {
      return null;
    }

    // The full release: title, artist, year and the track listing, all in one
    // request — a search result already answered the headline facts, but not
    // the tracklist, which is what a track-by-track correction needs.
    ReleaseMatch? full;
    try {
      full = await client.release(matchedId);
    } catch (_) {
      // Nothing to correct metadata with this time; the cover below is still
      // worth trying.
    }

    String? path;
    if (coverFile.existsSync() && coverFile.lengthSync() > 0) {
      path = coverPath;
    } else {
      try {
        final bytes = await client.frontCover(matchedId, size: _size);
        if (bytes != null && bytes.isNotEmpty) {
          await coverFile.parent.create(recursive: true);
          await coverFile.writeAsBytes(bytes);
          path = coverPath;
        }
      } catch (_) {
        // Including anything the client itself raises. MusicBrainz asking us
        // to slow down, a network that went away mid-request and a release
        // that does not parse are all the same outcome here.
      }
    }

    if (path == null && full == null) return null;
    return ReleaseUpgrade(coverPath: path, release: full);
  }

  /// A filename-safe key for a media id, which may contain anything at all.
  ///
  /// Hashed rather than sanitised: a media id is opaque and may hold slashes,
  /// colons and anything else a provider felt like putting in one, none of
  /// which belong in a path.
  String _key(String albumId) =>
      sha256.convert(utf8.encode(albumId)).toString().substring(0, 16);

  void close() => _client?.close();
}

/// The releases worth asking about, out of a batch of tracks.
///
/// One entry per release rather than one per song: the twelve tracks of a
/// record share a sleeve, and asking twelve times would spend twelve seconds
/// of a rate limit to fetch the same image.
///
/// A track with no release id is skipped, which is the whole of the "official
/// releases only" rule — see the library comment for why an upload has nothing
/// to look up.
List<CoverRequest> coverRequestsFor(Iterable<Track> tracks) {
  final byRelease = <String, CoverRequest>{};
  for (final track in tracks) {
    final albumId = track.albumId;
    if (albumId == null || albumId.isEmpty) continue;
    if (track.isVideo) continue;
    byRelease.putIfAbsent(
      albumId,
      () => CoverRequest(
        albumId: albumId,
        album: track.album,
        // The record's own credit where the source stated one, and the song's
        // where it did not. `albumArtist` already falls back that way.
        artist: track.albumArtist,
      ),
    );
  }
  return byRelease.values.toList();
}

/// What [release] would correct about [current] — the tracks currently filed
/// under it — and nothing more than that.
///
/// Two kinds of fact travel separately, because they are true at different
/// scopes. The release's own title, credited artist and year are true of
/// every track filed under it, so they are offered to all of them regardless
/// of whether this release's listing can place that particular song. A
/// track's own title, artist, track number and disc number are true of
/// exactly one entry in that listing, so they are offered only to the track
/// this release can actually name — matched by position, the one join key a
/// plugin's own listing and MusicBrainz's agree on without either side having
/// to guess at the other. (The desktop tagging screen matches a ripped file
/// by the length of its audio instead, because a rip that lost its titles
/// usually lost its numbering in the same accident — but a plugin track
/// carries the source's own track number, which is exactly the fact a rip
/// cannot be trusted to have kept.)
///
/// A track this release's listing cannot place — no track number of its own,
/// or on a disc this release's tracklist never mentions — keeps exactly what
/// the plugin gave it. So does every field, on every track, that MusicBrainz
/// has no opinion on: every argument built for [Track.copyWith] below is
/// either a real answer or null, and a null argument to [Track.copyWith]
/// means "leave this alone", never "clear it". That is what keeps this a
/// strict upgrade, the same as the cover swap it rides in on — see the
/// library comment.
///
/// Only the tracks that actually change come back, so a caller can upsert the
/// result directly without writing a row that is already correct.
List<Track> applyReleaseMetadata(
  Iterable<Track> current,
  ReleaseMatch release,
) {
  // MusicBrainzClient substitutes these when the release itself carries no
  // title or artist credit — a defensive fallback for a record almost nothing
  // in the database actually lacks. Treated as "MusicBrainz said nothing"
  // rather than applied literally, or a release the archive genuinely knows
  // nothing about would blank a real title down to the word "Untitled".
  final album = _realText(release.title, placeholder: 'Untitled');
  final albumArtist = _realText(release.artist, placeholder: 'Unknown artist');
  final year = release.year;

  // A [ReleaseTrack.discNumber] is only ever non-null when the release itself
  // has more than one disc — see [MusicBrainzClient.release]. So this is true
  // exactly when disc numbers in [byPosition] mean something, and false
  // exactly when every track on the release is implicitly disc one.
  final multiDisc = release.tracks.any((t) => t.discNumber != null);
  final byPosition = <String, ReleaseTrack>{
    for (final track in release.tracks)
      _positionKey(track.discNumber ?? 1, track.position): track,
  };

  final updated = <Track>[];
  for (final track in current) {
    final number = track.trackNumber;
    ReleaseTrack? match;
    if (number != null) {
      if (multiDisc) {
        // A multi-disc release with no disc number of the track's own is
        // genuinely ambiguous — track three could be on either disc — and
        // guessing disc one would risk writing disc two's title over a song
        // that is not it. Left alone rather than risked.
        final disc = track.discNumber;
        if (disc != null) match = byPosition[_positionKey(disc, number)];
      } else {
        match = byPosition[_positionKey(1, number)];
      }
    }

    final title = match == null ? null : _realText(match.title);
    final artist = match == null ? null : _realText(match.artist);
    final trackNumber = match?.position;
    final discNumber = match?.discNumber;

    final changed = (album != null && album != track.album) ||
        (albumArtist != null && albumArtist != track.albumArtist) ||
        (year != null && year != track.year) ||
        (title != null && title != track.title) ||
        (artist != null && artist != track.artist) ||
        (trackNumber != null && trackNumber != track.trackNumber) ||
        (discNumber != null && discNumber != track.discNumber);
    if (!changed) continue;

    updated.add(track.copyWith(
      album: album,
      albumArtist: albumArtist,
      year: year,
      title: title,
      artist: artist,
      trackNumber: trackNumber,
      discNumber: discNumber,
    ));
  }
  return updated;
}

/// A key that pairs a disc and a track number, so a two-disc release's disc
/// one, track three is never confused for disc two's.
String _positionKey(int disc, int number) => '$disc-$number';

/// [value], unless it is blank or is the exact placeholder MusicBrainz's own
/// client substitutes for a field the release did not have — in which case
/// null, meaning "no correction to offer".
String? _realText(String value, {String? placeholder}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  if (placeholder != null && trimmed == placeholder) return null;
  return trimmed;
}
