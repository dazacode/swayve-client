import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/audio/audio_quality.dart';
import '../../core/audio/sync_profile.dart';
import '../../core/models/track.dart';
import '../../core/utils/file_hash.dart';
import 'encoder.dart';

/// The file a phone should actually receive for a track, and what it is.
///
/// Deliberately not just a path. A converted copy has a different hash, a
/// different size and a different codec from the source, and every one of those
/// has to reach the phone or it will verify the wrong checksum and describe
/// itself with the wrong numbers.
class AudioVariant {
  const AudioVariant({
    required this.file,
    required this.hash,
    required this.size,
    required this.spec,
    required this.format,
    required this.profileId,
    required this.converted,
  });

  final File file;

  /// SHA-256 of exactly these bytes. What the phone checks against.
  final String hash;

  final int size;

  /// What this file is, measured after the fact rather than assumed from the
  /// bitrate that was requested.
  final AudioSpec spec;

  /// Lowercase extension without the dot.
  final String format;

  /// The profile that produced it. [SyncProfile.original] when the source was
  /// sent unchanged, whatever the phone asked for.
  final String profileId;

  /// True when this came out of an encoder.
  final bool converted;
}

class TranscodeException implements Exception {
  TranscodeException(this.message);
  final String message;

  @override
  String toString() => 'TranscodeException: $message';
}

/// Converts music into something a phone has room for, once, and remembers it.
///
/// Encoding is far slower than the network it feeds — a LAN moves a converted
/// album in seconds, while producing it takes a couple of seconds per song —
/// so the cache is not an optimisation here, it is what makes the second sync,
/// the second phone and the re-download after a wipe instant instead of another
/// full evening. It is keyed by source hash, so retagging or renaming a file
/// never invalidates the encode, and changing its audio always does.
class TranscodeService extends ChangeNotifier {
  TranscodeService({
    required Directory cacheDir,
    this.cacheLimitBytes = _defaultCacheLimit,
  }) : _cacheDir = cacheDir;

  final Directory _cacheDir;

  /// How large the cache may grow before the least recently produced entries
  /// are dropped. They cost time to rebuild, never correctness.
  int cacheLimitBytes;

  static const _defaultCacheLimit = 8 * 1024 * 1024 * 1024;

  /// A stuck encoder must not hold a sync open forever. Long enough for an
  /// hour-long live recording on a slow disk, short enough to notice.
  static const _encodeTimeout = Duration(minutes: 10);

  Encoder? _encoder;
  EncoderLookup _lookup = const EncoderLookup.missing(
    EncoderProblem.notFound,
    null,
  );

  /// Conversions already running, so that two phones — or one phone reading
  /// ahead of itself — asking for the same song produce one encode and share
  /// its result.
  final Map<String, Future<AudioVariant>> _inFlight = {};

  int _converted = 0;
  bool _disposed = false;

  /// Encoding outlives widgets. A worker that finishes after the desktop
  /// controller has gone would otherwise notify a disposed notifier and turn a
  /// successful conversion into a crash.
  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  // ------------------------------------------------------------------ state

  bool get isAvailable => _encoder != null;
  EncoderLookup get lookup => _lookup;
  String? get encoderVersion => _encoder?.version;

  /// Songs being encoded right now, for the desktop to show that it is busy on
  /// a phone's behalf rather than appearing to idle through a long sync.
  int get activeConversions => _inFlight.length;

  bool get isConverting => _inFlight.isNotEmpty;

  /// Songs converted since the app started. Resets on launch, which is the
  /// honest scope for a number nothing persists.
  int get convertedThisSession => _converted;

  /// How many encoders may run at once.
  ///
  /// Audio encoding barely threads, so the way to use a modern desktop is more
  /// processes rather than a bigger one. Capped well below the core count: the
  /// computer is someone's computer, and a sync should not make it unusable
  /// while it runs.
  static int get maxParallelEncodes {
    final cores = Platform.numberOfProcessors;
    return (cores <= 2 ? 1 : (cores ~/ 2)).clamp(1, 4);
  }

  /// Held by every running encode, so that a phone reading far ahead queues
  /// rather than starting thirty ffmpeg processes at once.
  final List<Completer<void>> _waiting = [];
  int _running = 0;

