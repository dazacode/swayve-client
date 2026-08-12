/// What a file actually is, measured rather than assumed.
///
/// An extension is not a quality claim: `.m4a` is ALAC as often as it is AAC,
/// and a 24-bit master downsampled by a careless converter still ends in
/// `.flac`. Everything here comes from the file's own headers, read at scan
/// time, so a "Lossless" badge in this app means the bits say so.
library;

import 'output_route.dart';

/// How the audio was encoded.
enum AudioCodec {
  flac,
  alac,

  /// Uncompressed PCM in a WAV container.
  pcm,
  mp3,
  aac,
  unknown;

  /// True when decoding returns exactly what was encoded.
  bool get isLossless =>
      this == AudioCodec.flac || this == AudioCodec.alac || this == AudioCodec.pcm;

  String get label => switch (this) {
        AudioCodec.flac => 'FLAC',
        AudioCodec.alac => 'ALAC',
        AudioCodec.pcm => 'WAV',
        AudioCodec.mp3 => 'MP3',
        AudioCodec.aac => 'AAC',
        AudioCodec.unknown => 'Audio',
      };

  static AudioCodec fromName(String? value) => switch (value) {
        'flac' => AudioCodec.flac,
        'alac' => AudioCodec.alac,
        'pcm' => AudioCodec.pcm,
        'mp3' => AudioCodec.mp3,
        'aac' => AudioCodec.aac,
        _ => AudioCodec.unknown,
      };

  /// Best guess from a container extension, for files indexed before the
  /// header reader existed. Deliberately conservative: `.m4a` could be either
  /// codec, so it reports the lossy one rather than promising lossless.
  static AudioCodec fromExtension(String extension) =>
      switch (extension.toLowerCase()) {
        'flac' => AudioCodec.flac,
        'wav' => AudioCodec.pcm,
        'mp3' => AudioCodec.mp3,
        'm4a' || 'aac' => AudioCodec.aac,
        _ => AudioCodec.unknown,
      };
}

/// Where a file sits, once its numbers are known.
enum QualityTier {
  /// Lossless above CD: more than 16 bits, or faster than 48 kHz.
  hiRes,

  /// Lossless at CD resolution.
  lossless,

  /// Lossy, but at a rate where most people stop hearing the difference.
  highLossy,

  /// Lossy at a rate where they don't.
  standardLossy,

  /// Not enough information to say.
  unknown;

  String get label => switch (this) {
        QualityTier.hiRes => 'Hi-Res Lossless',
        QualityTier.lossless => 'Lossless',
        QualityTier.highLossy => 'High quality',
        QualityTier.standardLossy => 'Compressed',
        QualityTier.unknown => 'Unknown',
      };

  /// Short form for a badge next to a track.
  String get shortLabel => switch (this) {
        QualityTier.hiRes => 'HI-RES',
        QualityTier.lossless => 'LOSSLESS',
        QualityTier.highLossy => 'HIGH',
        QualityTier.standardLossy => 'LOSSY',
        QualityTier.unknown => '',
      };

  bool get isLossless =>
      this == QualityTier.hiRes || this == QualityTier.lossless;
}

/// The measured properties of one file's audio stream.
class AudioSpec {
  const AudioSpec({
    this.codec = AudioCodec.unknown,
    this.sampleRate,
    this.bitDepth,
    this.bitrate,
    this.channels,
  });

  static const AudioSpec unknown = AudioSpec();

  final AudioCodec codec;

  /// Samples per second, e.g. 44100.
  final int? sampleRate;

  /// Bits per sample. Only meaningful for lossless formats — a lossy codec
  /// has no such thing, and reporting one would be an invention.
  final int? bitDepth;

  /// Bits per second. For lossless files this varies with the music.
  final int? bitrate;

  final int? channels;

  bool get isEmpty =>
      codec == AudioCodec.unknown &&
      sampleRate == null &&
      bitDepth == null &&
      bitrate == null;

  QualityTier get tier {
    if (codec.isLossless) {
      final rate = sampleRate ?? 44100;
      final depth = bitDepth ?? 16;
      if (depth > 16 || rate > 48000) return QualityTier.hiRes;
      return QualityTier.lossless;
    }
    if (codec == AudioCodec.unknown && bitrate == null) {
      return QualityTier.unknown;
    }
    final rate = bitrate ?? 0;
    // 256 kbps AAC is where Apple Music's lossy tier sits, and it's a fair
    // place to stop calling a file compromised.
    if (rate >= 256000) return QualityTier.highLossy;
    return QualityTier.standardLossy;
  }

  /// "24-bit / 96 kHz" for lossless, "320 kbps" for lossy — whichever number
  /// actually describes the file.
  String get detailLine {
    final parts = <String>[];
    if (codec.isLossless) {
      if (bitDepth != null) parts.add('$bitDepth-bit');
      if (sampleRate != null) parts.add(_formatRate(sampleRate!));
    } else {
      if (bitrate != null) parts.add('${(bitrate! / 1000).round()} kbps');
      if (sampleRate != null) parts.add(_formatRate(sampleRate!));
    }
    if (parts.isEmpty) return codec.label;
    return '${codec.label} · ${parts.join(' / ')}';
  }

