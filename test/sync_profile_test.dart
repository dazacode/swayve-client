import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';

/// What each quality setting is prepared to do to a file.
///
/// The rules matter more than the bitrates. Sending a phone a *worse* copy of
/// something it could have had unchanged, or a *bigger* one, are both real
/// failures that a bitrate comparison alone would let through — so those are
/// what these check.
void main() {
  const flac = AudioSpec(
    codec: AudioCodec.flac,
    sampleRate: 44100,
    bitDepth: 16,
    bitrate: 900000,
    channels: 2,
  );
  const hiRes = AudioSpec(
    codec: AudioCodec.flac,
    sampleRate: 96000,
    bitDepth: 24,
    bitrate: 4600000,
    channels: 2,
  );
  const mp3_320 = AudioSpec(
    codec: AudioCodec.mp3,
    sampleRate: 44100,
    bitrate: 320000,
    channels: 2,
  );
  const mp3_128 = AudioSpec(
    codec: AudioCodec.mp3,
    sampleRate: 44100,
    bitrate: 128000,
    channels: 2,
  );

  group('what gets converted', () {
    test('Original touches nothing at all', () {
      for (final source in [flac, hiRes, mp3_320, mp3_128]) {
        expect(SyncProfile.original.shouldConvert(source), isFalse);
      }
    });

    test('every converting profile takes lossless sources', () {
      for (final profile in [
        SyncProfile.high,
        SyncProfile.balanced,
        SyncProfile.saver,
      ]) {
        expect(profile.shouldConvert(flac), isTrue, reason: profile.id);
        expect(profile.shouldConvert(hiRes), isTrue, reason: profile.id);
      }
    });

    test('High never puts already-lossy audio through a second encoder', () {
      // The whole point of the default: a third of the space back, and not one
      // file compressed twice.
      expect(SyncProfile.high.shouldConvert(mp3_320), isFalse);
      expect(SyncProfile.high.shouldConvert(mp3_128), isFalse);
      expect(SyncProfile.high.mayCompressTwice, isFalse);
    });

    test(
      'the lower profiles will re-encode a lossy file that is big enough',
      () {
        for (final profile in [SyncProfile.balanced, SyncProfile.saver]) {
          expect(profile.shouldConvert(mp3_320), isTrue, reason: profile.id);
          expect(profile.mayCompressTwice, isTrue, reason: profile.id);
        }
      },
    );

    test('but not one already at or near the target', () {
      // 128 kbps MP3 to 128 kbps AAC costs a generation of loss and saves
      // nothing. The margin exists precisely to refuse this.
      expect(SyncProfile.saver.shouldConvert(mp3_128), isFalse);

      const mp3_160 = AudioSpec(codec: AudioCodec.mp3, bitrate: 160000);
      expect(SyncProfile.saver.shouldConvert(mp3_160), isFalse);
      expect(SyncProfile.balanced.shouldConvert(mp3_160), isFalse);
    });

    test('a 256 kbps target leaves ordinary MP3s alone, which is why the '
        'middle tier converts at 192 instead', () {
      // Almost nobody's MP3s are above 320, so nothing clears a 256 kbps
      // target by enough to be worth it. A "lossless only" middle tier would
      // therefore have saved almost exactly what High saves, and earned its
      // place on the list by doing nothing.
      expect(SyncProfile.high.shouldConvert(mp3_320), isFalse);
      expect(SyncProfile.balanced.shouldConvert(mp3_320), isTrue);
    });

    test('a file nothing is known about is sent as it is', () {
      // Rows indexed before the header reader existed. Guessing could mean
      // re-encoding something already small, and being wrong here is worse
      // than being slow.
      const unknown = AudioSpec();
      for (final profile in SyncProfile.values) {
        expect(profile.shouldConvert(unknown), isFalse, reason: profile.id);
      }
    });
  });

  group('what the phone ends up holding', () {
    test('a converted file is described as AAC at the target rate', () {
      final delivered = SyncProfile.balanced.deliveredSpec(flac);
      expect(delivered.codec, AudioCodec.aac);
      expect(delivered.bitrate, 192000);
      expect(delivered.sampleRate, 44100);
      expect(delivered.tier.isLossless, isFalse);
    });

    test('hi-res is brought down to 48 kHz, not carried at 96', () {
      expect(SyncProfile.balanced.deliveredSpec(hiRes).sampleRate, 48000);
    });

    test('an untouched file keeps its own description exactly', () {
      expect(SyncProfile.high.deliveredSpec(mp3_320), mp3_320);
      expect(SyncProfile.balanced.deliveredSpec(mp3_128), mp3_128);
      expect(SyncProfile.original.deliveredSpec(flac), flac);
    });
  });

  group('size estimates', () {
    const fourMinutes = Duration(minutes: 4);

    test('converting a lossless album is the large saving', () {
      const sourceBytes = 40 * 1024 * 1024;
      final estimate = SyncProfile.balanced.estimateBytes(
        source: flac,
        duration: fourMinutes,
        sourceBytes: sourceBytes,
      );
      // 192 kbps for four minutes is a little under 6 MB.
      expect(estimate, lessThan(7 * 1024 * 1024));
      expect(estimate, greaterThan(5 * 1024 * 1024));
    });

    test('an estimate never claims a file grew', () {
      // A short track where the container overhead outweighs the saving. The
      // transcoder sends the original in this case, so the estimate has to
      // agree with it or the storage screen drifts from the disk.
      const tiny = 64 * 1024;
      final estimate = SyncProfile.saver.estimateBytes(
        source: flac,
        duration: const Duration(seconds: 30),
        sourceBytes: tiny,
      );
      expect(estimate, tiny);
    });

    test('a file that is not converted is estimated at its own size', () {
      const sourceBytes = 9 * 1024 * 1024;
      expect(
        SyncProfile.high.estimateBytes(
          source: mp3_320,
          duration: fourMinutes,
          sourceBytes: sourceBytes,
        ),
        sourceBytes,
      );
    });
  });

  test('an unknown id falls back to the default rather than throwing', () {
    expect(SyncProfile.fromId('nonsense').id, SyncProfile.fallback.id);
    expect(SyncProfile.fromId(null).id, SyncProfile.fallback.id);
    expect(SyncProfile.fromId('high').id, SyncProfile.high.id);
  });

  test('the default saves space without ever compressing anything twice', () {
    // The one property the out-of-the-box setting has to have. Someone who
    // never opens the quality screen should still get most of the saving, and
    // should never have a second generation of loss applied to their music
    // because of a default they did not choose.
    expect(SyncProfile.fallback.convertsAnything, isTrue);
    expect(SyncProfile.fallback.mayCompressTwice, isFalse);
  });
}
