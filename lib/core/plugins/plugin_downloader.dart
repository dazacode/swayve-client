/// Keeping a plugin's music on this phone.
///
/// The paired-computer side of downloading is `SyncEngine`, and this is
/// deliberately not part of it. That one is a conversation with a machine that
/// speaks this app's own protocol: it knows the checksum before it starts, it
/// can ask for a converted copy, it resumes a partial file, and it writes a
/// run to disk so a closed app picks the queue back up. None of that exists
/// here. A plugin hands over a plain address and this fetches what is at it.
///
/// What the two do share is the shape of the result, because it has to be the
/// same shape: a verified file under [AppPaths.audioFile], a row moved to
/// [SyncState.downloaded] with the size and spec of the copy that actually
/// landed, and a library that has been told. From that moment the song is on
/// this device exactly as any other downloaded song is — it plays with the
/// network off, it counts against the storage budget, and removing it goes
/// through the same `removeDownloads` every other row does.
///
/// ## The permission is checked twice
///
/// Once against the manifest, and again against the source the plugin actually
/// resolved. The SDK is explicit that the two must agree and that the host
/// reads both — a plugin whose manifest says `downloadable: false` may not hand
/// back a downloadable source, and a source that says so may not be kept
/// whatever the manifest claims. Trusting either one alone is how a service's
/// terms get quietly exceeded by a bug in a manifest.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../audio/audio_quality.dart';
import '../audio/audio_spec_reader.dart';
import '../audio/sound_bridge.dart';
import '../database/app_database.dart';
import '../models/track.dart';
import '../services/app_paths.dart';
import '../services/library_store.dart';
import 'plugin_catalog.dart';

/// Why a download could not happen, in a sentence worth showing.
class PluginDownloadException implements Exception {
  const PluginDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Fetches plugin audio onto this device.
class PluginDownloader {
  PluginDownloader({
    required PluginCatalog catalog,
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    http.Client? httpClient,
    SoundBridge? soundBridge,
  }) : _catalog = catalog,
       _db = database,
       _library = library,
       _paths = paths,
       _http = httpClient ?? http.Client(),
       _sound = soundBridge ?? const SoundBridge();

  final PluginCatalog _catalog;
  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final http.Client _http;
  final SoundBridge _sound;

  /// What a plugin download is filed under in [Track.localProfile].
  ///
  /// Not one of the `SyncProfile` ids, and that is the honest answer: those
  /// name a conversion this app asked a computer to perform, and nothing was
  /// converted here — what arrived is what the service serves. Storing
  /// `original` would have the settings screen offer to re-fetch these at a
  /// different quality, which is not a thing a plugin can be asked for.
  static const profileId = 'plugin';

  /// What a plugin track's audio is called on disk.
  ///
  /// The content hash, **not** the track id. `AppPaths.audioFile` builds a
  /// filename out of whatever it is given, and a library track's id is a UUID,
  /// so that has always been safe — a plugin track's id is a
  /// `swayve://<plugin>/<value>` uri, full of slashes and colons and whatever
  /// else a provider felt like putting in an opaque identifier. Handing that
  /// to the filesystem is not a download that fails cleanly; it is a path that
  /// means something entirely different.
  ///
  /// The hash is hex, filesystem-safe by construction, unique per song, and
  /// stable across restarts — which also means a song downloaded, deleted and
  /// downloaded again lands in the same place rather than accumulating copies.
  static String fileNameFor(Track track) => track.hash;

  /// Songs being fetched right now, so two taps on one row do not race each
  /// other into the same file.
  final Set<String> _inFlight = {};

  bool isDownloading(String trackId) => _inFlight.contains(trackId);

  /// Fetches [tracks], one at a time.
  ///
  /// Sequential deliberately. These are whole audio files over somebody's
  /// mobile data, and three of them at once is three times as likely to be the
  /// reason a page stops loading — the same reason `SyncEngine` transfers one
  /// song at a time over a LAN that could easily carry more.
  ///
  /// Every song is independent: one that fails is marked failed and the rest
  /// carry on. Returns how many landed.
  Future<int> download(List<Track> tracks) async {
    var kept = 0;
    for (final track in tracks) {
      if (await _downloadOne(track)) kept++;
    }
    if (kept > 0) _library.reload();
    return kept;
  }

