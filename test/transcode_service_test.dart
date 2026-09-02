@Timeout(Duration(minutes: 3))
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/transcode/encoder.dart';
import 'package:music_sync/desktop/transcode/transcode_service.dart';
import 'package:path/path.dart' as p;

/// The encoder, run for real.
///
/// Everything else in this feature can be checked with fakes; this cannot. The
/// claims being made — that a converted album is a fraction of the size, that
/// the file is playable AAC, that the same source always produces the same
/// bytes — are claims about what ffmpeg actually does, and only ffmpeg can
/// settle them.
///
/// Skipped when no encoder is installed, which is a supported state for the
/// app and therefore a supported state for its tests. Run
/// `tool/fetch_ffmpeg.ps1` (Windows) or `tool/fetch_ffmpeg.sh` (Linux) to make
/// these run.
void main() {
  // Worked out before the tests are declared, so that a machine with no
  // encoder reports "skipped, and here is why" rather than a wall of failures
  // about a tool it was never told to install.
  final skipReason = _encoderMissingReason();

  group('encoding for a phone', skip: skipReason, () => _encodingTests());
}

void _encodingTests() {
  late Directory sandbox;
  late TranscodeService service;
  late File wav;
  late Track losslessTrack;

  const seconds = 8;
  const sampleRate = 44100;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_encode_');
    service = TranscodeService(
      cacheDir: Directory(p.join(sandbox.path, 'cache')),
    );
    await service.init();

    wav = File(p.join(sandbox.path, 'tone.wav'));
    wav.writeAsBytesSync(_sineWav(seconds: seconds, sampleRate: sampleRate));

    losslessTrack = Track(
      id: 'tone',
      hash: await hashFile(wav),
      title: 'A Tone',
      artist: 'A Generator',
      albumArtist: 'A Generator',
      album: 'Test Signals',
      duration: const Duration(seconds: seconds),
      format: 'wav',
      fileSize: wav.lengthSync(),
      sourcePath: wav.path,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      spec: const AudioSpec(
        codec: AudioCodec.pcm,
        sampleRate: sampleRate,
        bitDepth: 16,
        channels: 2,
        bitrate: sampleRate * 16 * 2,
      ),
    );
  });

  tearDown(() {
    service.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows may still hold a handle briefly; the temp dir is disposable.
    }
  });

  test('an encoder is found', () async {
    expect(service.isAvailable, isTrue, reason: service.lookup.message);
    expect(service.encoderVersion, isNotEmpty);
  });

  test('a lossless source becomes a much smaller AAC file', () async {
    final variant = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );

    expect(variant.converted, isTrue);
    expect(variant.format, 'm4a');
    expect(variant.profileId, SyncProfile.balanced.id);
    expect(variant.spec.codec, AudioCodec.aac);
    expect(variant.file.existsSync(), isTrue);

    // Eight seconds of 16-bit stereo PCM is ~1.4 MB; at 192 kbps it is ~190 KB.
    expect(variant.size, lessThan(losslessTrack.fileSize ~/ 4));
    expect(variant.size, await variant.file.length());

    // The container is what it says it is.
    final header = await variant.file.openRead(4, 8).first;
    expect(String.fromCharCodes(header), 'ftyp');
  });

  test('the hash describes the delivered bytes, not the source', () async {
    final variant = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );

    expect(variant.hash, isNot(losslessTrack.hash));
    expect(variant.hash, await hashFile(variant.file));
  });

  test(
    'the reported bitrate is measured, not the one that was requested',
    () async {
      final variant = await service.variantFor(
        track: losslessTrack,
        profile: SyncProfile.balanced,
      );

      // This is the invariant that matters: the number under a song title on a
      // phone comes from the bytes on disk. A target of 192 kbps is a ceiling
      // the encoder is free to come in under, and it does — simple material
      // genuinely costs fewer bits, and reporting 192 for a file that isn't
      // would be the kind of small lie this app avoids everywhere else.
      final fromBytes = variant.size * 8 / seconds;
      expect(variant.spec.bitrate, closeTo(fromBytes, fromBytes * 0.02));

      expect(
        variant.spec.bitrate,
        lessThanOrEqualTo(240000),
        reason: 'never meaningfully above the ceiling it was given',
      );
    },
  );

  test('a second request is served from the cache, unchanged', () async {
    final first = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );
    final before = service.convertedThisSession;

    final second = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );

    expect(second.hash, first.hash);
    expect(second.size, first.size);
    expect(second.file.path, first.file.path);
    expect(
      service.convertedThisSession,
      before,
      reason: 'nothing should have been encoded the second time',
    );
  });

  test('two profiles produce two different files', () async {
    final balanced = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );
    final saver = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.saver,
    );

    expect(saver.hash, isNot(balanced.hash));
    expect(saver.size, lessThan(balanced.size));
  });

  test('simultaneous requests for one song encode it once', () async {
    final results = await Future.wait([
      for (var i = 0; i < 5; i++)
        service.variantFor(track: losslessTrack, profile: SyncProfile.balanced),
    ]);

    expect(results.map((v) => v.hash).toSet(), hasLength(1));
    expect(
      service.convertedThisSession,
      1,
      reason: 'a phone reading ahead must not start five encoders',
    );
  });

  test('asking for the originals returns the source untouched', () async {
    final variant = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.original,
    );

    expect(variant.converted, isFalse);
    expect(variant.file.path, wav.path);
    expect(variant.hash, losslessTrack.hash);
    expect(variant.spec.codec, AudioCodec.pcm);
  });

  test('a lossy source is left alone by the default profile', () async {
    final mp3ish = losslessTrack.copyWith(
      format: 'mp3',
      spec: const AudioSpec(
        codec: AudioCodec.mp3,
        sampleRate: sampleRate,
        bitrate: 320000,
        channels: 2,
      ),
    );

    final variant = await service.variantFor(
      track: mp3ish,
      profile: SyncProfile.high,
    );

    expect(variant.converted, isFalse);
    expect(variant.profileId, SyncProfile.original.id);
  });

  test('the cache can be cleared and rebuilds itself', () async {
    await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );
    expect(await service.cacheSizeBytes(), greaterThan(0));

    final freed = await service.clearCache();
    expect(freed, greaterThan(0));
    expect(await service.cacheSizeBytes(), 0);

    final rebuilt = await service.variantFor(
      track: losslessTrack,
      profile: SyncProfile.balanced,
    );
    expect(rebuilt.file.existsSync(), isTrue);
  });

  test('a source that has vanished is reported, not crashed on', () async {
    wav.deleteSync();
    expect(
      () => service.variantFor(
        track: losslessTrack,
        profile: SyncProfile.balanced,
      ),
      throwsA(isA<TranscodeException>()),
    );
  });
}

