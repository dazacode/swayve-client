/// Looking an artist up in Wikipedia, and fetching a picture of them from
/// Wikimedia Commons.
///
/// ## Why Wikipedia
///
/// Every other source of artist biographies is somebody's product. Last.fm and
/// Discogs want a key and attach terms to what you do with the answer; the
/// streaming services' artist pages are not offered as data at all. Wikipedia
/// is written by people, readable without an account, and — this is the part
/// that matters for a library nobody is renting — it can be quoted, stored and
/// shown offline on a phone that may never see the internet again. Wikidata
/// sits underneath it and is where the article for an ambiguous name is
/// actually disambiguated, which is how "Bush" the band is told apart from
/// "Bush" the president.
///
/// ## The licence, which is not optional
///
/// **Wikipedia's text is CC BY-SA.** Showing a summary from it is allowed and
/// encouraged, and it comes with two conditions that this app has to meet
/// rather than intend to meet: say that the text came from Wikipedia, and link
/// the article it came from so a reader can reach the authors and the history.
/// That is why every profile stores a source label *and* a source URL, why
/// both travel to the phone, and why the artist screen prints an attribution
/// line under the biography on both halves of the app rather than only on the
/// computer where it was fetched. Text with no attribution line is not a
/// tidier interface — it is a licence breach.
///
/// **Commons images carry their own licences, individually.** There is no
/// single rule for them: one photograph is CC BY-SA 4.0 and needs its
/// photographer credited, the next is public domain and needs nothing, and the
/// two sit side by side in the same article. So the credit and the licence
/// name are read from the file's own metadata at the moment it is downloaded,
/// stored beside the image, and shown wherever the image is. A picture whose
/// terms we could not read is still shown with a link to its description page,
/// which is where the authoritative wording lives.
///
/// Nothing here is a substitute for the description page, and none of it is
/// legal advice — it is the minimum honest behaviour for reusing work that
/// people gave away on the condition that they were named.
///
/// ## The rules of the road
///
/// Wikimedia's API etiquette asks for two things, and both are honoured here
/// rather than left to the caller: **a User-Agent that identifies the
/// application** and gives them somewhere to complain, and **requests that do
/// not arrive in a burst**. Every call goes through [_throttle], which
/// serialises them and spaces them out; a generic or absent agent is refused
/// outright by their servers, and rightly so.
///
/// Everything in here treats failure as "no biography today". A search that
/// times out, an article with no picture, a Commons entry with no readable
/// credit — none of those are errors worth stopping anything for, and none of
/// them prevent the artist's songs from playing.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/app_info.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';

/// One candidate article, as the search index ranked it.
///
/// Deliberately not applied to anything by itself. Disambiguation is the whole
/// problem here: a search for "Bush" returns a band, a president, and a genus
/// of shrub, and only the person who owns the record knows which one is on it.
class ArticleMatch {
  const ArticleMatch({
    required this.key,
    required this.title,
    this.description,
    this.excerpt,
    this.thumbnailUrl,
  });

  /// The page's stable key — `Bush_(British_band)`. What later lookups use.
  final String key;

  /// The readable title — `Bush (British band)`.
  final String title;

  /// Wikidata's one-line description: "British rock band". The single most
  /// useful thing on screen when choosing between two identical names.
  final String? description;

  /// The opening of the article, as plain text.
  final String? excerpt;

  final String? thumbnailUrl;

  Uri get pageUrl =>
      Uri.parse('https://en.wikipedia.org/wiki/${Uri.encodeComponent(key)}');

  /// One line describing which article this is.
  String get subtitle {
    final text = description ?? excerpt ?? '';
    return text.length > 160 ? '${text.substring(0, 157)}…' : text;
  }
}

/// An article, read far enough to fill in a profile.
class ArticleSummary {
  const ArticleSummary({
    required this.title,
    required this.pageUrl,
    this.extract,
    this.imageFileName,
  });

  final String title;
  final Uri pageUrl;

