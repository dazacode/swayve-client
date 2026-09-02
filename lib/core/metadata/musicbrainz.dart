/// Looking a release up in MusicBrainz, and fetching its cover.
///
/// ## Why MusicBrainz
///
/// It is the open music encyclopaedia the rest of the ecosystem is built on —
/// MusicBrainz Picard, beets and Lidarr all read from it — and its core data is
/// released into the public domain. No key, no account, no terms about what you
/// may do with what you get back. For a personal library that is the whole
/// point: the corrections belong to the person who made them.
///
/// ## Why not fingerprinting
///
/// AcoustID and Chromaprint are the natural companions, and the ffmpeg this app
/// already ships can generate the fingerprints. They are deliberately left out.
/// Fingerprinting means uploading a description of the audio to a third party,
/// and it only helps files whose tags are too poor to search with — a much
/// smaller problem than the privacy cost of turning the app into something that
/// sends your library away. Searching by the tags a file already has needs no
/// key and reveals nothing that a web search would not.
///
/// ## The rules of the road
///
/// MusicBrainz is a donated service. Two obligations come with using it, and
/// both are honoured here rather than left to the caller: **one request per
/// second**, serialised through [_throttle], and a **User-Agent identifying
/// this application** so they can get in touch if it misbehaves. Ignoring
/// either gets an IP blocked, which would be this app's fault and the user's
/// problem.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_info.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../utils/formatting.dart';

/// One release as MusicBrainz describes it.
class ReleaseMatch {
  const ReleaseMatch({
    required this.id,
    required this.title,
    required this.artist,
    required this.score,
    this.year,
    this.trackCount,
    this.country,
    this.format,
    this.tracks = const [],
  });

  /// MusicBrainz release id — also the key into the Cover Art Archive.
  final String id;

  final String title;
  final String artist;

  /// 0-100, as returned by the search index. Ordering only; it says nothing
  /// about whether this is *your* pressing.
  final int score;

  final int? year;
  final int? trackCount;
  final String? country;

  /// "CD", "Digital Media", "12\" Vinyl" — the thing that most often
  /// distinguishes two otherwise identical results.
  final String? format;

  /// Populated by [MusicBrainzClient.release], not by a search.
  final List<ReleaseTrack> tracks;

  /// A single line describing which pressing this is.
  String get subtitle {
    final parts = <String>[
      if (year != null) '$year',
      if (country != null && country!.isNotEmpty) country!,
      if (format != null && format!.isNotEmpty) format!,
      if (trackCount != null) '$trackCount tracks',
    ];
    return parts.join(' · ');
  }

  ReleaseMatch withTracks(List<ReleaseTrack> tracks) => ReleaseMatch(
    id: id,
    title: title,
    artist: artist,
    score: score,
    year: year,
    trackCount: trackCount,
    country: country,
    format: format,
    tracks: tracks,
  );
}

/// One recording as MusicBrainz describes it.
///
/// A recording is the performance itself, which is a different thing from a
/// track: the same recording appears as a track on the original album, on a
/// compilation and on three reissues. That is exactly the right unit for
/// correcting one song, because someone fixing a single misnamed file cares
/// what the song is, not which of eleven pressings their copy was ripped from.
class RecordingMatch {
  const RecordingMatch({
    required this.id,
    required this.title,
    required this.artist,
    this.album,
    this.year,
    this.lengthMs,
    this.releaseId,
  });

  /// MusicBrainz recording id.
  final String id;

  final String title;
  final String artist;

  /// The release this recording was found on, when it is on one at all.
  ///
  /// Null happens: a recording can exist in the database without any release
  /// attached to it yet.
  final String? album;

  final int? year;
  final int? lengthMs;

  /// The release selected by the recording search, when one was returned.
  /// This is the id Cover Art Archive needs; the recording id is not a
  /// release id and must never be sent to the cover endpoint.
  final String? releaseId;

  Duration? get length =>
      lengthMs == null ? null : Duration(milliseconds: lengthMs!);

