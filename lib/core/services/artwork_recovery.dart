import 'dart:async';
import 'dart:io';

import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../models/track.dart';
import 'artwork_palette.dart';
import 'library_store.dart';

/// What happens when a row's cover turns out not to be on disk any more.
///
/// ## The state this exists to get out of
///
/// A `Track` carries an absolute `artworkPath`, and the whole point of that is
/// that everything drawing a cover — `MusicArtwork`, `VinylDisc`, the poster's
/// palette, the lock screen, iOS 26's own accessory — reads one file path and
/// does not care where it came from. The cost of that is a reference that can
/// outlive the file: a plugin's cache file cleared to free space, an artwork
/// directory pruned, a download removed. The row keeps pointing at it, and
/// nothing in the app ever noticed, so the row pointed at it *forever* —
/// every scroll past it re-resolving a `FileImage` that could only fail.
///
/// The visible half of that was benign: a placeholder, which is the right
/// picture for a cover nobody has. The half that was not is that the library
/// held a fact it could have corrected and never did, so the cover never came
/// back on its own — not on the next launch, not on the next browse.
///
/// ## What it does about it
///
/// [reportMissing] is called from the one place a miss is actually observed —
/// the image widget's error builder — and it is the *only* caller, which is
/// why the check is cheap enough to do properly:
///
/// 1. **Confirm.** A decode failure on a file that exists is a corrupt image,
///    not a stale reference, and clearing the row would throw away a cover
///    that a re-download could not improve on. Only a genuinely absent file
///    is treated as stale.
/// 2. **Invalidate.** The path is cleared from every row that named it, and
///    from [ArtworkPalette]'s tint cache, which had already memoised a
///    fallback colour for it and would otherwise keep answering with that
///    fallback after the real cover came back.
/// 3. **Refetch, where there is somewhere to fetch from.** A plugin row can
///    be asked for again — see [refetch], wired to `PluginCatalog` in
///    `main`. A scanned file's cover was extracted from tags this app can no
///    longer see (the source file is on a computer), so there is nothing to
///    ask, and clearing the row is the whole correction.
/// 4. **Say it once.** Every step is guarded by [_seen], so a shelf of
///    twelve rows sharing one dead cover is one repair and one log line, not
///    twelve of each.
///
/// ## Why it is a static with an installed hook
///
/// The observation happens in `lib/design`, which draws covers and knows
/// nothing about databases or plugins, and must stay that way — the design
/// system is used by the component gallery and by widget tests with no app
/// around them. The repair needs the database, the library and the plugin
/// catalogue, all of which are built in `main`. A hook installed at startup
/// is the seam between those two, and it is the same shape `ChromeBridge` and
/// `ArtworkPalette` already use for the same reason.
///
/// Uninstalled — in a test, in the gallery — [reportMissing] does nothing but
/// return, which is exactly right: nothing there has a library to correct.
abstract final class ArtworkRecovery {
  static AppDatabase? _database;
  static LibraryStore? _library;
  static Future<void> Function(Track track)? _refetch;

  /// Wires the repair to the app's own database, library and plugin
  /// catalogue. Called once from `main`, after all three exist.
  ///
  /// [refetch] is optional so a role with no plugins can install the
  /// invalidating half on its own.
  static void install({
    required AppDatabase database,
    required LibraryStore library,
    Future<void> Function(Track track)? refetch,
  }) {
    _database = database;
    _library = library;
    _refetch = refetch;
  }

  /// Paths already dealt with, so a screenful of rows sharing one dead cover
  /// is repaired once.
  ///
  /// Never pruned, and bounded by [_ceiling] instead. The set holds one string
  /// per *distinct* broken cover in a session, which for a working install is
  /// zero and for a badly broken one is a few hundred bytes; a library
  /// pathological enough to pass the ceiling has a bigger problem than this,
  /// and stopping there is what keeps a repair loop from becoming the reason
  /// the app is slow.
  static final Set<String> _seen = <String>{};
  static const int _ceiling = 500;

  /// Reports that the cover at [path] could not be drawn.
  ///
  /// Safe to call from a build — the work is deferred and asynchronous, and
  /// the caller has already drawn its placeholder by the time any of it runs.
  static void reportMissing(String path) {
    if (path.isEmpty) return;
    if (_seen.length >= _ceiling) return;
    if (!_seen.add(path)) return;
    unawaited(_repair(path));
  }

  static Future<void> _repair(String path) async {
    final database = _database;
    if (database == null) return;

    // A file that is there did not go missing; something about its *contents*
    // stopped it decoding. Nothing here can improve on that, and clearing the
    // row would lose a cover a later build of the decoder might read fine.
    if (await File(path).exists()) return;

    final rows = database.tracksWithArtwork(path);
    if (rows.isEmpty) {
      // The path is stale in a place this cannot reach — a `TrackEdit`'s own
      // artwork, or a row already corrected by something else. Forgetting the
      // memoised tint is still worth doing.
      ArtworkPalette.forget(path);
      return;
    }

    for (final row in rows) {
      database.updateArtworkPath(row.id, null);
    }
    ArtworkPalette.forget(path);
    _scheduleReload();

    Log.warn(
      LogSubsystem.artwork,
      'Cached cover was gone; cleared the rows that named it',
      data: {'path': path, 'rows': rows.length},
    );

    final refetch = _refetch;
    if (refetch == null) return;
    if (_refetches >= _refetchCeiling) return;

    // One ask per *cover*, not per row: the twelve songs of an album share a
    // file, and asking a plugin twelve times for the same picture is twelve
    // requests for one answer.
    final owner = rows.where((row) => row.isPluginTrack).firstOrNull;
    if (owner == null) return;

    _refetches++;
    try {
      await refetch(owner);
    } catch (_) {
      // Best effort, exactly as `PluginCatalog._fillArtwork` is: a cover that
      // could not be fetched is a placeholder with the song's initials on it,
      // which is what the row is already showing.
    }
  }

  /// How many covers this session will go back to the network for.
  ///
  /// Deliberately far below [_ceiling], because the two numbers are answering
  /// different questions. Clearing a dead reference is local, cheap and always
  /// worth doing, so it is bounded only by memory. Fetching is a request per
  /// cover, and the shape of the problem says how many are worth making: a
  /// handful of misses is a cache the OS pruned under pressure, which is
  /// exactly what this is for. Hundreds of them is something systemic — a
  /// relocated container, an artwork directory deleted wholesale — where a
  /// storm of searches is not the repair and would arrive as a phone that gets
  /// hot scrolling its own library.
  static const int _refetchCeiling = 24;
  static int _refetches = 0;

  /// Coalesces the library re-derivations.
  ///
  /// [LibraryStore.reload] re-reads the whole table and rebuilds every
  /// grouping, and a shelf of rows that all shared one missing cover produces
  /// one repair per *cover* — a screen with a dozen dead covers on it would
  /// otherwise pay for a dozen full reloads inside a couple of frames. One
  /// window's worth of clearing lands as one reload.
  static Timer? _reload;
  static const Duration _coalesce = Duration(milliseconds: 200);

  static void _scheduleReload() {
    _reload?.cancel();
    _reload = Timer(_coalesce, () {
      _reload = null;
      _library?.reload();
    });
  }

  /// Forgets what has been repaired. Tests only.
  static void resetForTesting() {
    _reload?.cancel();
    _reload = null;
    _seen.clear();
    _refetches = 0;
    _database = null;
    _library = null;
    _refetch = null;
  }
}
