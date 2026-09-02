@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/artist_profile.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/networking/protocol.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/server/library_server.dart';
import 'package:music_sync/desktop/server/pairing_manager.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:path/path.dart' as p;

/// An artist's photograph and biography reaching the phone.
///
/// Two things are being checked, and the second matters more than it looks.
/// One: a profile written on the computer arrives, picture included, without
/// any audio moving — the same property album corrections have. Two: the
/// **attribution travels with it**. Wikipedia's text is CC BY-SA and a Commons
/// photograph carries its author's own terms; a phone that showed the words and
/// the picture but dropped the credit would be the one place in the app where
/// the licence is not being met, and it is the place a person actually reads.
void main() {
  late Directory sandbox;
  late AppDatabase desktopDb;
  late AppDatabase phoneDb;
  late LibraryStore desktopLibrary;
  late LibraryStore phoneLibrary;
  late LibraryServer server;
  late LibraryClient client;
  late SyncEngine engine;
  late AppPaths desktopPaths;
  late AppPaths phonePaths;

  /// Stands in for a photograph: a PNG magic number and some noise, so the
  /// bytes that arrive can be told apart from the bytes that did not.
  final photo = <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    ...List<int>.generate(2048, (i) => (i * 13) & 0xff),
  ];

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_artist_');

    desktopPaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'pc')),
      makeCurrent: false,
    );
    phonePaths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'phone')),
    );

    desktopDb = AppDatabase.open(desktopPaths.databaseFile);
    phoneDb = AppDatabase.open(phonePaths.databaseFile);
    desktopLibrary = LibraryStore(desktopDb);
    phoneLibrary = LibraryStore(phoneDb);
    engine = SyncEngine(
      database: phoneDb,
      library: phoneLibrary,
      paths: phonePaths,
    );

    final music = Directory(p.join(sandbox.path, 'music'))..createSync();
    final file = File(p.join(music.path, 'song.flac'))
      ..writeAsBytesSync(List<int>.generate(4096, (i) => i & 0xff));

    final track = Track(
      id: 'track-1',
      hash: await hashFile(file),
      title: 'A Song',
      artist: 'The Band',
      albumArtist: 'The Band',
      album: 'An Album',
      duration: const Duration(minutes: 4),
      format: 'flac',
      fileSize: file.lengthSync(),
      sourcePath: file.path,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
    );
    desktopDb.upsertTrack(track);
    desktopLibrary.reload();

    // The phone already holds the audio, so anything that queues a download
    // during this test is a regression rather than a first sync.
    final localCopy = File(phonePaths.audioFile(track.id, 'flac'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(file.readAsBytesSync());
    phoneDb.upsertTrack(
      track.copyWith(
        sourcePath: '',
        localPath: localCopy.path,
        syncState: SyncState.downloaded,
      ),
    );
    phoneLibrary.reload();

    final pairing = PairingManager(desktopDb);
    server = LibraryServer(
      database: desktopDb,
      pairing: pairing,
      statusProvider: () => ServerStatus(
        deviceId: 'pc-under-test',
        deviceName: 'Test PC',
        libraryVersion: desktopDb.getIntSetting(SettingKeys.libraryVersion),
        trackCount: 1,
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: '9.9.9',
      ),
    );
    final started = await server.start(preferredPort: 47811);
    expect(started.isRunning, isTrue, reason: started.error);

    final device = pairing.redeem(
      code: pairing.begin().code,
      deviceId: 'phone-under-test',
      deviceName: 'Test Phone',
    )!;
    client = LibraryClient(
      baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: started.port!),
      token: device.token,
    );
  });

  tearDown(() async {
    client.close();
    await server.stop();
    desktopDb.dispose();
    phoneDb.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  /// Files a profile on the computer as though a Wikipedia lookup had produced
  /// it, picture and credits included.
  void storeProfileOnComputer() {
    final image = File(desktopPaths.artistImageFile(cacheKeyFor('the band')))
      ..createSync(recursive: true)
      ..writeAsBytesSync(photo);

    desktopDb.saveArtistProfile(
      ArtistProfile(
        key: 'the band',
        name: 'The Band',
        biography: 'A group that recorded four albums between 1979 and 1984.',
        source: ArtistProfileSource.wikipedia,
        sourceUrl: 'https://en.wikipedia.org/wiki/The_Band_(example)',
        imagePath: image.path,
        imageCredit: 'Photograph by A. Photographer',
        imageLicence: 'CC BY-SA 4.0',
        imageSourceUrl: 'https://commons.wikimedia.org/wiki/File:Example.png',
        fetchedAt: DateTime(2026, 3, 1),
      ),
    );
  }

  test('a profile written on the computer arrives on the phone', () async {
    storeProfileOnComputer();

    final plan = await engine.refreshMetadata(
      client,
      profile: SyncProfile.original,
    );
    phoneLibrary.reload();

    final onPhone = phoneDb.artistProfile('the band');
    expect(onPhone, isNotNull, reason: 'the profile has to cross the wire');
    expect(onPhone!.biography, contains('four albums'));
    expect(onPhone.name, 'The Band');

    expect(
      plan.missing,
      isEmpty,
      reason: 'a biography is not a reason to re-download any music',
    );
  });

  test('the credit and the licence travel with what they describe', () async {
    storeProfileOnComputer();
    await engine.refreshMetadata(client, profile: SyncProfile.original);

    final onPhone = phoneDb.artistProfile('the band')!;
    expect(onPhone.source, ArtistProfileSource.wikipedia);
    expect(onPhone.sourceUrl, contains('en.wikipedia.org'));
    expect(
      onPhone.textAttribution,
      isNotNull,
      reason: 'CC BY-SA text without a line saying so is a licence breach',
    );
    expect(onPhone.imageCredit, 'Photograph by A. Photographer');
    expect(onPhone.imageLicence, 'CC BY-SA 4.0');
    expect(onPhone.imageSourceUrl, contains('commons.wikimedia.org'));
  });

  test('the photograph is fetched and stored on the phone itself', () async {
    storeProfileOnComputer();
    await engine.refreshMetadata(client, profile: SyncProfile.original);

    final onPhone = phoneDb.artistProfile('the band')!;
    expect(onPhone.hasImage, isTrue);

    final stored = File(onPhone.imagePath!);
    expect(stored.existsSync(), isTrue);
    expect(stored.readAsBytesSync(), photo);
    // The path is this phone's own, not the computer's — a phone pointing at a
    // file on a PC it may never see again would show a broken portrait.
    expect(p.isWithin(phonePaths.root.path, stored.path), isTrue);
  });

  test('the artist screen reads the corrected name, not the tag', () async {
    desktopDb.saveArtistProfile(
      ArtistProfile(key: 'the band', name: 'The Band (Proper Spelling)'),
    );
    await engine.refreshMetadata(client, profile: SyncProfile.original);
    phoneLibrary.reload();

    final artist = phoneLibrary.artistByKey('the band');
    expect(artist, isNotNull);
    expect(artist!.name, 'The Band (Proper Spelling)');
    // Grouping still happens on what the files say, so the songs stay together
    // under the artist whose name was corrected.
    expect(artist.tracks, hasLength(1));
  });

  test(
    'a profile removed on the computer stops being shown on the phone',
    () async {
      storeProfileOnComputer();
      await engine.refreshMetadata(client, profile: SyncProfile.original);
      expect(phoneDb.artistProfile('the band'), isNotNull);

      desktopDb.deleteArtistProfile('the band');
      await engine.refreshMetadata(client, profile: SyncProfile.original);
      phoneLibrary.reload();

      expect(
        phoneDb.artistProfile('the band'),
        isNull,
        reason: 'a biography deleted on the computer is deleted everywhere',
      );
    },
  );

  test(
    'a computer with nothing to say about its artists syncs anyway',
    () async {
      // No profiles at all: the ordinary state of a library nobody has looked
      // anything up for, and the one that must not fail.
      final plan = await engine.refreshMetadata(
        client,
        profile: SyncProfile.original,
      );
      expect(plan.missing, isEmpty);
      expect(phoneDb.artistProfile('the band'), isNull);
      expect(phoneLibrary.artistByKey('the band')!.name, 'The Band');
    },
  );
}
