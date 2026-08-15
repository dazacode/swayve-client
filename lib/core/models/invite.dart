import 'dart:convert';

import 'device.dart';
import 'music_library.dart';

/// A persisted, revocable way into a library — the credential half of a
/// Library Card.
///
/// Distinct from the pairing session a live "Pair phone" QR uses
/// ([PairingSession] in `pairing_manager.dart`, which stays exactly as it
/// is): that one is in-memory, five minutes, single-use, and exists to move a
/// code from one screen to a camera in the same room. An [Invite] is made to
/// leave the room — saved, sent, posted — so it has to survive the app
/// closing and has to be revocable on its own, without touching anyone else's
/// access to the same library.
///
/// [id] is the QR's actual credential: an opaque, unguessable identifier —
/// never a password, never the library's bearer token. Knowing it lets a
/// phone ask "is this still good, and what would it get me" ([invalidReason])
/// before anything is granted; granting still requires a person to read the
/// answer and choose to connect.
class Invite {
  const Invite({
    required this.id,
    required this.shortCode,
    this.label,
    required this.createdAt,
    this.expiresAt,
    this.maxRedemptions,
    this.redemptionCount = 0,
    this.revoked = false,
    this.grant = LibraryGrant.full,
  });

  /// The QR's credential. Roughly 128 bits of randomness — long enough that
  /// holding it is the whole proof, the same trust model as a bearer token,
  /// just sized for something that travels as a picture rather than typing.
  final String id;

  /// Six characters from the same no-lookalike alphabet a pairing code uses.
  /// The only thing "Enter Code" ever sees — [id] is never typed by a person.
  final String shortCode;

  /// What the owner called this invite, for their own list of active ones.
  /// Null for the sole invite a Library Card currently points at.
  final String? label;

  final DateTime createdAt;

  /// When this invite itself stops being redeemable. Null means it stays
  /// good until revoked — distinct from [LibraryGrant.expiresAt], which is
  /// how long the *access it grants* lasts once redeemed. A card can be
  /// good for a week and hand out permanent access, or vice versa.
  final DateTime? expiresAt;

  /// How many times this invite may be redeemed. Null means unlimited — a
  /// card posted somewhere public is meant to work for everyone who finds
  /// it, the same shape as a Discord invite link.
  final int? maxRedemptions;

  final int redemptionCount;

  final bool revoked;

  /// What redeeming this invite hands out.
  final LibraryGrant grant;

  bool get isExpired {
    final ends = expiresAt;
    return ends != null && !DateTime.now().isBefore(ends);
  }

  bool get isExhausted {
    final max = maxRedemptions;
    return max != null && redemptionCount >= max;
  }

  bool get isRedeemable => !revoked && !isExpired && !isExhausted;

  /// Why this invite would refuse a redemption right now, or null when it
  /// wouldn't. What the preview route and the phone's "Shared with you"
  /// screen both read.
  String? get invalidReason {
    if (revoked) return 'revoked';
    if (isExpired) return 'expired';
    if (isExhausted) return 'exhausted';
    return null;
  }

  Invite copyWith({int? redemptionCount, bool? revoked}) => Invite(
    id: id,
    shortCode: shortCode,
    label: label,
    createdAt: createdAt,
    expiresAt: expiresAt,
    maxRedemptions: maxRedemptions,
    redemptionCount: redemptionCount ?? this.redemptionCount,
    revoked: revoked ?? this.revoked,
    grant: grant,
  );
}

/// What a phone learns before it is allowed to ask "Connect" — the reply to
/// `GET /api/invite/<id>`.
///
/// Deliberately holds nothing but what "Shared with you" needs to say: a
/// name and a size. No track list, no address beyond what the phone already
/// has from the QR itself, nothing a person didn't already choose to share
/// by making the invite.
class InvitePreview {
  const InvitePreview({
    required this.name,
    required this.trackCount,
    required this.albumCount,
    required this.valid,
    this.reason,
  });

  final String name;
  final int trackCount;
  final int albumCount;

