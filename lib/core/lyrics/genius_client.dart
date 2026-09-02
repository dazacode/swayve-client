/// Talking to Genius, for exactly two things it can do: verify a song is
/// really the one playing, and fetch what people have annotated about it.
///
/// ## What Genius is not, here
///
/// `docs.genius.com` publishes `search`, `songs`, `artists` and
/// `referents`/`annotations`. There is no endpoint that returns lyric text
/// and never has been — Genius's own lyrics pages render the words
/// server-side into a page nobody is meant to scrape, and doing so anyway
/// would be exactly the ToS grey area `musicbrainz.dart`'s own doc comment
/// says this app avoids on principle. So this client never asks for lyrics
/// and never will; `lrclib_client.dart` is where the words come from.
///
/// ## The token
///
/// Genius requires a personal Client Access Token, free from
/// genius.com/api-clients, entered by the person using this feature and
/// never bundled with the app — see `SettingKeys.geniusApiToken`. A rejected
/// token is the single most likely real-world failure of this feature, so
/// [_getJson] gives 401/403 a distinctly worded exception rather than folding
/// it into the generic "could not answer" message every other status gets.
///
/// ## Shape
///
/// Follows `musicbrainz.dart` deliberately: an injectable [HttpClient] for
/// tests, a real one by default, a politeness throttle even though Genius
/// publishes no hard limit (a donated API is a donated API), and every
/// failure mode turned into a [GeniusException] with a short, calm message.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import 'genius_models.dart';

class GeniusException implements Exception {
  GeniusException(this.message);
  final String message;

  @override
  String toString() => 'GeniusException: $message';
}

class GeniusClient {
  GeniusClient({required String accessToken, HttpClient? client, Uri? base})
    : _accessToken = accessToken,
      _client = client ?? (HttpClient()..connectionTimeout = _timeout),
      _base = base ?? Uri.parse('https://api.genius.com/');

  /// Never logged and never placed in an exception message — see
  /// [_getJson]'s 401/403 branch, which names the *problem* and not the
  /// value that caused it.
  final String _accessToken;
  final HttpClient _client;
  final Uri _base;

  static const _timeout = Duration(seconds: 10);

  /// Genius publishes no hard rate limit, but it is still a donated service
  /// run by other people — the same courtesy `musicbrainz.dart` pays
  /// MusicBrainz, at a shorter gap because Genius asks for none specifically.
  static const _minimumGap = Duration(milliseconds: 300);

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

  // ----------------------------------------------------------------- search

  /// Candidate songs for [query], in whatever order Genius ranked them.
  ///
  /// Nothing here decides which is right — that is `genius_match.dart`'s job,
  /// scoring each hit against the track that is actually playing. An empty
  /// result is a normal answer, not a failure.
  Future<List<GeniusSongHit>> search(String query, {int limit = 5}) async {
    final json = await _getJson(
      _base.resolve('search').replace(queryParameters: {'q': query}),
    );

    final response = json['response'];
    if (response is! Map<String, Object?>) return const [];
    final hits = response['hits'];
    if (hits is! List) return const [];

    final results = <GeniusSongHit>[];
    for (final entry in hits) {
      if (entry is! Map<String, Object?>) continue;
      final result = entry['result'];
      if (result is! Map<String, Object?>) continue;
      final hit = _hitFromResult(result);
      if (hit != null) results.add(hit);
      if (results.length >= limit) break;
    }
    return results;
  }

  /// What people have annotated about song [songId].
  ///
  /// Community data: a missing author, a blank body, an unexpected shape for
  /// one entry in the list is treated as that one entry having less to say,
  /// never as a reason to fail the whole call — most of a page of real
  /// annotations is a far better answer than none.
  Future<List<GeniusReferent>> referents(
    String songId, {
    int limit = 20,
  }) async {
    final json = await _getJson(
      _base
          .resolve('referents')
          .replace(
            queryParameters: {
              'song_id': songId,
              // `dom` alongside `plain` — `plain` remains the primary text this app
              // shows and reads with the same tolerant parsing as before; `dom` is
              // asked for only so [_extractImageUrls] has something to walk for the
              // `<img>` tags a plain rendering drops on the floor.
              'text_format': 'plain,dom',
              'per_page': '$limit',
            },
          ),
    );

    final response = json['response'];
    if (response is! Map<String, Object?>) return const [];
    final referents = response['referents'];
    if (referents is! List) return const [];

    final results = <GeniusReferent>[];
    for (final entry in referents) {
      if (entry is! Map<String, Object?>) continue;
      final referent = _referentFromJson(entry);
      if (referent != null) results.add(referent);
    }
    return results;
  }

  // -------------------------------------------------------------- internals

  GeniusSongHit? _hitFromResult(Map<String, Object?> json) {
    final id = json['id'];
    final title = _string(json['title']);
    if (id == null || title == null) return null;

    final primaryArtist = json['primary_artist'];
    final artistName = primaryArtist is Map<String, Object?>
        ? _string(primaryArtist['name'])
        : null;

    return GeniusSongHit(
      id: '$id',
      title: title,
      primaryArtistName: artistName ?? '',
      url: _uri(json['url']),
    );
  }

