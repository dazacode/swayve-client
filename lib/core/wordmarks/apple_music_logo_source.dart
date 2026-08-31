/// Apple Music's editorial wordmark, asked for by artist name.
///
/// Apple's editors commission a brand mark for a good many artists and
/// publish it as `editorialArtwork.musicContentColorLogoTrimmed` — a trimmed,
/// transparent logo, with the background colour it was drawn to sit on. It is
/// the best-looking wordmark source this app has found, and unlike every
/// other one it is keyed by **name**, so asking it costs no MusicBrainz hop.
///
/// ## Why this is here rather than in a plugin
///
/// A plugin may only speak through the SDK's HTTP transport, and this needs a
/// token lifecycle of its own — see below. A package that carried its own
/// transport would sit outside the permission model the plugin system exists
/// to enforce, so this lives host-side, next to the wordmark code that
/// already reaches TheAudioDB and MusicBrainz directly.
///
/// ## The token
///
/// The Apple Music API needs a bearer token. The documented way to get one is
/// a developer token: a JWT signed with a MusicKit private key, which needs a
/// paid Apple Developer Program membership and expires every six months. That
/// is not a thing to ask somebody to set up so a header can look nicer.
///
/// What this does instead is what Apple's own web player does: read the token
/// the web player ships with. `music.apple.com` serves a JavaScript bundle
/// with a short-lived JWT in it, issued to `AMPWebPlay`, and the same requests
/// this makes are the ones a browser makes loading an artist page. Nothing is
/// impersonated, no account is involved, and no user data is sent — the only
/// thing leaving this device is an artist's name.
///
/// It is still a scrape, and it is worth being plain that this is the one
/// place in this file's neighbourhood that reads something Apple did not
/// publish as an interface. The bundle name changes with every deploy, so the
/// token is discovered rather than pinned, cached for the process, and
/// re-discovered when the API rejects it.
///
/// ## Coverage
///
/// Roughly a third of the artists sampled while this was written had a mark
/// here: the pop and major-label catalogue does, a good deal of rock does
/// not. That is why this is a *first* source and not a replacement — see
/// `ArtistWordmarks`, which falls through to TheAudioDB, whose coverage is
/// close to complementary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';
import 'artist_logo_source.dart';

class AppleMusicLogoSource implements NamedArtistLogoSource {
  AppleMusicLogoSource({
    HttpClient? client,
    String storefront = 'us',
    Uri? webPlayerHome,
    Uri? searchBase,
    Uri? catalogBase,
  }) : _client = client ?? (HttpClient()..connectionTimeout = _timeout),
       _storefront = _normalizeStorefront(storefront),
       _webPlayerHome =
           webPlayerHome ?? Uri.parse('https://music.apple.com/us/new'),
       _searchBase =
           searchBase ?? Uri.parse('https://amp-api-edge.music.apple.com'),
       _catalogBase =
           catalogBase ?? Uri.parse('https://amp-api.music.apple.com');

  final HttpClient _client;
  final String _storefront;
  final Uri _webPlayerHome;
  final Uri _searchBase;
  final Uri _catalogBase;

  static const _timeout = Duration(seconds: 10);

  /// A JS bundle is a few megabytes and is read once per process. Anything
  /// past this is not the file being looked for.
  static const _maximumBundleBytes = 16 * 1024 * 1024;

  /// The width asked of Apple's image templates.
  ///
  /// Apple serves these through a `{w}x{h}{c}.{f}` template rather than at a
  /// fixed size. A wordmark is drawn wide and short, so the height is left
  /// generous and the aspect is preserved by asking for a square box: the
  /// service fits the mark inside it rather than stretching to fill.
  static const _requestedEdge = 1000;

  static String get _userAgent =>
      'Swayve/$kAppVersion ( https://github.com/$kReleaseRepo )';

  /// The web player's own bearer token, once found.
  String? _token;

  /// One discovery in flight at a time, so a burst of artist pages opening at
  /// once does not each fetch the same multi-megabyte bundle.
  Future<String?>? _discovering;

  @override
  String get sourceId => 'apple_music';

  @override
  void close() => _client.close(force: true);

