@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:path/path.dart' as p;

/// The update lever, exercised against a real HTTP server: an out-of-date
/// phone must be turned away with an explanation, and must still be able to
/// find out why.
void main() {
  group('the desktop turns away builds it cannot work with', () {
    late Directory sandbox;
    late AppDatabase db;
    late LibraryServer server;
    late int port;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_gate_');
      final paths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'pc')),
        makeCurrent: false,
      );
      db = AppDatabase.open(paths.databaseFile);

      server = LibraryServer(
        database: db,
        pairing: PairingManager(db),
        statusProvider: () => ServerStatus(
          deviceId: 'pc-under-test',
          deviceName: 'Test PC',
          libraryVersion: 1,
          trackCount: 0,
          protocolVersion: kProtocolVersion,
          minClientProtocol: kMinCompatibleProtocol,
          appVersion: '9.9.9',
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

    Future<HttpClientResponse> get(String path, {String? protocol}) async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(
          Uri(scheme: 'http', host: '127.0.0.1', port: port, path: path),
        );
        if (protocol != null) request.headers.set(kProtocolHeader, protocol);
        return await request.close();
      } finally {
        client.close(force: false);
      }
    }

    test(
      'status always answers, however old the caller claims to be',
      () async {
        // This is the escape hatch: a phone locked out of everything else must
        // still be able to read who it is talking to and why it was refused.
        final response = await get(ApiRoutes.status, protocol: '0');
        expect(response.statusCode, 200);

        final json =
            jsonDecode(await response.transform(utf8.decoder).join())
                as Map<String, Object?>;
        expect(json['minProtocol'], kMinCompatibleProtocol);
        expect(json['appVersion'], '9.9.9');
      },
    );

    test('a caller below the minimum is refused with 426', () async {
      final response = await get(ApiRoutes.libraryVersion, protocol: '0');
      expect(response.statusCode, kUpgradeRequiredStatus);

      final json =
          jsonDecode(await response.transform(utf8.decoder).join())
              as Map<String, Object?>;
      expect(json['error'], 'upgrade_required');
      expect(json['minProtocol'], kMinCompatibleProtocol);
      // The refusal has to say what to do about it, not just that it happened.
      expect(json['message'], contains('9.9.9'));
      expect(json['releases'], contains('github.com'));
    });

    test('a current caller gets past the gate', () async {
      final response = await get(
        ApiRoutes.libraryVersion,
        protocol: '$kProtocolVersion',
      );
      // 401 rather than 426: it reached the auth layer, which is the point.
      expect(response.statusCode, 401);
      await response.drain<void>();
    });

    test('a caller predating the header is assumed to be protocol 1', () async {
      // Builds shipped before the gate existed send nothing. They must not be
      // read as protocol 0 and locked out by a release that changed nothing.
      final response = await get(ApiRoutes.libraryVersion);
      expect(response.statusCode, isNot(kUpgradeRequiredStatus));
      await response.drain<void>();
    });

    test('the gate covers audio, not just metadata', () async {
      final response = await get('/api/tracks/anything/audio', protocol: '0');
      expect(response.statusCode, kUpgradeRequiredStatus);
      await response.drain<void>();
    });
  });

  group('the phone understands being turned away', () {
    late HttpServer stub;

    setUp(() async {
      // A desktop from the future: refuses everything with 426.
      stub = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      stub.listen((request) async {
        request.response
          ..statusCode = kUpgradeRequiredStatus
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'error': 'upgrade_required',
              'message':
                  'Studio PC is running Swayve 2.0.0 and needs a '
                  'newer version of the phone app.',
            }),
          );
        await request.response.close();
      });
    });

    tearDown(() => stub.close(force: true));

    test('a 426 becomes an update prompt, not a generic failure', () async {
      final client = LibraryClient(
        baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
        token: 'irrelevant',
      );
      addTearDown(client.close);

      await expectLater(
        client.libraryVersion(),
        throwsA(
          isA<LibraryClientException>()
              .having((e) => e.kind, 'kind', ClientErrorKind.updateRequired)
              // The server's own sentence reaches the screen, naming the
              // machine and its version.
              .having((e) => e.userMessage, 'userMessage', contains('2.0.0')),
        ),
      );
    });

    test('pairing against a too-new computer explains itself too', () async {
      await expectLater(
        LibraryClient.pair(
          baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
          code: 'ABC123',
          deviceId: 'phone-1',
          deviceName: 'Phone',
        ),
        throwsA(
          isA<LibraryClientException>().having(
            (e) => e.kind,
            'kind',
            ClientErrorKind.updateRequired,
          ),
        ),
      );
    });

    test(
      'a downloading phone is told to update rather than left retrying',
      () async {
        final client = LibraryClient(
          baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
          token: 'irrelevant',
        );
        addTearDown(client.close);

        final target = File(
          p.join(Directory.systemTemp.createTempSync('gate_dl_').path, 'a.mp3'),
        );

        await expectLater(
          client.downloadAudio(trackId: 't1', target: target),
          throwsA(
            isA<LibraryClientException>().having(
              (e) => e.kind,
              'kind',
              ClientErrorKind.updateRequired,
            ),
          ),
        );
      },
    );
  });
}
