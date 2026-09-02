import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../metadata/resolver/metadata_resolver.dart';
import '../metadata/resolver/metadata_query.dart';
import '../metadata/resolver/resolved_metadata.dart';
import '../models/track.dart';
import 'app_paths.dart';

/// The source which supplied the square artwork currently used by a track.
enum CanonicalArtworkSource { trusted, tidal, musicbrainz, plugin, fallback }

class CanonicalArtwork {
  const CanonicalArtwork({
    required this.path,
    required this.source,
    required this.confidence,
    required this.width,
    required this.height,
  });

  final String path;
  final CanonicalArtworkSource source;
  final int confidence;
  final int width;
  final int height;
}

/// Resolves and caches the best *square cover*. It has no knowledge of video
/// and must never be used to resolve a Canvas or other ambient visual.
class CanonicalArtworkResolver {
  CanonicalArtworkResolver({
    required this.metadata,
    required this.paths,
    http.Client? client,
    this.minimumConfidence = 90,
    this.minimumPixels = 800,
  }) : _client = client ?? http.Client();

  final MetadataResolver metadata;
  final AppPaths paths;
  final http.Client _client;
  final int minimumConfidence;
  final int minimumPixels;
  final Map<String, CanonicalArtwork> _memory = {};
  final Map<String, Future<CanonicalArtwork?>> _inFlight = {};
  final Map<String, Future<ResolvedMetadata>> _metadataInFlight = {};
  final Map<String, ResolvedMetadata> _metadataMemory = {};

  Future<CanonicalArtwork?> resolve(
    Track track, {
    Uri? pluginArtwork,
    String? existingPath,
  }) {
    final key = _key(track);
    final running = _inFlight[key];
    if (running != null) return running;
    final future = _resolveUncached(
      track,
      pluginArtwork: pluginArtwork,
      existingPath: existingPath,
    );
    _inFlight[key] = future;
    future.then(
      (_) => _inFlight.remove(key),
      onError: (Object error, StackTrace stack) {
        _inFlight.remove(key);
      },
    );
    return future;
  }

