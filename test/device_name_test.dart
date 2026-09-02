@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:path/path.dart' as p;

/// Renaming a phone, and having it mean something.
///
/// A device name used to be captured once at pairing and never mentioned
/// again, which made the setting a lie: you could rename your phone and the
/// computer's list of paired devices would keep the old name forever. The name
/// now travels on every request, so the setting is real.
///
/// It is cosmetic and must stay that way — identity is the token. A phone that
/// sends a different name is still the same phone.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late PairingManager pairing;
  late LibraryServer server;
  late PairedDevice device;
  late Uri baseUri;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_name_');
    final paths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'pc')),
      makeCurrent: false,
    );
    db = AppDatabase.open(paths.databaseFile);
    pairing = PairingManager(db);

    server = LibraryServer(
      database: db,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: 1,
        trackCount: 0,
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: '9.9.9',
      ),
    );
    final started = await server.start(preferredPort: 47811);
    expect(started.isRunning, isTrue, reason: started.error);
    baseUri = Uri(scheme: 'http', host: '127.0.0.1', port: started.port!);

    device = pairing.redeem(
      code: pairing.begin().code,
      deviceId: 'phone-under-test',
      deviceName: 'Seans iPhone',
    )!;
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

  LibraryClient clientNamed(String? name) =>
      LibraryClient(baseUri: baseUri, token: device.token, deviceName: name);

  test('the name from pairing is what the computer lists', () {
    expect(pairing.pairedDevices().single.name, 'Seans iPhone');
  });

  test('a rename reaches the computer on the next request', () async {
    final client = clientNamed('The Good Phone');
    await client.libraryVersion();
    client.close();

    expect(pairing.pairedDevices().single.name, 'The Good Phone');
  });

  test('and the pairing itself is untouched by it', () async {
    final client = clientNamed('Something Else Entirely');
    await client.libraryVersion();
    client.close();

    final paired = pairing.pairedDevices().single;
    expect(paired.id, 'phone-under-test');
    expect(
      paired.token,
      device.token,
      reason: 'a name is cosmetic; the token is the identity',
    );
  });

  test('a phone that sends no name keeps the one it paired with', () async {
    // Which is also every build made before the header existed.
    final client = clientNamed(null);
    await client.libraryVersion();
    client.close();

    expect(pairing.pairedDevices().single.name, 'Seans iPhone');
  });

  test('a blank name is ignored rather than blanking the entry', () async {
    final client = clientNamed('   ');
    await client.libraryVersion();
    client.close();

    expect(pairing.pairedDevices().single.name, 'Seans iPhone');
  });

  test('a name outside Latin-1 is dropped, not thrown over', () async {
    // Header values cannot carry arbitrary text, and a phone can be called
    // anything. Failing every request over a cosmetic field would be the worst
    // possible trade, so the name is simply left off.
    final client = clientNamed('Seán’s iPhone 📱');

    await expectLater(client.libraryVersion(), completes);
    expect(pairing.pairedDevices().single.name, 'Seans iPhone');

    client.close();
  });

  test('renaming persists across a restart', () async {
    await DeviceIdentity.rename(db, 'Renamed Phone');
    final reloaded = await DeviceIdentity.load(db);
    expect(reloaded.name, 'Renamed Phone');
    expect(reloaded.id, isNotEmpty);
  });

  test('an empty rename is refused rather than clearing the name', () async {
    final before = await DeviceIdentity.load(db);
    await DeviceIdentity.rename(db, '   ');
    final after = await DeviceIdentity.load(db);
    expect(after.name, before.name);
  });
}
