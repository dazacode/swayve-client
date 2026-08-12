/// The contract between the desktop server and the phone client.
///
/// Both sides import this file, so a route can never drift out of sync.
library;

/// Bumped when the wire format changes incompatibly.
const int kProtocolVersion = 1;

/// The oldest peer this build will still talk to.
///
/// **This is the update lever.** Raising it in a release is what makes older
/// copies of the app stop working instead of failing in confusing ways: the
/// desktop refuses old phones with [kUpgradeRequiredStatus], and a phone that
/// sees a desktop demanding more than it can offer says so plainly rather than
/// retrying forever.
///
/// Raise it only when an older peer genuinely cannot work — it is a deliberate
/// break, and everyone on the old build has to go and install a new one before
/// they can sync again. Leaving it behind [kProtocolVersion] is the polite
/// default: new features negotiate, old copies keep working.
const int kMinCompatibleProtocol = 1;

/// Sent by the phone on every request so the desktop can turn away builds it
/// no longer supports.
const String kProtocolHeader = 'x-musicsync-protocol';

/// Sent alongside it, for diagnostics only — never for access decisions, since
/// a marketing version says nothing reliable about wire compatibility.
const String kClientVersionHeader = 'x-musicsync-version';

/// HTTP 426. The one status that means "your software is too old", which is
/// exactly the situation rather than a generic 400.
const int kUpgradeRequiredStatus = 426;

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

/// Whether two halves of the app can still work together, and if not, which
/// one the person actually has to go and update.
enum Compatibility {
  /// The two builds can talk.
  ok,

  /// This device is behind: the peer requires a newer protocol than we speak.
  updateThisDevice,

  /// The peer is behind: it speaks a protocol we no longer support.
  updatePeer;

  bool get isOk => this == Compatibility.ok;
}

/// Decides whether a peer advertising [peerProtocol] can be worked with.
///
/// [peerMinProtocol] is the oldest protocol *that peer* will accept. Both
/// directions are checked, because either half can be the stale one: a phone
/// that never got updated, or a desktop still running last year's build while
/// the phone updated through the App Store equivalent.
///
/// Deliberately pure and side-effect free — the whole point is that this rule
/// is identical on both sides of the wire and can be tested without a network.
Compatibility checkCompatibility({
  required int peerProtocol,
  required int peerMinProtocol,
  int ourProtocol = kProtocolVersion,
  int ourMinProtocol = kMinCompatibleProtocol,
}) {
  // The peer won't serve something as old as us.
  if (ourProtocol < peerMinProtocol) return Compatibility.updateThisDevice;

  // We won't serve something as old as the peer.
  if (peerProtocol < ourMinProtocol) return Compatibility.updatePeer;

  return Compatibility.ok;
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