  Future<CanonicalArtwork?> _resolveUncached(
    Track track, {
    Uri? pluginArtwork,
    String? existingPath,
  }) async {
    final key = _key(track);
    Log.debug(
      LogSubsystem.artwork,
      'Canonical artwork lookup started',
      data: {
        'trackId': track.id,
        'pluginTrack': track.isPluginTrack,
        'hasPluginArtwork': pluginArtwork != null,
        'hasExistingArtwork': existingPath != null,
      },
    );
    final cached = _memory[key] ?? await _readCache(key);
    if (cached != null &&
        await File(cached.path).exists() &&
        _isUsableCover(cached.width, cached.height)) {
      _memory[key] = cached;
      Log.debug(
        LogSubsystem.artwork,
        'Canonical artwork cache hit',
        data: {
          'source': cached.source.name,
          'width': cached.width,
          'height': cached.height,
        },
      );
      return cached;
    }

    final existing = await _inspectExisting(existingPath);
    if (existing != null &&
        existing.source == CanonicalArtworkSource.trusted &&
        _isUsableCover(existing.width, existing.height)) {
      _memory[key] = existing;
      await _writeCache(key, existing);
      return existing;
    }

    // A square plugin image is already good enough for a cover. Validate it
    // before paying for a metadata request; landscape video thumbnails fall
    // through to the higher-quality lookup below.
    if (pluginArtwork != null) {
      final bytes = await _download(pluginArtwork);
      final size = _dimensions(bytes);
      if (bytes.isNotEmpty &&
          size != null &&
          _isUsableCover(size.$1, size.$2)) {
        final result = await _store(
          key,
          bytes,
          CanonicalArtworkSource.plugin,
          0,
          size.$1,
          size.$2,
        );
        _memory[key] = result;
        Log.debug(LogSubsystem.artwork, 'Square plugin artwork selected');
        return result;
      }
    }

    final resolved = await _resolveMetadata(MetadataQuery.fromTrack(track));
    Log.debug(
      LogSubsystem.artwork,
      'Artwork metadata sources completed',
      data: {
        'outcomes': {
          for (final entry in resolved.sourceOutcomes.entries)
            entry.key: switch (entry.value) {
              SourceAnswered(:final matchCount) => 'answered:$matchCount',
              SourceNoMatch() => 'no_match',
              SourceFailed(:final reason) =>
                'failed:${reason.length > 80 ? reason.substring(0, 80) : reason}',
            },
        },
        'candidates': resolved.candidates.length,
      },
    );
    for (final candidate in resolved.candidates) {
      Log.debug(
        LogSubsystem.artwork,
        'Artwork candidate scored',
        data: {
          'source': candidate.candidate.sourceId,
          'confidence': candidate.confidence,
          'hasArtwork': candidate.candidate.artwork != null,
          'hasDuration': candidate.candidate.duration != null,
          'hasAlbum': candidate.candidate.album != null,
        },
      );
    }
    final candidates = resolved.candidates
        .where((candidate) => candidate.candidate.artwork != null)
        .where((candidate) => candidate.confidence >= minimumConfidence)
        .toList();
    candidates.sort((a, b) {
      final priority = _priority(
        b.candidate.sourceId,
      ).compareTo(_priority(a.candidate.sourceId));
      return priority == 0 ? b.confidence.compareTo(a.confidence) : priority;
    });

    for (final scored in candidates) {
      final candidate = scored.candidate;
      final bytes = await _download(candidate.artwork!);
      final size = _dimensions(bytes);
      Log.debug(
        LogSubsystem.artwork,
        'Candidate artwork inspected',
        data: {
          'source': candidate.sourceId,
          'host': candidate.artwork!.host,
          'bytes': bytes.length,
          'width': size?.$1 ?? 0,
          'height': size?.$2 ?? 0,
          'accepted':
              size != null &&
              size.$1 >= minimumPixels &&
              size.$2 >= minimumPixels,
        },
      );
      if (size == null || !_isUsableCover(size.$1, size.$2)) {
        continue;
      }
      final result = await _store(
        key,
        bytes,
        _sourceFor(candidate.sourceId),
        scored.confidence,
        size.$1,
        size.$2,
      );
      _memory[key] = result;
      Log.info(
        LogSubsystem.artwork,
        'Canonical artwork selected',
        data: {
          'source': result.source.name,
          'confidence': result.confidence,
          'width': result.width,
          'height': result.height,
        },
      );
      return result;
    }

    // Playback refreshes may not have the original plugin URL on the Track
    // row. Recover it from the metadata answer, but only from a plugin
    // candidate; a weak TIDAL/MB artwork response must not be silently used as
    // the cover fallback.
    ScoredCandidate? pluginCandidate;
    for (final candidate in candidates) {
      if (_priority(candidate.candidate.sourceId) == 1) {
        pluginCandidate = candidate;
        break;
      }
    }
    if (pluginCandidate != null) {
      final bytes = await _download(pluginCandidate.candidate.artwork!);
      final size = _dimensions(bytes);
      if (bytes.isNotEmpty &&
          size != null &&
          _isUsableCover(size.$1, size.$2)) {
        final result = await _store(
          key,
          bytes,
          CanonicalArtworkSource.plugin,
          0,
          size.$1,
          size.$2,
        );
        _memory[key] = result;
        Log.debug(
          LogSubsystem.artwork,
          'Plugin artwork recovered from metadata',
        );
        return result;
      }
    }
    Log.debug(
      LogSubsystem.artwork,
      'No artwork replacement selected',
      data: {
        'hadExisting': existing != null,
        'pluginArtworkAvailable': pluginArtwork != null,
      },
    );
    // A plugin thumbnail is often a landscape video frame. It is useful as a
    // search-result decoration, but it is not a canonical cover and must not
    // be handed to playback or Now Playing. Do not return it here: callers
    // may otherwise preserve the stale path forever.
    return existing?.source == CanonicalArtworkSource.trusted ? existing : null;
  }

  bool _isUsableCover(int width, int height) =>
      width >= minimumPixels &&
      height >= minimumPixels &&
      (width - height).abs() <= (width > height ? width : height) ~/ 20;

  Future<ResolvedMetadata> _resolveMetadata(MetadataQuery query) {
    final key = [
      query.title?.trim().toLowerCase() ?? '',
      query.primaryArtist.trim().toLowerCase(),
      query.album?.trim().toLowerCase() ?? '',
      query.duration?.inSeconds ?? 0,
    ].join('\u001f');
    final cached = _metadataMemory[key];
    if (cached != null) return Future.value(cached);
    final running = _metadataInFlight[key];
    if (running != null) return running;
    final future = metadata.resolve(query);
    _metadataInFlight[key] = future;
    future.then(
      (value) {
        _metadataMemory[key] = value;
        _metadataInFlight.remove(key);
      },
      onError: (Object error, StackTrace stack) {
        _metadataInFlight.remove(key);
      },
    );
    return future;
  }

  int _priority(String source) {
    final id = source.toLowerCase();
    if (id == 'trusted' || id == 'local') return 4;
    if (id.contains('tidal')) return 3;
    if (id == 'musicbrainz' || id == 'coverartarchive') return 2;
    return 1;
  }

