import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/app_info.dart';
import '../../core/audio/audio_quality.dart';
import '../../core/audio/sync_profile.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/device.dart';
import '../../core/models/invite.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/networking/protocol.dart';
import '../../core/utils/cancellation.dart';

/// Why a request failed, in terms the UI can explain to a person.
enum ClientErrorKind {
  /// The computer didn't answer — asleep, off, or a different network.
  unreachable,

  /// The pairing is no longer valid.
  unauthorized,

  /// The pairing is fine and the library said no anyway.
  ///
  /// Held apart from [unauthorized] because the two lead somewhere different:
  /// one means pair again, the other means this library lends but does not
  /// give, or the access it gave has run out. Offering "pair again" for the
  /// second would send somebody round a loop that cannot help them.
  notPermitted,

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
        // "Library", not "your computer". These sentences are shown on the
        // phone about a machine that is not necessarily the phone owner's — it
        // may be a home server or somebody else's library — and the caller
        // names it where it knows the name.
        ClientErrorKind.unreachable =>
          "Can't reach that library. Make sure it's awake and on the same Wi‑Fi.",
        ClientErrorKind.unauthorized =>
          'That library no longer recognises this phone. Connect again to '
              'continue.',
        // Whatever the library said, in its own words when it sent any.
        ClientErrorKind.notPermitted => message,
        // Not "file". What somebody put in a library is a song; the file is an
        // implementation detail of where it was kept.
        ClientErrorKind.missing => 'That song is no longer in the library.',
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
  const RemoteLibrary({
    required this.version,
    required this.tracks,
    this.protocol = 1,
  });

  final int version;
  final List<RemoteTrack> tracks;

  /// What the computer that sent this speaks.
  ///
  /// Read from the payload rather than from `/api/status` so that the answer
  /// belongs to the same response as the tracks it describes, and defaulted to
  /// the oldest protocol there has ever been when the key is absent — which is
  /// what a computer from before the field existed sends.
  final int protocol;

  /// True when the computer that sent this keeps likes.
  ///
  /// The distinction matters in one place and matters a great deal there: an
  /// older computer says nothing about likes, and "nothing" must not be read as
  /// "none of them are liked". Treating silence as a negative would have every
  /// sync with an old desktop quietly erase every heart on the phone.
  bool get keepsLikes => protocol >= kLikesProtocol;
}

/// One artist's details as advertised by the computer.
///
/// The profile arrives without an image path — that names a file on the
/// computer's disk — so [imageKey] is what the phone asks for the picture with
/// and [hasImage] says whether there is one to ask for.
class RemoteArtistProfile {
  const RemoteArtistProfile({
    required this.profile,
    required this.imageKey,
    required this.hasImage,
  });

  final ArtistProfile profile;
  final String imageKey;
  final bool hasImage;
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

  HttpClient _client;

  /// Set by [close], so a connection is never quietly reopened afterwards.
  bool _closed = false;

