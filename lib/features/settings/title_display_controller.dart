import 'package:flutter/foundation.dart';

import '../../core/database/app_database.dart';
import '../../core/localization/title_display.dart';

/// Which of a song's names the interface puts on screen.
///
/// Shaped after [ThemeController], its nearest relative in this codebase, and
/// for the same reasons: a small piece of durable state that a great many
/// widgets read, that has to survive the process, and that is cheap enough to
/// restore synchronously in a constructor so the first frame is already drawn
/// with the answer rather than correcting itself a moment later. A song list
/// that paints Japanese titles and then re-paints them in English half a second
/// after launch would read as a bug, not as a preference being applied.
///
/// ## This is a display preference and nothing else
///
/// The distinction is the whole point of the class, so it is worth stating
/// where somebody changing this file will read it. Nothing here writes to the
/// `tracks` table, and nothing here can. A song's title is whatever its own
/// metadata says it is, in whatever script whoever released it chose; the
/// translated and romanised forms sit beside it in [AlternateNames] and are
/// only ever *added*. So [TitleDisplay.translated] is a lens, not an edit —
/// setting it and setting it back returns exactly the string that was there
/// before, because that string was never touched. The alternative design, in
/// which choosing "Translated" rewrote the library in place, is the one people
/// are right to be afraid of: it is lossy the moment a translation is wrong,
/// and there is no preference you can flip afterwards that gets the original
/// name back.
///
/// ## Why [TitleDisplay.both] is the default
///
/// It is the only option that cannot hide something from somebody. A library of
/// English-titled files looks identical under all three, so the default costs
/// that person nothing; a library with Japanese, Korean or Cyrillic titles shows
/// the name the record actually has *and* the name they can read. Defaulting to
/// [TitleDisplay.original] was the conservative alternative and would have made
/// the whole feature invisible until it was found in Settings, which is a poor
/// trade for a feature whose entire job is to make a library legible. Defaulting
/// to [TitleDisplay.translated] was never on the table: it would present a
/// machine's guess as the name of the song to somebody who never asked for one.
///
/// ## Why it lives here and not in `core/services`
///
/// [ThemeController] and `AccentController` — the two controllers this is
/// modelled on — sit in `core/services`, and that is where a preference read by
/// half the product eventually belongs. It sits in the settings feature for now
/// because the layer it feeds, `core/localization`, is still arriving, and a
/// preference is easier to keep honest next to the screen that sets it than
/// split across two folders while both halves are moving. Moving it is a file
/// rename and an import fix, not a redesign.
class TitleDisplayController extends ChangeNotifier {
  TitleDisplayController({AppDatabase? database}) : _db = database {
    _restore();
  }

  /// Optional, so a test can build one without a database — the same concession
  /// [ThemeController] makes, and for the same reason: most of what is worth
  /// asserting about this class is about the value it publishes, not about the
  /// row it publishes it from.
  final AppDatabase? _db;

  /// The settings-table key, which lives in `SettingKeys` with every other key
  /// in the product.
  ///
  /// Re-exported here rather than referred to directly at the two call sites,
  /// so that a test can assert against the stored row without reaching into
  /// the database layer for a string — and so that the indirection is one
  /// line rather than an import in every test that touches titles.
  static const settingKey = SettingKeys.titleDisplay;

  TitleDisplay _mode = TitleDisplay.both;

  /// What titles are currently shown as. This is the value [displayTitle],
  /// [displayArtist] and [displayAlbum] take.
  TitleDisplay get mode => _mode;

  /// Switches, and remembers.
  ///
  /// Writes through to the settings table before notifying rather than after,
  /// so a crash inside a listener cannot leave the interface showing one thing
  /// and the database holding another — the ordering [ThemeController.setMode]
  /// already establishes.
  void setMode(TitleDisplay mode) {
    if (_mode == mode) return;
    _mode = mode;
    _db?.setSetting(settingKey, mode.name);
    notifyListeners();
  }

  void _restore() {
    final db = _db;
    if (db == null) return;
    _mode = decode(db.getSetting(settingKey));
  }

  /// Reads the stored form back.
  ///
  /// Stored as the enum's name rather than its index, the convention
  /// `SettingKeys.themeMode` documents: somebody reading the settings table
  /// sees `original` and not `0`, and reordering [TitleDisplay] — which is a
  /// decision the localization layer gets to make without consulting this file
  /// — cannot silently repoint everybody's saved preference at a different
  /// option.
  ///
  /// Anything unrecognised, including the null a fresh install returns, falls
  /// back to [TitleDisplay.both]. Public so the test for that fallback can name
  /// the thing it is testing.
  static TitleDisplay decode(String? value) => switch (value) {
        'original' => TitleDisplay.original,
        'translated' => TitleDisplay.translated,
        _ => TitleDisplay.both,
      };
}
