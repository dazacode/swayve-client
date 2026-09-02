// Development helper, not a real test: points an installed desktop instance at
// a music folder so the UI can be exercised without driving the native folder
// picker by hand.
//
//   flutter test test/dev_seed_folder.dart --dart-define=SEED_DB=<path to library.db> \
//                                          --dart-define=SEED_FOLDER=<music folder>
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';

const _db = String.fromEnvironment('SEED_DB');
const _folder = String.fromEnvironment('SEED_FOLDER');

void main() {
  test('seed music folder setting', () {
    expect(_db, isNotEmpty, reason: 'pass --dart-define=SEED_DB=...');
    expect(_folder, isNotEmpty, reason: 'pass --dart-define=SEED_FOLDER=...');
    expect(
      File(_db).existsSync(),
      isTrue,
      reason: 'database not found at $_db',
    );

    final database = AppDatabase.open(_db);
    addTearDown(database.dispose);
    database.setSetting(SettingKeys.musicFolder, _folder);

    expect(database.getSetting(SettingKeys.musicFolder), _folder);
  });
}
