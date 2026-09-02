/// Reads the numbers that decide a file's quality out of its own headers.
///
/// The tag reader the scanner already uses reports a sample rate and a bitrate,
/// but not bit depth, and it cannot tell ALAC from AAC — both live in `.m4a`,
/// one is lossless and the other isn't. Since the whole "better than streaming"
/// claim rests on those numbers being true, they're read directly here.
///
/// Every parser is bounded, reads a few kilobytes at most, and returns null
/// rather than throwing. A file this can't understand simply keeps whatever the
/// tag reader guessed.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'audio_quality.dart';

/// Reads what [file] really contains.
///
/// [taggedSampleRate] and [taggedBitrate] come from the tag reader and are used
/// where the container itself doesn't say — MP3 in particular, whose bitrate is
/// a property of the frames rather than a header field.
AudioSpec readAudioSpec(
  File file, {
  int? taggedSampleRate,
  int? taggedBitrate,
  Duration? duration,
}) {
  final extension = p.extension(file.path).toLowerCase().replaceFirst('.', '');

  AudioSpec? parsed;
  try {
    parsed = switch (extension) {
      'flac' => _readFlac(file),
      'wav' => _readWav(file),
      'm4a' || 'aac' || 'mp4' => _readMp4(file),
      _ => null,
    };
  } on FileSystemException {
    parsed = null;
  } on RangeError {
    // A truncated or malformed header. The tagged values still stand.
    parsed = null;
  }

  final codec = parsed?.codec ?? AudioCodec.fromExtension(extension);
  final sampleRate = parsed?.sampleRate ?? taggedSampleRate;
  final bitDepth = parsed?.bitDepth;

  // Lossless bitrate isn't a header field — it's just how big the file turned
  // out. Deriving it from size and duration is both accurate and free.
  var bitrate = parsed?.bitrate ?? taggedBitrate;
  if (bitrate == null && duration != null && duration.inMilliseconds > 0) {
    try {
      final bytes = file.lengthSync();
      bitrate = (bytes * 8000 / duration.inMilliseconds).round();
    } on FileSystemException {
      bitrate = null;
    }
  }

  return AudioSpec(
    codec: codec,
    sampleRate: sampleRate,
    // A lossy codec has no bit depth; carrying one would be an invention.
    bitDepth: codec.isLossless ? bitDepth : null,
    bitrate: bitrate,
    channels: parsed?.channels,
  );
}

/// Reads the first [length] bytes of a file without loading the whole thing.
Uint8List _head(File file, int length) {
  final handle = file.openSync();
  try {
    return handle.readSync(length);
  } finally {
    handle.closeSync();
  }
}

// ------------------------------------------------------------------- FLAC

/// FLAC's STREAMINFO block, which is always the first metadata block and is
/// always at the same place: 4 bytes of magic, a 4-byte block header, then the
/// fields. The ones we want are packed as bit fields rather than bytes.
AudioSpec? _readFlac(File file) {
  final bytes = _head(file, 42);
  if (bytes.length < 26) return null;
  if (bytes[0] != 0x66 ||
      bytes[1] != 0x4C ||
      bytes[2] != 0x61 ||
      bytes[3] != 0x43) {
    return null; // Not "fLaC".
  }

  // Skip the magic (4), the block header (4), and the block/frame sizes (10).
  const offset = 18;
  final b0 = bytes[offset];
  final b1 = bytes[offset + 1];
  final b2 = bytes[offset + 2];
  final b3 = bytes[offset + 3];

  // 20 bits of sample rate, 3 of channel count, 5 of bit depth, in that order.
  final sampleRate = (b0 << 12) | (b1 << 4) | (b2 >> 4);
  final channels = ((b2 >> 1) & 0x07) + 1;
  final bitDepth = (((b2 & 0x01) << 4) | (b3 >> 4)) + 1;

  if (sampleRate <= 0) return null;

  return AudioSpec(
    codec: AudioCodec.flac,
    sampleRate: sampleRate,
    bitDepth: bitDepth,
    channels: channels,
  );
}

// -------------------------------------------------------------------- WAV

/// Walks the RIFF chunk list looking for `fmt `.
///
/// The chunk is nearly always first, but writers are free to put other chunks
/// ahead of it, so this walks rather than assuming an offset.
AudioSpec? _readWav(File file) {
  final bytes = _head(file, 4096);
  if (bytes.length < 44) return null;

  final data = ByteData.sublistView(bytes);
  if (_fourCc(bytes, 0) != 'RIFF' || _fourCc(bytes, 8) != 'WAVE') return null;

  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final id = _fourCc(bytes, offset);
    final size = data.getUint32(offset + 4, Endian.little);
    final body = offset + 8;

    if (id == 'fmt ' && body + 16 <= bytes.length) {
      final channels = data.getUint16(body + 2, Endian.little);
      final sampleRate = data.getUint32(body + 4, Endian.little);
      final byteRate = data.getUint32(body + 8, Endian.little);
      final bitDepth = data.getUint16(body + 14, Endian.little);
      if (sampleRate <= 0) return null;
      return AudioSpec(
        codec: AudioCodec.pcm,
        sampleRate: sampleRate,
        bitDepth: bitDepth,
        bitrate: byteRate * 8,
        channels: channels,
      );
    }

    // Chunks are padded to an even length.
    offset = body + size + (size.isOdd ? 1 : 0);
    if (size <= 0) break;
  }
  return null;
}