  Future<bool> _downloadOne(Track track) async {
    if (!_inFlight.add(track.id)) return false;
    try {
      final plugin = _catalog.pluginFor(track);
      if (plugin == null) {
        throw PluginDownloadException(
          'The plugin that holds "${track.title}" is not running.',
        );
      }
      if (!plugin.isDownloadable) {
        throw PluginDownloadException(
          '${plugin.name} allows listening but not downloading.',
        );
      }

      _db.updateSyncState(track.id, SyncState.downloading);
      _library.reload();

      final source = await _catalog.resolve(track, video: false);
      if (!source.availability.downloadable) {
        throw PluginDownloadException(
          '${plugin.name} will not allow "${track.title}" to be kept.',
        );
      }
      final uri = source.uri;
      if (uri == null) {
        // A web embed is a page to render, not bytes to keep. The manifest
        // should already have said so, and a plugin that got this far while
        // only holding an embed is one whose declarations disagree with
        // itself.
        throw PluginDownloadException(
          '"${track.title}" plays through an embedded player, which cannot be '
          'kept on this device.',
        );
      }

      final format = _formatFor(source, fallback: track.format);
      final name = fileNameFor(track);
      final partial = File(p.join(_paths.tempDir.path, '$name.part'));
      await _paths.tempDir.create(recursive: true);
      if (partial.existsSync()) await partial.delete();

      final size = await _fetch(uri, source.headers, partial);
      if (size <= 0) {
        throw PluginDownloadException(
          '"${track.title}" arrived empty. It may no longer be available.',
        );
      }

      final destination = File(_paths.audioFile(name, format));
      await destination.parent.create(recursive: true);
      if (destination.existsSync()) await destination.delete();
      await partial.rename(destination.path);

      final fixedSize = await _maybeFixupAudio(destination, format, name);

      _db.recordDownload(
        track.id,
        localPath: destination.path,
        spec: _specOf(destination, track),
        profileId: profileId,
        size: fixedSize ?? size,
      );
      _correctDuration(track, source.duration);
      return true;
    } on SwayvePluginException catch (error) {
      _fail(track, error.message);
      return false;
    } on PluginDownloadException catch (error) {
      _fail(track, error.message);
      return false;
    } catch (_) {
      _fail(track, 'Could not save "${track.title}".');
      return false;
    } finally {
      _inFlight.remove(track.id);
    }
  }

  /// What the file that landed actually is.
  ///
  /// Read off the file rather than taken from the plugin, which is the whole
  /// reason this app reads specs itself: a claimed bitrate and a real one are
  /// different facts, and every number the interface shows about a local copy
  /// has to describe the local copy.
  ///
  /// A file whose headers cannot be made sense of is not a failed download. It
  /// is a downloaded file this app cannot describe, which is exactly what an
  /// unparseable file in the music folder already is — the reader is written
  /// to return rather than throw for the cases it anticipates, and this covers
  /// the ones it does not. The audio still plays: the engine sniffs the stream
  /// regardless of what any header says.
  AudioSpec _specOf(File file, Track track) {
    try {
      return readAudioSpec(file, duration: track.duration);
    } catch (_) {
      return AudioSpec.unknown;
    }
  }

  /// Bakes a correct start/end trim into an m4a landed from YouTube Music,
  /// when this platform can do it.
  ///
  /// YouTube's DASH-fetched AAC audio carries no edit list and no encoder-delay
  /// hint of any kind — confirmed by dumping a real download's box tree, which
  /// has no `elst`/`edts`/`cslg` anywhere — so the raw AAC priming samples play
  /// as an audible gap unless something with the codec's own knowledge of that
  /// standard delay removes them. `AudioFixup` on the iOS side does that by
  /// decoding through AudioToolbox's own AAC decoder (which discards the
  /// standard priming by default, absent a contradicting container hint) and
  /// re-encoding — a passthrough remux would carry the untrimmed samples
  /// through unchanged, since there is no edit list for one to preserve or
  /// correct.
  ///
  /// Returns the fixed file's new byte length, or `null` when nothing ran —
  /// wrong platform, wrong format, or the native side could not fix this file.
  /// [destination] is left exactly as downloaded in every `null` case: a
  /// download this cannot improve is still a download, and must not become a
  /// failure.
  Future<int?> _maybeFixupAudio(
    File destination,
    String format,
    String name,
  ) async {
    if (!Platform.isIOS || format != 'm4a') return null;
    final fixedPath = p.join(_paths.tempDir.path, '$name.fixed.m4a');
    try {
      final result = await _sound.fixupAudioFile(destination.path, fixedPath);
      if (result == null) return null;
      final fixed = File(result);
      if (!fixed.existsSync()) return null;
      await destination.delete();
      await fixed.rename(destination.path);
      return destination.lengthSync();
    } catch (error) {
      debugPrint(
        'PluginDownloader: audio fixup failed, keeping original ($error)',
      );
      return null;
    } finally {
      final leftover = File(fixedPath);
      if (leftover.existsSync()) await leftover.delete();
    }
  }

