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

import '../../core/app_info.dart';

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
      'MusicSync/$kAppVersion ( https://github.com/$kReleaseRepo )';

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
      _base.resolve('release').replace(queryParameters: {
        'query': query.toString(),
        'fmt': 'json',
        'limit': '$limit',
      }),
    );

    final releases = json['releases'];
    if (releases is! List) return const [];

    return [
      for (final entry in releases)
        if (entry is Map<String, Object?>) _releaseFromSearch(entry),
    ];
  }

  /// Full track listing for one release.
  Future<ReleaseMatch> release(String id) async {
    final json = await _getJson(
      _base.resolve('release/$id').replace(queryParameters: {
        'fmt': 'json',
        'inc': 'recordings+artist-credits',
      }),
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
          final title = _string(entry['title']) ??
              (recording is Map<String, Object?>
                  ? _string(recording['title'])
                  : null);
          if (title == null) continue;

          tracks.add(ReleaseTrack(
            position: (entry['position'] as num?)?.toInt() ?? tracks.length + 1,
            title: title,
            artist: _credit(entry['artist-credit']) ??
                (recording is Map<String, Object?>
                    ? _credit(recording['artist-credit']) ?? ''
                    : ''),
            discNumber: media.length > 1 ? discIndex + 1 : null,
            lengthMs: (entry['length'] as num?)?.toInt() ??
                (recording is Map<String, Object?>
                    ? (recording['length'] as num?)?.toInt()
                    : null),
          ));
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
          throw MusicBrainzException(
            'MusicBrainz answered ${response.statusCode}.',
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
        throw MusicBrainzException(error.message);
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

  /// Joins a credit list into one name, keeping the separators the database
  /// stores — so "Simon & Garfunkel" and "Jay-Z feat. Alicia Keys" both come
  /// out the way they are written on the record.
  static String? _credit(Object? value) {
    if (value is! List) return null;
    final buffer = StringBuffer();
    for (final entry in value) {
      if (entry is! Map<String, Object?>) continue;
      final name = _string(entry['name']) ??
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

  static bool _isUnknown(String value) {
    final lower = value.trim().toLowerCase();
    return lower == 'unknown artist' || lower == 'unknown' || lower.isEmpty;
  }
}