  CanonicalArtworkSource _sourceFor(String source) {
    final id = source.toLowerCase();
    if (id.contains('tidal')) return CanonicalArtworkSource.tidal;
    if (id == 'musicbrainz' || id == 'coverartarchive') {
      return CanonicalArtworkSource.musicbrainz;
    }
    return _priority(source) >= 4
        ? CanonicalArtworkSource.trusted
        : CanonicalArtworkSource.plugin;
  }

  Future<List<int>> _download(Uri uri) async {
    try {
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 12));
      Log.debug(
        LogSubsystem.artwork,
        'Artwork request completed',
        data: {
          'host': uri.host,
          'status': response.statusCode,
          'bytes': response.bodyBytes.length,
          'contentType': response.headers['content-type'] ?? '',
        },
      );
      return response.statusCode == 200 ? response.bodyBytes : const [];
    } catch (error) {
      Log.debug(
        LogSubsystem.artwork,
        'Artwork request failed',
        data: {'host': uri.host, 'error': error.runtimeType.toString()},
      );
      return const [];
    }
  }

  Future<CanonicalArtwork?> _inspectExisting(String? path) async {
    if (path == null) return null;
    List<int> bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (_) {
      return null;
    }
    final size = _dimensions(bytes);
    if (size == null) return null;
    final isPluginCache = path
        .replaceAll('\\', '/')
        .split('/')
        .last
        .startsWith('plugin-');
    return CanonicalArtwork(
      path: path,
      source: isPluginCache
          ? CanonicalArtworkSource.plugin
          : CanonicalArtworkSource.trusted,
      confidence: 100,
      width: size.$1,
      height: size.$2,
    );
  }

  Future<CanonicalArtwork> _store(
    String key,
    List<int> bytes,
    CanonicalArtworkSource source,
    int confidence,
    int width,
    int height,
  ) async {
    final path = paths.artworkFile('canonical-$key');
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    final result = CanonicalArtwork(
      path: path,
      source: source,
      confidence: confidence,
      width: width,
      height: height,
    );
    await _writeCache(key, result);
    return result;
  }

  String _key(Track track) => base64Url
      .encode(utf8.encode(track.mediaId ?? track.hash))
      .replaceAll('=', '');

  Future<void> _writeCache(String key, CanonicalArtwork value) async {
    final file = File('${paths.artworkFile('canonical-$key')}.json');
    await file.writeAsString(
      jsonEncode({
        'path': value.path,
        'source': value.source.name,
        'confidence': value.confidence,
        'width': value.width,
        'height': value.height,
      }),
    );
  }

  Future<CanonicalArtwork?> _readCache(String key) async {
    try {
      final json = jsonDecode(
        await File(
          '${paths.artworkFile('canonical-$key')}.json',
        ).readAsString(),
      );
      // Validate the shape and destructure in one step. The file on disk is
      // this app's own writing, but it is still a file: a truncated write or
      // a cache left behind by an older field set decodes to something that
      // isn't this record, and reading a field straight out of `dynamic`
      // would turn that into a `TypeError` thrown from a getter rather than
      // a cache miss.
      if (json case {
        'path': final String path,
        'source': final String source,
        'confidence': final int confidence,
        'width': final int width,
        'height': final int height,
      }) {
        return CanonicalArtwork(
          path: path,
          source: CanonicalArtworkSource.values.byName(source),
          confidence: confidence,
          width: width,
          height: height,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}

/// Returns dimensions for common PNG/JPEG/WebP images without decoding the
/// full bitmap. This prevents a tiny thumbnail from being accepted as a cover.
(int, int)? _dimensions(List<int> b) {
  if (b.length >= 24 && b[0] == 137 && b[1] == 80 && b[2] == 78 && b[3] == 71) {
    return (_u32(b, 16), _u32(b, 20));
  }
  if (b.length >= 30 &&
      b[0] == 82 &&
      b[1] == 73 &&
      b[2] == 70 &&
      b[3] == 70 &&
      b[8] == 87 &&
      b[9] == 69 &&
      b[10] == 66 &&
      b[11] == 80) {
    if (b[12] == 86 && b.length >= 30) return (_u24(b, 24), _u24(b, 27));
  }
  if (b.length < 4 || b[0] != 0xff || b[1] != 0xd8) return null;
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xff) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker >= 0xc0 && marker <= 0xc3 ||
        marker >= 0xc5 && marker <= 0xc7 ||
        marker >= 0xc9 && marker <= 0xcb ||
        marker >= 0xcd && marker <= 0xcf) {
      return (_u16(b, i + 7), _u16(b, i + 5));
    }
    if (i + 4 >= b.length) break;
    i += 2 + _u16(b, i + 2);
  }
  return null;
}

int _u16(List<int> b, int i) => (b[i] << 8) | b[i + 1];
int _u24(List<int> b, int i) => (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
int _u32(List<int> b, int i) =>
    (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
