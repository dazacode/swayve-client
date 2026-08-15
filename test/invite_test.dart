import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/invite.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/desktop/server/invite_manager.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:path/path.dart' as p;

/// A Library Card's invite: made to leave the room, and revocable once it
/// has.
///
/// Where `library_permissions_test.dart` is about the terms a grant carries
/// once redeemed, this suite is about the door itself — whether an invite can
/// be looked at before anything is granted, whether it stops working the ways
/// it is supposed to (revoked, expired, used up), and that "Enter Code"
/// resolves one exactly as it resolves a live pairing code, through the same
/// route.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late PairingManager pairing;
  late InviteManager invites;
  late LibraryServer server;
  late int port;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_invites_');
    db = AppDatabase.open(p.join(sandbox.path, 'library.db'));

    final audioFile = File(p.join(sandbox.path, 'song.mp3'))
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
    invites = InviteManager(db);
    server = LibraryServer(
      database: db,
      pairing: pairing,
      invites: invites,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: "Sean's Library",
        libraryVersion: 1,
        trackCount: db.trackCount(),
        protocolVersion: kProtocolVersion,
        port: port,
      ),
    );

    final started = await server.start(preferredPort: 47511);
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

  Future<HttpClientResponse> get(String path) async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(uri(path));
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    final response = await request.close();
    return response;
  }

  Future<HttpClientResponse> post(
    String path,
    Map<String, Object?> body,
  ) async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.postUrl(uri(path));
    request.headers.contentType = ContentType.json;
    request.headers.set(kProtocolHeader, '$kProtocolVersion');
    request.write(jsonEncode(body));
    final response = await request.close();
    return response;
  }

  Future<InvitePreview> previewOf(String id) async {
    final response = await get(ApiRoutes.invite(id));
    final body = await response.transform(utf8.decoder).join();
    expect(response.statusCode, 200);
    return InvitePreview.fromJson(jsonDecode(body) as Map<String, Object?>);
  }

  group('the preview a phone reads before anything is granted', () {
    test('says the invite is good, and how big the library is', () async {
      final invite = invites.create();

      final preview = await previewOf(invite.id);

      expect(preview.valid, isTrue);
      expect(preview.name, "Sean's Library");
      expect(preview.trackCount, 1);
      expect(preview.albumCount, 1);
      expect(preview.reason, isNull);
    });

    test(
      'an id nobody issued reads as not found rather than throwing',
      () async {
        final preview = await previewOf('not-a-real-invite');

        expect(preview.valid, isFalse);
        expect(preview.reason, 'not_found');
      },
    );

    test('never redeems anything by being looked at', () async {
      final invite = invites.create();

      await previewOf(invite.id);
      await previewOf(invite.id);
      await previewOf(invite.id);

      final stored = db.inviteById(invite.id);
      expect(stored!.redemptionCount, 0);
    });
  });

  group('redeeming', () {
    test(
      'exchanges an invite id for a token, on the terms it carries',
      () async {
        final invite = invites.create(grant: LibraryGrant.streamOnly);

        final response = await post(ApiRoutes.inviteRedeem(invite.id), {
          'deviceId': 'phone-1',
          'deviceName': 'Test Phone',
        });
        final body =
            jsonDecode(await response.transform(utf8.decoder).join())
                as Map<String, Object?>;

        expect(response.statusCode, 200);
        expect(body['token'], isA<String>());
        expect(LibraryGrant.fromJson(body[kGrantKey]), LibraryGrant.streamOnly);
      },
    );

    test('a redeemed token authenticates like any other', () async {
      final invite = invites.create();
      final redeemed = await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });
      final token =
          (jsonDecode(await redeemed.transform(utf8.decoder).join())
                  as Map<String, Object?>)['token']
              as String;

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(uri(ApiRoutes.library));
      request.headers.set(kProtocolHeader, '$kProtocolVersion');
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      await response.drain<void>();

      expect(response.statusCode, 200);
    });

    test('records the redemption', () async {
      final invite = invites.create();

      await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(db.inviteById(invite.id)!.redemptionCount, 1);
    });

    test('refuses an id nobody issued', () async {
      final response = await post(ApiRoutes.inviteRedeem('not-a-real-invite'), {
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(response.statusCode, 401);
    });
  });

  group('an invite that no longer works', () {
    test('revoked: the preview says so, and redeeming fails', () async {
      final invite = invites.create();
      invites.revoke(invite.id);

      final preview = await previewOf(invite.id);
      final redeemed = await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(preview.valid, isFalse);
      expect(preview.reason, 'revoked');
      expect(redeemed.statusCode, 401);
    });

    test('expired: same shape of refusal', () async {
      final invite = invites.create(
        expiresAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );

      final preview = await previewOf(invite.id);
      final redeemed = await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(preview.reason, 'expired');
      expect(redeemed.statusCode, 401);
    });

    test('exhausted: good until its one redemption is spent', () async {
      final invite = invites.create(maxRedemptions: 1);

      final first = await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-1',
        'deviceName': 'First Phone',
      });
      final preview = await previewOf(invite.id);
      final second = await post(ApiRoutes.inviteRedeem(invite.id), {
        'deviceId': 'phone-2',
        'deviceName': 'Second Phone',
      });

      expect(first.statusCode, 200);
      expect(preview.reason, 'exhausted');
      expect(second.statusCode, 401);
    });

    test('revoking one invite leaves a sibling untouched', () async {
      final revoked = invites.create(label: 'Posted publicly');
      final untouched = invites.create(label: "Sean's phone");

      invites.revoke(revoked.id);

      expect((await previewOf(revoked.id)).valid, isFalse);
      expect((await previewOf(untouched.id)).valid, isTrue);
    });
  });

  group('"Enter Code" resolves either kind of code, through one route', () {
    test('a live pairing code still pairs exactly as it always has', () async {
      final session = pairing.begin();

      final response = await post(ApiRoutes.pair, {
        'code': session.code,
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(response.statusCode, 200);
    });

    test("an invite's short code pairs through the same route", () async {
      final invite = invites.create();

      final response = await post(ApiRoutes.pair, {
        'code': invite.shortCode,
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });
      final body =
          jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, Object?>;

      expect(response.statusCode, 200);
      expect(body['token'], isA<String>());
      expect(db.inviteById(invite.id)!.redemptionCount, 1);
    });

    test('a code that is neither is refused, not crashed on', () async {
      final response = await post(ApiRoutes.pair, {
        'code': 'ZZZZZZ',
        'deviceId': 'phone-1',
        'deviceName': 'Test Phone',
      });

      expect(response.statusCode, 401);
    });
  });
}
