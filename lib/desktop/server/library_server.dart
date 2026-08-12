import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import '../../core/app_info.dart';
import '../../core/database/app_database.dart';
import '../../core/models/device.dart';
import '../../core/networking/protocol.dart';
import 'pairing_manager.dart';

/// Result of trying to bring the LAN server up.
class ServerStartResult {
  const ServerStartResult.success(this.port)
      : error = null,
        isRunning = true;
  const ServerStartResult.failure(this.error)
      : port = null,
        isRunning = false;

  final int? port;
  final String? error;
  final bool isRunning;
}

/// The small HTTP API the phone talks to.
///
/// Deliberately minimal: status, library listing, and byte streams for audio
/// and artwork. Everything except `/api/status` and `/api/pair` requires a
/// device token issued during pairing.
class LibraryServer {
  LibraryServer({
    required AppDatabase database,
    required PairingManager pairing,
    required ServerStatus Function() statusProvider,
  })  : _db = database,
        _pairing = pairing,
        _statusProvider = statusProvider;

  final AppDatabase _db;
  final PairingManager _pairing;
  final ServerStatus Function() _statusProvider;

  HttpServer? _server;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  /// Binds to all interfaces, walking up the port range if the preferred port
  /// is taken (a second instance, or a leftover process).
  Future<ServerStartResult> start({int preferredPort = kDefaultServerPort}) async {
    if (_server != null) return ServerStartResult.success(_server!.port);

    final handler = const Pipeline()
        .addMiddleware(_errorMiddleware())
        .addMiddleware(_versionGate())
        .addHandler(_router().call);

    Object? lastError;
    final lastPort = preferredPort + kPortSearchSpan;
    for (var candidate = preferredPort; candidate <= lastPort; candidate++) {
      try {
        _server = await shelf_io.serve(
          handler,
          InternetAddress.anyIPv4,
          candidate,
          shared: false,
        );
        return ServerStartResult.success(candidate);
      } on SocketException catch (error) {
        lastError = error;
        continue;
      }
    }

    return ServerStartResult.failure(
      'Could not open a network port between $preferredPort and $lastPort. '
      '${lastError is SocketException ? lastError.osError?.message ?? '' : ''}'
          .trim(),
    );
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  // ---------------------------------------------------------------- routing

  Router _router() {
    final router = Router()
      ..get(ApiRoutes.status, _handleStatus)
      ..post(ApiRoutes.pair, _handlePair)
      ..get(ApiRoutes.libraryVersion, _authed(_handleLibraryVersion))
      ..get(ApiRoutes.library, _authed(_handleLibrary))
      ..get('/api/tracks/<id>', _authed(_handleTrack))
      ..get('/api/tracks/<id>/audio', _authed(_handleAudio))
      ..get('/api/tracks/<id>/artwork', _authed(_handleArtwork));
    return router;
  }

  /// Turns away phones running a build this one can no longer work with.
  ///
  /// `/api/status` is deliberately exempt. It is how a stale phone finds out
  /// that it is stale — gating it too would leave the old build unable to
  /// discover anything except that the computer stopped answering, which is
  /// the confusing failure this whole mechanism exists to remove.
  Middleware _versionGate() {
    return (Handler inner) {
      return (Request request) {
        if (request.requestedUri.path == ApiRoutes.status) {
          return inner(request);
        }

        // A build old enough not to send the header predates the gate, so it
        // is treated as the oldest protocol there has ever been.
        final claimed = int.tryParse(request.headers[kProtocolHeader] ?? '') ?? 1;
        if (claimed >= kMinCompatibleProtocol) return inner(request);

        final status = _statusProvider();
        return _json(
          {
            'error': 'upgrade_required',
            'message': 'This computer is running Music Sync '
                '${status.appVersion} and needs a newer version of the phone '
                'app to sync with.',
            'minProtocol': kMinCompatibleProtocol,
            'protocol': kProtocolVersion,
            'appVersion': status.appVersion,
            'releases': releasesPage().toString(),
          },
          status: kUpgradeRequiredStatus,
        );
      };
    };
  }

  /// Wraps a handler so it only runs for a device that presented a valid token.
  Handler _authed(FutureOr<Response> Function(Request, PairedDevice) inner) {
    return (Request request) async {
      final token = _tokenFrom(request);
      if (token == null) return _json({'error': 'missing_token'}, status: 401);

      final device = _pairing.deviceForToken(token);
      if (device == null) return _json({'error': 'unknown_token'}, status: 401);

      _pairing.touch(device);
      return inner(request, device);
    };
  }

  String? _tokenFrom(Request request) {
    final header = request.headers[kAuthHeader];
    if (header != null && header.toLowerCase().startsWith('bearer ')) {
      return header.substring(7).trim();
    }
    final query = request.url.queryParameters[kTokenQueryParam];
    if (query != null && query.isNotEmpty) return query;
    return null;
  }

  // --------------------------------------------------------------- handlers

  Response _handleStatus(Request request) => _json(_statusProvider().toJson());

  Future<Response> _handlePair(Request request) async {
    final body = await request.readAsString();
    Map<String, Object?> json;
    try {
      json = jsonDecode(body) as Map<String, Object?>;
    } catch (_) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final code = (json['code'] as String?)?.trim();
    final deviceId = (json['deviceId'] as String?)?.trim();
    final deviceName = (json['deviceName'] as String?)?.trim();

    if (code == null || deviceId == null || deviceId.isEmpty) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final device = _pairing.redeem(
      code: code,
      deviceId: deviceId,
      deviceName: deviceName?.isNotEmpty == true ? deviceName! : 'Phone',
    );
    if (device == null) {
      return _json({'error': 'invalid_or_expired_code'}, status: 401);
    }

    final status = _statusProvider();
    return _json({
      'token': device.token,
      'server': status.toJson(),
    });
  }

  Response _handleLibraryVersion(Request request, PairedDevice device) {
    final status = _statusProvider();
    return _json({
      'version': status.libraryVersion,
      'trackCount': status.trackCount,
    });
  }

  Response _handleLibrary(Request request, PairedDevice device) {
    final tracks = _db.allTracks();
    return _json({
      'version': _statusProvider().libraryVersion,
      'protocol': kProtocolVersion,
      'tracks': [
        for (final track in tracks)
          track.toWireJson(hasArtwork: track.artworkPath != null),
      ],
    });
  }

  Response _handleTrack(Request request, PairedDevice device) {
    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    if (track == null) return _json({'error': 'not_found'}, status: 404);
    return _json(track.toWireJson(hasArtwork: track.artworkPath != null));
  }

  Future<Response> _handleAudio(Request request, PairedDevice device) async {
    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    if (track == null) return _json({'error': 'not_found'}, status: 404);

    final path = track.sourcePath;
    if (path == null) return _json({'error': 'no_source'}, status: 404);

    final file = File(path);
    if (!file.existsSync()) {
      // The file was deleted or the drive is disconnected; tell the phone
      // precisely so it can skip instead of retrying forever.
      return _json({'error': 'file_missing'}, status: 410);
    }

    return _fileResponse(
      request,
      file,
      contentType: _audioContentType(track.format),
      filename: p.basename(path),
      extraHeaders: {'x-track-hash': track.hash},
    );
  }

  Future<Response> _handleArtwork(Request request, PairedDevice device) async {
    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    if (track?.artworkPath == null) {
      return _json({'error': 'no_artwork'}, status: 404);
    }

    final file = File(track!.artworkPath!);
    if (!file.existsSync()) return _json({'error': 'no_artwork'}, status: 404);

    final bytes = await file.readAsBytes();
    return Response.ok(
      bytes,
      headers: {
        'content-type': _sniffImageType(bytes),
        'content-length': '${bytes.length}',
        'cache-control': 'public, max-age=86400',
      },
    );
  }

  // ---------------------------------------------------------------- helpers

  /// Serves a file with HTTP range support so playback can seek while
  /// streaming and interrupted downloads can resume.
  Future<Response> _fileResponse(
    Request request,
    File file, {
    required String contentType,
    required String filename,
    Map<String, String> extraHeaders = const {},
  }) async {
    final length = await file.length();
    final range = _parseRange(request.headers['range'], length);

    final headers = <String, String>{
      'content-type': contentType,
      'accept-ranges': 'bytes',
      'content-disposition': 'inline; filename="$filename"',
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

  Response _json(Map<String, Object?> body, {int status = 200}) => Response(
        status,
        body: jsonEncode(body),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Middleware _errorMiddleware() => (Handler inner) {
        return (Request request) async {
          try {
            return await inner(request);
          } catch (error) {
            return Response.internalServerError(
              body: jsonEncode({'error': 'server_error', 'detail': '$error'}),
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
        };
      };
}

String _audioContentType(String format) => switch (format.toLowerCase()) {
      'mp3' => 'audio/mpeg',
      'm4a' || 'aac' => 'audio/mp4',
      'flac' => 'audio/flac',
      'wav' => 'audio/wav',
      _ => 'application/octet-stream',
    };

/// Artwork is stored without an extension, so the type is sniffed from the
/// magic bytes rather than trusted from the tag.
String _sniffImageType(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50) {
    return 'image/png';
  }
  if (bytes.length >= 12 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  return 'application/octet-stream';
}