/// Null when an encoder is usable, or the sentence explaining why not.
///
/// Synchronous on purpose: `skip:` has to be decided while the tests are being
/// declared, and this only has to answer the same question [findEncoder] does,
/// not do it as carefully.
String? _encoderMissingReason() {
  final exeName = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
  final candidates = <String>[
    p.join(p.dirname(Platform.resolvedExecutable), exeName),
    p.join(
      Directory.current.path,
      Platform.isWindows ? 'windows' : 'linux',
      'vendor',
      'ffmpeg',
      exeName,
    ),
    'ffmpeg',
  ];

  for (final candidate in candidates) {
    final isBareName = p.basename(candidate) == candidate;
    if (!isBareName && !File(candidate).existsSync()) continue;
    try {
      final result = Process.runSync(candidate, const ['-version']);
      if (result.exitCode == 0) return null;
    } on ProcessException {
      continue;
    }
  }

  return 'No ffmpeg found. Run ${Platform.isWindows ? 'tool/fetch_ffmpeg.ps1' : 'tool/fetch_ffmpeg.sh'} '
      'to exercise the encoder.';
}

/// A WAV file of a sine tone, written by hand so the test does not depend on
/// the thing it is testing to produce its own input.
Uint8List _sineWav({required int seconds, required int sampleRate}) {
  const channels = 2;
  const bytesPerSample = 2;
  final frames = seconds * sampleRate;
  final dataBytes = frames * channels * bytesPerSample;

  final out = BytesBuilder();
  void ascii(String value) => out.add(value.codeUnits);
  void u32(int value) => out.add([
    value & 0xff,
    (value >> 8) & 0xff,
    (value >> 16) & 0xff,
    (value >> 24) & 0xff,
  ]);
  void u16(int value) => out.add([value & 0xff, (value >> 8) & 0xff]);

  ascii('RIFF');
  u32(36 + dataBytes);
  ascii('WAVE');
  ascii('fmt ');
  u32(16);
  u16(1); // PCM
  u16(channels);
  u32(sampleRate);
  u32(sampleRate * channels * bytesPerSample);
  u16(channels * bytesPerSample);
  u16(8 * bytesPerSample);
  ascii('data');
  u32(dataBytes);

  final samples = Uint8List(dataBytes);
  final view = ByteData.view(samples.buffer);

  // Tones plus broadband noise. Pure sines are almost free to encode — a
  // 192 kbps target over two sine waves lands nearer 120 — so the noise is
  // what makes this behave like music and the resulting sizes mean anything.
  // The generator is a fixed-seed LCG rather than Random(), so the same input
  // is produced on every machine and a hash can be compared across runs.
  var seed = 0x2545F491;
  double noise() {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return (seed / 0x7fffffff) * 2 - 1;
  }

  for (var frame = 0; frame < frames; frame++) {
    final t = frame / sampleRate;
    final value =
        0.30 * math.sin(2 * math.pi * 440 * t) +
        0.20 * math.sin(2 * math.pi * 1319 * t) +
        0.35 * noise();
    final pcm = (value * 32767).round().clamp(-32768, 32767);
    for (var channel = 0; channel < channels; channel++) {
      view.setInt16(
        (frame * channels + channel) * bytesPerSample,
        pcm,
        Endian.little,
      );
    }
  }
  out.add(samples);

  return out.toBytes();
}
