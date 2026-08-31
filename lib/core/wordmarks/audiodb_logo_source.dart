/// TheAudioDB, asked one question: does this MBID have a wordmark.
///
/// Shape follows `musicbrainz.dart` and `lrclib_client.dart` — an injectable
/// [HttpClient], a polite throttle, and every failure turned into null rather
/// than thrown. There is no exception type here on purpose: the only caller
/// draws a header, and a header has exactly one thing to do when a lookup
/// does not work out, which is to set the artist's name in type. A thrown
/// error would give it a second thing to do and no better answer to show.
///
/// ## The key
///
/// `123` is TheAudioDB's published free test key — no account, no signup, and
/// documented as such. It is rate limited to roughly thirty requests a minute
/// across everyone using it, so [_minimumGap] spaces requests two seconds
/// apart and the client is never fanned out: one artist page asks about one
/// artist. Almost every ask is answered from the database cache before it
/// gets here anyway (see `ArtistWordmarks`), so the sustained rate this
/// contributes is close to zero.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';
import 'artist_logo_source.dart';

class AudioDbLogoSource implements ArtistLogoSource {
  AudioDbLogoSource({HttpClient? client, Uri? base, String apiKey = _freeKey})
    : _client = client ?? (HttpClient()..connectionTimeout = _timeout),
      _base = base ?? Uri.parse('https://www.theaudiodb.com/api/v1/json/'),
      _apiKey = apiKey;

  final HttpClient _client;
  final Uri _base;
  final String _apiKey;

  /// TheAudioDB's public test key — see the library doc.
  static const _freeKey = '123';

  static const _timeout = Duration(seconds: 10);

  /// Two seconds, against a published ceiling of about thirty a minute. The
  /// same courtesy `MusicBrainzClient` pays, at the gap this service asks
  /// for rather than the one that one does.
  static const _minimumGap = Duration(seconds: 2);

  static String get userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  Future<void> _throttleGate = Future.value();
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  /// Serialises requests and spaces them out, chained through a single future
  /// so concurrent callers queue in order rather than all waking at once —
  /// the same gate, and the same reasoning, as `MusicBrainzClient._throttle`.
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

  @override
  String get sourceId => 'theaudiodb';

  @override
  void close() => _client.close(force: true);

  @override
  Future<Uri?> logoFor({required String mbid}) {
    if (mbid.trim().isEmpty) return Future.value();

    return _throttle(() async {
      try {
        final url = _base
            .resolve('$_apiKey/artist-mb.php')
            .replace(queryParameters: {'i': mbid.trim()});

        final request = await _client.getUrl(url);
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json');

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);
        if (response.statusCode != 200) return null;

        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) return null;

        // `{"artists": null}` is how this service says "no such artist", and
        // it is the answer for most MBIDs. Not an error, and not distinct
        // from "this artist has no logo" as far as the header is concerned.
        final artists = decoded['artists'];
        if (artists is! List || artists.isEmpty) return null;

        final first = artists.first;
        if (first is! Map<String, Object?>) return null;

        final logo = first['strArtistLogo'];
        if (logo is! String) return null;
        final trimmed = logo.trim();
        if (trimmed.isEmpty) return null;

        // A stored field, not a URL this app constructed, so it is parsed
        // rather than trusted — and only http(s) is accepted, because
        // everything downstream of here is going to fetch whatever comes
        // back.
        final uri = Uri.tryParse(trimmed);
        if (uri == null || !uri.hasScheme) return null;
        if (uri.scheme != 'http' && uri.scheme != 'https') return null;
        return uri;
      } on TimeoutException {
        return null;
      } on SocketException {
        return null;
      } on HttpException {
        return null;
      } on FormatException {
        return null;
      }
    });
  }
}
