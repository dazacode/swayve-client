/// Filling in who an artist is.
///
/// Two ways in, one way out — the same shape the track corrections have.
/// Someone types a name, a paragraph and picks a picture, or they accept an
/// article from Wikipedia; either way it lands in the same `artist_profiles`
/// row and the same library-version bump sends it to every paired phone. No
/// audio moves, because none of this is in the audio.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/database/app_database.dart';
import '../../core/models/artist_profile.dart';
import '../../core/models/collections.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/file_hash.dart';
import 'wikipedia.dart';

/// How accepting an article turned out.
typedef ArtistApplyOutcome = ({
  bool biographyChanged,
  bool imageChanged,
  String? note,
});

/// Owns artist profiles on the computer that owns the library.
///
/// **Why the picture is copied rather than referenced.** Someone choosing a
/// photograph off their own disk is choosing a file that may be in a download
/// folder they empty on Fridays. The bytes are copied into the app's own
/// storage and named by their hash, so the profile keeps working afterwards
/// and two artists who happen to share a picture share one file.
class ArtistProfileService extends ChangeNotifier {
  ArtistProfileService({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    WikipediaClient? client,
  }) : _db = database,
       _library = library,
       _paths = paths,
       _client = client ?? WikipediaClient();

  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final WikipediaClient _client;

  bool _busy = false;
  String? _error;

  bool get isBusy => _busy;
  String? get error => _error;

  /// How many artists have anything written about them.
  int get profileCount => _db.artistProfileCount();

  void clearError() {
    _error = null;
    notifyListeners();
  }

  // ------------------------------------------------------------- consent

  /// Whether this computer has been given permission to reach Wikipedia.
  ///
  /// Off until somebody says otherwise, and asked for at the moment it would
  /// be used rather than buried in a settings screen nobody opens.
  bool get lookupAllowed => _db.getBoolSetting(SettingKeys.artistLookup);

  void allowLookup() {
    _db.setBoolSetting(SettingKeys.artistLookup, true);
    notifyListeners();
  }

  // -------------------------------------------------------------- reading

  ArtistProfile? profileFor(String key) => _db.artistProfile(key);

  // --------------------------------------------------------- hand edits

  /// Saves what somebody typed.
  ///
  /// A box left empty stops overriding anything, and a name identical to what
  /// the tags already say is not a correction — storing either would mark the
  /// artist as edited forever over a change that changes nothing.
  void saveDetails({required Artist artist, String? name, String? biography}) {
    final existing =
        _db.artistProfile(artist.key) ?? ArtistProfile(key: artist.key);
    final manual = {...existing.manualFields};

    var resolvedName = existing.name;
    if (name != null) {
      final trimmed = name.trim();
      if (trimmed.isEmpty || trimmed == artist.taggedName) {
        resolvedName = null;
        manual.remove(ArtistProfileField.name);
      } else {
        resolvedName = trimmed;
        manual.add(ArtistProfileField.name);
      }
    }

    var resolvedBiography = existing.biography;
    var source = existing.source;
    var sourceUrl = existing.sourceUrl;

    if (biography != null) {
      final trimmed = biography.trim();
      if (trimmed.isEmpty) {
        // Nothing left to attribute, so the credit line goes with the text.
        resolvedBiography = null;
        source = ArtistProfileSource.manual;
        sourceUrl = null;
        manual.remove(ArtistProfileField.biography);
      } else if (trimmed != existing.biography) {
        resolvedBiography = trimmed;
        manual.add(ArtistProfileField.biography);
        // The source label and link are deliberately left alone. Editing a few
        // words of a Wikipedia summary produces a derivative of CC BY-SA text,
        // which still has to say where it came from; quietly dropping the
        // credit because a typo was fixed would be the wrong way round. Only
        // clearing the box entirely removes it.
      }
    }

    _db.saveArtistProfile(
      ArtistProfile(
        key: artist.key,
        name: resolvedName,
        biography: resolvedBiography,
        source: source,
        sourceUrl: sourceUrl,
        imagePath: existing.imagePath,
        imageCredit: existing.imageCredit,
        imageLicence: existing.imageLicence,
        imageSourceUrl: existing.imageSourceUrl,
        manualFields: manual,
        fetchedAt: existing.fetchedAt,
      ),
    );
    _refresh();
  }

