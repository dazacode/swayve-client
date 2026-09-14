import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import '../../core/app_info.dart';
import '../../core/audio/sync_profile.dart';
import '../../core/database/app_database.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/device.dart';
import '../../core/models/invite.dart';
import '../../core/models/track.dart';
import '../../core/networking/protocol.dart';
import '../../core/utils/file_hash.dart';
import '../transcode/transcode_service.dart';
import 'invite_manager.dart';
import 'pairing_manager.dart';
import 'ranged_file_response.dart';
import 'webdav_handler.dart';

/// Result of trying to bring the LAN server up.
class ServerStartResult {
  const ServerStartResult.success(this.port) : error = null, isRunning = true;
  const ServerStartResult.failure(this.error) : port = null, isRunning = false;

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
    InviteManager? invites,
    TranscodeService? transcoder,
    void Function()? onLikeChanged,
    WebDavCredentials? Function()? webdavCredentials,
  }) : _db = database,
       _pairing = pairing,
       _invites = invites ?? InviteManager(database),
       _statusProvider = statusProvider,
       _transcoder = transcoder,
       _onLikeChanged = onLikeChanged,
       _webdavCredentials = webdavCredentials,
       _webdav = WebDavHandler(database);

  final AppDatabase _db;
  final PairingManager _pairing;

  /// Read on every `/dav` request rather than cached, and null when the
  /// caller never wired WebDAV up at all (every existing test that builds a
  /// [LibraryServer] doesn't know about it, same reason [transcoder] is
  /// optional). Returning null from the callback itself is how "the setting
  /// is off" is expressed — the route then answers 404, so an unauthenticated
  /// prober cannot tell the feature exists from one that was never built.
  final WebDavCredentials? Function()? _webdavCredentials;
  final WebDavHandler _webdav;

  /// Resolves and redeems the invites a Library Card points at. Defaults to
  /// one built on the same database when the caller doesn't hand one in —
  /// every existing test that constructs a [LibraryServer] does not know
  /// about invites and shouldn't have to, the same reason [transcoder] is
  /// optional above.
  final InviteManager _invites;
  final ServerStatus Function() _statusProvider;

  /// Told after a phone has changed a like, so the computer's own screens
  /// follow and the library version moves.
  ///
  /// A callback rather than this class reaching for the desktop's
  /// [LibraryStore]: the server's whole job is to answer HTTP with a database,
  /// and it is constructed in tests with no interface behind it at all. Null
  /// there, and nothing is worse for it.
  final void Function()? _onLikeChanged;

  /// Produces smaller copies on request. Null in tests and on any build
  /// without an encoder, in which case every request is answered with the
  /// original file — a smaller product, not a broken one.
  final TranscodeService? _transcoder;

  HttpServer? _server;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  /// Binds to all interfaces, walking up the port range if the preferred port
  /// is taken (a second instance, or a leftover process).
  Future<ServerStartResult> start({
    int preferredPort = kDefaultServerPort,
  }) async {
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
    final router = Router(notFoundHandler: _handleNotFound)
      ..get(ApiRoutes.status, _handleStatus)
      ..post(ApiRoutes.pair, _handlePair)
      ..get('/api/invite/<id>', _handleInvitePreview)
      ..post('/api/invite/<id>/redeem', _handleInviteRedeem)
      ..get(ApiRoutes.libraryVersion, _authed(_handleLibraryVersion))
      ..get(ApiRoutes.library, _authed(_handleLibrary))
      ..get('/api/tracks/<id>', _authed(_handleTrack))
      ..get('/api/tracks/<id>/variant', _authed(_handleVariant))
      ..get('/api/tracks/<id>/audio', _authed(_handleAudio))
      ..get('/api/tracks/<id>/artwork', _authed(_handleArtwork))
      ..post('/api/tracks/<id>/like', _authed(_handleLike))
      ..get(ApiRoutes.artists, _authed(_handleArtists))
      ..get('/api/artists/<key>/image', _authed(_handleArtistImage))
      ..add('OPTIONS', '/dav', _webdavAuthed((r) => _webdav.handleOptions(r)))
      ..add(
        'OPTIONS',
        '/dav/<path|.*>',
        _webdavAuthed((r) => _webdav.handleOptions(r)),
      )
      ..add(
        'PROPFIND',
        '/dav',
        _webdavAuthed((r) => _webdav.handlePropfind(r, '')),
      )
      ..add(
        'PROPFIND',
        '/dav/<path|.*>',
        _webdavAuthed((r) => _webdav.handlePropfind(r, r.params['path'] ?? '')),
      )
      ..get('/dav', _webdavAuthed((r) => _webdav.handleGet(r, '')))
      ..get(
        '/dav/<path|.*>',
        _webdavAuthed((r) => _webdav.handleGet(r, r.params['path'] ?? '')),
      );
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
        final claimed =
            int.tryParse(request.headers[kProtocolHeader] ?? '') ?? 1;
        if (claimed >= kMinCompatibleProtocol) return inner(request);

        final status = _statusProvider();
        return _json({
          'error': 'upgrade_required',
          // Written here and read on the phone, which is why it names
          // itself rather than saying "this computer": on the other end this
          // is one library among several, and "this computer" there means
          // whichever one the reader happens to be thinking of.
          'message':
              '${status.deviceName} is running Swayve '
              '${status.appVersion} and needs a newer version of the phone '
              'app to connect.',
          'minProtocol': kMinCompatibleProtocol,
          'protocol': kProtocolVersion,
          'appVersion': status.appVersion,
          'releases': releasesPage().toString(),
        }, status: kUpgradeRequiredStatus);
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

      // Access that was granted for a week and has run out. 403 rather than
      // 401, and the difference matters: the phone reads 401 as "this pairing
      // is dead" and offers to forget the library, which is wrong here. The
      // pairing is intact, the terms have lapsed, and the fix is to be given
      // access again rather than to start over.
      if (device.grant.hasExpired()) {
        return _json({'error': 'access_expired'}, status: kForbiddenStatus);
      }

      // A phone renamed in its own settings says so on every request, so the
      // paired-devices list here follows along instead of showing whatever it
      // was called on the day it paired.
      _pairing.touch(device, name: request.headers[kDeviceNameHeader]);
      return inner(request, device);
    };
  }

  /// Wraps a WebDAV handler so it only runs once HTTP Basic auth checks out.
  ///
  /// A WebDAV client speaks Basic, not this app's bearer token, so this is a
  /// second gate rather than a reuse of [_authed] — and a distinct one from
  /// the pairing/device model entirely, since a WebDAV share has no concept
  /// of "this phone" to remember or expire.
  Handler _webdavAuthed(FutureOr<Response> Function(Request) inner) {
    return (Request request) async {
      final credentials = _webdavCredentials?.call();
      if (credentials == null) return Response.notFound(null);

      if (!_hasValidBasicAuth(request, credentials)) {
        return Response(
          401,
          headers: {'www-authenticate': 'Basic realm="Swayve"'},
        );
      }
      return inner(request);
    };
  }

  bool _hasValidBasicAuth(Request request, WebDavCredentials credentials) {
    final header = request.headers['authorization'];
    if (header == null || !header.toLowerCase().startsWith('basic ')) {
      return false;
    }

    final String decoded;
    try {
      decoded = utf8.decode(base64.decode(header.substring(6).trim()));
    } catch (_) {
      return false;
    }

    final separator = decoded.indexOf(':');
    if (separator < 0) return false;
    final user = decoded.substring(0, separator);
    final pass = decoded.substring(separator + 1);
    return _constantTimeEquals(user, credentials.username) &&
        _constantTimeEquals(pass, credentials.password);
  }

  /// Comparison that doesn't leak how much of the credential matched —
  /// mirrors [PairingManager]'s own code check, for the same reason.
  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Turns away a request to keep a copy from a library that only lends.
  ///
  /// Null when the request may proceed. Applied to the variant route
  /// unconditionally — nothing asks what a file would convert to except a
  /// download — and to the audio route only when the phone says it is keeping
  /// the bytes, so that streaming from a lend-only library still works.
  Response? _refuseDownload(PairedDevice device) {
    if (device.grant.allowDownload) return null;
    return _json({
      'error': 'download_not_permitted',
      'message': 'This library allows listening but not downloading.',
    }, status: kForbiddenStatus);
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
    final platform = (json['platform'] as String?)?.trim();

    if (code == null || deviceId == null || deviceId.isEmpty) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final resolvedName = deviceName?.isNotEmpty == true ? deviceName! : 'Phone';

    // A live "Pair phone" code first — it is the far more common case, and
    // checking it costs one comparison against whatever session happens to be
    // open. Only a code it doesn't recognise is worth asking the invites
    // table about, which is how "Enter Code" ends up accepting either kind of
    // code without the phone ever having to say which one it typed.
    final device =
        _pairing.redeem(
          code: code,
          deviceId: deviceId,
          deviceName: resolvedName,
          platform: platform,
        ) ??
        _invites.redeemByShortCode(
          code,
          deviceId: deviceId,
          deviceName: resolvedName,
          platform: platform,
        );
    if (device == null) {
      return _json({'error': 'invalid_or_expired_code'}, status: 401);
    }

    final status = _statusProvider();
    return _json({
      'token': device.token,
      'server': status.toJson(),
      // What the token that was just issued is allowed to do.
      //
      // A person's own computer grants everything, which is what
      // [PairedDevice.grant] defaults to and what this app has always done. It
      // is sent explicitly all the same: the phone has to be able to tell
      // "unrestricted" from "too old to say", and the day a computer starts
      // handing out narrower terms, the only thing that changes is what
      // `redeem` stored — not this route.
      kGrantKey: device.grant.toJson(),
    });
  }

  /// What a Library Card's QR resolves to before anybody has agreed to
  /// anything: whether the invite is still good, and the size of what it
  /// points at. Never the track list, never an address beyond what the QR
  /// already carried — this route exists so "Shared with you" has something
  /// to say, not so a stranger can enumerate somebody's library.
  Response _handleInvitePreview(Request request) {
    final id = request.params['id'];
    final invite = id == null ? null : _invites.preview(id);
    if (invite == null) {
      return _json(
        const InvitePreview(
          name: '',
          trackCount: 0,
          albumCount: 0,
          valid: false,
          reason: 'not_found',
        ).toJson(),
      );
    }

    final status = _statusProvider();
    return _json(
      InvitePreview(
        name: status.deviceName,
        trackCount: status.trackCount,
        albumCount: _db.albumCount(),
        valid: invite.isRedeemable,
        reason: invite.invalidReason,
      ).toJson(),
    );
  }

  /// The invite equivalent of [_handlePair] — same reply shape, spent on an
  /// invite id instead of a typed code, and reachable only after a person has
  /// seen [_handleInvitePreview]'s answer and chosen Connect.
  Future<Response> _handleInviteRedeem(Request request) async {
    final id = request.params['id'];
    if (id == null) return _json({'error': 'not_found'}, status: 404);

    final body = await request.readAsString();
    Map<String, Object?> json;
    try {
      json = jsonDecode(body) as Map<String, Object?>;
    } catch (_) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final deviceId = (json['deviceId'] as String?)?.trim();
    final deviceName = (json['deviceName'] as String?)?.trim();
    final platform = (json['platform'] as String?)?.trim();
    if (deviceId == null || deviceId.isEmpty) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final device = _invites.redeem(
      id,
      deviceId: deviceId,
      deviceName: deviceName?.isNotEmpty == true ? deviceName! : 'Phone',
      platform: platform,
    );
    if (device == null) {
      return _json({'error': 'invalid_invite'}, status: 401);
    }

    final status = _statusProvider();
    return _json({
      'token': device.token,
      'server': status.toJson(),
      kGrantKey: device.grant.toJson(),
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
    return _json({
      'version': _statusProvider().libraryVersion,
      'protocol': kProtocolVersion,
      'tracks': [
        // What this computer holds, which is not the same as every row in its
        // table. A plugin installed on the desktop puts its catalogue in the
        // same table, and those songs are not this machine's to serve: it has
        // no file to send, and a phone that asked for one would get a 404 for
        // music it had been told was there. The phone reaches that plugin's
        // catalogue by installing the plugin, not by syncing.
        for (final track in _db.allTracks())
          if (!track.isPluginTrack)
            track.toWireJson(hasArtwork: track.artworkPath != null),
      ],
    });
  }

  Response _handleTrack(Request request, PairedDevice device) {
    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    // A plugin's song reads as absent for the same reason it is left out of
    // the listing above: this computer does not hold it.
    if (track == null || track.isPluginTrack) {
      return _json({'error': 'not_found'}, status: 404);
    }
    return _json(track.toWireJson(hasArtwork: track.artworkPath != null));
  }

  /// Records that a phone liked, or unliked, a song.
  ///
  /// The only route on which the phone is an author rather than a reader, and
  /// deliberately the smallest one that could be: a flag, and a hash to attach
  /// it to. The computer owns the library, so this writes into the same likes
  /// overlay the desktop's own heart writes into and every paired phone hears
  /// the result on its next refresh.
  ///
  /// The hash in the body wins over the id in the path when the id has stopped
  /// meaning anything. A "Rebuild library" here between the phone's last sync
  /// and this request renumbers every track, and a like arriving moments later
  /// would otherwise be dropped with a 404 for a song that is plainly still
  /// there. The bytes are the identity; the id is a convenience.
  Future<Response> _handleLike(Request request, PairedDevice device) async {
    final Map<String, Object?> json;
    try {
      json = jsonDecode(await request.readAsString()) as Map<String, Object?>;
    } catch (_) {
      return _json({'error': 'bad_request'}, status: 400);
    }

    final liked = json['liked'];
    if (liked is! bool) return _json({'error': 'bad_request'}, status: 400);

    final id = request.params['id'];
    final byId = id == null ? null : _db.trackById(id);
    final claimed = (json['hash'] as String?)?.trim();
    final hash =
        byId?.hash ??
        (claimed != null && _db.trackByHash(claimed) != null ? claimed : null);
    if (hash == null) return _json({'error': 'not_found'}, status: 404);

    // The phone's own clock, when it sent one. A like made on Tuesday and
    // delivered on Friday belongs on Tuesday in the list, or the order of
    // somebody's liked songs would depend on when their computer happened to
    // be awake.
    final likedAtMs = (json['likedAt'] as num?)?.toInt();
    _db.setLiked(
      hash,
      liked,
      at: likedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(likedAtMs),
    );
    _onLikeChanged?.call();

    return _json({'hash': hash, 'liked': liked});
  }

  /// Describes what would be sent, and produces it, without sending it.
  Future<Response> _handleVariant(Request request, PairedDevice device) async {
    final refusal = _refuseDownload(device);
    if (refusal != null) return refusal;

    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    if (track == null) return _json({'error': 'not_found'}, status: 404);

    final requested = _requestedProfile(request);
    final AudioVariant variant;
    try {
      variant = await _variantFor(track, requested);
    } on TranscodeException catch (error) {
      // Answered rather than refused, for the same reason as the audio route:
      // the phone is about to be sent the original, and it needs the original's
      // size and hash to receive it correctly. The message rides along so the
      // failure is still visible rather than silently absorbed.
      try {
        final original = await _originalFor(track);
        return _json({
          'requested': requested.id,
          'profile': original.profileId,
          'hash': original.hash,
          'size': original.size,
          'format': original.format,
          'converted': false,
          'spec': original.spec.toJson(),
          'message': error.message,
        });
      } on FileSystemException {
        return _json({'error': 'file_missing'}, status: 410);
      }
    } on FileSystemException {
      return _json({'error': 'file_missing'}, status: 410);
    }

    return _json({
      'requested': requested.id,
      'profile': variant.profileId,
      'hash': variant.hash,
      'size': variant.size,
      'format': variant.format,
      'converted': variant.converted,
      'spec': variant.spec.toJson(),
    });
  }

  Future<Response> _handleAudio(Request request, PairedDevice device) async {
    // Only when the phone says it is keeping these bytes. A stream-only
    // library still streams, which is the point of being stream-only.
    if (request.url.queryParameters[kDownloadIntentParam] == '1') {
      final refusal = _refuseDownload(device);
      if (refusal != null) return refusal;
    }

    final id = request.params['id'];
    final track = id == null ? null : _db.trackById(id);
    if (track == null) return _json({'error': 'not_found'}, status: 404);

    if (track.sourcePath == null) {
      return _json({'error': 'no_source'}, status: 404);
    }

    AudioVariant variant;
    try {
      variant = await _variantFor(track, _requestedProfile(request));
    } on TranscodeException {
      // One song the encoder cannot handle — a damaged file, an exotic codec —
      // must not become a song that can never be synced. The original always
      // works, and the headers below say that is what was sent, so the phone
      // stores it and describes it accurately rather than failing forever on
      // a quality setting it cannot have.
      try {
        variant = await _originalFor(track);
      } on FileSystemException {
        return _json({'error': 'file_missing'}, status: 410);
      }
    } on FileSystemException {
      // Deleted, or the drive is disconnected; tell the phone precisely so it
      // can skip instead of retrying forever.
      return _json({'error': 'file_missing'}, status: 410);
    }

    if (!variant.file.existsSync()) {
      return _json({'error': 'file_missing'}, status: 410);
    }

    return _fileResponse(
      request,
      variant.file,
      contentType: audioContentType(variant.format),
      filename: '${_safeFilename(track)}.${variant.format}',
      extraHeaders: {
        // Kept for phones that predate variants and check this one.
        'x-track-hash': track.hash,
        VariantHeaders.hash: variant.hash,
        VariantHeaders.profile: variant.profileId,
        VariantHeaders.format: variant.format,
        VariantHeaders.size: '${variant.size}',
        VariantHeaders.codec: variant.spec.codec.name,
        if (variant.spec.bitrate != null)
          VariantHeaders.bitrate: '${variant.spec.bitrate}',
        if (variant.spec.sampleRate != null)
          VariantHeaders.sampleRate: '${variant.spec.sampleRate}',
        if (variant.spec.channels != null)
          VariantHeaders.channels: '${variant.spec.channels}',
      },
    );
  }

  /// The quality this request asked for, defaulting to the original.
  ///
  /// A phone that sends nothing is either old or deliberately asking for the
  /// files as they are. Both mean the same thing here.
  SyncProfile _requestedProfile(Request request) {
    final raw = request.url.queryParameters[kProfileQueryParam];
    if (raw == null || raw.isEmpty) return SyncProfile.original;
    return SyncProfile.fromId(raw);
  }

  Future<AudioVariant> _variantFor(Track track, SyncProfile profile) async {
    final transcoder = _transcoder;
    if (transcoder == null || !profile.convertsAnything) {
      return _originalFor(track);
    }
    return transcoder.variantFor(track: track, profile: profile);
  }

  /// The source file, described as the variant it is.
  Future<AudioVariant> _originalFor(Track track) async {
    final file = File(track.sourcePath!);
    if (!file.existsSync()) {
      throw const FileSystemException('The source file is gone');
    }
    return AudioVariant(
      file: file,
      hash: track.hash,
      // Read from disk rather than taken from the index: an edited file makes
      // the indexed length stale, and the phone would size a progress bar
      // against a number of bytes that never arrives.
      size: await file.length(),
      spec: track.spec,
      format: track.format,
      profileId: SyncProfile.original.id,
      converted: false,
    );
  }

  /// A filename a phone can show and a filesystem will accept.
  ///
  /// Only ever seen in a `content-disposition` header, but a converted file has
  /// no name of its own, and "3f9c1e…m4a" in a download list helps nobody.
  String _safeFilename(Track track) {
    final raw = '${track.artist} - ${track.title}';
    final cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    if (cleaned.isEmpty) return track.id;
    return cleaned.length > 96 ? cleaned.substring(0, 96) : cleaned;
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

  /// Every artist profile at once, with the key each picture is fetched by.
  ///
  /// Sent whole rather than one artist at a time because it is a few kilobytes
  /// of text for a whole library, and because a phone deciding which artists
  /// it needs would have to know what it is missing before it has anything to
  /// compare against.
  Response _handleArtists(Request request, PairedDevice device) {
    final profiles = _db.allArtistProfiles();
    return _json({
      'version': _statusProvider().libraryVersion,
      'protocol': kProtocolVersion,
      'artists': [
        for (final profile in profiles.values)
          profile.toWireJson(
            imageKey: cacheKeyFor(profile.key),
            // Asked of the disk rather than of the row. A picture whose file
            // has been deleted underneath us would otherwise have every phone
            // requesting it once per sync, forever.
            imageAvailable:
                profile.imagePath != null &&
                File(profile.imagePath!).existsSync(),
          ),
      ],
    });
  }

  Future<Response> _handleArtistImage(
    Request request,
    PairedDevice device,
  ) async {
    final key = request.params['key'];
    if (key == null || key.isEmpty) {
      return _json({'error': 'not_found'}, status: 404);
    }

    // The path carries a hash of the artist key, so the profile is found by
    // hashing each key rather than by looking one up. A library has tens of
    // profiles, this runs once per picture per sync, and it saves both sides
    // agreeing on how to escape a name like "AC/DC" in a URL.
    String? path;
    for (final profile in _db.allArtistProfiles().values) {
      if (cacheKeyFor(profile.key) == key) {
        path = profile.imagePath;
        break;
      }
    }
    if (path == null) return _json({'error': 'no_image'}, status: 404);

    final file = File(path);
    if (!file.existsSync()) return _json({'error': 'no_image'}, status: 404);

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
  }) {
    return rangedFileResponse(
      request,
      file,
      contentType: contentType,
      extraHeaders: {
        'content-disposition': 'inline; filename="$filename"',
        ...extraHeaders,
      },
    );
  }

  Response _json(Map<String, Object?> body, {int status = 200}) => Response(
    status,
    body: jsonEncode(body),
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  /// Shelf_router's own answer to an unmatched path is the plain string
  /// "Route not found", including at `/` itself — so the off-Wi-Fi address
  /// this server hands out, opened by a person rather than the app it was
  /// written for, greets them with a bare technical phrase instead of
  /// something that tells them what they are looking at.
  Response _handleNotFound(Request request) => Response.notFound(
    'This is a Swayve library address, not a web page. Open it from the '
    'Swayve app to connect — there is nothing to see here in a browser.',
    headers: {'content-type': 'text/plain; charset=utf-8'},
  );

  /// The last thing between an unhandled failure here and a phone somewhere
  /// else.
  ///
  /// It used to put `'$error'` on the wire, which meant a Dart exception's
  /// `toString` — a file path, a socket message, sometimes a stack fragment —
  /// travelled off this computer to whatever the phone did with it, while the
  /// only copy of the actual failure vanished with the request. Both halves of
  /// that were the wrong way round.
  ///
  /// Now the exception goes to the log, where it can be read with its stack and
  /// the route that produced it, and the phone is sent something it can act on:
  /// a stable `error` code for anything that wants to branch, and a `detail`
  /// written for a person to read. The route is included in the log and not in
  /// the response, because the phone already knows what it asked for and this
  /// computer is the only place the answer lives.
  Middleware _errorMiddleware() => (Handler inner) {
    return (Request request) async {
      try {
        return await inner(request);
      } catch (error, stack) {
        Log.error(
          LogSubsystem.network,
          'Request failed on this computer',
          data: {'method': request.method, 'route': '/${request.url.path}'},
          error: error,
          stack: stack,
        );
        return Response.internalServerError(
          body: jsonEncode({
            'error': 'server_error',
            'detail':
                'This computer could not finish that request. It is '
                'still running, so trying again usually works.',
          }),
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
    };
  };
}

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
