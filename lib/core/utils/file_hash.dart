import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Streams a file through SHA-256 without loading it into memory.
///
/// The hash is the app's notion of "same song": a renamed or moved file keeps
/// its hash, so the phone never re-downloads audio it already has.
Future<String> hashFile(File file) async {
  Digest? digest;
  final sink = sha256.startChunkedConversion(
    ChunkedConversionSink<Digest>.withCallback((digests) {
      digest = digests.single;
    }),
  );

  try {
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
  } finally {
    sink.close();
  }

  final result = digest;
  if (result == null) {
    throw StateError('SHA-256 produced no digest for ${file.path}');
  }
  return result.toString();
}

/// SHA-256 of an in-memory payload. Used to verify small downloads and to name
/// cached artwork.
String hashBytes(List<int> bytes) => sha256.convert(bytes).toString();

/// Streams a file through MD5 without loading it into memory.
///
/// Not this app's own notion of "same song" — [hashFile] (SHA-256) is that,
/// and stays that for every existing purpose. This exists only for
/// `SwayveUploadHashAlgorithm.md5`: the one digest a `personal_library_push`
/// provider's upload protocol may ask the host to compare against, matched
/// exactly because a dedup check only works when both sides agree on which
/// digest they mean.
Future<String> hashFileMd5(File file) async {
  Digest? digest;
  final sink = md5.startChunkedConversion(
    ChunkedConversionSink<Digest>.withCallback((digests) {
      digest = digests.single;
    }),
  );

  try {
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
  } finally {
    sink.close();
  }

  final result = digest;
  if (result == null) {
    throw StateError('MD5 produced no digest for ${file.path}');
  }
  return result.toString();
}

/// Short, filesystem-safe key derived from an arbitrary string.
String cacheKeyFor(String value) =>
    sha1.convert(utf8.encode(value)).toString().substring(0, 24);