  /// Adopts a picture from a file on this computer.
  ///
  /// Returns false when the file could not be read or stored, which the caller
  /// reports — this is one of the few failures here worth mentioning, because
  /// the person just picked the file and is watching for it to appear.
  Future<bool> setImageFromFile({
    required Artist artist,
    required String path,
  }) async {
    final Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (_) {
      _error = 'That picture could not be read.';
      notifyListeners();
      return false;
    }
    if (bytes.isEmpty) {
      _error = 'That picture is empty.';
      notifyListeners();
      return false;
    }

    final stored = await _storeImage(bytes);
    if (stored == null) {
      _error = 'That picture could not be saved.';
      notifyListeners();
      return false;
    }

    final existing =
        _db.artistProfile(artist.key) ?? ArtistProfile(key: artist.key);
    _db.saveArtistProfile(
      ArtistProfile(
        key: artist.key,
        name: existing.name,
        biography: existing.biography,
        source: existing.source,
        sourceUrl: existing.sourceUrl,
        imagePath: stored,
        // A picture off this computer's own disk has no Commons credit, and
        // carrying the previous one over would put a photographer's name under
        // a photograph that is not theirs.
        manualFields: {...existing.manualFields, ArtistProfileField.image},
        fetchedAt: existing.fetchedAt,
      ),
    );
    _refresh();
    return true;
  }

  /// Drops the picture, leaving the text alone.
  void clearImage(Artist artist) {
    final existing = _db.artistProfile(artist.key);
    if (existing == null) return;
    _db.saveArtistProfile(
      existing.copyWith(
        clearImage: true,
        manualFields: {...existing.manualFields}
          ..remove(ArtistProfileField.image),
      ),
    );
    _refresh();
  }

  /// Forgets everything written about an artist. Their songs are untouched.
  void revert(Artist artist) {
    _db.deleteArtistProfile(artist.key);
    // The image file itself is left where it is. It is named by its own hash,
    // so another artist may be pointing at the same one, and a stray image in
    // a cache directory costs kilobytes where deleting a shared one costs
    // somebody else's picture.
    _refresh();
  }

  // --------------------------------------------------------------- lookups