  /// A single line saying where this recording comes from and how long it runs.
  ///
  /// The length is the useful half. Two recordings of the same song by the same
  /// artist are usually a studio take and a live one, and the running time is
  /// what tells them apart at a glance.
  String get subtitle {
    final parts = <String>[
      if (album != null && album!.isNotEmpty) album!,
      if (year != null) '$year',
      if (length != null) formatDuration(length!),
    ];
    return parts.join(' · ');
  }
}

/// One artist as MusicBrainz describes them.
///
/// Deliberately thin. This exists to carry a *join key* — see
/// [MusicBrainzClient.searchArtists], where the rule about what may and may
/// not be done with the rest of it is written out — so it holds the id, the
/// name needed to check that the id belongs to the artist that was asked
/// for, and the score needed to know whether the search index was confident.
/// Nothing else is parsed, because nothing else is allowed to be used.
class ArtistMatch {
  const ArtistMatch({
    required this.id,
    required this.name,
    required this.score,
  });

  /// MusicBrainz artist id — the MBID other services key their own artist
  /// records off.
  final String id;

  /// The name MusicBrainz files them under. Compared against the name that
  /// was searched for, and never displayed.
  final String name;

  /// 0-100, as returned by the search index. A ranking, not a verdict — see
  /// `wordmark_match.dart` for why a high score on its own is not enough.
  final int score;
}

/// One track on a release.
class ReleaseTrack {
  const ReleaseTrack({
    required this.position,
    required this.title,
    required this.artist,
    this.discNumber,
    this.lengthMs,
  });

  final int position;
  final String title;
  final String artist;
  final int? discNumber;
  final int? lengthMs;

  Duration? get length =>
      lengthMs == null ? null : Duration(milliseconds: lengthMs!);
}

class MusicBrainzException implements Exception {
  MusicBrainzException(this.message);
  final String message;

  @override
  String toString() => 'MusicBrainzException: $message';
}

/// Talks to MusicBrainz and the Cover Art Archive.
class MusicBrainzClient {
  MusicBrainzClient({HttpClient? client, Uri? base, Uri? coverArtBase})
    : _client = client ?? (HttpClient()..connectionTimeout = _timeout),
      _base = base ?? Uri.parse('https://musicbrainz.org/ws/2/'),
      _coverArtBase = coverArtBase ?? Uri.parse('https://coverartarchive.org/');

  final HttpClient _client;
  final Uri _base;
  final Uri _coverArtBase;

  static const _timeout = Duration(seconds: 10);

  /// Their published limit, with a little headroom. Requests queue behind this
  /// rather than being dropped, so a twelve-album sweep simply takes twelve
  /// seconds instead of getting the machine blocked.
  static const _minimumGap = Duration(milliseconds: 1100);

  /// Identifies the application and gives them a way to reach whoever runs it,
  /// which their terms require. A generic or absent agent is refused.
  static String get userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  Future<void> _throttleGate = Future.value();
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  /// Serialises every request and spaces them out.
  ///
  /// Chained through a single future rather than a timer so that concurrent
  /// callers queue in order instead of all waking at once and firing together,
  /// which is the failure mode a naive "sleep if too soon" check has.
  Future<T> _throttle<T>(Future<T> Function() request) {
    final result = _throttleGate.then((_) async {
      final since = DateTime.now().difference(_lastRequest);
      if (since < _minimumGap) {
        await Future<void>.delayed(_minimumGap - since);
      }
      _lastRequest = DateTime.now();
      return request();
    });
    // The gate must advance even when a request fails, or one error would
    // wedge every later lookup behind a future that never completes.
    _throttleGate = result.then((_) {}, onError: (_) {});
    return result;
  }

  void close() => _client.close(force: true);

  // ----------------------------------------------------------------- search