  /// The badge text: "FLAC 24/96", "MP3 320".
  String get badge {
    if (codec.isLossless && bitDepth != null && sampleRate != null) {
      return '${codec.label} $bitDepth/${(sampleRate! / 1000).round()}';
    }
    if (!codec.isLossless && bitrate != null) {
      return '${codec.label} ${(bitrate! / 1000).round()}';
    }
    return codec.label;
  }

  Map<String, Object?> toJson() => {
        'codec': codec.name,
        'sampleRate': sampleRate,
        'bitDepth': bitDepth,
        'bitrate': bitrate,
        'channels': channels,
      };

  static AudioSpec fromJson(Map<String, Object?> json) => AudioSpec(
        codec: AudioCodec.fromName(json['codec'] as String?),
        sampleRate: json['sampleRate'] as int?,
        bitDepth: json['bitDepth'] as int?,
        bitrate: json['bitrate'] as int?,
        channels: json['channels'] as int?,
      );

  @override
  bool operator ==(Object other) =>
      other is AudioSpec &&
      other.codec == codec &&
      other.sampleRate == sampleRate &&
      other.bitDepth == bitDepth &&
      other.bitrate == bitrate &&
      other.channels == channels;

  @override
  int get hashCode => Object.hash(codec, sampleRate, bitDepth, bitrate, channels);

  @override
  String toString() => 'AudioSpec($detailLine)';
}

String _formatRate(int hertz) {
  final khz = hertz / 1000;
  final text = khz == khz.roundToDouble()
      ? khz.round().toString()
      : khz.toStringAsFixed(1);
  return '$text kHz';
}

/// How many times the audio gets compressed on its way to the listener.
///
/// This is the whole argument for a local library, reduced to a number anyone
/// can check. Streaming starts from a compressed file and then re-compresses
/// it for a wireless link. Starting from the master costs one stage less, and
/// on a wire it costs none at all.
class SignalPath {
  const SignalPath({
    required this.spec,
    required this.output,
    this.sourceSpec,
  });

  /// What is actually being played on this device.
  final AudioSpec spec;

  final OutputKind output;

  /// What the computer holds, when the file here was made from it rather than
  /// copied from it.
  ///
  /// Null when this device has the original. Set on a phone that received a
  /// converted copy — and it has to be set, because a 320 kbps MP3 turned into
  /// 128 kbps AAC has been through two encoders, and [spec] alone can only ever
  /// admit to the second one.
  final AudioSpec? sourceSpec;

  /// True when this device's file came out of an encoder rather than off the
  /// computer unchanged.
  bool get isReencoded => sourceSpec != null && sourceSpec != spec;

  /// Lossy stages between the recording and the ear.
  int get generations {
    final origin = sourceSpec ?? spec;
    var count = 0;
    if (!origin.codec.isLossless && origin.codec != AudioCodec.unknown) count++;
    if (isReencoded &&
        !spec.codec.isLossless &&
        spec.codec != AudioCodec.unknown) {
      count++;
    }
    if (output.isLossyLink) count++;
    return count;
  }

  /// True when nothing between the file and the drivers throws information
  /// away — a lossless file down a wire.
  bool get isTransparent => generations == 0;

  /// The same journey on a streaming service, for comparison.
  ///
  /// Their catalogue is lossy on every tier that most people are actually on,
  /// so the count starts at one before the link is even considered.
  int get streamingGenerations => output.isLossyLink ? 2 : 1;

  /// A sentence that is true, checkable and worth reading.
  String get summary {
    if (isTransparent) {
      return 'Nothing between this file and your ears compresses it. '
          'No streaming tier can do that over any connection.';
    }
    if (generations == 1 && output.isLossyLink && spec.codec.isLossless) {
      return 'Compressed once, by the wireless link itself. A streaming app '
          'compresses twice: their file, then the same link.';
    }
    if (isReencoded) {
      // The device converted this to fit, and that is worth saying plainly
      // rather than letting a bitrate badge imply it was always this size.
      final origin = sourceSpec!;
      if (origin.codec.isLossless) {
        return 'Made from the lossless copy on your computer to save space '
            'here. Compressed once${output.isLossyLink ? ', then again by the '
                'wireless link' : ' — the wire adds nothing on top'}.';
      }
      return 'Compressed twice before it reached this phone: once when the '
          'file was made, once when it was converted to fit. Raising the '
          'download quality removes the second.';
    }
    if (generations == 1) {
      return 'Compressed once, when this file was made. The connection to your '
          'headphones adds nothing on top.';
    }
    return 'Compressed twice: once in this file, once by the wireless link. '
        'A lossless copy of this album would remove the first.';
  }
}