  /// Asks Wikipedia which articles might be about [query].
  ///
  /// Takes the words rather than the artist, because the name on the record is
  /// often not the name of the article and the person searching needs to be
  /// able to say so — "Bush band" finds what "Bush" cannot.
  ///
  /// Returns the candidates for a person to choose between. Nothing is applied
  /// here, and nothing picks a winner: a library that quietly filed a
  /// photograph of a president under a rock band would be worse than one that
  /// left the circle empty.
  Future<List<ArticleMatch>> search(String query) async {
    if (!lookupAllowed) {
      _error = 'Looking artists up online is turned off.';
      notifyListeners();
      return const [];
    }

    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await _client.searchArticles(query);
    } on WikipediaException catch (error) {
      _error = error.message;
      return const [];
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Takes the biography, the link and — if there is one — the picture from
  /// [match], and stores them against [artist].
  ///
  /// Anything typed by hand stays typed by hand. Someone who wrote their own
  /// paragraph and then pressed this to fetch a photograph keeps the paragraph,
  /// and is told so rather than left to notice.
  Future<ArtistApplyOutcome> applyArticle({
    required Artist artist,
    required ArticleMatch match,
    bool includeImage = true,
  }) async {
    if (!lookupAllowed) {
      _error = 'Looking artists up online is turned off.';
      notifyListeners();
      return (biographyChanged: false, imageChanged: false, note: null);
    }

    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final summary = await _client.article(match.key);
      if (summary == null) {
        _error = 'Wikipedia no longer has an article at "${match.title}".';
        return (biographyChanged: false, imageChanged: false, note: null);
      }

      final existing =
          _db.artistProfile(artist.key) ?? ArtistProfile(key: artist.key);
      final keepBiography =
          existing.isManual(ArtistProfileField.biography) &&
          existing.hasBiography;
      final keepImage =
          existing.isManual(ArtistProfileField.image) && existing.hasImage;

      var imagePath = existing.imagePath;
      var imageCredit = existing.imageCredit;
      var imageLicence = existing.imageLicence;
      var imageSourceUrl = existing.imageSourceUrl;
      var imageChanged = false;

      if (includeImage && !keepImage && summary.imageFileName != null) {
        final picture = await _client.image(summary.imageFileName!);
        if (picture != null) {
          final stored = await _storeImage(picture.bytes);
          if (stored != null) {
            imagePath = stored;
            // Stored with the picture, never derived later: this is what the
            // licence on that particular file asks for, and the file page is
            // the only place the full terms exist.
            imageCredit = picture.credit;
            imageLicence = picture.licence;
            imageSourceUrl = picture.descriptionUrl?.toString();
            imageChanged = true;
          }
        }
      }

      final biography = keepBiography
          ? existing.biography
          : (summary.extract ?? existing.biography);
      final biographyChanged =
          !keepBiography &&
          summary.hasExtract &&
          biography != existing.biography;

      _db.saveArtistProfile(
        ArtistProfile(
          key: artist.key,
          // The displayed name is never taken from an article. Its title is
          // written to be unambiguous in an encyclopaedia — "Bush (British
          // band)" — which is exactly what nobody wants at the top of a list of
          // songs.
          name: existing.name,
          biography: biography,
          source: keepBiography
              ? existing.source
              : (summary.hasExtract
                    ? ArtistProfileSource.wikipedia
                    : existing.source),
          sourceUrl: keepBiography
              ? existing.sourceUrl
              : (summary.hasExtract
                    ? summary.pageUrl.toString()
                    : existing.sourceUrl),
          imagePath: imagePath,
          imageCredit: imageCredit,
          imageLicence: imageLicence,
          imageSourceUrl: imageSourceUrl,
          manualFields: existing.manualFields,
          fetchedAt: DateTime.now(),
        ),
      );
      _refresh();

      return (
        biographyChanged: biographyChanged,
        imageChanged: imageChanged,
        note: _applyNote(
          keptBiography: keepBiography,
          keptImage: keepImage,
          gotBiography: biographyChanged,
          gotImage: imageChanged,
        ),
      );
    } on WikipediaException catch (error) {
      _error = error.message;
      return (
        biographyChanged: false,
        imageChanged: false,
        note: error.message,
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// What to say afterwards, in terms of what actually happened.
  static String? _applyNote({
    required bool keptBiography,
    required bool keptImage,
    required bool gotBiography,
    required bool gotImage,
  }) {
    if (keptBiography && keptImage) {
      return 'Your own biography and picture were kept. Clear them first if '
          'you want Wikipedia\'s instead.';
    }
    if (keptBiography) {
      return 'Your own biography was kept. Clear it first if you want '
          'Wikipedia\'s instead.';
    }
    if (keptImage) {
      return 'Your own picture was kept. Remove it first if you want the one '
          'from the article.';
    }
    if (gotBiography && gotImage) return 'Biography and picture added.';
    if (gotBiography) {
      return 'Biography added. That article has no freely licensed picture.';
    }
    if (gotImage) return 'Picture added. That article has no summary to quote.';
    return 'That article had nothing this app can use.';
  }

  // -------------------------------------------------------------- internals

  /// Writes [bytes] into the app's own storage, named by their hash.
  Future<String?> _storeImage(Uint8List bytes) async {
    try {
      await _paths.artistImageDir.create(recursive: true);
      final file = File(_paths.artistImageFile(cacheKeyFor(hashBytes(bytes))));
      if (!file.existsSync()) {
        await file.writeAsBytes(bytes, flush: true);
      }
      return file.path;
    } catch (_) {
      // A disk that will not take a picture must not fail the rest of the
      // profile, which is the part with the words in it.
      return null;
    }
  }

  /// Re-reads the library and tells every paired phone something moved.
  ///
  /// Same mechanism the track corrections use: phones ask "has anything
  /// changed?" and pull fresh metadata when the answer is yes.
  void _refresh() {
    _db.setIntSetting(
      SettingKeys.libraryVersion,
      _db.getIntSetting(SettingKeys.libraryVersion) + 1,
    );
    _library.reload();
    notifyListeners();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}
