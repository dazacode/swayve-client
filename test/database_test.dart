import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String id = 't1',
  String hash = 'hash-1',
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  String? sourcePath,
  SyncState syncState = SyncState.remote,
}) {
  return Track(
    id: id,
    hash: hash,
    title: title,
    artist: artist,
    albumArtist: artist,
    album: album,
    duration: const Duration(minutes: 3),
    format: 'mp3',
    fileSize: 4096,
    sourcePath: sourcePath,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
    syncState: syncState,
  );
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  test('sqlite is available and the schema is created', () {
    expect(db.trackCount(), 0);
    expect(db.allTracks(), isEmpty);
  });

  test('tracks round-trip through storage', () {
    final track = _track(sourcePath: r'C:\Music\song.mp3');
    db.upsertTrack(track);

    final loaded = db.trackById('t1');
    expect(loaded, isNotNull);
    expect(loaded!.title, 'Song');
    expect(loaded.duration, const Duration(minutes: 3));
    expect(loaded.sourcePath, r'C:\Music\song.mp3');
    expect(loaded.syncState, SyncState.remote);
    expect(loaded.dateAdded.millisecondsSinceEpoch, 1000);
  });

  test('upsert updates an existing row instead of duplicating it', () {
    db.upsertTrack(_track());
    db.upsertTrack(_track(title: 'Renamed Song'));

    expect(db.trackCount(), 1);
    expect(db.trackById('t1')!.title, 'Renamed Song');
  });

  test('lookup by hash finds a track regardless of its path', () {
    db.upsertTrack(_track(sourcePath: r'C:\Music\old name.mp3'));
    expect(db.trackByHash('hash-1')!.id, 't1');
    expect(db.trackByHash('nope'), isNull);
  });

  test('sync state and local path can be updated independently', () {
    db.upsertTrack(_track());
    db.updateSyncState('t1', SyncState.downloaded, localPath: '/data/t1.mp3');

    var loaded = db.trackById('t1')!;
    expect(loaded.syncState, SyncState.downloaded);
    expect(loaded.localPath, '/data/t1.mp3');
    expect(loaded.isPlayableOffline, isTrue);

    db.updateSyncState('t1', SyncState.remote, clearLocalPath: true);
    loaded = db.trackById('t1')!;
    expect(loaded.localPath, isNull);
    expect(loaded.isPlayableOffline, isFalse);
  });

  test('source file states expose size and mtime for incremental scans', () {
    db.upsertTrack(_track(sourcePath: r'C:\Music\a.mp3'));
    db.upsertTrack(_track(id: 't2', hash: 'hash-2'));

    final states = db.sourceFileStates();
    expect(states, hasLength(1));
    expect(states[r'C:\Music\a.mp3']!.hash, 'hash-1');
  });

  test('settings persist typed values', () {
    db.setSetting(SettingKeys.musicFolder, r'C:\Music');
    db.setIntSetting(SettingKeys.libraryVersion, 7);
    db.setBoolSetting(SettingKeys.autoSync, true);

    expect(db.getSetting(SettingKeys.musicFolder), r'C:\Music');
    expect(db.getIntSetting(SettingKeys.libraryVersion), 7);
    expect(db.getBoolSetting(SettingKeys.autoSync), isTrue);
    expect(db.getIntSetting('missing', fallback: 3), 3);
  });

  test('paired devices are stored and can be looked up by token', () {
    final device = PairedDevice(
      id: 'phone-1',
      name: 'iPhone',
      token: 'secret-token',
      pairedAt: DateTime.fromMillisecondsSinceEpoch(5000),
    );
    db.upsertDevice(device);

    expect(db.deviceByToken('secret-token')!.name, 'iPhone');
    expect(db.deviceByToken('wrong'), isNull);
    expect(db.devices(), hasLength(1));

    db.deleteDevice('phone-1');
    expect(db.devices(), isEmpty);
  });

  test('play counts increment', () {
    db.upsertTrack(_track());
    db.markPlayed('t1', DateTime.fromMillisecondsSinceEpoch(9000));
    db.markPlayed('t1', DateTime.fromMillisecondsSinceEpoch(9500));

    final loaded = db.trackById('t1')!;
    expect(loaded.playCount, 2);
    expect(loaded.lastPlayed!.millisecondsSinceEpoch, 9500);
  });
}
