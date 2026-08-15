/// The contract between the desktop server and the phone client.
///
/// Both sides import this file, so a route can never drift out of sync.
library;

/// Bumped when the wire format changes incompatibly.
///
/// 2 added quality profiles: a phone may ask for a smaller copy of a song and
/// the computer produces one. Additive in both directions — a phone that never
/// sends [kProfileQueryParam] gets the original file, exactly as before, and a
/// phone that does send it to a version 1 computer has the parameter ignored
/// and receives the original too. Neither needs [kMinCompatibleProtocol] moved.
///
/// 3 added artist profiles: a biography, a picture and the attribution both of
/// them carry. Additive again, and in the least demanding way there is — two
/// new routes and nothing changed on any existing one. An old phone never asks
/// for [ApiRoutes.artists] and syncs exactly as it always did; a new phone
/// asking an old computer gets a 404, treats it as "this library has no artist
/// details", and carries on with the music. Neither is a reason to make
/// anybody install anything, so [kMinCompatibleProtocol] stays where it is.
///
/// 4 added liked songs. Additive in both of the ways that matter. Downwards:
/// the computer's library payload gained a `liked` key, and a phone too old to
/// look for it reads the same library it always did. Upwards: the phone gained
/// one new route to send a like back on, and a computer too old to have it
/// answers 404 — which the phone treats as "this computer doesn't keep likes",
/// stores the like locally anyway, and carries on syncing music. That is the
/// deliberate degradation, and it is why the version does not have to move:
/// nothing an old peer does is *wrong*, it is only smaller. A sync that failed
/// because a heart could not be delivered would be an app that stopped
/// transferring music over a single bit, which is not a trade worth making.
///
/// [kMinCompatibleProtocol] therefore stays at 1, as it has through every bump
/// so far. It moves when an old peer genuinely cannot work, and an old peer
/// that simply keeps its likes on the phone is working.
/// 5 added grants: a computer now says, when it hands out a token, what that
/// token is allowed to do — stream, download, and until when. Additive in the
/// same deliberate way. Downwards: a computer too old to send one is read as
/// granting everything, which is precisely what it does, so nothing a person
/// already had is taken away by updating their phone. Upwards: a phone too old
/// to look for the grant ignores the extra key and behaves as it always has.
///
/// The enforcement that matters is the computer's, not the phone's. A grant
/// the phone respects is a courtesy — it stops the interface offering a button
/// that would fail — and it is written here first so that the day the desktop
/// starts refusing a download, the phone is already asking the question.
const int kProtocolVersion = 5;

/// The protocol from which a peer can be told about a like.
///
/// Named rather than written as a bare `4` at the two places that check it,
/// because those checks are the whole compatibility story for this feature and
/// a literal there would be unreadable the moment the version moves again.
const int kLikesProtocol = 4;

/// The protocol from which a computer states what a token may do.
///
/// Below it, silence means everything — see [LibraryGrant.fromJson], which is
/// the one place that default lives.
const int kGrantsProtocol = 5;

/// The key a grant travels under, in the pairing reply and in `/api/status`.
const String kGrantKey = 'grant';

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

/// What the phone currently calls itself.
///
/// A device name is captured at pairing and then never mentioned again, so
/// renaming a phone afterwards used to change nothing anyone could see — the
/// computer's list of paired devices kept the old name forever. Sending it on
/// every request costs a few bytes and makes the setting real.
///
/// Purely cosmetic: identity is the token, never this. An older computer
/// ignores the header and simply keeps showing the name from pairing.
const String kDeviceNameHeader = 'x-musicsync-device-name';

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

/// Which quality the phone is asking for, by [SyncProfile] id.
///
/// Absent means "whatever you have" — which is how a build from before quality
/// profiles existed asks, and it still gets the right answer.
const String kProfileQueryParam = 'profile';

