import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/music_library.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:path/path.dart' as p;

/// Deleting a download, and the one question a confirmation has to get right.
///
/// Removing a download is ordinarily reversible in seconds — the library is in
/// the next room and the song comes straight back. For some songs it is not,
/// and the difference is invisible at the moment somebody presses the button.
/// `strandedBy` is what the dialog counts, so what it counts has to be the same
/// thing the sentence promises.
///
/// The trap it was written out of: an earlier version asked "could this still
/// be *streamed*", while every sentence built on it talked about getting the
/// file back. Those come apart in both directions — a library with a lapsed
/// grant is awake and would still refuse, and a lend-only library streams
/// happily while never sending a file again.
///
/// One half of that is covered here and one half is not, deliberately. A link
/// only becomes `connected` after a real probe over a socket, so everything in
/// this file is out of reach and `isStranded` short-circuits on reachability
/// before it ever reads the grant. The grant half is held down instead by
/// `MusicLibrary.canDownload` in `music_library_test.dart` and by the server's
/// own refusals in `library_permissions_test.dart`; proving the two joined up
/// would take the paired-server harness that `end_to_end_sync_test.dart` uses.
void main() {
  late Directory sandbox;
  late AppDatabase db;
  late LibraryStore library;
  late MobileController mobile;

  Track song(
    String id, {
    required String title,
    String? origin,
    String? localPath,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: 'Artist',
      albumArtist: 'Artist',
      album: 'Album',
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 4096,
      localPath: localPath,
      originDeviceId: origin,
      syncState: localPath == null ? SyncState.remote : SyncState.downloaded,
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
    );
  }

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_removal_');
    final paths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'phone')),
      makeCurrent: false,
    );
    db = AppDatabase.open(paths.databaseFile);

    db.upsertTracks([
      song(
        'here',
        title: 'Held Here',
        origin: 'studio',
        localPath: '/p/a.flac',
      ),
      song(
        'also',
        title: 'Also Held',
        origin: 'studio',
        localPath: '/p/b.flac',
      ),
      song('orphan', title: 'From Nowhere', localPath: '/p/c.flac'),
      song('remote', title: 'Not Downloaded', origin: 'studio'),
    ]);
    db.upsertDevice(
      PairedDevice(
        id: 'studio',
        name: 'Studio PC',
        token: 'token',
        pairedAt: DateTime(2026),
      ),
    );

    library = LibraryStore(db);
    mobile = MobileController(
      database: db,
      library: library,
      paths: paths,
      identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
    );
    library.reload();
    // The registry without the network half of `init`, which would go hunting
    // for a computer that does not exist and take a subnet sweep to find out.
    // Everything is therefore unreachable, which is the phone's ordinary state
    // away from home and the state this file is mostly about.
    await mobile.loadDevices();
  });

  tearDown(() {
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL briefly; the temp dir is disposable.
    }
  });

  Track track(String id) => library.trackById(id)!;

  group('what could not be fetched back', () {
    test('a song whose library is out of reach', () {
      expect(mobile.isStranded(track('here')), isTrue);
    });

    test('a song whose library has been forgotten entirely', () {
      // No origin and no pairing to fall back on. Nothing on the network could
      // answer for it, which is the strongest form of the same problem.
      expect(mobile.isStranded(track('orphan')), isTrue);
    });

    test('a song that is not downloaded cannot be stranded by deleting it', () {
      // Nothing to delete, so nothing to warn about. Counting it would inflate
      // every figure on a screen listing a mixed album.
      expect(mobile.isStranded(track('remote')), isFalse);
    });

    test('the count is over the downloaded songs only', () {
      final all = library.allTracks;

      expect(all.length, 4);
      expect(mobile.strandedBy(all), 3, reason: 'three of the four are here');
    });

    test('an empty set strands nothing', () {
      expect(mobile.strandedBy(const []), 0);
    });
  });

  group('what the phone is holding', () {
    test('counts bytes only for songs actually downloaded', () {
      // The figure a confirmation quotes has to describe the files that are
      // about to be deleted, not the rows it was handed. An album half of
      // which is downloaded would otherwise offer to free the other half.
      expect(mobile.heldBytes(library.allTracks), 4096 * 3);
      expect(mobile.heldBytes([track('remote')]), 0);
    });

    test('downloads can be listed per library', () {
      expect(
        mobile.downloadsFrom('studio').map((t) => t.id),
        containsAll(<String>['here', 'also']),
      );
      expect(mobile.downloadsFrom('studio').length, 2);
    });

    test('asking this phone for its downloads answers with all of them', () {
      // `thisDeviceId` is the one library whose downloads are everything on
      // the phone, whichever machine each song originally came from.
      expect(mobile.downloadsFrom(MusicLibrary.thisDeviceId).length, 3);
    });
  });

  group('removing a download', () {
    test('leaves the song in the library and takes it off the phone', () async {
      final freed = await mobile.removeDownloads([track('here')]);

      final after = library.trackById('here')!;
      expect(freed, 0, reason: 'the fixture has no real file behind the path');
      expect(after.syncState, SyncState.remote);
      expect(after.localPath, isNull);
      expect(after.originDeviceId, 'studio');
      expect(library.allTracks.length, 4, reason: 'the row survives');
      expect(library.downloadedCount, 2);
    });

    test('ignores anything that was not downloaded', () async {
      await mobile.removeDownloads([track('remote')]);

      expect(library.trackById('remote')!.syncState, SyncState.remote);
      expect(library.downloadedCount, 3, reason: 'nothing was here to remove');
    });

    test('a song out of reach becomes unplayable, and says so', () async {
      // The state the whole warning is about: the copy on this phone was the
      // only one within reach, and deleting it is the moment that stops being
      // true.
      await mobile.removeDownloads([track('here')]);

      final standing = mobile.standingFor(library.trackById('here')!);
      expect(standing.isPlayable, isFalse);
      expect(standing.label, 'Offline');
      expect(
        standing.deviceName,
        'Studio PC',
        reason: 'it still names the library to go back to',
      );
    });
  });
}
