import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/app_info.dart';
import '../../core/audio/audio_quality.dart';
import '../../core/audio/sync_profile.dart';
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

/// What the computer says it will send for one track at one quality.
///
/// Asked for before the transfer, which is what lets the phone show a real
/// progress bar, recognise a copy it already finished, and check the bytes
/// against the right hash — a converted file has its own, and checking it
/// against the source's would fail every time.
class RemoteVariant {
  const RemoteVariant({
    required this.profileId,
    required this.hash,
    required this.size,
    required this.format,
    required this.converted,
    required this.spec,
  });

  /// The profile actually applied. May be [SyncProfile.original] even when
  /// something else was asked for — the computer has no encoder, the source
  /// was already smaller than the target, or the profile leaves this kind of
  /// file alone.
  final String profileId;

  final String hash;
  final int size;
  final String format;
  final bool converted;
  final AudioSpec spec;

  static RemoteVariant? fromJson(Map<String, Object?> json) {
    final hash = json['hash'] as String?;
    final size = (json['size'] as num?)?.toInt();
    if (hash == null || size == null || size <= 0) return null;

    return RemoteVariant(
      profileId: (json['profileId'] ?? json['profile']) as String? ??
          SyncProfile.original.id,
      hash: hash,
      size: size,
      format: (json['format'] as String?) ?? 'mp3',
      converted: json['converted'] == true,
      spec: switch (json['spec']) {
        final Map<String, Object?> spec => AudioSpec.fromJson(spec),
        _ => AudioSpec.unknown,
      },
    );
  }
}

/// The result of a transfer, including what the computer said it sent.
typedef DownloadOutcome = ({
  int received,
  String? variantHash,
  String? variantProfile,
});

/// Talks to the desktop's LAN API.
///
/// Uses `dart:io` directly rather than a package so that audio downloads can be
/// streamed to disk with progress and resumed from a byte offset.
class LibraryClient {
  LibraryClient({
    required this.baseUri,
    required this.token,
    this.deviceName,
    HttpClient? client,
  }) : _client = client ?? _defaultClient();

  final Uri baseUri;
  final String token;

  /// What this phone currently calls itself, so the computer's list of paired
  /// devices follows a rename. Cosmetic — the token is the identity.
  final String? deviceName;

  final HttpClient _client;

  static HttpClient _defaultClient() {
    return HttpClient()
      // A sleeping PC should fail fast so the UI can say so, rather than
      // leaving a spinner up for a minute.
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15);
  }

  void close() => _client.close(force: true);

  Uri _uri(String path, {Map<String, String>? query}) => baseUri.replace(
        path: path,
        queryParameters: query == null || query.isEmpty ? null : query,
      );

  /// Stamps every outgoing request with what this build speaks, so the desktop
  /// can turn it away with an explanation instead of failing obscurely.
  static void _stampVersion(HttpClientRequest request, {String? deviceName}) {
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    request.headers.set(kClientVersionHeader, kAppVersion);
    final name = deviceName?.trim();
    if (name != null && name.isNotEmpty) {
      // Header values must be Latin-1 on the wire, and a phone can be called
      // anything at all. Anything outside that is dropped rather than risking
      // an exception on every request over a cosmetic field.
      if (name.codeUnits.every((unit) => unit >= 0x20 && unit <= 0x7e)) {
        request.headers.set(kDeviceNameHeader, name);
      }
    }
  }

  /// Pulls a human-readable sentence out of an error body, if there is one.
  static String? _messageFrom(String body) {
    try {
      final json = jsonDecode(body);
      if (json is Map<String, Object?>) {
        final message = json['message'];
        if (message is String && message.trim().isNotEmpty) {
          return message.trim();
        }
      }
    } catch (_) {
      // Not JSON — an HTML error page or a plain-text 404 from the router.
    }
    return null;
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

  /// Asks what would be sent for [trackId] at [profile], and waits while the
  /// computer produces it.
  ///
  /// Returns null whenever the computer cannot answer — an older build with no
  /// such route, or a conversion that failed. Null is not an error here: the
  /// caller falls back to transferring the original, which always works. Only
  /// pairing and version problems are thrown, because those need saying out
  /// loud rather than quietly working around.
  Future<RemoteVariant?> variant({
    required String trackId,
    required SyncProfile profile,
  }) async {
    if (!profile.convertsAnything) return null;
    try {
      final json = await _getJson(
        ApiRoutes.trackVariant(trackId),
        query: {kProfileQueryParam: profile.id},
      );
      return RemoteVariant.fromJson(json);
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized ||
          error.kind == ClientErrorKind.updateRequired) {
        rethrow;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> artwork(String trackId) async {
    try {
      final request = await _client.getUrl(_uri(ApiRoutes.trackArtwork(trackId)));
      _stampVersion(request, deviceName: deviceName);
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
  Future<DownloadOutcome> downloadAudio({
    required String trackId,
    required File target,
    int expectedSize = 0,
    SyncProfile profile = SyncProfile.original,
    void Function(int received, int total)? onProgress,
    bool allowResume = true,
  }) async {
    var existing = 0;
    if (allowResume && target.existsSync()) {
      existing = target.lengthSync();
      if (expectedSize > 0 && existing >= expectedSize) {
        // Already complete on disk; let the caller verify it.
        return (received: existing, variantHash: null, variantProfile: null);
      }
    }

    try {
      final request = await _client.getUrl(
        _uri(
          ApiRoutes.trackAudio(trackId),
          query: profile.convertsAnything
              ? {kProfileQueryParam: profile.id}
              : null,
        ),
      );
      _stampVersion(request, deviceName: deviceName);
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
          final body = await response.transform(utf8.decoder).join();
          throw LibraryClientException(
            ClientErrorKind.server,
            _messageFrom(body) ??
                'Transfer failed (HTTP ${response.statusCode}).',
          );
      }

      final total = existing +
          (response.contentLength > 0 ? response.contentLength : expectedSize);

      // Read before the body: this is what the received bytes get checked
      // against, and on a resumed transfer it is the only proof that the
      // second half belongs to the same file as the first.
      final variantHash = response.headers.value(VariantHeaders.hash);
      final variantProfile = response.headers.value(VariantHeaders.profile);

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
      return (
        received: received,
        variantHash: variantHash,
        variantProfile: variantProfile,
      );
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
    Map<String, String>? query,
  }) async {
    try {
      final request = await _client.getUrl(_uri(path, query: query));
      _stampVersion(request, deviceName: deviceName);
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
      if (response.statusCode == 404 || response.statusCode == 410) {
        throw LibraryClientException(
          ClientErrorKind.missing,
          'The computer no longer has this file.',
        );
      }
      if (response.statusCode != 200) {
        // The server writes its failures for a person to read; prefer its
        // sentence over an HTTP number nobody can act on.
        throw LibraryClientException(
          ClientErrorKind.server,
          _messageFrom(body) ?? 'Request failed (HTTP ${response.statusCode}).',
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
