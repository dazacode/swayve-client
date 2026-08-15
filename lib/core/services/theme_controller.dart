import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../database/app_database.dart';

/// Which ground the interface is standing on, and who decided.
///
/// Deliberately shaped like `AccentController`, its neighbour in this folder,
/// because it is the same kind of object doing the same kind of job: a small
/// piece of durable state that the whole widget tree reads, that survives the
/// process, and that `lib/app/app.dart` watches through a narrow `Selector` so
/// the theme can be rebuilt without rebuilding every navigator under it.
///
/// It is not shaped like `AccentController` in one respect, and the difference
/// is the interesting part. The accent publishes a *seed* and lets the design
/// system normalise it, because "which colour is this record" and "which colour
/// is legible on the canvas" are two different questions belonging to two
/// different layers. A theme mode has no such split — [ThemeMode] is already
/// the whole answer, and `MaterialApp` is the thing that consumes it. So this
/// class is thin on purpose, and resisting the urge to give it a
/// `GroundPalette` getter is what keeps `core` from depending on `design`.
///
/// ## Why [ThemeMode.system] is the default
///
/// Every platform this ships on has a system-wide appearance setting, and a
/// person who has already told their operating system that they want light has
/// not asked to be asked again. The rejected alternative was to default to
/// [ThemeMode.dark] on the grounds that dark is the ground this product is
/// designed in and the one it looks best on — which is true, and is an argument
/// for what the app should look like, not for overriding a preference the user
/// has already expressed. Somebody who wants the designed-for ground on a light
/// machine can still say so, and that choice then sticks.
class ThemeController extends ChangeNotifier {
  ThemeController({AppDatabase? database}) : _db = database {
    _restore();
  }

  /// Optional, so a test can build one without a database — the same
  /// concession `AccentController` makes, for the same reason.
  final AppDatabase? _db;

  ThemeMode _mode = ThemeMode.system;

  /// What the app is currently set to follow.
  ///
  /// Note that this is the *setting*, not the ground in force: under
  /// [ThemeMode.system] the ground is whatever the platform says this second,
  /// and only `MediaQuery.platformBrightnessOf` knows that. A getter here that
  /// claimed to answer "is it dark right now" would be lying two thirds of the
  /// time.
  ThemeMode get mode => _mode;

  /// Switches ground, and remembers.
  ///
  /// Writes through to the settings table before notifying rather than after,
  /// so a crash inside a listener cannot leave the interface showing one thing
  /// and the database holding another.
  void setMode(ThemeMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    _db?.setSetting(SettingKeys.themeMode, mode.name);
    notifyListeners();
  }

  void _restore() {
    final db = _db;
    if (db == null) return;
    _mode = _decode(db.getSetting(SettingKeys.themeMode));
  }

  /// Stored as [ThemeMode.name] rather than as an index, so a person reading
  /// the settings table sees `light` and not `2`, and so that reordering the
  /// enum — which is not this codebase's decision to make, it is Flutter's —
  /// could never silently repoint everybody's saved preference at a different
  /// value.
  ///
  /// Anything unrecognised, including a null from a fresh install, falls back
  /// to following the system.
  static ThemeMode _decode(String? value) => switch (value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
}