  /// Whether Connect would succeed right now.
  final bool valid;

  /// Set when [valid] is false: `revoked`, `expired`, or `exhausted` — see
  /// [Invite.invalidReason], which is where this comes from.
  final String? reason;

  Map<String, Object?> toJson() => {
    'name': name,
    'trackCount': trackCount,
    'albumCount': albumCount,
    'valid': valid,
    if (reason != null) 'reason': reason,
  };

  static InvitePreview fromJson(Map<String, Object?> json) => InvitePreview(
    name: (json['name'] as String?) ?? 'Library',
    trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
    albumCount: (json['albumCount'] as num?)?.toInt() ?? 0,
    valid: json['valid'] == true,
    reason: json['reason'] as String?,
  );
}

/// Everything a phone needs to preview and redeem a shared invite, encoded
/// into a Library Card's QR.
///
/// The sibling of [PairingPayload] for the other kind of QR. Kept as a
/// separate class rather than a variant of that one because the two really
/// are different objects: a [PairingPayload] carries a short-lived code that
/// is spent the instant it is read, and this carries a durable identifier
/// that a phone resolves, shows to a person, and only then may spend.
///
/// Carries no secret beyond [inviteId] itself — see the class doc on
/// [Invite] for why that is enough, and why it is still not the same as
/// granting access: redeeming is a second, explicit step ([InviteManager]),
/// gated on a person reading an [InvitePreview] and choosing Connect.
class InvitePayload {
  const InvitePayload({
    required this.deviceId,
    required this.deviceName,
    required this.host,
    required this.port,
    required this.inviteId,
    this.relayUrl,
  });

  static const version = 1;

  final String deviceId;
  final String deviceName;

  /// Where to try first — the library's LAN address, exactly as
  /// [PairingPayload.host]/[PairingPayload.port] work today.
  final String host;
  final int port;

  final String inviteId;

  /// The off-LAN relay's public base URL, when the owner has one running.
  /// Omitted from the encoded JSON entirely when there isn't one — not sent
  /// as null — so a LAN-only card stays exactly as small as it always was.
  final String? relayUrl;

  String encode() => jsonEncode({
    'v': version,
    'id': deviceId,
    'n': deviceName,
    'h': host,
    'p': port,
    'i': inviteId,
    if (relayUrl != null) 'r': relayUrl,
  });

  /// Parses a scanned or imported payload. Returns null when it isn't ours —
  /// including when it is a [PairingPayload]'s JSON instead, which has no
  /// `i` key.
  static InvitePayload? tryDecode(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return null;
      if (json['v'] != version) return null;
      final inviteId = json['i'];
      if (inviteId is! String || inviteId.isEmpty) return null;
      return InvitePayload(
        deviceId: json['id']! as String,
        deviceName: (json['n'] as String?) ?? 'Library',
        host: json['h']! as String,
        port: (json['p'] as num).toInt(),
        inviteId: inviteId,
        relayUrl: json['r'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// What a decoded QR turned out to be.
///
/// The one seam every capture source funnels through — a live camera frame,
/// a photo picked from the gallery, someday a pasted string — so there is
/// exactly one place that knows how to tell a live "Pair phone" code from a
/// shared Library Card, rather than one for each way a QR reaches the phone.
sealed class ScannedPayload {
  const ScannedPayload();

  static ScannedPayload? tryDecode(String raw) {
    final pairing = PairingPayload.tryDecode(raw);
    if (pairing != null) return ScannedPairing(pairing);
    final invite = InvitePayload.tryDecode(raw);
    if (invite != null) return ScannedInvite(invite);
    return null;
  }
}

/// A live pairing code — connects immediately, exactly as it always has.
class ScannedPairing extends ScannedPayload {
  const ScannedPairing(this.payload);
  final PairingPayload payload;
}

/// A shared invite — routes to "Shared with you" rather than connecting on
/// the spot, because nobody chose to be in the room for this one.
class ScannedInvite extends ScannedPayload {
  const ScannedInvite(this.payload);
  final InvitePayload payload;
}