  /// The introduction, as plain text. CC BY-SA — see the note at the top of
  /// this file before showing it anywhere.
  final String? extract;

  /// The Commons file name for the article's lead image, if it has one.
  final String? imageFileName;

  bool get hasExtract => (extract ?? '').trim().isNotEmpty;
}

/// A picture, with the credit that has to accompany it.
class CommonsImage {
  const CommonsImage({
    required this.bytes,
    this.credit,
    this.licence,
    this.descriptionUrl,
  });

  final Uint8List bytes;

  /// The author, as plain text. Null when the file's metadata does not name
  /// one, which happens and is not a reason to refuse the picture.
  final String? credit;

  /// The short licence name — "CC BY-SA 4.0", "Public domain".
  final String? licence;

  /// The file's page on Commons, where the full terms are.
  final Uri? descriptionUrl;
}

class WikipediaException implements Exception {
  WikipediaException(this.message);
  final String message;

  @override
  String toString() => 'WikipediaException: $message';
}

/// Talks to Wikipedia and Wikimedia Commons.
class WikipediaClient {
  WikipediaClient({
    HttpClient? client,
    Uri? searchBase,
    Uri? actionApi,
    Uri? commonsApi,
  }) : _client = client ?? (HttpClient()..connectionTimeout = _timeout),
       _searchBase =
           searchBase ?? Uri.parse('https://en.wikipedia.org/w/rest.php/v1/'),
       _actionApi =
           actionApi ?? Uri.parse('https://en.wikipedia.org/w/api.php'),
       _commonsApi =
           commonsApi ?? Uri.parse('https://commons.wikimedia.org/w/api.php');

  final HttpClient _client;

  /// Searching uses the REST endpoint and reading an article uses the older
  /// action API. Not an inconsistency for its own sake: REST returns results
  /// already ranked and already carrying the one-line description that makes
  /// two identical names distinguishable, while the action API is the only one
  /// that will hand back the introduction, the lead image's file name and the
  /// canonical article URL in a single request.
  final Uri _searchBase;
  final Uri _actionApi;
  final Uri _commonsApi;

  static const _timeout = Duration(seconds: 10);

  /// Gentle rather than fast. A person looking one artist up will never notice
  /// it; a loop that somehow ran over a whole library would still arrive as a
  /// polite trickle rather than as something worth blocking.
  static const _minimumGap = Duration(milliseconds: 400);

  /// Identifies the application and gives them a way to reach whoever runs it,
  /// which their API etiquette requires. Same shape as the MusicBrainz agent,
  /// for the same reason.
  static String get userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  Future<void> _throttleGate = Future.value();
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  /// Serialises every request and spaces them out.
  ///
  /// Chained through a single future rather than a timer so that concurrent
  /// callers queue in order instead of all waking at once and firing together.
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

  /// Finds articles that might be about [name].
  ///
  /// Returns them in Wikipedia's own order. Nothing is applied by this, and
  /// nothing here tries to guess which one is right — see [ArticleMatch].
  Future<List<ArticleMatch>> searchArticles(
    String name, {
    int limit = 8,
  }) async {
    final query = name.trim();
    if (query.isEmpty || _isUnknown(query)) return const [];

    final json = await _getJson(
      _searchBase
          .resolve('search/page')
          .replace(queryParameters: {'q': query, 'limit': '$limit'}),
    );

    final pages = json['pages'];
    if (pages is! List) return const [];

    final matches = <ArticleMatch>[];
    for (final entry in pages) {
      if (entry is! Map<String, Object?>) continue;
      final key = _string(entry['key']) ?? _string(entry['title']);
      if (key == null) continue;
      final thumbnail = entry['thumbnail'];

      matches.add(
        ArticleMatch(
          key: key,
          title: _string(entry['title']) ?? key,
          description: _string(entry['description']),
          // The excerpt arrives with the matched words wrapped in markup, so it
          // is stripped rather than shown — a row reading
          // `<span class="searchmatch">Bush</span>` helps nobody choose.
          excerpt: _plainText(_string(entry['excerpt'])),
          thumbnailUrl: _absoluteUrl(
            thumbnail is Map<String, Object?>
                ? _string(thumbnail['url'])
                : null,
          ),
        ),
      );
    }
    return matches;
  }

