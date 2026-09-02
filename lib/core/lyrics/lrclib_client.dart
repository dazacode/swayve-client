/// Talking to LRCLIB — free, keyless, open, and the only source in this
/// feature that actually holds lyric text.
///
/// Genius verifies a song and carries annotations; it has no lyrics at all.
/// LRCLIB is the other half: plain lyrics and time-synced LRC text, with no
/// account and no consent gate needed, because nothing about *why* someone is
/// asking leaves this device — only a title and an artist, the same shape of
/// question a search box already asks.
///
/// Shape follows `musicbrainz.dart` and `genius_client.dart`: an injectable
/// [HttpClient], a polite throttle even though LRCLIB is more permissive than
/// either of them, and every failure turned into a calm [LrclibException] —
/// except "no lyrics for this song", which is LRCLIB's ordinary 404 and comes
/// back as `null` rather than as a thrown error, because it is not a failure.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';

class LrclibException implements Exception {
  LrclibException(this.message);
  final String message;

  @override
  String toString() => 'LrclibException: $message';
}

/// One LRCLIB answer for a track.
///
/// Both fields are the raw text LRCLIB stores, not parsed — [syncedLyrics] is
/// still `[mm:ss.xx]text` LRC and is handed to `parseLrc` by the caller, kept
/// separate so a caller that only wants the plain text never pays for parsing
/// it never asked for.
class LrclibTrack {
  const LrclibTrack({this.plainLyrics, this.syncedLyrics});

  final String? plainLyrics;

  /// Raw LRC text, `[mm:ss.xx]text` per line. Null when LRCLIB has this song
  /// but nobody has synced it — plain lyrics can exist on their own.
  final String? syncedLyrics;
}

/// One LRCLIB search result — richer than [LrclibTrack] because a search
/// candidate has to be told apart from any other before it is trusted, the
/// same way a Genius search hit does — see `genius_match.dart`, and this
/// file's own `lrclib_match.dart` counterpart.
class LrclibSearchResult {
  const LrclibSearchResult({
    required this.id,
    required this.trackName,
    required this.artistName,
    this.albumName,
    this.durationSeconds,
    this.instrumental = false,
    this.plainLyrics,
    this.syncedLyrics,
  });

  final int id;
  final String trackName;
  final String artistName;
  final String? albumName;
  final int? durationSeconds;

  /// True for a recording with no words at all — scoring well against the
  /// track playing would still be the wrong answer, since there is nothing
  /// here for `LyricsStage` to show.
  final bool instrumental;

  final String? plainLyrics;
  final String? syncedLyrics;

  /// This result's lyrics, in the shape [LrclibClient.get] hands back —
  /// null when LRCLIB's index found the song but nobody has transcribed it,
  /// which is a real, ordinary answer rather than a reason to keep trying.
  LrclibTrack? get asTrack {
    if (instrumental) return null;
    if (plainLyrics == null && syncedLyrics == null) return null;
    return LrclibTrack(plainLyrics: plainLyrics, syncedLyrics: syncedLyrics);
  }
}

class LrclibClient {
  LrclibClient({HttpClient? client, Uri? base})
    : _client = client ?? (HttpClient()..connectionTimeout = _timeout),
      _base = base ?? Uri.parse('https://lrclib.net/api/');

  final HttpClient _client;
  final Uri _base;

  static const _timeout = Duration(seconds: 10);

  /// LRCLIB asks for no throttling at all, but it is still somebody's free
  /// server — the same courtesy this app pays every donated service, at the
  /// shortest gap of the three because LRCLIB is the most permissive.
  static const _minimumGap = Duration(milliseconds: 250);

  static String get userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  Future<void> _throttleGate = Future.value();
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  Future<T> _throttle<T>(Future<T> Function() request) {
    final result = _throttleGate.then((_) async {
      final since = DateTime.now().difference(_lastRequest);
      if (since < _minimumGap) {
        await Future<void>.delayed(_minimumGap - since);
      }
      _lastRequest = DateTime.now();
      return request();
    });
    _throttleGate = result.then((_) {}, onError: (_) {});
    return result;
  }

  void close() => _client.close(force: true);

