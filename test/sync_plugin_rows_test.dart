import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/plugins/plugin_track_mapper.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';

import 'support/fake_plugin.dart';

/// What a computer is not allowed to have an opinion about.
///
/// A sync is a conversation with one machine, and its most destructive step is
/// working out which of this phone's rows that machine no longer advertises —
/// those are songs that were deleted, and the sync offers to free their space.
/// That step reads *every* row when a phone is paired with a single computer,
/// which was correct right up until a second kind of library started living in
/// the same table.
///
/// Without the guard this file exists for, one refresh from a laptop would
/// read every song a plugin ever supplied as a song the laptop had deleted.
void main() {
  const pluginId = 'app.example.plugins.alpha';

  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late LibraryStore library;
  late SyncEngine engine;

  Track fromPlugin(String value) => pluginTrackToTrack(
    fakePluginTrack(pluginId: pluginId, value: value, title: 'Plugin $value'),
    pluginId: pluginId,
    seenAt: DateTime(2026, 8, 15),
  );

  Track fromComputer(String id, {String? origin}) => Track(
    id: id,
    hash: 'hash-$id',
    title: 'Computer $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    format: 'flac',
    fileSize: 4096,
    originDeviceId: origin,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_sync_plugin_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    library = LibraryStore(db);
    engine = SyncEngine(database: db, library: library, paths: paths);
  });

  tearDown(() {
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  /// A library payload advertising exactly [tracks].
  RemoteLibrary remote(List<Track> tracks) => RemoteLibrary(
    version: 2,
    tracks: <RemoteTrack>[
      for (final Track track in tracks)
        RemoteTrack(track: track, hasArtwork: false),
    ],
  );

  test('a single-library sync does not orphan plugin rows', () async {
    db.upsertTracks(<Track>[fromComputer('local-1'), fromPlugin('a')]);
    library.reload();

    // `deviceId: null` is the case this guard exists for: it means "this phone
    // has one library and it is this one", which was true before a plugin's
    // catalogue started living in the same table.
    final plan = await engine.mergeLibrary(
      remote(<Track>[fromComputer('local-1')]),
    );

    expect(plan.orphaned, isEmpty);
    expect(
      library.allTracks.where((Track t) => t.isPluginTrack),
      hasLength(1),
      reason:
          'A computer is not in a position to have an opinion about a '
          'plugin\'s catalogue.',
    );
  });

  test('a computer\'s own deleted song is still found', () async {
    db.upsertTracks(<Track>[
      fromComputer('local-1'),
      fromComputer('local-2'),
      fromPlugin('a'),
    ]);
    library.reload();

    final plan = await engine.mergeLibrary(
      remote(<Track>[fromComputer('local-1')]),
    );

    expect(plan.orphaned.map((Track t) => t.id), <String>['local-2']);
  });

  test('plugin music is not counted as still to download', () async {
    db.upsertTracks(<Track>[fromComputer('local-1'), fromPlugin('a')]);
    library.reload();

    final plan = await engine.mergeLibrary(
      remote(<Track>[fromComputer('local-1')]),
    );

    expect(
      plan.missing.map((Track t) => t.id),
      <String>['local-1'],
      reason:
          'A plan that counted it would say the library was two songs '
          'behind and then fetch one.',
    );
  });

  test('a plugin download is never at the wrong quality', () async {
    final held = fromPlugin('a').copyWith(
      syncState: SyncState.downloaded,
      localPath: '${tempRoot.path}/a.m4a',
      localProfile: 'plugin',
    );
    db.upsertTracks(<Track>[held]);
    db.recordDownload(
      held.id,
      localPath: held.localPath!,
      spec: held.spec,
      profileId: 'plugin',
      size: 1234,
    );
    library.reload();

    expect(
      SyncEngine.tracksAtOtherQuality(library.allTracks, SyncProfile.high),
      isEmpty,
      reason:
          'A quality profile describes a conversion a computer performs '
          'on a file it owns. A service that hands over one rendition has no '
          'other for this app to prefer, so counting it would put a plugin\'s '
          'whole downloaded catalogue behind an offer to re-fetch it at a '
          'setting that means nothing to it.',
    );
  });

  test(
    'a computer emptying its library orphans none of the plugin\'s',
    () async {
      db.upsertTracks(<Track>[
        fromComputer('local-1'),
        fromPlugin('a'),
        fromPlugin('b'),
      ]);
      library.reload();

      final plan = await engine.mergeLibrary(remote(const <Track>[]));

      expect(
        plan.orphaned.map((Track t) => t.id),
        <String>['local-1'],
        reason:
            'Everything the computer stopped advertising, and nothing else. '
            'A sync does not delete rows — it reports them, and the sync screen '
            'offers to free their space — so the damage this guard prevents is '
            'an offer to throw away music the computer never held.',
      );
      expect(
        library.allTracks.where((Track t) => t.isPluginTrack),
        hasLength(2),
      );
    },
  );
}
