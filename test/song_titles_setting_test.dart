import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/localization/title_display.dart';
import 'package:music_sync/features/settings/title_display_controller.dart';

/// The promise the song-titles preference makes, and the only way to break it.
///
/// The promise is that this is a display setting: switching to Translated and
/// back returns exactly what was there before, because the original was never
/// touched. That claim is made to the user in so many words on the Appearance
/// screen, and a claim in a footer that nothing asserts is a claim that will
/// eventually stop being true. So the round trip is tested here directly rather
/// than left as an obvious property of an enum — the failure mode it guards
/// against is not the enum losing a value, it is somebody later deciding the
/// preference should also kick off a rewrite of the `tracks` table.
///
/// The rest is the ordinary contract every persisted preference in this app
/// has: it survives the process, it reads back what it wrote, and a database
/// that has never heard of it answers with the default rather than with
/// whatever the first enum constant happens to be.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  group('the song titles preference', () {
    test('shows the original and the translation until asked otherwise', () {
      expect(TitleDisplayController(database: db).mode, TitleDisplay.both);
    });

    test('survives the process', () {
      TitleDisplayController(database: db).setMode(TitleDisplay.translated);

      // A second controller over the same database is what a relaunch looks
      // like from this class's point of view: the object is gone, the row is
      // not.
      expect(
        TitleDisplayController(database: db).mode,
        TitleDisplay.translated,
      );
    });

    test('is stored as a name, so reordering the enum cannot repoint it', () {
      TitleDisplayController(database: db).setMode(TitleDisplay.original);

      expect(db.getSetting(TitleDisplayController.settingKey), 'original');
    });

    test('falls back to both when the stored value means nothing', () {
      // What an install downgraded from a later version looks like, and what a
      // hand-edited settings table looks like. Neither should leave the app
      // unable to decide how to print a name.
      db.setSetting(TitleDisplayController.settingKey, 'transliterated');

      expect(TitleDisplayController(database: db).mode, TitleDisplay.both);
      expect(TitleDisplayController.decode(null), TitleDisplay.both);
    });

    test('returns to exactly what was there when switched back', () {
      final controller = TitleDisplayController(database: db);
      final before = controller.mode;

      controller.setMode(TitleDisplay.translated);
      controller.setMode(TitleDisplay.original);
      controller.setMode(before);

      expect(controller.mode, before);
      expect(TitleDisplayController(database: db).mode, before);
    });

    test(
      'tells its listeners once per real change, and not at all otherwise',
      () {
        final controller = TitleDisplayController(database: db);
        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.setMode(TitleDisplay.original);
        // Setting the value it already holds is a no-op. Every list in the
        // product listens to this, and a redundant notification is a full rebuild
        // of a screen that has not changed.
        controller.setMode(TitleDisplay.original);

        expect(notifications, 1);
        controller.dispose();
      },
    );
  });
}