  static HttpClient _defaultClient() {
    return HttpClient()
      // A sleeping PC should fail fast so the UI can say so, rather than
      // leaving a spinner up for a minute.
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15);
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }

  /// Throws away every pooled connection and starts again with fresh ones.
  ///
  /// Called when a transfer is torn down part-way. Requests are sent down
  /// kept-alive sockets that are handed back to a pool afterwards, and the
  /// socket a stopped song was using is the first one the next request reaches
  /// for — with the rest of that song's body still arriving on it. What follows
  /// is not an error but a hang: the next response is queued behind megabytes
  /// nobody is reading, and the phone waits for a header that will not come
  /// until the whole abandoned file has crossed the network.
  ///
  /// A stopped transfer is rare and a discarded connection costs one handshake,
  /// so this is the cheap side of the trade by a wide margin.
  void _dropPooledConnections() {
    if (_closed) return;
    _client.close(force: true);
    _client = _defaultClient();
  }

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
    var message = 'The app on that library needs a newer version of this '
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

  /// Exchanges a pairing code for a long-lived token, and for the terms that
  /// token comes with.
  ///
  /// The grant is read here rather than looked up later because it is the one
  /// moment the computer is guaranteed to be talking to us. A computer below
  /// [kGrantsProtocol] sends nothing and [LibraryGrant.fromJson] reads that as
  /// unrestricted — which is exactly what such a computer does.
  static Future<({String token, ServerStatus server, LibraryGrant grant})>
      pair({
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
        grant: LibraryGrant.fromJson(json[kGrantKey]),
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

  // ------------------------------------------------------------------ invite

  /// Asks whether a Library Card's invite would still work, and what it's an
  /// invite *to* — before anything is granted. What powers "Shared with you".
  static Future<InvitePreview> previewInvite({
    required Uri baseUri,
    required String inviteId,
  }) async {
    final client = _defaultClient();
    try {
      final request = await client
          .getUrl(baseUri.replace(path: ApiRoutes.invite(inviteId)));
      _stampVersion(request);

      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == kUpgradeRequiredStatus) {
        throw _upgradeRequired(body);
      }
      if (response.statusCode != 200) {
        throw LibraryClientException(
          ClientErrorKind.server,
          'Could not reach that invite (HTTP ${response.statusCode}).',
        );
      }

      return InvitePreview.fromJson(jsonDecode(body) as Map<String, Object?>);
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

  /// Exchanges an invite for a long-lived token, once a person has seen the
  /// preview and chosen Connect. Same reply shape as [pair].
  static Future<({String token, ServerStatus server, LibraryGrant grant})>
      redeemInvite({
    required Uri baseUri,
    required String inviteId,
    required String deviceId,
    required String deviceName,
  }) async {
    final client = _defaultClient();
    try {
      final request = await client.postUrl(
        baseUri.replace(path: ApiRoutes.inviteRedeem(inviteId)),
      );
      request.headers.contentType = ContentType.json;
      _stampVersion(request);
      request.write(jsonEncode({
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
          'This invite is no longer valid.',
        );
      }
      if (response.statusCode != 200) {
        throw LibraryClientException(
          ClientErrorKind.server,
          'Connecting failed (HTTP ${response.statusCode}).',
        );
      }

      final json = jsonDecode(body) as Map<String, Object?>;
      return (
        token: json['token']! as String,
        server: ServerStatus.fromJson(json['server']! as Map<String, Object?>),
        grant: LibraryGrant.fromJson(json[kGrantKey]),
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
      protocol: (json['protocol'] as num?)?.toInt() ?? 1,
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

  /// Every artist profile the computer holds.
  ///
  /// Returns an empty list rather than throwing whenever the computer has
  /// nothing to say — including a computer old enough not to have the route at
  /// all, which answers 404. Artist details are the last thing that should
  /// stop a sync: the music is the point, and a phone that refused to
  /// transfer songs because a biography was unavailable would have its
  /// priorities exactly backwards. Only a dead pairing and a version mismatch
  /// are passed on, because those need saying out loud.
  Future<List<RemoteArtistProfile>> artistProfiles() async {
    final Map<String, Object?> json;
    try {
      json = await _getJson(ApiRoutes.artists);
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized ||
          error.kind == ClientErrorKind.notPermitted ||
          error.kind == ClientErrorKind.updateRequired) {
        rethrow;
      }
      return const [];
    }

    final raw = json['artists'];
    if (raw is! List) return const [];

    final profiles = <RemoteArtistProfile>[];
    for (final entry in raw) {
      if (entry is! Map<String, Object?>) continue;
      final key = (entry['key'] as String?)?.trim();
      final imageKey = (entry['imageKey'] as String?)?.trim();
      if (key == null || key.isEmpty || imageKey == null || imageKey.isEmpty) {
        continue;
      }
      profiles.add(RemoteArtistProfile(
        profile: ArtistProfile.fromWireJson(entry),
        imageKey: imageKey,
        hasImage: entry['hasImage'] == true,
      ));
    }
    return profiles;
  }

  /// The picture for one artist, or null when there isn't one to be had.
  Future<Uint8List?> artistImage(String imageKey) =>
      _imageBytes(ApiRoutes.artistImage(imageKey));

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
    CancelSignal? cancel,
  }) async {
    if (!profile.convertsAnything) return null;
    try {
      final json = await _getJson(
        ApiRoutes.trackVariant(trackId),
        query: {kProfileQueryParam: profile.id},
        cancel: cancel,
      );
      return RemoteVariant.fromJson(json);
    } on SyncCancelledException {
      // Falling back to "the computer couldn't answer" here would send the
      // original file instead, which is the one thing a stopped sync must not
      // start doing.
      rethrow;
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized ||
          error.kind == ClientErrorKind.notPermitted ||
          error.kind == ClientErrorKind.updateRequired) {
        rethrow;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------ writes

  /// Tells the computer that this phone likes, or no longer likes, a song.
  ///
  /// The only thing the phone ever asks the computer to change. Everything
  /// else here reads.
  ///
  /// Returns true when the computer recorded it. Returns false when it could
  /// not, in a way that asking again will not fix: a build old enough not to
  /// have the route at all, which answers 404, or a song that is no longer in
  /// its library. The caller drops those from its queue — "likes stay on this
  /// phone" is the honest outcome, and retrying forever would only be a phone
  /// making the same doomed request every time it comes home.
  ///
  /// Everything that *might* improve is thrown instead: a computer that is
  /// asleep, a network that is down, a pairing that was revoked. The queue has
  /// to be able to tell "delivered" from "try later", and the difference
  /// between the two is exactly this line.
  Future<bool> setLiked({
    required String trackId,
    required String hash,
    required bool liked,
    DateTime? likedAt,
  }) async {
    try {
      final request = await _client.postUrl(_uri(ApiRoutes.trackLike(trackId)));
      request.headers.contentType = ContentType.json;
      _stampVersion(request, deviceName: deviceName);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({
        'hash': hash,
        'liked': liked,
        'likedAt': (likedAt ?? DateTime.now()).millisecondsSinceEpoch,
      }));

      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      switch (response.statusCode) {
        case 200:
          return true;
        case kUpgradeRequiredStatus:
          throw _upgradeRequired(body);
        case 401:
          throw LibraryClientException(
            ClientErrorKind.unauthorized,
            'Pairing rejected.',
          );
        case 404:
          // Either the route or the song is missing. Both mean the same thing
          // to the caller, and neither is worth telling anyone about: a like
          // is not a transfer, and a computer that cannot keep one is still a
          // computer this phone syncs music with perfectly well.
          return false;
        default:
          throw LibraryClientException(
            ClientErrorKind.server,
            _messageFrom(body) ??
                'Could not save that (HTTP ${response.statusCode}).',
          );
      }
    } on SocketException catch (error) {
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      throw LibraryClientException(ClientErrorKind.unreachable, error.message);
    }
  }

  Future<Uint8List?> artwork(String trackId) =>
      _imageBytes(ApiRoutes.trackArtwork(trackId));

  /// Fetches a small image into memory, or null for anything that goes wrong.
  ///
  /// Pictures are optional everywhere they appear, so nothing here throws: a
  /// missing cover or a missing artist photograph is a slightly plainer
  /// screen, never a failed sync.
  Future<Uint8List?> _imageBytes(String path) async {
    try {
      final request = await _client.getUrl(_uri(path));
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
  ///
  /// [cancel] stops the transfer where it stands: the socket is torn down
  /// rather than drained, and whatever had already arrived is flushed to
  /// [target] so the next attempt continues from there instead of starting the
  /// file again. Without it, "Stop" could only ever take effect between songs,
  /// which on a phone means somewhere between one second and one minute after
  /// it was pressed.
  Future<DownloadOutcome> downloadAudio({
    required String trackId,
    required File target,
    int expectedSize = 0,
    SyncProfile profile = SyncProfile.original,
    void Function(int received, int total)? onProgress,
    bool allowResume = true,
    CancelSignal? cancel,
  }) async {
    try {
      return await _downloadAudioOnce(
        trackId: trackId,
        target: target,
        expectedSize: expectedSize,
        profile: profile,
        onProgress: onProgress,
        allowResume: allowResume,
        cancel: cancel,
      );
    } on SyncCancelledException {
      _dropPooledConnections();
      rethrow;
    } on LibraryClientException catch (error) {
      if (!_isStaleConnection(error)) rethrow;
      if (cancel?.isCancelled ?? false) rethrow;

      // Not a computer that went away — a connection that had. Requests are
      // sent down a pooled, kept-alive socket, and either end may quietly drop
      // one it considers idle: the desktop after its own timeout, or the
      // network itself. Aborting a transfer makes it likelier still, since the
      // socket the stopped song was using is exactly the one the next request
      // reaches for.
      //
      // The distinguishing mark is that nothing came back at all, not even a
      // status line, so nothing has been received and nothing can have been
      // written. Asking once more on a fresh connection is safe, and it is what
      // separates "your computer is asleep" from a socket that had simply been
      // sitting still — a distinction the person holding the phone should never
      // have to make.
      return _downloadAudioOnce(
        trackId: trackId,
        target: target,
        expectedSize: expectedSize,
        profile: profile,
        onProgress: onProgress,
        allowResume: allowResume,
        cancel: cancel,
      );
    }
  }

  /// True for the failure a dead kept-alive connection produces.
  ///
  /// Matched on the message because `dart:io` gives these no code of their own.
  /// Deliberately narrow: anything vaguer would start retrying real network
  /// faults, and a phone that cannot reach its computer should say so rather
  /// than trying twice as slowly.
  static bool _isStaleConnection(LibraryClientException error) {
    if (error.kind != ClientErrorKind.unreachable) return false;
    final message = error.message.toLowerCase();
    return message.contains('connection closed before full header') ||
        message.contains('connection closed while receiving data');
  }

  Future<DownloadOutcome> _downloadAudioOnce({
    required String trackId,
    required File target,
    required int expectedSize,
    required SyncProfile profile,
    required void Function(int received, int total)? onProgress,
    required bool allowResume,
    required CancelSignal? cancel,
  }) async {
    if (cancel?.isCancelled ?? false) throw const SyncCancelledException();

    var existing = 0;
    if (allowResume && target.existsSync()) {
      existing = target.lengthSync();
      if (expectedSize > 0 && existing >= expectedSize) {
        // Already complete on disk; let the caller verify it.
        return (received: existing, variantHash: null, variantProfile: null);
      }
    }

    // Dropped and re-registered as the transfer moves through its stages: first
    // it aborts the request, then it tears down the body stream. Whichever is
    // current is the only thing a cancel has to reach.
    void Function() stopWatching = () {};

    try {
      final request = await _client.getUrl(
        _uri(
          ApiRoutes.trackAudio(trackId),
          query: {
            if (profile.convertsAnything) kProfileQueryParam: profile.id,
            // These bytes are being kept, not listened to once. The streaming
            // path — `MobileController.streamUriFor` — deliberately does not
            // send this, which is what lets a library permit one and refuse
            // the other.
            kDownloadIntentParam: '1',
          },
        ),
      );
      _stampVersion(request, deviceName: deviceName);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (existing > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      }

      // The wait for headers is not a formality here: a computer asked for a
      // converted copy answers only once it has encoded the song, which can be
      // several seconds with nothing on the wire to interrupt.
      stopWatching = cancel?.whenCancelled(request.abort) ?? stopWatching;
      final response = await request.close();
      stopWatching();
      if (cancel?.isCancelled ?? false) {
        await response.drain<void>();
        throw const SyncCancelledException();
      }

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
        case kForbiddenStatus:
          final refusal = await response.transform(utf8.decoder).join();
          throw LibraryClientException(
            ClientErrorKind.notPermitted,
            _messageFrom(refusal) ??
                'This library allows listening but not downloading.',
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
      var stopped = false;

      // Subscribed to by hand rather than with `await for`, because an
      // interrupted transfer has to stop at the chunk boundary it is on. A
      // for-loop can only be left between chunks it has already received, and a
      // socket that has gone quiet never delivers another one.
      final finished = Completer<void>();
      final subscription = response.listen(
        (chunk) {
          if (stopped) return;
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        },
        onDone: () {
          if (!finished.isCompleted) finished.complete();
        },
        onError: (Object error, StackTrace trace) {
          if (!finished.isCompleted) finished.completeError(error, trace);
        },
        cancelOnError: true,
      );

      stopWatching = cancel?.whenCancelled(() {
            stopped = true;
            unawaited(subscription.cancel());
            if (!finished.isCompleted) {
              finished.completeError(const SyncCancelledException());
            }
          }) ??
          stopWatching;

      try {
        await finished.future;
        await sink.flush();
      } finally {
        stopWatching();
        // Closed on every path, including a cancelled one: the bytes that did
        // arrive are what the next attempt resumes from, and an unflushed sink
        // would throw that away and start the file from zero.
        await sink.close();
      }
      return (
        received: received,
        variantHash: variantHash,
        variantProfile: variantProfile,
      );
    } on SocketException catch (error) {
      // An aborted request surfaces as a broken socket. It was not broken; it
      // was stopped, and saying otherwise would put "check your Wi-Fi" on
      // screen in answer to someone pressing Stop.
      if (cancel?.isCancelled ?? false) throw const SyncCancelledException();
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      if (cancel?.isCancelled ?? false) throw const SyncCancelledException();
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
    } finally {
      // A transfer that ended before the body began still left a teardown
      // registered against the signal. Seven hundred of those would each be
      // holding a finished request open.
      stopWatching();
    }
  }

  // --------------------------------------------------------------- internals

  Future<Map<String, Object?>> _getJson(
    String path, {
    bool authenticated = true,
    Map<String, String>? query,
    CancelSignal? cancel,
  }) async {
    try {
      return await _getJsonOnce(
        path,
        authenticated: authenticated,
        query: query,
        cancel: cancel,
      );
    } on SyncCancelledException {
      // Same reasoning as a stopped transfer: this request was aborted, so the
      // connection it was using cannot be assumed to be empty. Wrapped out here
      // because several of the paths below raise cancellation from inside a
      // catch clause, where a sibling clause would never see it.
      _dropPooledConnections();
      rethrow;
    }
  }

  Future<Map<String, Object?>> _getJsonOnce(
    String path, {
    required bool authenticated,
    required Map<String, String>? query,
    required CancelSignal? cancel,
  }) async {
    if (cancel?.isCancelled ?? false) throw const SyncCancelledException();
    void Function() stopWatching = () {};
    try {
      final request = await _client.getUrl(_uri(path, query: query));
      _stampVersion(request, deviceName: deviceName);
      if (authenticated) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      stopWatching = cancel?.whenCancelled(request.abort) ?? stopWatching;
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (cancel?.isCancelled ?? false) throw const SyncCancelledException();

      if (response.statusCode == kUpgradeRequiredStatus) {
        throw _upgradeRequired(body);
      }
      if (response.statusCode == 401) {
        throw LibraryClientException(
          ClientErrorKind.unauthorized,
          'Pairing rejected.',
        );
      }
      if (response.statusCode == kForbiddenStatus) {
        throw LibraryClientException(
          ClientErrorKind.notPermitted,
          _messageFrom(body) ?? 'This library does not allow that.',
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
      if (cancel?.isCancelled ?? false) throw const SyncCancelledException();
      throw LibraryClientException(
        ClientErrorKind.unreachable,
        error.osError?.message ?? error.message,
      );
    } on HttpException catch (error) {
      if (cancel?.isCancelled ?? false) throw const SyncCancelledException();
      throw LibraryClientException(ClientErrorKind.unreachable, error.message);
    } on FormatException catch (error) {
      throw LibraryClientException(ClientErrorKind.server, error.message);
    } finally {
      stopWatching();
    }
  }
}