  /// Finds releases matching an album and artist.
  ///
  /// Returns them in the order MusicBrainz ranked them. Nothing is applied
  /// here — picking a pressing out of eleven reissues is a judgement only the
  /// person who owns the record can make.
  Future<List<ReleaseMatch>> searchReleases({
    required String album,
    String? artist,
    int limit = 8,
  }) async {
    final query = StringBuffer('release:"${_escape(album)}"');
    if (artist != null && artist.trim().isNotEmpty && !_isUnknown(artist)) {
      query.write(' AND artist:"${_escape(artist)}"');
    }

    final json = await _getJson(
      _base
          .resolve('release')
          .replace(
            queryParameters: {
              'query': query.toString(),
              'fmt': 'json',
              'limit': '$limit',
            },
          ),
    );

    final releases = json['releases'];
    if (releases is! List) return const [];

    return [
      for (final entry in releases)
        if (entry is Map<String, Object?>) _releaseFromSearch(entry),
    ];
  }

  /// Finds recordings matching one song.
  ///
  /// The album is included in the query when there is a usable one, because it
  /// is what separates a song from the forty covers of it — but only as one
  /// term among several, so a file whose album tag is wrong can still be found
  /// by its title and artist. Nothing is applied here either.
  Future<List<RecordingMatch>> searchRecordings({
    required String title,
    String? artist,
    String? album,
    int limit = 8,
  }) async {
    final query = StringBuffer('recording:"${_escape(title)}"');
    if (artist != null && artist.trim().isNotEmpty && !_isUnknown(artist)) {
      query.write(' AND artist:"${_escape(artist)}"');
    }
    if (album != null && album.trim().isNotEmpty && !_isUnknown(album)) {
      query.write(' AND release:"${_escape(album)}"');
    }

    final json = await _getJson(
      _base
          .resolve('recording')
          .replace(
            queryParameters: {
              'query': query.toString(),
              'fmt': 'json',
              'limit': '$limit',
            },
          ),
    );

    final recordings = json['recordings'];
    if (recordings is! List) return const [];

    return [
      for (final entry in recordings)
        if (entry is Map<String, Object?>) _recordingFromSearch(entry),
    ];
  }

