import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/app_info.dart';
import '../../core/models/device.dart';
import '../../core/models/track.dart';
import '../../core/networking/protocol.dart';

/// Why a request failed, in terms the UI can explain to a person.
enum ClientErrorKind {
  /// The computer didn't answer — asleep, off, or a different network.
  unreachable,

  /// The pairing is no longer valid.
  unauthorized,

  /// The computer answered but couldn't produce the file.
  missing,

  /// The transferred bytes didn't match the expected hash.
  corrupt,

  /// Ran out of space while writing.
  storageFull,

  /// One of the two apps is too old for the other to work with.
  updateRequired,

  /// Anything else.
  server,
}

class LibraryClientException implements Exception {
  LibraryClientException(this.kind, this.message);

  final ClientErrorKind kind;
  final String message;

  /// A sentence suitable for showing directly in the interface.
  String get userMessage => switch (kind) {
        ClientErrorKind.unreachable =>
          "Can't reach your computer. Make sure it's awake and on the same Wi‑Fi.",
        ClientErrorKind.unauthorized =>
          'This computer no longer recognises this phone. Pair again to continue.',
        ClientErrorKind.missing =>
          'That file is no longer on your computer.',
        ClientErrorKind.corrupt =>
          'The transfer was incomplete, so it was discarded. Try again.',
        ClientErrorKind.storageFull =>
          'Your phone is out of storage. Free some space and try again.',
        // The server sends a sentence written for a person, so pass it through
        // rather than replacing it with a vaguer one written here.
        ClientErrorKind.updateRequired => message,
        ClientErrorKind.server => message,
      };

  @override
  String toString() => 'LibraryClientException($kind): $message';
}

/// A track as advertised by the computer.
class RemoteTrack {
  const RemoteTrack({required this.track, required this.hasArtwork});

  final Track track;
  final bool hasArtwork;
}

class RemoteLibrary {
  const RemoteLibrary({required this.version, required this.tracks});

  final int version;
  final List<RemoteTrack> tracks;
}

/// Talks to the desktop's LAN API.
///
/// Uses `dart:io` directly rather than a package so that audio downloads can be
/// streamed to disk with progress and resumed from a byte offset.
class LibraryClient {
  LibraryClient({required this.baseUri, required this.token, HttpClient? client})
      : _client = client ?? _defaultClient();

  final Uri baseUri;
  final String token;
  final HttpClient _client;