  /// Looks up lyrics for one song. Null means LRCLIB has nothing for it,
  /// which is the ordinary outcome for a library that is mostly not on
  /// there — not an error, and not logged as one.
  Future<LrclibTrack?> get({
    required String artist,
    required String title,
    String? album,
    int? durationSeconds,
  }) async {
    final params = <String, String>{
      'artist_name': artist,
      'track_name': title,
      if (album != null && album.trim().isNotEmpty) 'album_name': album,
      if (durationSeconds != null) 'duration': '$durationSeconds',
    };

    return _throttle(() async {
      try {
        final request = await _client.getUrl(
          _base.resolve('get').replace(queryParameters: params),
        );
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json');

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);

        if (response.statusCode == 404) return null;
        if (response.statusCode != 200) {
          Log.warn(
            LogSubsystem.metadata,
            'LRCLIB answered with an unexpected status',
            data: {'status': response.statusCode},
          );
          throw LrclibException(
            'LRCLIB could not answer that just now. Try again in a moment.',
          );
        }

        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) {
          throw LrclibException('Unexpected answer from LRCLIB.');
        }

        final plain = _string(decoded['plainLyrics']);
        final synced = _string(decoded['syncedLyrics']);
        if (plain == null && synced == null) return null;
        return LrclibTrack(plainLyrics: plain, syncedLyrics: synced);
      } on TimeoutException {
        throw LrclibException('LRCLIB took too long to answer.');
      } on SocketException {
        throw LrclibException(
          'Could not reach LRCLIB. Check this device is online.',
        );
      } on HttpException catch (error) {
        Log.warn(
          LogSubsystem.metadata,
          'LRCLIB connection failed',
          error: error,
        );
        throw LrclibException(
          'Could not reach LRCLIB. Check this device is online.',
        );
      } on FormatException {
        throw LrclibException('LRCLIB sent something unreadable.');
      }
    });
  }

  /// Candidate songs for [artist]/[title] — LRCLIB's fuzzy index, the same
  /// one its own web search at lrclib.net uses.
  ///
  /// [get] is a strict lookup: `artist_name`/`track_name`/`album_name` have
  /// to line up almost exactly with whatever string LRCLIB itself stored,
  /// and it 404s the instant one of them doesn't. That is fine for the
  /// common case — a well-tagged file in the same script LRCLIB indexed it
  /// under — and silently wrong for the rest: a differently romanized
  /// artist name, an album edition LRCLIB filed separately, tags a plugin
  /// wrote a little differently than however the upload was titled. None of
  /// that means LRCLIB has nothing; it means the exact lookup asked the
  /// wrong question. This is the fallback that asks the right one — nothing
  /// here is assumed to be the song, which is why every candidate comes
  /// back for `lrclib_match.dart` to score rather than this method guessing.
  Future<List<LrclibSearchResult>> search({
    required String artist,
    required String title,
  }) async {
    final params = <String, String>{'track_name': title, 'artist_name': artist};

    return _throttle(() async {
      try {
        final request = await _client.getUrl(
          _base.resolve('search').replace(queryParameters: params),
        );
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json');

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);

        if (response.statusCode != 200) {
          Log.warn(
            LogSubsystem.metadata,
            'LRCLIB search answered with an unexpected status',
            data: {'status': response.statusCode},
          );
          throw LrclibException(
            'LRCLIB could not answer that just now. Try again in a moment.',
          );
        }

        // Nothing matching the query is `[]` at this endpoint, not a 404 —
        // search has no single result to be missing the way `get` does.
        final decoded = jsonDecode(body);
        if (decoded is! List) {
          throw LrclibException('Unexpected answer from LRCLIB.');
        }

        final results = <LrclibSearchResult>[];
        for (final entry in decoded) {
          if (entry is! Map<String, Object?>) continue;
          final result = _searchResultFromJson(entry);
          if (result != null) results.add(result);
        }
        return results;
      } on TimeoutException {
        throw LrclibException('LRCLIB took too long to answer.');
      } on SocketException {
        throw LrclibException(
          'Could not reach LRCLIB. Check this device is online.',
        );
      } on HttpException catch (error) {
        Log.warn(
          LogSubsystem.metadata,
          'LRCLIB connection failed',
          error: error,
        );
        throw LrclibException(
          'Could not reach LRCLIB. Check this device is online.',
        );
      } on FormatException {
        throw LrclibException('LRCLIB sent something unreadable.');
      }
    });
  }

  LrclibSearchResult? _searchResultFromJson(Map<String, Object?> json) {
    final id = json['id'];
    final trackName = _string(json['trackName']);
    final artistName = _string(json['artistName']);
    if (id is! int || trackName == null || artistName == null) return null;

    return LrclibSearchResult(
      id: id,
      trackName: trackName,
      artistName: artistName,
      albumName: _string(json['albumName']),
      durationSeconds: (json['duration'] as num?)?.round(),
      instrumental: json['instrumental'] == true,
      plainLyrics: _string(json['plainLyrics']),
      syncedLyrics: _string(json['syncedLyrics']),
    );
  }

  static String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