  Future<void> _acquireSlot() async {
    if (_running < maxParallelEncodes) {
      _running++;
      return;
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    await turn.future;
  }

  void _releaseSlot() {
    if (_waiting.isNotEmpty) {
      // Hand the slot straight on rather than dropping the count and racing
      // for it; _running stays exactly at the number of live encoders.
      _waiting.removeAt(0).complete();
      return;
    }
    _running--;
  }

  // ------------------------------------------------------------------ setup

  Future<void> init({String? overridePath}) async {
    await _cacheDir.create(recursive: true);
    _lookup = await findEncoder(overridePath: overridePath);
    _encoder = _lookup.encoder;
    _notify();
  }

  // --------------------------------------------------------------- variants

  /// The file to serve for [track] under [profile], producing it if needed.
  ///
  /// Falls back to the original whenever converting is not possible or not
  /// worth it, and says so in the returned [AudioVariant] rather than pretending
  /// the request was honoured.
  Future<AudioVariant> variantFor({
    required Track track,
    required SyncProfile profile,
  }) async {
    final sourcePath = track.sourcePath;
    if (sourcePath == null) {
      throw TranscodeException('No source file is recorded for this track.');
    }
    final source = File(sourcePath);
    if (!source.existsSync()) {
      throw TranscodeException(
        'The source file is no longer on this computer.',
      );
    }

    if (!profile.shouldConvert(track.spec) || !isAvailable) {
      return _originalVariant(track, source);
    }

    final key = '${profile.id}/${track.hash}';
    final pending = _inFlight[key];
    if (pending != null) return pending;

    final work = _produce(track: track, source: source, profile: profile);
    _inFlight[key] = work;
    _notify();
    try {
      return await work;
    } finally {
      _inFlight.remove(key);
      _notify();
    }
  }

  Future<AudioVariant> _originalVariant(Track track, File source) async {
    // Size is read from disk rather than taken from the index: if the file has
    // been edited since the last scan, the length in the row is stale and a
    // phone would size its progress bar against a number that never arrives.
    final size = await source.length();
    return AudioVariant(
      file: source,
      hash: track.hash,
      size: size,
      spec: track.spec,
      format: track.format,
      profileId: SyncProfile.original.id,
      converted: false,
    );
  }

  Future<AudioVariant> _produce({
    required Track track,
    required File source,
    required SyncProfile profile,
  }) async {
    final cached = await _readCached(track: track, profile: profile);
    if (cached != null) return cached;

    final dir = Directory(p.join(_cacheDir.path, profile.id));
    await dir.create(recursive: true);

    final output = File(p.join(dir.path, '${track.hash}.m4a'));
    final partial = File('${output.path}.$pid.part');

    try {
      await _acquireSlot();
      try {
        await _runEncoder(
          source: source,
          target: partial,
          profile: profile,
          spec: track.spec,
        );
      } finally {
        _releaseSlot();
      }

      if (!partial.existsSync()) {
        throw TranscodeException('The encoder produced no file.');
      }
      final size = await partial.length();
      if (size <= 0) {
        throw TranscodeException('The encoder produced an empty file.');
      }

      final sourceSize = await source.length();
      if (size >= sourceSize) {
        // Converting made it bigger. Happens with very short tracks, and with
        // sources already encoded below the target. Sending the original is
        // both smaller and better, and the note stops this being rediscovered
        // on every sync.
        await _safeDelete(partial);
        await _writeMeta(track, profile, const {'passthrough': true});
        return await _originalVariant(track, source);
      }

      if (output.existsSync()) await _safeDelete(output);
      await partial.rename(output.path);

      final hash = await hashFile(output);
      final spec = _measuredSpec(
        profile: profile,
        source: track.spec,
        bytes: size,
        duration: track.duration,
      );

      await _writeMeta(track, profile, {
        'hash': hash,
        'size': size,
        'codec': spec.codec.name,
        'sampleRate': spec.sampleRate,
        'bitrate': spec.bitrate,
        'channels': spec.channels,
      });

      _converted++;
      unawaited(_enforceCacheLimit());

      return AudioVariant(
        file: output,
        hash: hash,
        size: size,
        spec: spec,
        format: SyncProfile.containerFormat,
        profileId: profile.id,
        converted: true,
      );
    } catch (error) {
      await _safeDelete(partial);
      if (error is TranscodeException) rethrow;
      throw TranscodeException('$error');
    }
  }

  /// What the encoder actually produced, rather than what it was asked for.
  ///
  /// The requested bitrate is a target; the file that lands is the fact. On a
  /// phone this number ends up under a song title, so it should come from the
  /// bytes.
  AudioSpec _measuredSpec({
    required SyncProfile profile,
    required AudioSpec source,
    required int bytes,
    required Duration duration,
  }) {
    final declared = profile.deliveredSpec(source);
    final seconds = duration.inMilliseconds / 1000;
    if (seconds <= 0) return declared;

    final measured = (bytes * 8 / seconds).round();
    return AudioSpec(
      codec: declared.codec,
      sampleRate: declared.sampleRate,
      bitrate: measured,
      channels: declared.channels,
    );
  }

  Future<void> _runEncoder({
    required File source,
    required File target,
    required SyncProfile profile,
    required AudioSpec spec,
  }) async {
    final encoder = _encoder;
    if (encoder == null) {
      throw TranscodeException('No encoder is available.');
    }

    final arguments = <String>[
      '-nostdin',
      '-hide_banner',
      '-loglevel', 'error',
      '-y',
      '-i', source.path,

      // The first audio stream and nothing else.
      '-map', '0:a:0',

      // Cover art is deliberately dropped. The phone already caches one image
      // per album and shows that everywhere, so a copy embedded in each of an
      // album's twelve tracks would be the same picture stored twelve times —
      // real space, spent on something nothing reads.
      '-vn',

      '-c:a', 'aac',
      '-b:a', '${profile.bitrate! ~/ 1000}k',

      // Tags travel. A song that arrives on a phone without its album is a
      // song nobody can find again.
      '-map_metadata', '0',

      // Named explicitly rather than inferred from the extension, because the
      // file being written is still `.part` at this point and ffmpeg would
      // have nothing to guess from.
      '-f', 'mp4',

      // Puts the MP4 index at the front, so a player can start without reading
      // to the end of the file first.
      '-movflags', '+faststart',

      // Leaves out the encoder's name and the time of encoding, which are the
      // only things that would otherwise differ between two runs over the same
      // song. Without this, clearing the cache would change every hash and
      // every phone would re-download a library identical to the one it has.
      '-fflags', '+bitexact',
      '-flags:a', '+bitexact',
    ];

    final targetRate = profile.resolvedSampleRate(spec);
    if ((spec.sampleRate ?? targetRate) > targetRate) {
      arguments.addAll(['-ar', '$targetRate']);
    }
    if ((spec.channels ?? 2) > 2) {
      arguments.addAll(['-ac', '2']);
    }

    arguments.add(target.path);

    final process = await Process.start(
      encoder.path,
      arguments,
      runInShell: false,
    );

    // ffmpeg writes progress and errors to stderr and will block on a full
    // pipe if nobody is reading it.
    final errorOutput = StringBuffer();
    final draining = process.stderr
        .transform(const SystemEncoding().decoder)
        .forEach(errorOutput.write);
    unawaited(process.stdout.drain<void>());

    int exitCode;
    try {
      exitCode = await process.exitCode.timeout(_encodeTimeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      throw TranscodeException(
        'The encoder did not finish within ${_encodeTimeout.inMinutes} minutes.',
      );
    }

    await draining.catchError((_) {});

    if (exitCode != 0) {
      final detail = errorOutput.toString().trim().split('\n').last;
      throw TranscodeException(
        detail.isEmpty ? 'The encoder failed (exit $exitCode).' : detail,
      );
    }
  }

  // ------------------------------------------------------------------ cache

  File _metaFile(Track track, SyncProfile profile) =>
      File(p.join(_cacheDir.path, profile.id, '${track.hash}.json'));

  Future<void> _writeMeta(
    Track track,
    SyncProfile profile,
    Map<String, Object?> body,
  ) async {
    try {
      final file = _metaFile(track, profile);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(body), flush: true);
    } catch (_) {
      // The cache is a convenience. Failing to describe an entry costs one
      // re-encode later and nothing else, so it must never fail a transfer.
    }
  }

  /// Returns a previously produced variant, or null if there isn't a usable one.
  Future<AudioVariant?> _readCached({
    required Track track,
    required SyncProfile profile,
  }) async {
    final meta = _metaFile(track, profile);
    if (!meta.existsSync()) return null;

    Map<String, Object?> json;
    try {
      final decoded = jsonDecode(await meta.readAsString());
      if (decoded is! Map<String, Object?>) return null;
      json = decoded;
    } catch (_) {
      return null;
    }

    final sourcePath = track.sourcePath;
    if (json['passthrough'] == true) {
      if (sourcePath == null) return null;
      return _originalVariant(track, File(sourcePath));
    }

    final audio = File(p.join(_cacheDir.path, profile.id, '${track.hash}.m4a'));
    if (!audio.existsSync()) return null;

    final size = json['size'] as int?;
    final hash = json['hash'] as String?;
    if (size == null || hash == null) return null;

    // The note and the file have to agree. If they don't, something truncated
    // the file after it was written and re-encoding is the honest answer.
    if (await audio.length() != size) return null;

    // Keep the entry looking recently used, so the size sweep drops the music
    // nobody syncs rather than the album on every phone in the house.
    try {
      await audio.setLastModified(DateTime.now());
    } catch (_) {
      // Best effort; a read-only cache still serves.
    }

    return AudioVariant(
      file: audio,
      hash: hash,
      size: size,
      spec: AudioSpec(
        codec: AudioCodec.fromName(json['codec'] as String?),
        sampleRate: json['sampleRate'] as int?,
        bitrate: json['bitrate'] as int?,
        channels: json['channels'] as int?,
      ),
      format: SyncProfile.containerFormat,
      profileId: profile.id,
      converted: true,
    );
  }

  /// Bytes currently held in the cache.
  Future<int> cacheSizeBytes() async {
    if (!_cacheDir.existsSync()) return 0;
    var total = 0;
    await for (final entity in _cacheDir.list(recursive: true)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {
          // Vanished mid-walk. Not counting it is the right answer.
        }
      }
    }
    return total;
  }