  static HttpClient _defaultClient() {
    return HttpClient()
      // A sleeping PC should fail fast so the UI can say so, rather than
      // leaving a spinner up for a minute.
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15);
  }

  void close() => _client.close(force: true);

  Uri _uri(String path) => baseUri.replace(path: path);

  /// Stamps every outgoing request with what this build speaks, so the desktop
  /// can turn it away with an explanation instead of failing obscurely.
  static void _stampVersion(HttpClientRequest request) {
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    request.headers.set(kClientVersionHeader, kAppVersion);
  }

  /// Reads a 426 body into an exception carrying the server's own wording.
  static LibraryClientException _upgradeRequired(String body) {
    var message = 'The app on your computer needs a newer version of this '
        'phone app. Update this phone to keep syncing.';
    try {
      final json = jsonDecode(body);
      if (json is Map<String, Object?>) {
        final served = json['message'];
        if (served is String && served.trim().isNotEmpty) message = served;
      }
    } catch (_) {
      // Keep the default sentence; a malformed body must not mask the cause.
    }
    return LibraryClientException(ClientErrorKind.updateRequired, message);
  }

  // ---------------------------------------------------------------- pairing

  /// Exchanges a pairing code for a long-lived token.
  static Future<({String token, ServerStatus server})> pair({
    required Uri baseUri,
    required String code,
    required String deviceId,
    required String deviceName,
  }) async {
    final client = _defaultClient();
    try {
      final request = await client.postUrl(baseUri.replace(path: ApiRoutes.pair));
      request.headers.contentType = ContentType.json;
      _stampVersion(request);
      request.write(jsonEncode({
        'code': code,
        'deviceId': deviceId,
        'deviceName': deviceName,
      }));

      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == kUpgradeRequiredStatus) {
        throw _upgradeRequired(body);
      }
      if (response.statusCode == 401) {
        throw LibraryClientException(
          ClientErrorKind.unauthorized,
          'That pairing code is wrong or has expired.',
        );
      }
      if (response.statusCode != 200) {
        throw LibraryClientException(
          ClientErrorKind.server,
          'Pairing failed (HTTP ${response.statusCode}).',
        );
      }

      final json = jsonDecode(body) as Map<String, Object?>;
      return (
        token: json['token']! as String,
        server: ServerStatus.fromJson(json['server']! as Map<String, Object?>),
      );
    } on SocketException catch (error) {
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      throw LibraryClientException(ClientErrorKind.unreachable, error.message);
    } finally {
      client.close(force: true);
    }
  }

  // ------------------------------------------------------------------ reads

  Future<ServerStatus> status() async {
    final json = await _getJson(ApiRoutes.status, authenticated: false);
    return ServerStatus.fromJson(json);
  }

  Future<int> libraryVersion() async {
    final json = await _getJson(ApiRoutes.libraryVersion);
    return (json['version'] as num?)?.toInt() ?? 0;
  }

  Future<RemoteLibrary> library() async {
    final json = await _getJson(ApiRoutes.library);
    final rawTracks = (json['tracks'] as List<Object?>? ?? const []);
    return RemoteLibrary(
      version: (json['version'] as num?)?.toInt() ?? 0,
      tracks: [
        for (final raw in rawTracks)
          if (raw is Map<String, Object?>)
            RemoteTrack(
              track: Track.fromWireJson(raw),
              hasArtwork: Track.wireHasArtwork(raw),
            ),
      ],
    );
  }

  Future<Uint8List?> artwork(String trackId) async {
    try {
      final request = await _client.getUrl(_uri(ApiRoutes.trackArtwork(trackId)));
      _stampVersion(request);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } on SocketException {
      return null;
    } on HttpException {
      return null;
    }
  }

  /// Streams a track's audio to [target], resuming a partial file when possible.
  ///
  /// Returns the number of bytes written. The caller verifies the hash before
  /// treating the file as usable.
  Future<int> downloadAudio({
    required String trackId,
    required File target,
    int expectedSize = 0,
    void Function(int received, int total)? onProgress,
    bool allowResume = true,
  }) async {
    var existing = 0;
    if (allowResume && target.existsSync()) {
      existing = target.lengthSync();
      if (expectedSize > 0 && existing >= expectedSize) {
        // Already complete on disk; let the caller verify it.
        return existing;
      }
    }

    try {
      final request = await _client.getUrl(_uri(ApiRoutes.trackAudio(trackId)));
      _stampVersion(request);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (existing > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      }

      final response = await request.close();

      switch (response.statusCode) {
        case 200:
          // Server ignored the range (or we asked for the whole file): restart.
          existing = 0;
        case 206:
          break;
        case kUpgradeRequiredStatus:
          throw _upgradeRequired(
            await response.transform(utf8.decoder).join(),
          );
        case 401:
          await response.drain<void>();
          throw LibraryClientException(
            ClientErrorKind.unauthorized,
            'Pairing rejected.',
          );
        case 404:
        case 410:
          await response.drain<void>();
          throw LibraryClientException(
            ClientErrorKind.missing,
            'The computer no longer has this file.',
          );
        default:
          await response.drain<void>();
          throw LibraryClientException(
            ClientErrorKind.server,
            'Transfer failed (HTTP ${response.statusCode}).',
          );
      }

      final total = existing +
          (response.contentLength > 0 ? response.contentLength : expectedSize);

      final sink = target.openWrite(
        mode: existing > 0 ? FileMode.writeOnlyAppend : FileMode.writeOnly,
      );
      var received = existing;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      return received;
    } on SocketException catch (error) {
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      throw LibraryClientException(ClientErrorKind.unreachable, error.message);
    } on FileSystemException catch (error) {
      final message = error.osError?.message ?? error.message;
      final isFull = message.toLowerCase().contains('space') ||
          error.osError?.errorCode == 28 ||
          error.osError?.errorCode == 112;
      throw LibraryClientException(
        isFull ? ClientErrorKind.storageFull : ClientErrorKind.server,
        message,
      );
    }
  }

  // --------------------------------------------------------------- internals

  Future<Map<String, Object?>> _getJson(
    String path, {
    bool authenticated = true,
  }) async {
    try {
      final request = await _client.getUrl(_uri(path));
      _stampVersion(request);
      if (authenticated) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == kUpgradeRequiredStatus) {
        throw _upgradeRequired(body);
      }
      if (response.statusCode == 401) {
        throw LibraryClientException(
          ClientErrorKind.unauthorized,
          'Pairing rejected.',
        );
      }
      if (response.statusCode != 200) {
        throw LibraryClientException(
          ClientErrorKind.server,
          'Request failed (HTTP ${response.statusCode}).',
        );
      }

      final decoded = jsonDecode(body);
      if (decoded is! Map<String, Object?>) {
        throw LibraryClientException(
          ClientErrorKind.server,
          'Unexpected response from the computer.',
        );
      }
      return decoded;
    } on SocketException catch (error) {
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      throw LibraryClientException(ClientErrorKind.unreachable, error.message);
    } on FormatException catch (error) {
      throw LibraryClientException(ClientErrorKind.server, error.message);
    }
  }
}
