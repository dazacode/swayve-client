/// Better covers for plugin releases, from the open music encyclopaedia.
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

  /// Looks up covers for [requests] and reports each one that lands.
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
    required void Function(String albumId, String path) onFound,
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
          _one(request).then((path) {
            if (path != null) onFound(request.albumId, path);
          }),
      ]);
    }
  }

  /// One release's sleeve on disk, or null when there is not one to be had.
  ///
  /// Every failure is silent and every failure is the same answer: the picture
  /// the plugin already supplied stays where it is. This is an improvement on
  /// something that already works, so nothing about it is worth an error
  /// message, and certainly not worth failing a search over.
  Future<String?> _one(CoverRequest request) async {
    // Both non-null whenever this runs: `fetch` returns before reaching here on
    // a disabled instance, which is the only one that has neither.
    final client = _client!;
    final path = _paths!.artworkFile('release-${_key(request.albumId)}');
    final file = File(path);
    if (file.existsSync() && file.lengthSync() > 0) return path;

    try {
      final matches = await client.searchReleases(
        album: request.album,
        artist: request.artist,
        // Only the front runner is wanted. Picking a pressing out of eleven
        // reissues is a judgement, and it is one the desktop's own metadata
        // screen asks a person to make — but a cover is not a pressing: the
        // reissues of a record overwhelmingly share its sleeve, so the best
        // match's artwork is the right picture even when the exact edition is
        // not the one somebody owns.
        limit: 1,
      );
      if (matches.isEmpty) return null;

      final bytes = await client.frontCover(matches.first.id, size: _size);
      if (bytes == null || bytes.isEmpty) return null;

      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      return path;
    } catch (_) {
      // Including anything the client itself raises. MusicBrainz asking us to
      // slow down, a network that went away mid-request and a release that does
      // not parse are all the same outcome here.
      return null;
    }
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