  /// Drops everything. The next sync rebuilds whatever it still needs.
  Future<int> clearCache() async {
    final freed = await cacheSizeBytes();
    if (_cacheDir.existsSync()) {
      try {
        await _cacheDir.delete(recursive: true);
      } catch (_) {
        return 0;
      }
    }
    await _cacheDir.create(recursive: true);
    _notify();
    return freed;
  }

  Future<void> _enforceCacheLimit() async {
    try {
      // Only the audio files are candidates. An entry is a `.m4a` and the
      // `.json` describing it, and they have to leave together — dropping a
      // note on its own would leave audio nothing can read, and dropping audio
      // on its own would leave a note pointing at nothing.
      final entries = <({File audio, int size, DateTime touched})>[];
      var total = 0;

      await for (final entity in _cacheDir.list(recursive: true)) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          total += stat.size;
          if (entity.path.endsWith('.m4a')) {
            entries.add((
              audio: entity,
              size: stat.size,
              touched: stat.modified,
            ));
          }
        } catch (_) {
          continue;
        }
      }

      if (total <= cacheLimitBytes) return;

      // Oldest first. A cache hit touches its file, so what goes is what no
      // phone has asked for in the longest time.
      entries.sort((a, b) => a.touched.compareTo(b.touched));

      for (final entry in entries) {
        if (total <= cacheLimitBytes) break;
        final meta = File('${p.withoutExtension(entry.audio.path)}.json');
        final metaSize = meta.existsSync() ? await meta.length() : 0;

        // The note goes first: a crash between the two leaves an unreferenced
        // audio file that the next sweep collects, rather than a note that
        // promises a file which is no longer there.
        await _safeDelete(meta);
        await _safeDelete(entry.audio);
        total -= entry.size + metaSize;
      }
    } catch (_) {
      // Running over the limit is a housekeeping failure, not a sync failure.
    }
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {
      // Locked by a reader; the next sweep gets it.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
