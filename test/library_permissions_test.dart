import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:path/path.dart' as p;

/// A library that lends but does not give.
///
/// The permissions half of the product's premise: a music source is not
/// automatically the phone owner's own computer, and one that belongs to
/// somebody else may allow listening and refuse copies. These tests are about
/// the seam that makes that possible — what a computer says when it hands out a
/// token, and what it does afterwards when the token asks for something the
/// grant does not cover.
///
/// Deliberately not dependent on the generated audio fixtures: a few bytes in a
/// file are enough to tell a 200 from a 403, and this suite has to run on a
/// fresh clone.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late PairingManager pairing;
  late LibraryServer server;
  late int port;
  late File audioFile;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_grants_');
    db = AppDatabase.open(p.join(sandbox.path, 'library.db'));

    audioFile = File(p.join(sandbox.path, 'song.mp3'))
      ..writeAsBytesSync(List<int>.filled(2048, 7));

    db.upsertTracks([
      Track(
        id: 'song-1',
        hash: 'hash-1',
        title: 'Squabble Up',
        artist: 'Kendrick Lamar',
        albumArtist: 'Kendrick Lamar',
        album: 'GNX',
        duration: const Duration(minutes: 3),
        format: 'mp3',
        fileSize: 2048,
        sourcePath: audioFile.path,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        syncState: SyncState.downloaded,
      ),
    ]);

    pairing = PairingManager(db);
    server = LibraryServer(
      database: db,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: 1,
        trackCount: db.trackCount(),
        protocolVersion: kProtocolVersion,
        port: port,
      ),
    );

    final started = await server.start(preferredPort: 47411);
    expect(started.isRunning, isTrue, reason: started.error);
    port = started.port!;
  });

  tearDown(() async {
    await server.stop();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Uri uri(String path, {Map<String, String>? query}) => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: port,
    path: path,
    queryParameters: query,
  );

  /// Pairs over the real route and returns the reply.
  ///
  /// The route redeems on this computer's own terms, which today are
  /// unrestricted — so this is the path that exercises the wire format, and
  /// [grantTo] below is the one that exercises the terms.
  Future<Map<String, Object?>> pairOverTheWire() async {
    final session = pairing.begin();
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    final request = await client.postUrl(uri(ApiRoutes.pair));
    request.headers.contentType = ContentType.json;
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    request.write(
      jsonEncode({
        'code': session.code,
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      }),
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    expect(response.statusCode, 200);
    return jsonDecode(body) as Map<String, Object?>;
  }

  /// Redeems a code on [grant]'s terms, and returns the token it issued.
  ///
  /// Through the manager rather than the route, because the route is where a
  /// sharing UI would *choose* a grant and there is no such UI yet. Redeeming
  /// twice would not do: re-pairing deliberately re-grants, so a second,
  /// unrestricted redemption would overwrite exactly the thing under test.
  String grantTo(LibraryGrant grant) {
    final session = pairing.begin();
    final device = pairing.redeem(
      code: session.code,
      deviceId: 'phone-1',
      deviceName: 'Test Phone',
      grant: grant,
    );
    expect(device, isNotNull);
    return device!.token;
  }

  Future<HttpClientResponse> get(
    String path, {
    required String token,
    Map<String, String>? query,
  }) async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(uri(path, query: query));
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final response = await request.close();
    await response.drain<void>();
    return response;
  }

  group('what a computer says when it hands out a token', () {
    test(
      'states the terms, so silence can keep meaning "everything"',
      () async {
        final reply = await pairOverTheWire();

        expect(reply[kGrantKey], isNotNull);
        expect(LibraryGrant.fromJson(reply[kGrantKey]), LibraryGrant.full);
      },
    );

    test('a phone reading no grant at all still gets everything', () {
      // The compatibility promise in one line: a computer too old to send this
      // key grants what it has always granted, so updating a phone cannot take
      // away downloads that worked yesterday.
      expect(LibraryGrant.fromJson(null), LibraryGrant.full);
    });
  });

  group('a lend-only library', () {
    late String token;

    setUp(() => token = grantTo(LibraryGrant.streamOnly));

    test('still streams', () async {
      // The whole point of lending. A refusal here would make "allow
      // streaming, refuse downloading" indistinguishable from no access.
      final response = await get(ApiRoutes.trackAudio('song-1'), token: token);

      expect(response.statusCode, anyOf(200, 206));
    });

    test('refuses the same bytes when they are being kept', () async {
      final response = await get(
        ApiRoutes.trackAudio('song-1'),
        token: token,
        query: {kDownloadIntentParam: '1'},
      );

      expect(response.statusCode, kForbiddenStatus);
    });

    test(
      'refuses to describe a variant, which only a download asks for',
      () async {
        final response = await get(
          ApiRoutes.trackVariant('song-1'),
          token: token,
        );

        expect(response.statusCode, kForbiddenStatus);
      },
    );

    test(
      'says no with 403 rather than 401, which means something else',
      () async {
        // 401 is what the phone reads as "this pairing is dead", and it responds
        // by offering to pair again — which cannot help somebody whose library
        // simply does not lend files. The two have to stay distinguishable.
        final response = await get(
          ApiRoutes.trackVariant('song-1'),
          token: token,
        );

        expect(response.statusCode, isNot(401));
        expect(response.statusCode, kForbiddenStatus);
      },
    );

    test('still serves the library listing', () async {
      final response = await get(ApiRoutes.library, token: token);

      expect(response.statusCode, 200);
    });
  });

  group('access that has run out', () {
    late String token;

    setUp(() {
      token = grantTo(
        LibraryGrant(
          expiresAt: DateTime.now().subtract(const Duration(days: 1)),
        ),
      );
    });

    test('stops everything, not only downloading', () async {
      final listing = await get(ApiRoutes.library, token: token);
      final audio = await get(ApiRoutes.trackAudio('song-1'), token: token);

      expect(listing.statusCode, kForbiddenStatus);
      expect(audio.statusCode, kForbiddenStatus);
    });

    test('leaves the pairing itself intact', () async {
      // Expiry is not revocation. The row is still there, and the phone is
      // told 403 rather than 401 precisely so it does not throw the pairing
      // away over terms that could be renewed.
      expect(db.deviceById('phone-1'), isNotNull);
      expect(db.deviceById('phone-1')!.grant.hasExpired(), isTrue);
    });
  });

  group('a library that grants everything', () {
    late String token;

    setUp(() => token = grantTo(LibraryGrant.full));

    test('serves a download exactly as it always did', () async {
      final variant = await get(ApiRoutes.trackVariant('song-1'), token: token);
      final audio = await get(
        ApiRoutes.trackAudio('song-1'),
        token: token,
        query: {kDownloadIntentParam: '1'},
      );

      expect(variant.statusCode, 200);
      expect(audio.statusCode, anyOf(200, 206));
    });
  });
}