  /// Returns null only when the fragment itself is unusable — no fragment
  /// text means there is nothing for `annotation_mapper.dart` to match
  /// against a lyric line, and an annotation with nowhere to attach is one
  /// this app cannot show.
  GeniusReferent? _referentFromJson(Map<String, Object?> json) {
    final fragment = _string(json['fragment']);
    if (fragment == null) return null;

    final annotations = <GeniusAnnotation>[];
    final raw = json['annotations'];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is! Map<String, Object?>) continue;
        final annotation = _annotationFromJson(entry);
        if (annotation != null) annotations.add(annotation);
      }
    }
    if (annotations.isEmpty) return null;

    return GeniusReferent(fragment: fragment, annotations: annotations);
  }

  /// The real `/referents` response nests plain text under
  /// `body.plain` and an author under `authors[0].name` — coded here from
  /// Genius's published documentation rather than verified against a live
  /// call (no token was available while writing this), so every read below
  /// tolerates the field being missing, differently shaped, or the whole
  /// entry being something else entirely. See the class doc for why that
  /// tolerance is the right default for community data even when the shape
  /// turns out to be exactly right.
  GeniusAnnotation? _annotationFromJson(Map<String, Object?> json) {
    final body = json['body'];
    final bodyPlain = body is Map<String, Object?>
        ? _string(body['plain'])
        : _string(body);
    if (bodyPlain == null) return null;

    String? authorName;
    final authors = json['authors'];
    if (authors is List && authors.isNotEmpty) {
      final first = authors.first;
      if (first is Map<String, Object?>) {
        authorName = _string(first['name']);
      }
    }

    // Plenty of annotations carry their picture as a bare link pasted into
    // the text itself rather than a real embed — a contributor writing
    // "before: https://pbs.twimg.com/media/..." rather than using Genius's
    // own image markdown. This is what turns that link into a picture in the
    // right place, rather than a wall of URL characters sitting where the
    // link used to be.
    final blocks = _blocksFromText(bodyPlain);
    final textImageCount = blocks.whereType<AnnotationImageBlock>().length;

    // A genuine `<img>` embed has no equivalent text at all in `body.plain`
    // for [_blocksFromText] to find — there is no marker left behind to say
    // where it belonged — so anything [_extractImageUrls] found in the `dom`
    // body that isn't already accounted for above is appended at the end
    // rather than guessed into a position. Rare in practice; most of what
    // shows up here already came from the text pass.
    final domRaw = body is Map<String, Object?> ? body['dom'] : null;
    final domImages = domRaw == null
        ? const <Uri>[]
        : _extractImageUrls(domRaw);
    if (domImages.isNotEmpty) {
      final seen = <String>{
        for (final block in blocks)
          if (block is AnnotationImageBlock) block.url.toString(),
      };
      for (final domImage in domImages) {
        if (seen.add(domImage.toString())) {
          blocks.add(AnnotationImageBlock(domImage));
        }
      }
    }

    // Traces exactly where a picture is expected to come from without ever
    // logging what anyone actually wrote — Genius's `dom` format was
    // requested but has never been checked against a live response (see the
    // class doc for `_annotationFromJson`), so `haveDom: false` here would
    // mean Genius silently ignored the second `text_format` and this whole
    // feature has only ever had the text-scanning pass to work with.
    Log.debug(
      LogSubsystem.network,
      'Genius annotation body parsed',
      data: {
        'plainLength': bodyPlain.length,
        'haveDom': domRaw != null,
        'domImagesFound': domImages.length,
        'textImagesFound': textImageCount,
        'totalBlocks': blocks.length,
      },
    );

    return GeniusAnnotation(
      bodyPlain: bodyPlain,
      blocks: blocks,
      votesTotal: (json['votes_total'] as num?)?.toInt() ?? 0,
      authorName: authorName,
      url: _uri(json['url']),
    );
  }

  static final RegExp _urlPattern = RegExp(r'https?://\S+');

  /// Domains Genius's own contributors paste images from often enough that
  /// this is worth naming outright, on top of the extension check below —
  /// most of these serve images through URLs that never end in `.jpg` at
  /// all (Twitter's own media links carry the format in a query string
  /// instead: `?format=jpg&name=...`).
  static const _imageHosts = {
    'pbs.twimg.com',
    'i.imgur.com',
    'imgur.com',
    'media.giphy.com',
    'i.redd.it',
    'images.genius.com',
    't2.genius.com',
  };

  static const _imageExtensions = [
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
  ];

  static bool _looksLikeImageUrl(Uri uri) {
    final host = uri.host.toLowerCase();
    if (_imageHosts.contains(host)) return true;

    final path = uri.path.toLowerCase();
    if (_imageExtensions.any(path.endsWith)) return true;

    final format = uri.queryParameters['format']?.toLowerCase();
    return format != null && _imageExtensions.contains('.$format');
  }

  /// Splits [text] into the order-preserving run of [AnnotationTextBlock]s
  /// and [AnnotationImageBlock]s [AnnotationEntry] actually draws.
  ///
  /// A link that isn't recognised as a picture (an ordinary "read more
  /// here" reference) is left exactly where it was, as part of whichever
  /// text block it sits inside — this only ever splits out what it is also
  /// handing back as an image.
  static List<AnnotationBlock> _blocksFromText(String text) {
    final blocks = <AnnotationBlock>[];
    var cursor = 0;

    void addText(String raw) {
      // Whitespace left over from trimming a line a picture used to share is
      // not a paragraph of its own.
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) blocks.add(AnnotationTextBlock(trimmed));
    }

    var candidateCount = 0;
    for (final match in _urlPattern.allMatches(text)) {
      candidateCount++;
      var raw = match.group(0)!;
      var end = match.end;
      // A URL a sentence ends with rarely legitimately ends in one of
      // these — they are punctuation the sentence added, not part of the
      // address, so they stay behind in the surrounding text.
      while (raw.isNotEmpty && '.,;:!?)]}"\''.contains(raw[raw.length - 1])) {
        raw = raw.substring(0, raw.length - 1);
        end--;
      }

      final uri = Uri.tryParse(raw);
      final recognized = uri != null && _looksLikeImageUrl(uri);
      // Logs the shape of the link, never the sentence around it — this is
      // the line that says exactly why a given link did or didn't turn into
      // a picture: an unrecognised host, no matching extension, and no
      // `format=` query parameter naming one either.
      Log.debug(
        LogSubsystem.network,
        'Annotation link checked for an embeddable image',
        data: {
          'host': uri?.host,
          'path': uri?.path,
          'format': uri?.queryParameters['format'],
          'recognizedAsImage': recognized,
        },
      );
      if (!recognized) continue;

      addText(text.substring(cursor, match.start));
      blocks.add(AnnotationImageBlock(uri));
      cursor = end;
    }
    addText(text.substring(cursor));

    if (candidateCount == 0) {
      Log.debug(
        LogSubsystem.network,
        'No links at all in this annotation\'s text',
      );
    }

    return blocks;
  }

  /// Walks a `dom`-format annotation body looking for `<img>` tags.
  ///
  /// Genius's `dom` format is a small, recursive JSON tree — each node is
  /// either a bare string (a run of text) or a map with a `tag`, optional
  /// `attributes`, and optional `children` of the same two shapes. There is
  /// no published schema for exactly which tags can nest inside which, so
  /// this walks everything rather than assuming images only ever sit at one
  /// depth — cheap, since a single annotation's body is never large.
  static List<Uri> _extractImageUrls(Object? node) {
    final urls = <Uri>[];

    void walk(Object? value) {
      if (value is Map<String, Object?>) {
        if (value['tag'] == 'img') {
          final attributes = value['attributes'];
          final src = attributes is Map<String, Object?>
              ? _uri(attributes['src'])
              : null;
          if (src != null) urls.add(src);
        }
        final children = value['children'];
        if (children is List) {
          for (final child in children) {
            walk(child);
          }
        }
      } else if (value is List) {
        for (final entry in value) {
          walk(entry);
        }
      }
      // A bare string is a text run — nothing for this walk to do with it.
    }

    walk(node);
    return urls;
  }

  Future<Map<String, Object?>> _getJson(Uri url) {
    return _throttle(() async {
      try {
        final request = await _client.getUrl(url);
        request.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/json')
          ..set(HttpHeaders.authorizationHeader, 'Bearer $_accessToken');

        final response = await request.close().timeout(_timeout);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_timeout);

        if (response.statusCode == 401 || response.statusCode == 403) {
          throw GeniusException(
            'Your Genius token was rejected — check it in Settings.',
          );
        }
        if (response.statusCode != 200) {
          Log.warn(
            LogSubsystem.metadata,
            'Genius answered with an unexpected status',
            data: {'status': response.statusCode},
          );
          throw GeniusException(
            'Genius could not answer that just now. Try again in a moment.',
          );
        }

        final decoded = jsonDecode(body);
        if (decoded is! Map<String, Object?>) {
          throw GeniusException('Unexpected answer from Genius.');
        }
        return decoded;
      } on TimeoutException {
        throw GeniusException('Genius took too long to answer.');
      } on SocketException {
        throw GeniusException(
          'Could not reach Genius. Check this device is online.',
        );
      } on HttpException catch (error) {
        Log.warn(
          LogSubsystem.metadata,
          'Genius connection failed',
          error: error,
        );
        throw GeniusException(
          'Could not reach Genius. Check this device is online.',
        );
      } on FormatException {
        throw GeniusException('Genius sent something unreadable.');
      }
    });
  }

  static String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Uri? _uri(Object? value) {
    final string = _string(value);
    return string == null ? null : Uri.tryParse(string);
  }
}