  @override
  Future<ArtistLogoAsset?> logoFor({required String name}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;

    try {
      var token = await _bearerToken();
      if (token == null) return null;

      var search = await _get(_searchUrl(trimmed), headers: _apiHeaders(token));
      if (_rejected(search.status)) {
        // The cached token has stopped working — a deploy rotated it. Throw
        // it away and discover once more before giving up, so a rotation
        // costs one wasted request rather than every wordmark until restart.
        _token = null;
        token = await _bearerToken();
        if (token == null) return null;
        search = await _get(_searchUrl(trimmed), headers: _apiHeaders(token));
      }

      final artistId = _artistIdFrom(search.body);
      if (artistId == null) return null;

      final artist = await _get(
        _artistUrl(artistId),
        headers: _apiHeaders(token),
      );
      return _logoFrom(artist.body);
    } on TimeoutException {
      return null;
    } on SocketException {
      return null;
    } on HttpException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Whether [status] means Apple refused the token rather than the request.
  ///
  /// The one failure worth reacting to: everything else this class meets is
  /// answered the same way, with no wordmark and no fuss.
  static bool _rejected(int status) => status == 401 || status == 403;

  Future<String?> _bearerToken() {
    final cached = _token;
    if (cached != null) return Future.value(cached);

    final running = _discovering;
    if (running != null) return running;

    final run = _discoverToken().whenComplete(() => _discovering = null);
    _discovering = run;
    return run;
  }

  /// Finds the web player's bearer token in its JavaScript bundle.
  Future<String?> _discoverToken() async {
    final home = (await _get(_webPlayerHome, headers: const {})).body;
    if (home == null) return null;

    // The bundle is named with a content hash that changes on every deploy,
    // so it is read out of the page rather than pinned. `index~<hash>.js` is
    // the modern entry point; the `-legacy` sibling beside it is for browsers
    // this is not pretending to be, and carries the same token if it comes to
    // it.
    final match = RegExp(
      r'/assets/(?:index~|index-)[A-Za-z0-9~._-]+\.js',
    ).firstMatch(home);
    if (match == null) return null;

    final bundle = (await _get(
      _webPlayerHome.resolve(match.group(0)!),
      headers: const {},
      maximumBytes: _maximumBundleBytes,
    )).body;
    if (bundle == null) return null;

    // Several JWTs ship in the bundle, issued to different Apple services.
    // The one the music API accepts is the web player's own, which says so in
    // its payload — picking by issuer rather than by "the first one that
    // looks like a JWT" is what keeps this from silently sending the wrong
    // service's token.
    for (final token in RegExp(
      r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+',
    ).allMatches(bundle).map((m) => m.group(0)!).toSet()) {
      if (_issuerOf(token) != 'AMPWebPlay') continue;
      _token = token;
      return token;
    }
    return null;
  }

  /// The `iss` claim of [token], or null when it cannot be read.
  String? _issuerOf(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final payload = parts[1];
      final normalized = base64Url.normalize(payload);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is! Map<String, Object?>) return null;
      final issuer = decoded['iss'];
      return issuer is String ? issuer : null;
    } catch (_) {
      // A base64 run that is not actually a JWT payload. Not this token.
      return null;
    }
  }

  /// Where to ask which artist [name] is.
  Uri _searchUrl(String name) => _searchBase.replace(
    path: '/v1/catalog/$_storefront/search',
    queryParameters: {
      'term': name,
      'types': 'artists',
      'limit': '1',
      'l': 'en-US',
      'platform': 'web',
    },
  );

  /// Where to ask what Apple's editors made for [artistId].
  Uri _artistUrl(String artistId) => _catalogBase.replace(
    path: '/v1/catalog/$_storefront/artists/$artistId',
    queryParameters: {
      'extend': 'editorialArtwork,keyColor',
      'l': 'en-US',
      'platform': 'web',
    },
  );

  /// The Apple artist id in a search response, or null when nothing matched.
  String? _artistIdFrom(String? body) {
    if (body == null) return null;
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, Object?>) return null;
    final results = decoded['results'];
    if (results is! Map<String, Object?>) return null;
    final artists = results['artists'];
    if (artists is! Map<String, Object?>) return null;
    final data = artists['data'];
    if (data is! List || data.isEmpty) return null;
    final first = data.first;
    if (first is! Map<String, Object?>) return null;
    final id = first['id'];
    return id is String && id.trim().isNotEmpty ? id.trim() : null;
  }

  /// The editorial wordmark in an artist response, or null when there is none.
  ArtistLogoAsset? _logoFrom(String? body) {
    if (body == null) return null;
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, Object?>) return null;
    final data = decoded['data'];
    if (data is! List || data.isEmpty) return null;
    final first = data.first;
    if (first is! Map<String, Object?>) return null;
    final attributes = first['attributes'];
    if (attributes is! Map<String, Object?>) return null;
    final editorial = attributes['editorialArtwork'];
    if (editorial is! Map<String, Object?>) return null;

    // One key, not a ladder of them. The others Apple publishes here are
    // photographs and banners — `subscriptionHero`, `bannerUber`,
    // `storeFlowcase` — and none of them is a wordmark. Falling back to one
    // would put a picture of the artist where their name in lettering should
    // be, which is worse than the plain type this feature replaces.
    final logo = editorial['musicContentColorLogoTrimmed'];
    if (logo is! Map<String, Object?>) return null;

    final template = logo['url'];
    if (template is! String || template.trim().isEmpty) return null;
    final resolved = _resolveTemplate(template.trim());
    if (resolved == null) return null;

    final background = logo['bgColor'];
    return ArtistLogoAsset(
      url: resolved,
      backgroundColor: background is String && _isHexColour(background)
          ? background.toLowerCase()
          : null,
    );
  }

  /// Turns Apple's `{w}x{h}{c}.{f}` image template into a real address.
  ///
  /// Parsed and rebuilt rather than string-substituted so a template that is
  /// not the expected shape yields null instead of a URL with braces still in
  /// it, and only http(s) survives — everything downstream is going to fetch
  /// whatever comes back.
  Uri? _resolveTemplate(String template) {
    final filled = template
        .replaceAll('{w}', '$_requestedEdge')
        .replaceAll('{h}', '$_requestedEdge')
        // `c` is Apple's crop code. An empty value means "fit", which is what
        // a wide, short mark needs — cropping one to a square cuts the name
        // in half.
        .replaceAll('{c}', '')
        .replaceAll('{f}', 'png');
    if (filled.contains('{') || filled.contains('}')) return null;

    final uri = Uri.tryParse(filled);
    if (uri == null || !uri.hasScheme) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    return uri;
  }

  Map<String, String> _apiHeaders(String token) => {
    HttpHeaders.authorizationHeader: 'Bearer $token',
    // Apple's API is CORS-guarded for browsers and simply expects the web
    // player's origin to be declared. Saying which page these requests belong
    // to is more honest than omitting it.
    'Origin': 'https://music.apple.com',
    HttpHeaders.acceptHeader: 'application/json',
  };

  /// Fetches [url] as text, alongside the status that came with it.
  ///
  /// The status is carried rather than folded into the body because exactly
  /// one failure is worth reacting to — a rejected token, worth re-discovering
  /// once — and every other one earns the same silence. An earlier version
  /// encoded that single case as a magic body string, which worked and read as
  /// though a body could be a status. A status of 0 means the request never
  /// completed at all.
  Future<({int status, String? body})> _get(
    Uri url, {
    required Map<String, String> headers,
    int maximumBytes = 4 * 1024 * 1024,
  }) async {
    try {
      final request = await _client.getUrl(url);
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      request.followRedirects = true;
      request.maxRedirects = 5;

      final response = await request.close().timeout(_timeout);
      final status = response.statusCode;
      if (status != 200) {
        await response.drain<void>();
        return (status: status, body: null);
      }

      final buffer = StringBuffer();
      var length = 0;
      await for (final chunk in response.transform(utf8.decoder)) {
        length += chunk.length;
        if (length > maximumBytes) {
          await response.drain<void>();
          return (status: status, body: null);
        }
        buffer.write(chunk);
      }
      return (status: status, body: buffer.toString());
    } on TimeoutException {
      return (status: 0, body: null);
    } on SocketException {
      return (status: 0, body: null);
    } on HttpException {
      return (status: 0, body: null);
    }
  }
}

bool _isHexColour(String value) =>
    RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(value.trim());

String _normalizeStorefront(String value) {
  final candidate = value.trim().toLowerCase();
  return RegExp(r'^[a-z]{2}$').hasMatch(candidate) ? candidate : 'us';
}