/// Set by the phone when the bytes it is asking for are going to be *kept*.
///
/// The audio route serves both listening and keeping, and a library that
/// permits one and not the other has no way to tell them apart from the request
/// alone — the same range GET starts a stream and starts a download. So the
/// phone declares its intent.
///
/// Stating the obvious about what this is worth: a phone that lied would get
/// the bytes, and could keep them regardless. It is not a security boundary and
/// nothing here pretends otherwise — the token already grants read access to
/// the whole library over an unencrypted LAN. What it buys is that the two
/// *honest* cases stay distinguishable, so a stream-only library can refuse a
/// download the phone has already decided not to offer, and both ends agree on
/// what happened instead of one silently doing something the other forbade.
const String kDownloadIntentParam = 'download';

/// HTTP 403. The token is valid and the answer is still no — the library does
/// not permit this, or no longer permits anything. Deliberately not 401, which
/// the phone treats as "this pairing is dead" and would act on by unpairing.
const int kForbiddenStatus = 403;

/// Headers describing the bytes actually being sent, which are not necessarily
/// the bytes on the computer's disk.
///
/// The phone verifies against [kVariantHashHeader] rather than the track's own
/// hash: a converted file is a different file, and checking it against the
/// source would fail every single time. The rest let the phone describe its own
/// copy truthfully without decoding it.
abstract final class VariantHeaders {
  static const hash = 'x-variant-hash';
  static const profile = 'x-variant-profile';
  static const format = 'x-variant-format';
  static const size = 'x-variant-size';
  static const codec = 'x-variant-codec';
  static const bitrate = 'x-variant-bitrate';
  static const sampleRate = 'x-variant-sample-rate';
  static const channels = 'x-variant-channels';

  const VariantHeaders._();
}

/// Route builders. The server registers these paths and the client calls them.
abstract final class ApiRoutes {
  static const status = '/api/status';
  static const pair = '/api/pair';
  static const library = '/api/library';
  static const libraryVersion = '/api/library/version';

  /// Whether a Library Card's invite would still work, and what it's an
  /// invite *to* — read before anyone has agreed to anything.
  static String invite(String id) => '/api/invite/$id';

  /// The same invite, spent.
  static String inviteRedeem(String id) => '/api/invite/$id/redeem';

  static String track(String id) => '/api/tracks/$id';
  static String trackAudio(String id) => '/api/tracks/$id/audio';
  static String trackArtwork(String id) => '/api/tracks/$id/artwork';

  /// What the computer would send for this track at a given quality, and how
  /// big it is, without sending it.
  ///
  /// Asking first is what makes the transfer itself ordinary: the phone knows
  /// the size before the first byte, so progress is real rather than
  /// guessed, a resumed download knows when it is already complete, and a copy
  /// that is somehow already on disk is recognised without moving it again.
  /// Producing the file is the slow part, and this is where the waiting
  /// happens — which is also where the phone can say the computer is busy
  /// converting rather than appearing to have stalled.
  static String trackVariant(String id) => '/api/tracks/$id/variant';

  /// Says whether this phone likes a song, so the computer can record it.
  ///
  /// A POST rather than a PUT on the track: this does not replace the track,
  /// and the body is one flag plus the hash that identifies the audio. The
  /// hash is sent as well as the id because ids are the identity the computer
  /// throws away — a "Rebuild library" between the phone's last sync and this
  /// request leaves the id meaningless while the hash still finds the song.
  ///
  /// Answered with 404 by any computer built before protocol
  /// [kLikesProtocol], which is exactly what the phone needs to hear.
  static String trackLike(String id) => '/api/tracks/$id/like';

  /// Every artist the computer has details for: names, biographies, and the
  /// attribution that has to travel with both.
  ///
  /// One request for all of them rather than one per artist. A library has a
  /// few dozen artists with anything written about them and the whole payload
  /// is smaller than a second of audio, so a phone that syncs metadata takes
  /// the lot in one go and never asks again until the library version moves.
  static const artists = '/api/artists';

  /// The picture for one artist.
  ///
  /// [imageKey] is a hashed form of the artist key, not the artist's name.
  /// Names are the one identifier here that contains anything at all — "AC/DC"
  /// in a path is two segments, and a colon or a question mark is worse. The
  /// listing at [artists] hands the phone the key to use, so neither side has
  /// to agree on an escaping scheme.
  static String artistImage(String imageKey) => '/api/artists/$imageKey/image';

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
