/// An artist's name, set in their own lettering.
///
/// A wordmark is the transparent PNG a label puts on a poster — the artist's
/// name drawn the way they draw it. It is the one piece of artwork no music
/// service publishes: a plugin hands over a song, a sleeve and a thumbnail,
/// and never a brand mark. So this is the one asset class that has to be gone
/// and found, and the finding is two hops:
///
/// 1. **name → MBID.** MusicBrainz's artist search, with a strict guard on
///    the answer — see `wordmark_match.dart`, and see the note at the lookup
///    site below for the rule about what MusicBrainz may be used for here.
/// 2. **MBID → logo.** An [ArtistLogoSource] keyed by that id. TheAudioDB
///    today; fanart.tv is the reason that is an interface.
///
/// Both hops are expensive in the only currency that matters here — someone
/// else's donated server — and both are wasted on the overwhelming majority
/// of artists, who have no wordmark anywhere. So **both outcomes are cached**,
/// the negative one explicitly: an `artist_logos` row with a null `logo_url`
/// means "asked, nothing there", and it stops the next visit to that page
/// from asking again. A cache that only remembers successes is a cache that
/// does nothing at all for the common case.
///
/// ## Where the picture goes
///
/// On disk, next to the artist photographs, and the row holds the path — the
/// same arrangement every other downloaded image in this app uses. There is
/// no network image cache in this project to lean on: covers are downloaded
/// to files and drawn with `Image.file`, and a wordmark that behaved
/// differently would be the only picture in the app that vanished on a train.
///
/// ## Consent
///
/// None asked for, matching `LyricsService`'s treatment of LRCLIB rather than
/// `ArtistProfileService`'s treatment of Wikipedia. What leaves the device is
/// an artist's name and then an opaque id — the same shape of question the
/// search box already sends to a plugin — and nothing about *why* anyone is
/// asking. What the Wikipedia gate protects is different: that lookup writes
/// prose and a photograph into the library, where it stays.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../app_info.dart';
import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../metadata/musicbrainz.dart';
import '../models/artist_logo.dart';
import '../services/app_paths.dart';
import '../utils/file_hash.dart';
import 'artist_logo_source.dart';
import 'audiodb_logo_source.dart';
import 'wordmark_match.dart';

/// Finds, caches and hands back artist wordmarks.
///
/// A plain class rather than a `ChangeNotifier`, following `LyricsService`:
/// nothing here is state the app watches, only something one header calls
/// into and awaits.
class ArtistWordmarks {
  ArtistWordmarks({
    required AppDatabase database,
    required AppPaths paths,
    MusicBrainzClient? musicBrainz,
    ArtistLogoSource? source,
    HttpClient? imageClient,
  })  : _db = database,
        _paths = paths,
        _musicBrainz = musicBrainz ?? MusicBrainzClient(),
        _source = source ?? AudioDbLogoSource(),
        _imageClient =
            imageClient ?? (HttpClient()..connectionTimeout = _timeout);

  final AppDatabase _db;
  final AppPaths _paths;
  final MusicBrainzClient _musicBrainz;
  final ArtistLogoSource _source;
  final HttpClient _imageClient;

  static const _timeout = Duration(seconds: 10);

  /// A wordmark that will not fit in memory is not a wordmark.
  ///
  /// These are transparent PNGs a few hundred pixels wide; anything past this
  /// is a redirect to something else, and reading it would cost more than the
  /// header it decorates is worth.
  static const _maximumBytes = 4 * 1024 * 1024;

  /// Identifies this app to whoever is serving the picture — the same string
  /// every other client in this project sends, and its own rather than the
  /// logo source's, because the source that *named* the file is not
  /// necessarily the host that serves it.
  static String get _userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  /// Lookups already running, by artist key.
  ///
  /// The artist page can rebuild several times before a lookup finishes —
  /// a plugin's activity feed arriving does it on its own — and without this
  /// each rebuild would start its own pair of requests for the same artist.
  /// One future per artist, shared by every caller asking about them.
  final Map<String, Future<String?>> _inFlight = {};

  /// The local file holding [artistKey]'s wordmark, or null when there is
  /// none to draw.
  ///
  /// Answers from the database without touching the network whenever the
  /// question has been asked before — including when the answer was "no".
  /// Never throws: every failure resolves to null, because the caller's
  /// fallback for null is the artist's name in type, which is also the right
  /// thing to show when a lookup breaks.
  Future<String?> wordmarkFor({
    required String artistKey,
    required String name,
  }) {
    final key = artistKey.trim().toLowerCase();
    if (key.isEmpty || name.trim().isEmpty) return Future.value();

    final existing = _inFlight[key];
    if (existing != null) return existing;

    // A block body, not an arrow. `Map.remove` hands back the value it
    // removed — which here is this very future — and `whenComplete` waits on
    // any future its callback returns. An arrow body makes the lookup wait
    // for itself, forever.
    final run = _resolve(key: key, name: name).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = run;
    return run;
  }

