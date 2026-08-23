import 'dart:io';

import 'package:shelf/shelf.dart';

/// Serves [file] with HTTP range support, so playback can seek while
/// streaming and an interrupted download can resume.
///
/// Shared by the sync API's audio route and the WebDAV surface — both stream
/// a track from disk the same way, and carrying two copies of the same
/// byte-range arithmetic is how the two quietly drift apart.
Future<Response> rangedFileResponse(
  Request request,
  File file, {
  required String contentType,
  Map<String, String> extraHeaders = const {},
}) async {
  final length = await file.length();
  final range = _parseRange(request.headers['range'], length);

  final headers = <String, String>{
    'content-type': contentType,
    'accept-ranges': 'bytes',
    ...extraHeaders,
  };

  if (range == null) {
    return Response.ok(
      file.openRead(),
      headers: {...headers, 'content-length': '$length'},
    );
  }

  if (range.start >= length) {
    return Response(
      416,
      headers: {...headers, 'content-range': 'bytes */$length'},
    );
  }

  final end = range.end.clamp(range.start, length - 1);
  return Response(
    206,
    body: file.openRead(range.start, end + 1),
    headers: {
      ...headers,
      'content-length': '${end - range.start + 1}',
      'content-range': 'bytes ${range.start}-$end/$length',
    },
  );
}

({int start, int end})? _parseRange(String? header, int length) {
  if (header == null || !header.startsWith('bytes=')) return null;
  final spec = header.substring(6).split(',').first.trim();
  final parts = spec.split('-');
  if (parts.length != 2) return null;

  if (parts[0].isEmpty) {
    // Suffix range: "bytes=-500" means the last 500 bytes.
    final suffix = int.tryParse(parts[1]);
    if (suffix == null || suffix <= 0) return null;
    final start = (length - suffix).clamp(0, length - 1);
    return (start: start, end: length - 1);
  }

  final start = int.tryParse(parts[0]);
  if (start == null) return null;
  final end = parts[1].isEmpty ? length - 1 : int.tryParse(parts[1]);
  if (end == null) return null;
  return (start: start, end: end);
}

/// The content type a WebDAV or sync client should be told a track is, from
/// its stored format string.
String audioContentType(String format) => switch (format.toLowerCase()) {
      'mp3' => 'audio/mpeg',
      'm4a' || 'aac' => 'audio/mp4',
      'flac' => 'audio/flac',
      'wav' => 'audio/wav',
      _ => 'application/octet-stream',
    };