// -------------------------------------------------------------------- MP4

/// Finds the codec inside an MP4 container.
///
/// `.m4a` says nothing about what's inside: Apple uses it for both AAC and
/// ALAC. The answer is in the sample description box, reached by walking
/// `moov → trak → mdia → minf → stbl → stsd`. Only box headers are read on the
/// way down, so this stays cheap even when `moov` sits after the audio.
AudioSpec? _readMp4(File file) {
  final handle = file.openSync();
  try {
    final length = handle.lengthSync();
    final moov = _findBox(handle, 'moov', start: 0, end: length);
    if (moov == null) return null;

    final path = ['trak', 'mdia', 'minf', 'stbl', 'stsd'];
    var range = moov;
    for (final name in path) {
      final found = _findBox(handle, name, start: range.$1, end: range.$2);
      if (found == null) return null;
      range = found;
    }

    // stsd: 4 bytes of version/flags, 4 of entry count, then the entries.
    final entryStart = range.$1 + 8;
    if (entryStart + 16 > range.$2) return null;

    handle.setPositionSync(entryStart);
    final entry = handle.readSync(range.$2 - entryStart);
    if (entry.length < 36) return null;

    final format = _fourCc(entry, 4);
    final data = ByteData.sublistView(entry);

    // AudioSampleEntry: 8 header, 6 reserved, 2 data reference index, then
    // 8 bytes of version/revision/vendor, channels, sample size, 4 bytes of
    // compression id and packet size, then the sample rate as 16.16 fixed.
    final channels = data.getUint16(24);
    final sampleSize = data.getUint16(26);
    final sampleRate = data.getUint32(32) >> 16;

    if (format == 'alac') {
      // The sample entry lies about 24-bit ALAC — it reports 16. The real
      // figures live in the ALACSpecificConfig box that follows.
      final config = _alacConfig(entry, 36);
      return AudioSpec(
        codec: AudioCodec.alac,
        sampleRate: config?.$1 ?? (sampleRate > 0 ? sampleRate : null),
        bitDepth: config?.$2 ?? sampleSize,
        bitrate: config?.$3,
        channels: channels,
      );
    }

    if (format == 'mp4a') {
      return AudioSpec(
        codec: AudioCodec.aac,
        sampleRate: sampleRate > 0 ? sampleRate : null,
        channels: channels,
      );
    }

    return null;
  } on FileSystemException {
    return null;
  } finally {
    handle.closeSync();
  }
}

/// Pulls sample rate, bit depth and average bitrate out of an ALAC config box.
(int, int, int)? _alacConfig(Uint8List entry, int from) {
  // Look for the `alac` child box holding the config.
  var offset = from;
  final data = ByteData.sublistView(entry);
  while (offset + 8 <= entry.length) {
    final size = data.getUint32(offset);
    final name = _fourCc(entry, offset + 4);
    if (size < 8) return null;

    if (name == 'alac' && offset + 36 <= entry.length) {
      // 8 header + 4 version/flags, then: frameLength(4), compatibleVersion(1),
      // bitDepth(1), pb/mb/kb(3), channels(1), maxRun(2), maxFrameBytes(4),
      // avgBitRate(4), sampleRate(4).
      final body = offset + 12;
      final bitDepth = entry[body + 5];
      final bitrate = data.getUint32(body + 20);
      final sampleRate = data.getUint32(body + 24);
      if (sampleRate <= 0) return null;
      return (sampleRate, bitDepth, bitrate);
    }

    offset += size;
  }
  return null;
}

/// Finds a box by name within `[start, end)`, returning its body's range.
///
/// Returns `(bodyStart, bodyEnd)`, i.e. the contents without the header, which
/// is what the next step down the path needs to search.
(int, int)? _findBox(
  RandomAccessFile handle,
  String name, {
  required int start,
  required int end,
}) {
  var offset = start;
  while (offset + 8 <= end) {
    handle.setPositionSync(offset);
    final header = handle.readSync(8);
    if (header.length < 8) return null;

    final data = ByteData.sublistView(header);
    var size = data.getUint32(0);
    final type = _fourCc(header, 4);
    var bodyStart = offset + 8;

    if (size == 1) {
      // 64-bit size, stored immediately after the header.
      final large = handle.readSync(8);
      if (large.length < 8) return null;
      size = ByteData.sublistView(large).getUint64(0);
      bodyStart += 8;
    } else if (size == 0) {
      // Runs to the end of the file.
      size = end - offset;
    }

    if (size < 8) return null;
    final boxEnd = offset + size;
    if (type == name) return (bodyStart, boxEnd > end ? end : boxEnd);

    offset = boxEnd;
  }
  return null;
}

String _fourCc(List<int> bytes, int offset) {
  if (offset + 4 > bytes.length) return '';
  return String.fromCharCodes(bytes.sublist(offset, offset + 4));
}
