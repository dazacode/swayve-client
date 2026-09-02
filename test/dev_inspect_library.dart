// Development helper, not a real test: reports what's actually in an
// installed desktop instance's database, for verifying a scan happened
// without needing a sqlite3 CLI.
//
//   flutter test test/dev_inspect_library.dart --dart-define=SEED_DB=<path>
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';

const _db = String.fromEnvironment('SEED_DB');

void main() {
  test('inspect library database', () {
    expect(_db, isNotEmpty, reason: 'pass --dart-define=SEED_DB=...');
    expect(
      File(_db).existsSync(),
      isTrue,
      reason: 'database not found at $_db',
    );

    final database = AppDatabase.open(_db);
    addTearDown(database.dispose);

    // ignore: avoid_print
    print('musicFolder = ${database.getSetting(SettingKeys.musicFolder)}');
    final tracks = database.allTracks();
    // ignore: avoid_print
    print('track count = ${tracks.length}');
    for (final track in tracks.take(5)) {
      // ignore: avoid_print
      print('  track: ${track.title}');
    }
  });
}