  /// Finds artists matching a name, ranked as MusicBrainz ranked them.
  ///
  /// ## What this may be used for, and what it may not
  ///
  /// This app has a standing rule that MusicBrainz never touches rows that
  /// came from a streaming service through a plugin — not their names, not
  /// their artwork, not any part of their metadata. A service owns its own
  /// catalogue, and a row that arrived from YouTube Music describes what that
  /// service published, not what an encyclopaedia says about it.
  ///
  /// One narrow exception was approved, and this method is it: MusicBrainz
  /// may be asked to resolve **a join key and nothing else** — an MBID —
  /// for an asset class no streaming service exposes at all, namely an
  /// artist's wordmark. The id is handed to a logo provider and the answer is
  /// a picture. Nothing MusicBrainz returns here may be displayed, merged
  /// into, or written onto a row: not the name, not a disambiguation comment,
  /// not a country, not a life span. That is why [ArtistMatch] carries three
  /// fields, two of which exist purely to decide whether the third can be
  /// trusted.
  ///
  /// Widening this — "while we are here, the proper spelling of their name" —
  /// is the change this comment exists to prevent.
  ///
  /// Nothing is picked here. Deciding which of these is the artist that was
  /// asked for is `pickArtistMbid`'s job in `core/wordmarks/`, for the same
  /// reason [searchReleases] leaves the choice of pressing to its caller.
  Future<List<ArtistMatch>> searchArtists({
    required String name,
    int limit = 5,
  }) async {
    if (name.trim().isEmpty || _isUnknown(name)) return const [];

    final json = await _getJson(
      _base
          .resolve('artist')
          .replace(
            queryParameters: {
              'query': 'artist:"${_escape(name)}"',
              'fmt': 'json',
              'limit': '$limit',
            },
          ),
    );

    final artists = json['artists'];
    if (artists is! List) return const [];

    return [
      for (final entry in artists)
        if (entry is Map<String, Object?>)
          ArtistMatch(
            id: _string(entry['id']) ?? '',
            name: _string(entry['name']) ?? '',
            score: (entry['score'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  /// Full track listing for one release.
  Future<ReleaseMatch> release(String id) async {
    final json = await _getJson(
      _base
          .resolve('release/$id')
          .replace(
            queryParameters: {
              'fmt': 'json',
              'inc': 'recordings+artist-credits',
            },
          ),
    );

    final tracks = <ReleaseTrack>[];
    final media = json['media'];
    if (media is List) {
      for (var discIndex = 0; discIndex < media.length; discIndex++) {
        final disc = media[discIndex];
        if (disc is! Map<String, Object?>) continue;
        final entries = disc['tracks'];
        if (entries is! List) continue;

        for (final entry in entries) {
          if (entry is! Map<String, Object?>) continue;
          final recording = entry['recording'];
          // A track's title is omitted when it matches the recording's, which
          // is how they keep the payload small — so fall through rather than
          // showing an empty row.
          final title =
              _string(entry['title']) ??
              (recording is Map<String, Object?>
                  ? _string(recording['title'])
                  : null);
          if (title == null) continue;

          tracks.add(
            ReleaseTrack(
              position:
                  (entry['position'] as num?)?.toInt() ?? tracks.length + 1,
              title: title,
              artist:
                  _credit(entry['artist-credit']) ??
                  (recording is Map<String, Object?>
                      ? _credit(recording['artist-credit']) ?? ''
                      : ''),
              discNumber: media.length > 1 ? discIndex + 1 : null,
              lengthMs:
                  (entry['length'] as num?)?.toInt() ??
                  (recording is Map<String, Object?>
                      ? (recording['length'] as num?)?.toInt()
                      : null),
            ),
          );
        }
      }
    }

    return _releaseFromSearch(json).withTracks(tracks);
  }

  /// The front cover for a release, or null when the archive has none.
  ///
  /// A missing cover is the common case and not an error — most releases in
  /// MusicBrainz have no artwork uploaded.
  Future<Uint8List?> frontCover(String releaseId, {int size = 500}) async {
    return _throttle(() async {
      try {
        final request = await _client.getUrl(
          _coverArtBase.resolve('release/$releaseId/front-$size'),
        );
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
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
        }
        final bytes = builder.takeBytes();
        return bytes.isEmpty ? null : bytes;
      } on TimeoutException {
        return null;
      } on SocketException {
        return null;
      } on HttpException {
        return null;
      }
    });
  }

  // -------------------------------------------------------------- internals

  Future<Map<String, Object?>> _getJson(Uri url) {
    return _throttle(() async {
      try {
        final request = await _client.getUrl(url);
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json');

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);

        if (response.statusCode == 503) {
          throw MusicBrainzException(
            'MusicBrainz is asking us to slow down. Try again in a moment.',
          );
        }
        if (response.statusCode != 200) {
          // The number said nothing to the person who pressed "Find match" and
          // everything to whoever has to work out why it stopped matching, so
          // it goes to the log and the sentence stays in the voice of the two
          // branches below it.
          Log.warn(
            LogSubsystem.metadata,
            'MusicBrainz answered with an unexpected status',
            data: {'status': response.statusCode},
          );
          throw MusicBrainzException(
            'MusicBrainz could not answer that just now. Try again in a '
            'moment.',
          );
        }

        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) {
          throw MusicBrainzException('Unexpected answer from MusicBrainz.');
        }
        return decoded;
      } on TimeoutException {
        throw MusicBrainzException('MusicBrainz took too long to answer.');
      } on SocketException {
        throw MusicBrainzException(
          'Could not reach MusicBrainz. Check this computer is online.',
        );
      } on HttpException catch (error) {
        // `HttpException.message` is written by dart:io for a developer —
        // "Connection closed before full header was received" and its
        // relatives. The condition it describes is the one the SocketException
        // branch above already has a sentence for, so it borrows it.
        Log.warn(
          LogSubsystem.metadata,
          'MusicBrainz connection failed',
          error: error,
        );
        throw MusicBrainzException(
          'Could not reach MusicBrainz. Check this computer is online.',
        );
      } on FormatException {
        throw MusicBrainzException('MusicBrainz sent something unreadable.');
      }
    });
  }

  ReleaseMatch _releaseFromSearch(Map<String, Object?> json) {
    final media = json['media'];
    String? format;
    int? trackCount;
    if (media is List && media.isNotEmpty) {
      final first = media.first;
      if (first is Map<String, Object?>) {
        format = _string(first['format']);
        trackCount = (first['track-count'] as num?)?.toInt();
      }
      if (media.length > 1) {
        trackCount = media.fold<int>(0, (total, disc) {
          if (disc is! Map<String, Object?>) return total;
          return total + ((disc['track-count'] as num?)?.toInt() ?? 0);
        });
      }
    }

    return ReleaseMatch(
      id: _string(json['id']) ?? '',
      title: _string(json['title']) ?? 'Untitled',
      artist: _credit(json['artist-credit']) ?? 'Unknown artist',
      score: (json['score'] as num?)?.toInt() ?? 0,
      year: _year(_string(json['date'])),
      trackCount: trackCount ?? (json['track-count'] as num?)?.toInt(),
      country: _string(json['country']),
      format: format,
    );
  }

  RecordingMatch _recordingFromSearch(Map<String, Object?> json) {
    // A recording usually lists every release it has ever appeared on. The
    // first is the one MusicBrainz ranked highest, and both the album name and
    // the year are read from that same entry deliberately: taking a title from
    // one release and a date from another would describe a pressing that does
    // not exist.
    Map<String, Object?>? release;
    final releases = json['releases'];
    if (releases is List) {
      for (final entry in releases) {
        if (entry is Map<String, Object?>) {
          release = entry;
          break;
        }
      }
    }

    return RecordingMatch(
      id: _string(json['id']) ?? '',
      title: _string(json['title']) ?? 'Untitled',
      artist: _credit(json['artist-credit']) ?? 'Unknown artist',
      album: release == null ? null : _string(release['title']),
      releaseId: release == null ? null : _string(release['id']),
      year: release == null ? null : _year(_string(release['date'])),
      lengthMs: (json['length'] as num?)?.toInt(),
    );
  }

  /// Joins a credit list into one name, keeping the separators the database
  /// stores — so "Simon & Garfunkel" and "Jay-Z feat. Alicia Keys" both come
  /// out the way they are written on the record.
  static String? _credit(Object? value) {
    if (value is! List) return null;
    final buffer = StringBuffer();
    for (final entry in value) {
      if (entry is! Map<String, Object?>) continue;
      final name =
          _string(entry['name']) ??
          (entry['artist'] is Map<String, Object?>
              ? _string((entry['artist']! as Map<String, Object?>)['name'])
              : null);
      if (name == null) continue;
      buffer.write(name);
      // Taken raw, not trimmed. The surrounding spaces are the whole point of
      // a join phrase: " & " and " feat. " are how the credit reads on the
      // record, and trimming them gives "Simon&Garfunkel".
      final join = entry['joinphrase'];
      if (join is String) buffer.write(join);
    }
    final result = buffer.toString().trim();
    return result.isEmpty ? null : result;
  }

  static String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Dates arrive as `1979`, `1979-10` or `1979-10-05`.
  static int? _year(String? date) {
    if (date == null || date.length < 4) return null;
    return int.tryParse(date.substring(0, 4));
  }

  /// Lucene treats these as syntax; a record called `Where Are We Now?` would
  /// otherwise become a malformed query rather than a search.
  static String _escape(String value) =>
      value.replaceAll(RegExp(r'[+\-&|!(){}\[\]^"~*?:\\/]'), ' ').trim();

  /// The placeholders the scanner writes when a file has no tag worth reading.
  ///
  /// Searching for them narrows a query to nothing, so they are dropped rather
  /// than sent — a song with no album tag should still be findable by its title
  /// and artist.
  static bool _isUnknown(String value) {
    final lower = value.trim().toLowerCase();
    return lower == 'unknown artist' ||
        lower == 'unknown album' ||
        lower == 'unknown title' ||
        lower == 'unknown' ||
        lower.isEmpty;
  }
}