  /// Reads one article: its introduction, its canonical URL and the file name
  /// of its lead picture.
  Future<ArticleSummary?> article(String pageKey) async {
    final title = pageKey.trim();
    if (title.isEmpty) return null;

    final json = await _getJson(
      _actionApi.replace(
        queryParameters: {
          'action': 'query',
          'format': 'json',
          'formatversion': '2',
          // An artist's article is often reached through a redirect from the
          // name on the record ("Ziggy Stardust" -> "David Bowie"), and without
          // this the answer is a page that exists but says nothing.
          'redirects': '1',
          'titles': title.replaceAll('_', ' '),
          'prop': 'extracts|pageimages|info',
          // The introduction only, as plain text: the lead section is the part
          // that reads as a description of a musician, and the rest is a
          // discography nobody wants pasted into an app.
          'exintro': '1',
          'explaintext': '1',
          'piprop': 'original|name',
          'inprop': 'url',
        },
      ),
    );

    final query = json['query'];
    if (query is! Map<String, Object?>) return null;
    final pages = query['pages'];
    if (pages is! List || pages.isEmpty) return null;
    final page = pages.first;
    if (page is! Map<String, Object?>) return null;
    if (page['missing'] == true) return null;

    final resolved = _string(page['title']) ?? title;
    return ArticleSummary(
      title: resolved,
      pageUrl: Uri.parse(
        _string(page['fullurl']) ??
            'https://en.wikipedia.org/wiki/${Uri.encodeComponent(resolved)}',
      ),
      extract: _string(page['extract']),
      imageFileName: _string(page['pageimage']),
    );
  }

  // ------------------------------------------------------------------ images

  /// Downloads [fileName] from Commons at roughly [width] pixels across,
  /// together with whoever made it and under what terms.
  ///
  /// Returns null for anything that goes wrong, including a file that turns
  /// out to live on Wikipedia itself rather than on Commons. A missing picture
  /// is the ordinary case, not a failure worth reporting.
  Future<CommonsImage?> image(String fileName, {int width = 640}) async {
    final name = fileName.trim();
    if (name.isEmpty) return null;
    final title = name.startsWith('File:') ? name : 'File:$name';

    Map<String, Object?>? info;
    try {
      info = await _imageInfo(_commonsApi, title, width: width);
      // Some files are uploaded to the English Wikipedia rather than to
      // Commons — non-free logos, mostly. Asking the local wiki as well costs
      // one request and is the difference between a picture and a blank
      // circle.
      info ??= await _imageInfo(_actionApi, title, width: width);
    } on WikipediaException {
      return null;
    }
    if (info == null) return null;

    final url = _string(info['thumburl']) ?? _string(info['url']);
    if (url == null) return null;

    final bytes = await _getBytes(Uri.parse(url));
    if (bytes == null || bytes.isEmpty) return null;

    final extra = info['extmetadata'];
    final Map<String, Object?> metadata = extra is Map<String, Object?>
        ? extra
        : const {};

    return CommonsImage(
      bytes: bytes,
      // "Artist" is Commons' name for the author of the work, and its value is
      // a fragment of HTML — usually a link to the photographer's user page.
      credit:
          _plainText(_metadataValue(metadata, 'Artist')) ??
          _plainText(_metadataValue(metadata, 'Credit')),
      licence: _plainText(_metadataValue(metadata, 'LicenseShortName')),
      descriptionUrl: switch (_string(info['descriptionurl'])) {
        final String page => Uri.tryParse(page),
        _ => null,
      },
    );
  }