  /// How far the stored length may be out before it is worth rewriting.
  ///
  /// A second covers rounding — a service that states whole seconds against a
  /// container that knows milliseconds — and nothing that anybody would see.
  /// Matches the drift `PlayerController` uses for the same correction during
  /// streaming.
  static const _durationDrift = Duration(seconds: 1);

  /// Replaces [track]'s stored length with [resolved], when the source knew
  /// one and it disagrees.
  ///
  /// `SwayveTrack.duration` — what [track] carries going in — is the
  /// recording as the catalogue lists it, often read off a line of display
  /// text; `SwayvePlayableSource.duration` is the length of the specific
  /// rendition that was just resolved and downloaded, and the SDK is explicit
  /// that the two "disagree more often than is comfortable". Once bytes have
  /// actually landed, the second is simply the truer answer, and leaving the
  /// first in place would mean the seek bar promises minutes of song that the
  /// downloaded file does not hold — the file plays and then goes silent
  /// while the bar keeps counting toward a length nothing downloaded matches.
  ///
  /// `PlayerController` already performs this same correction reactively, the
  /// moment such a song is played — but only once it is played, and only
  /// after `_resolved` has forgotten the source a download resolved through a
  /// different path entirely. Doing it here means the row is right from the
  /// first time "On device" draws it, not from the first time somebody
  /// presses play on it.
  void _correctDuration(Track track, Duration? resolved) {
    if (resolved == null || resolved <= Duration.zero) return;
    if ((track.duration - resolved).abs() <= _durationDrift) return;
    _db.upsertTracks([track.copyWith(duration: resolved)]);
  }

  /// The most recent reason a download did not finish, or null.
  ///
  /// One string rather than a list: the interface shows it as a message the
  /// moment it happens, and a queue of stale reasons is not something anybody
  /// goes looking for. The row itself carries the durable half — it sits at
  /// [SyncState.failed] with a retry on it.
  String? get lastError => _lastError;
  String? _lastError;

  void _fail(Track track, String message) {
    _lastError = message;
    _db.updateSyncState(track.id, SyncState.failed, clearLocalPath: true);
    _library.reload();
  }

  /// The largest span asked for in one request.
  ///
  /// Downloads are fetched in pieces rather than as one open-ended `GET`, and
  /// the reason is not politeness alone — though it is that too. Services
  /// routinely throttle a single large response to a little above real-time
  /// playback while serving the same bytes at full speed in bounded ranges,
  /// which turns a four-second download into a four-minute one for anybody who
  /// asks for the whole file at once. Eight mebibytes is comfortably inside
  /// every such threshold this app has met and is a whole short album track,
  /// so the common case is still exactly one request.
  ///
  /// A host policy rather than something a plugin asks for. A plugin that
  /// could dictate the host's request shapes would be driving its transport,
  /// which is the one thing the permission model exists to prevent.
  static const _chunkBytes = 8 * 1024 * 1024;

  /// How many times one range is asked for again after arriving short of its
  /// own promise.
  ///
  /// Not a transport retry in the ordinary sense — the request already
  /// succeeded with a `200`/`206` and a `Content-Length`. This is for when the
  /// connection closes before that many bytes actually arrive, which Google's
  /// video CDN in particular does under load: the stream ends cleanly, so
  /// nothing throws, and a short read looks exactly like the range having run
  /// past the end of the file. Three attempts is enough to ride out a bad
  /// connection without turning a truly unavailable file into a long hang.
  static const _rangeRetries = 3;

