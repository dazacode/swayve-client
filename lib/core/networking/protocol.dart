/// The contract between the desktop server and the phone client.
///
/// Both sides import this file, so a route can never drift out of sync.
library;

/// Bumped when the wire format changes incompatibly.
const int kProtocolVersion = 1;

/// Default TCP port for the library server.
const int kDefaultServerPort = 45777;

/// How many consecutive ports to try when the preferred one is already taken.
const int kPortSearchSpan = 14;

/// UDP port used for "is there a music library on this network?" broadcasts.
const int kDiscoveryPort = 45778;

/// Magic prefix so we ignore unrelated broadcast traffic.
const String kDiscoveryProbe = 'MUSICSYNC-DISCOVER/1';
const String kDiscoveryReply = 'MUSICSYNC-HERE/1';

/// How long a pairing code stays valid.
const Duration kPairingCodeTtl = Duration(minutes: 5);

/// Header carrying the device token.
const String kAuthHeader = 'authorization';

/// Query parameter accepted as an alternative to the header, so plain URLs
/// (artwork, audio streaming) work without custom header plumbing.
const String kTokenQueryParam = 'token';

/// Route builders. The server registers these paths and the client calls them.
abstract final class ApiRoutes {
  static const status = '/api/status';
  static const pair = '/api/pair';
  static const library = '/api/library';
  static const libraryVersion = '/api/library/version';

  static String track(String id) => '/api/tracks/$id';
  static String trackAudio(String id) => '/api/tracks/$id/audio';
  static String trackArtwork(String id) => '/api/tracks/$id/artwork';

  const ApiRoutes._();
}

/// Builds a full URL for a route on a given server.
Uri apiUri(Uri base, String path, {String? token, Map<String, String>? query}) {
  return base.replace(
    path: path,
    queryParameters: {
      ...?query,
      kTokenQueryParam: ?token,
    },
  );
}