  /// The `imageinfo` record for [title] on [api], or null when that wiki does
  /// not hold the file.
  Future<Map<String, Object?>?> _imageInfo(
    Uri api,
    String title, {
    required int width,
  }) async {
    final json = await _getJson(
      api.replace(
        queryParameters: {
          'action': 'query',
          'format': 'json',
          'formatversion': '2',
          'titles': title,
          'prop': 'imageinfo',
          'iiprop': 'url|extmetadata',
          // A profile picture on a phone has no use for the 4000-pixel original,
          // and asking for one would move several megabytes over somebody's
          // connection to fill a circle 150 points wide.
          'iiurlwidth': '$width',
          'iiextmetadatafilter': 'Artist|Credit|LicenseShortName|LicenseUrl',
        },
      ),
    );

    final query = json['query'];
    if (query is! Map<String, Object?>) return null;
    final pages = query['pages'];
    if (pages is! List || pages.isEmpty) return null;
    final page = pages.first;
    if (page is! Map<String, Object?>) return null;
    if (page['missing'] == true) return null;

    final info = page['imageinfo'];
    if (info is! List || info.isEmpty) return null;
    final first = info.first;
    return first is Map<String, Object?> ? first : null;
  }

  // -------------------------------------------------------------- internals

  Future<Map<String, Object?>> _getJson(Uri url) {
    return _throttle(() async {
      try {
        final request = await _client.getUrl(url);
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json');
        request.followRedirects = true;
        request.maxRedirects = 5;

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);

        if (response.statusCode == 429) {
          throw WikipediaException(
            'Wikipedia is asking us to slow down. Try again in a moment.',
          );
        }
        if (response.statusCode != 200) {
          // The number belongs in a diagnostics export, not in front of
          // somebody looking up an artist. The sentence is written to sit
          // beside the two below it, which already say this well.
          Log.warn(
            LogSubsystem.metadata,
            'Wikipedia answered with an unexpected status',
            data: {'status': response.statusCode},
          );
          throw WikipediaException(
            'Wikipedia could not answer that just now. Try again in a moment.',
          );
        }

        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) {
          throw WikipediaException('Unexpected answer from Wikipedia.');
        }
        return decoded;
      } on TimeoutException {
        throw WikipediaException('Wikipedia took too long to answer.');
      } on SocketException {
        throw WikipediaException(
          'Could not reach Wikipedia. Check this computer is online.',
        );
      } on HttpException catch (error) {
        // dart:io writes `HttpException.message` for whoever is debugging the
        // socket. What it means to a person is the same thing the
        // SocketException branch above means, so it says the same thing.
        Log.warn(
          LogSubsystem.metadata,
          'Wikipedia connection failed',
          error: error,
        );
        throw WikipediaException(
          'Could not reach Wikipedia. Check this computer is online.',
        );
      } on FormatException {
        throw WikipediaException('Wikipedia sent something unreadable.');
      }
    });
  }

  Future<Uint8List?> _getBytes(Uri url) {
    return _throttle(() async {
      try {
        final request = await _client.getUrl(url);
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

  static String? _metadataValue(Map<String, Object?> metadata, String field) {
    final entry = metadata[field];
    if (entry is! Map<String, Object?>) return null;
    return _string(entry['value']);
  }

  static String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Thumbnail URLs come back protocol-relative — `//upload.wikimedia.org/…` —
  /// which is meaningless outside a browser that has a page to inherit a
  /// scheme from.
  static String? _absoluteUrl(String? url) {
    if (url == null) return null;
    if (url.startsWith('//')) return 'https:$url';
    return url;
  }

  /// Turns a fragment of wiki HTML into something a text widget can show.
  ///
  /// Deliberately crude: this only ever sees search excerpts and Commons
  /// credit lines, both of which are a few words wrapped in a link or a span.
  /// A real HTML parser would be a dependency earned by nothing.
  static String? _plainText(String? html) {
    if (html == null) return null;
    final stripped = html
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return stripped.isEmpty ? null : stripped;
  }

  static bool _isUnknown(String value) {
    final lower = value.trim().toLowerCase();
    return lower == 'unknown artist' || lower == 'unknown' || lower.isEmpty;
  }
}