  /// Fetches [uri] into [target] and returns how many bytes landed.
  ///
  /// Ranges are requested until the server stops sending. A server that
  /// ignores `Range` answers `200` with the whole body, which this handles by
  /// noticing the status and stopping after one pass — the file is complete
  /// either way, and refusing to accept a complete file because it arrived in
  /// one piece would be pedantry.
  Future<int> _fetch(Uri uri, Map<String, String> headers, File target) async {
    final sink = target.openWrite();
    var written = 0;
    try {
      while (true) {
        final chunk = await _fetchRange(uri, headers, written);
        if (chunk == null) break; // A range past the end of the file.
        sink.add(chunk.bytes);
        written += chunk.bytes.length;

        // Either the server sent everything it had, or it ignored the range
        // and sent the whole file. Both mean there is nothing left to ask for.
        if (chunk.bytes.length < _chunkBytes || chunk.wholeBody) break;
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return written;
  }

  /// One range, starting at [from], retried while it arrives short of the
  /// length the response itself declared.
  ///
  /// Returns `null` for a `416` past the file's end — reachable only when the
  /// previous total was an exact multiple of the chunk size, meaning the
  /// download is finished rather than failed. Buffered in memory rather than
  /// streamed straight to disk: a short read has to be discarded and asked
  /// for again rather than left half-written, and one range is bounded at
  /// [_chunkBytes] regardless of how long the whole track runs.
  Future<_RangeChunk?> _fetchRange(
    Uri uri,
    Map<String, String> headers,
    int from,
  ) async {
    PluginDownloadException? lastFailure;
    for (var attempt = 0; attempt <= _rangeRetries; attempt++) {
      final request = http.Request('GET', uri);
      // Exactly what the plugin gave, plus the range. The SDK promises the
      // plugin's headers are sufficient on their own and that the host adds
      // no credentials of its own — adding a user agent here "to be safe" is
      // how a service that signed a URL for one client refuses to serve it
      // to another.
      request.headers
        ..addAll(headers)
        ..['range'] = 'bytes=$from-${from + _chunkBytes - 1}';

      final response = await _http.send(request);
      if (response.statusCode != 200 && response.statusCode != 206) {
        if (response.statusCode == 416 && from > 0) return null;
        throw PluginDownloadException(
          'The service refused the download (${response.statusCode}).',
        );
      }

      final bytes = <int>[];
      await for (final part in response.stream) {
        bytes.addAll(part);
      }

      // What this response promised for itself. A read short of that is the
      // connection closing before it finished, not the file ending — a real
      // end-of-file is the server saying so up front in `Content-Length`,
      // not saying one thing and delivering less of it.
      final expected = response.contentLength;
      if (expected != null && bytes.length < expected) {
        lastFailure = const PluginDownloadException(
          'The download connection closed before it finished.',
        );
        continue;
      }

      return _RangeChunk(bytes, wholeBody: response.statusCode == 200);
    }
    throw lastFailure!;
  }

  /// The container extension a source's bytes should be filed under.
  ///
  /// The mime type when the plugin declared one, because it is the only party
  /// that knows; the row's existing guess otherwise. It decides the filename's
  /// extension and therefore which parser [readAudioSpec] reaches for, so
  /// getting it wrong costs the quality numbers rather than the audio — the
  /// engine sniffs the stream regardless.
  String _formatFor(SwayvePlayableSource source, {required String fallback}) {
    final mime = source.mimeType?.toLowerCase();
    if (mime == null) return fallback;
    if (mime.contains('mp4') || mime.contains('m4a') || mime.contains('aac')) {
      return 'm4a';
    }
    if (mime.contains('webm') || mime.contains('opus')) return 'webm';
    if (mime.contains('mpeg') || mime.contains('mp3')) return 'mp3';
    if (mime.contains('flac')) return 'flac';
    if (mime.contains('wav')) return 'wav';
    return fallback;
  }

  void dispose() => _http.close();
}

/// The bytes one range request produced, and whether it ignored the range.
class _RangeChunk {
  const _RangeChunk(this.bytes, {required this.wholeBody});

  final List<int> bytes;

  /// Whether the server answered `200` with the whole file rather than
  /// honouring the range with a `206`.
  final bool wholeBody;
}