  /// What is already known about [artistKey], without asking anybody.
  ///
  /// Lets a header paint the right thing on its first frame when the answer
  /// is already on this device, instead of showing the text title for one
  /// frame and swapping it for a logo — the same reason `PosterField` seeds
  /// its palette synchronously from cache.
  String? cachedWordmarkFor(String artistKey) {
    final row = _db.artistLogo(artistKey);
    final path = row?.logoPath;
    if (path == null || path.isEmpty) return null;
    return File(path).existsSync() ? path : null;
  }

  Future<String?> _resolve({required String key, required String name}) async {
    try {
      final cached = _db.artistLogo(key);
      if (cached != null) {
        // The recorded "no wordmark for this artist". The whole point of
        // storing it: this returns without a single request.
        if (!cached.hasLogo) return null;

        final path = cached.logoPath;
        if (path != null && path.isNotEmpty && File(path).existsSync()) {
          return path;
        }

        // The answer is known but the file has gone — the phone was
        // reinstalled and the container moved, or somebody cleared storage.
        // Re-fetch the picture; do not re-ask either service where it is.
        return await _download(cached);
      }

      final mbid = await _resolveMbid(name);
      if (mbid == null) {
        _remember(ArtistLogo(key: key));
        return null;
      }

      final url = await _source.logoFor(mbid: mbid);
      if (url == null) {
        _remember(ArtistLogo(key: key, mbid: mbid));
        return null;
      }

      return await _download(
        ArtistLogo(key: key, mbid: mbid, logoUrl: url.toString()),
      );
    } catch (error) {
      // Nothing above is allowed to reach the header. A wordmark that could
      // not be found is a header with the artist's name in it, which is what
      // the page showed before this feature existed.
      Log.warn(
        LogSubsystem.artwork,
        'Artist wordmark lookup failed',
        error: error,
        data: {'artist': key},
      );
      return null;
    }
  }

  /// [name]'s MusicBrainz id, or null when nothing matched confidently.
  Future<String?> _resolveMbid(String name) async {
    // ---------------------------------------------------------------------
    // MusicBrainz is used here for one thing: an id.
    //
    // This app's standing rule is that MusicBrainz never touches rows that
    // came from a streaming service through a plugin — no name, no artwork,
    // no metadata of any kind — because the service owns its own catalogue
    // and an encyclopaedia's opinion about a YouTube Music row is not that
    // row's truth.
    //
    // The exception approved for this feature is deliberately narrow, and it
    // is this call: MusicBrainz resolves a **join key** for an asset class no
    // streaming service exposes at all. A wordmark cannot be asked for by
    // name — every provider that has one keys it by MBID — so without this
    // hop the feature does not exist. What comes back is used to look up a
    // picture and then discarded. Nothing MusicBrainz returns is displayed,
    // merged into a row, or written anywhere: not the artist's name, not a
    // disambiguation, not a country, not a life span. `ArtistMatch` carries
    // three fields for exactly that reason, and `artist_logos` has no column
    // that could hold anything else if somebody tried.
    //
    // If you are here to add "and while we have the MBID, let's take the
    // proper spelling of the name" — that is the widening this comment
    // exists to refuse. See `MusicBrainzClient.searchArtists`.
    // ---------------------------------------------------------------------
    final candidates = await _musicBrainz.searchArtists(name: name);
    return pickArtistMbid(name, candidates);
  }

  /// Fetches [logo]'s picture, records the outcome, and hands back the path.
  ///
  /// The row is written either way. A logo whose bytes would not download is
  /// still a logo that exists, so the URL is kept and only the path is left
  /// null — the next visit retries the picture without re-running either
  /// lookup.
  Future<String?> _download(ArtistLogo logo) async {
    final url = logo.logoUrl;
    if (url == null) {
      _remember(logo);
      return null;
    }

    final target = File(_paths.artistLogoFile(cacheKeyFor(logo.key)));
    final bytes = await _fetch(Uri.parse(url));
    if (bytes == null || bytes.isEmpty) {
      _remember(logo.copyWith(clearLogoPath: true));
      return null;
    }

    try {
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
    } catch (_) {
      // Storage said no. The answer is still worth keeping; the picture is
      // not, so the row records the URL and no path.
      _remember(logo.copyWith(clearLogoPath: true));
      return null;
    }

    _remember(logo.copyWith(logoPath: target.path));
    return target.path;
  }

  Future<List<int>?> _fetch(Uri url) async {
    try {
      final request = await _imageClient.getUrl(url);
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.followRedirects = true;
      request.maxRedirects = 5;

      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }

      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
        if (builder.length > _maximumBytes) {
          await response.drain<void>();
          return null;
        }
      }
      return builder.takeBytes();
    } on TimeoutException {
      return null;
    } on SocketException {
      return null;
    } on HttpException {
      return null;
    }
  }

  void _remember(ArtistLogo logo) =>
      _db.saveArtistLogo(logo.copyWith(checkedAt: DateTime.now()));

  void close() {
    _musicBrainz.close();
    _source.close();
    _imageClient.close(force: true);
  }
}
