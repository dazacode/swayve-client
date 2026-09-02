import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import '../models/track.dart';
import 'artwork_palette.dart';
import 'player_controller.dart';

/// Where the interface's accent comes from.
enum AccentSource {
  /// The record currently playing. The interface takes its one colour from the
  /// music, which is the whole idea.
  artwork,

  /// A colour somebody chose, held whatever is playing.
  fixed;

  static AccentSource fromName(String? value) =>
      value == 'fixed' ? AccentSource.fixed : AccentSource.artwork;
}

/// Decides which colour the interface is currently wearing.
///
/// It publishes a *seed* rather than a finished palette, and that is a layering
/// decision rather than a stylistic one: turning a colour into an accent that
/// clears contrast on the canvas is the design system's job (`AccentPalette`),
/// and this lives under `core`, which the design system is allowed to depend on
/// and not the other way round.
///
/// Two things it is careful about:
///
/// * **The colour is never dropped.** Pausing, reaching the end of a queue or
///   clearing the player leaves the last record's colour in place. An interface
///   that snapped back to blue every time the music stopped would flash on
///   every track change, because a queue change momentarily has no current
///   track.
/// * **Artwork is read once.** [ArtworkPalette] caches by path and this only
///   asks when the *artwork* changes, not when the track does — playing three
///   songs from one album costs one decode, not three.
class AccentController extends ChangeNotifier {
  AccentController({required PlayerController player, AppDatabase? database})
    : _player = player,
      _db = database {
    _restore();
    _player.addListener(_playerChanged);
    _playerChanged();
  }

  final PlayerController _player;

  /// Optional, so a test can build one without a database.
  final AppDatabase? _db;

  AccentSource _source = AccentSource.artwork;

  /// The chosen colour, kept even while [AccentSource.artwork] is running so
  /// that switching back restores it rather than starting from grey.
  Color? _chosen;

  /// The last colour successfully read from a cover.
  Color? _artwork;

  /// The artwork path [_artwork] came from, so the same cover is never decoded
  /// twice in a row.
  String? _artworkPath;

  /// Incremented on every change of artwork, so a slow decode for a cover that
  /// is no longer on screen can't publish its colour over the newer one.
  ///
  /// It is bumped in [_playerChanged] rather than in [_resolve], because the
  /// interesting event is the artwork *changing* and not a decode *starting* —
  /// and those are not the same thing, since a track with no cover changes the
  /// artwork without starting anything. Bumping only where a resolve begins
  /// would leave the counter unable to describe that case, and an in-flight
  /// decode for the previous record would land after the skip and paint the
  /// interface the colour of something that is no longer playing.
  int _generation = 0;

  /// Set in [dispose]. A decode can be in flight when the controller goes away,
  /// and [ChangeNotifier.notifyListeners] asserts if it is called afterwards.
  ///
  /// In the app this cannot happen — the controller is built once and lives as
  /// long as the process — but a test that constructs one, plays a record with
  /// a cover and tears down inside the decode window hits it every time, and a
  /// component that can only be torn down safely by never being torn down is a
  /// component that is awkward to test.
  bool _disposed = false;

  AccentSource get source => _source;

  /// The chosen colour, or null if one has never been picked.
  Color? get chosenColor => _chosen;

  /// The colour the accent should be derived from, or null for the product's
  /// own Signal Blue.
  Color? get seed => switch (_source) {
    AccentSource.fixed => _chosen,
    AccentSource.artwork => _artwork,
  };

  /// Switches between following the music and holding one colour.
  ///
  /// Turning *on* "hold one colour" without ever having picked one adopts the
  /// colour the interface is wearing at that moment. Without this the setting
  /// looks broken from both ends: the accent jumps to Signal Blue the instant
  /// you choose to hold it — the opposite of holding — and no swatch comes up
  /// selected, so the row offers no account of what just happened. Freezing the
  /// current colour is what the words on the row say, and it leaves the user
  /// somewhere sensible to start from rather than at the brand default.
  ///
  /// The rejected alternative was to default to Signal Blue's own seed, so that
  /// a swatch always lights up. It reads worse — it changes the interface's
  /// colour as a side effect of a setting whose entire promise is that the
  /// colour stops changing — and it would mean this file reaching up into the
  /// design layer for a token, which is the dependency this class exists to
  /// keep pointing the other way.
  ///
  /// With no artwork resolved yet there is nothing to adopt, and nothing needs
  /// adopting: a null seed is Signal Blue in both modes, so the accent already
  /// stays exactly where it is.
  void setSource(AccentSource source) {
    if (_source == source) return;

    final adopted = source == AccentSource.fixed && _chosen == null
        ? _artwork
        : null;
    if (adopted != null) {
      _chosen = adopted;
      _db?.setSetting(SettingKeys.accentColor, _encode(adopted));
    }

    _source = source;
    _db?.setSetting(SettingKeys.accentSource, source.name);
    notifyListeners();
  }

  /// Picks the held colour, and switches to holding it.
  ///
  /// One call rather than two, because choosing a colour out of a swatch and
  /// then having to also flip a switch before it appears is the kind of
  /// two-step that reads as the control being broken.
  void chooseColor(Color color) {
    _chosen = color;
    _source = AccentSource.fixed;
    _db?.setSetting(SettingKeys.accentColor, _encode(color));
    _db?.setSetting(SettingKeys.accentSource, AccentSource.fixed.name);
    notifyListeners();
  }

  void _restore() {
    final db = _db;
    if (db == null) return;
    _source = AccentSource.fromName(db.getSetting(SettingKeys.accentSource));
    _chosen = _decode(db.getSetting(SettingKeys.accentColor));
  }

  void _playerChanged() {
    final path = _player.current?.artworkPath;
    if (path == _artworkPath) return;

    _artworkPath = path;
    final generation = ++_generation;

    // Nothing to read — a track with no embedded cover. The colour on screen
    // stands rather than being replaced by a hash of the album name, which
    // would change the whole interface for a song that simply has no artwork.
    //
    // The generation was bumped above the return, so any decode still running
    // for the record we just skipped past is abandoned too. That is the point:
    // "the colour stands" means the colour the interface is *showing*, and
    // letting a late decode land would instead paint it the colour of a record
    // that stopped playing.
    if (path == null || path.isEmpty) return;

    unawaited(_resolve(generation, path, _player.current));
  }

  Future<void> _resolve(int generation, String path, Track? track) async {
    final tint = await ArtworkPalette.resolve(
      path,
      seed: track?.albumKey ?? '',
    );
    if (_disposed || generation != _generation) return;
    if (_artwork == tint) return;
    _artwork = tint;
    if (_source == AccentSource.artwork) notifyListeners();
  }

  /// `#AARRGGBB`. Written out in full rather than as a bare integer so that a
  /// person reading the settings table can see what the value is.
  static String _encode(Color color) =>
      '#${color.toARGB32().toRadixString(16).padLeft(8, '0')}';

  static Color? _decode(String? value) {
    if (value == null || !value.startsWith('#') || value.length != 9) {
      return null;
    }
    final parsed = int.tryParse(value.substring(1), radix: 16);
    return parsed == null ? null : Color(parsed);
  }

  @override
  void dispose() {
    _disposed = true;
    _player.removeListener(_playerChanged);
    super.dispose();
  }
}
