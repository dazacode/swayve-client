import 'dart:convert';
import 'dart:math';

import '../../core/database/app_database.dart';
import '../../core/models/device.dart';
import '../../core/models/invite.dart';
import '../../core/models/music_library.dart';

/// Issues, resolves and revokes the invites a Library Card's QR points at.
///
/// The persisted sibling of `PairingManager`: that one keeps a single,
/// in-memory, five-minute code for the live "Pair phone" QR; this one keeps
/// as many invites as a person creates, each with its own lifetime, each
/// individually revocable, surviving the app restarting. Both end at the same
/// place — a [PairedDevice] written by [AppDatabase.upsertDevice] — so
/// redeeming either is the same fact from the rest of the app's point of
/// view, just arrived at on different terms. Deliberately not merged into
/// `PairingManager` itself: that class is small, already shipped, and its one
/// in-memory session has no business becoming a database table just to save
/// writing a sibling class.
class InviteManager {
  InviteManager(this._db);

  final AppDatabase _db;
  final Random _random = Random.secure();

  /// A fresh, redeemable invite.
  Invite create({
    String? label,
    LibraryGrant grant = LibraryGrant.full,
    DateTime? expiresAt,
    int? maxRedemptions,
  }) {
    final invite = Invite(
      id: _randomId(),
      shortCode: _randomShortCode(),
      label: label,
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
      maxRedemptions: maxRedemptions,
      grant: grant,
    );
    _db.insertInvite(invite);
    return invite;
  }

  List<Invite> list() => _db.invites();

  /// What a phone is allowed to know before anyone has agreed to anything:
  /// whether the invite would still work. The caller — the server route —
  /// fills in the library's name and size from the library itself; this only
  /// judges the invite.
  Invite? preview(String id) => _db.inviteById(id);

  /// Exchanges an invite id for a device token, once a person has seen the
  /// preview and chosen to connect.
  ///
  /// Returns null when the invite is gone, revoked, expired or exhausted —
  /// the caller turns that into the same shape of refusal `PairingManager`
  /// already returns for a bad pairing code.
  PairedDevice? redeem(
    String id, {
    required String deviceId,
    required String deviceName,
    String? platform,
  }) {
    final invite = _db.inviteById(id);
    if (invite == null || !invite.isRedeemable) return null;
    return _finish(
      invite,
      deviceId: deviceId,
      deviceName: deviceName,
      platform: platform,
    );
  }

  /// The "Enter Code" path: the same exchange, keyed by the short code a
  /// person actually types rather than the id a QR carries.
  ///
  /// Looked up the same way [AppDatabase.deviceByToken] already looks up a
  /// bearer token — a plain indexed match, not a constant-time compare.
  /// `PairingManager`'s single in-memory code compares itself byte-for-byte
  /// against the one value it holds because that is cheap and exact; doing
  /// the equivalent against every row in a growing table is neither, and
  /// nothing else that looks a code or token up in this database does it
  /// either.
  PairedDevice? redeemByShortCode(
    String shortCode, {
    required String deviceId,
    required String deviceName,
    String? platform,
  }) {
    final invite = _db.inviteByShortCode(shortCode.trim().toUpperCase());
    if (invite == null || !invite.isRedeemable) return null;
    return _finish(
      invite,
      deviceId: deviceId,
      deviceName: deviceName,
      platform: platform,
    );
  }

  void revoke(String id) => _db.revokeInvite(id);

  PairedDevice _finish(
    Invite invite, {
    required String deviceId,
    required String deviceName,
    String? platform,
  }) {
    // `kind` is left at its default here, exactly as `PairingManager.redeem`
    // leaves it: this row is the desktop's own record of a phone that
    // connected, and nothing on this side reads what kind of *library* that
    // phone thinks it's looking at. That classification belongs to the
    // phone's own copy of a `PairedDevice` — see `MobileController._pair`,
    // which is what Explore actually reads.
    final device = PairedDevice(
      id: deviceId,
      name: deviceName,
      token: _randomToken(),
      pairedAt: DateTime.now(),
      lastSeen: DateTime.now(),
      grant: invite.grant,
      platform: platform,
    );
    _db.upsertDevice(device);
    _db.markInviteRedeemed(invite.id);
    return device;
  }

  String _randomId() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Six characters from an alphabet without look-alikes (no O/0, I/1) — the
  /// same one `PairingManager` draws pairing codes from, so "Enter Code"
  /// never has to explain two different sets of characters somebody might be
  /// looking at.
  String _randomShortCode() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    return List.generate(
      6,
      (_) => alphabet[_random.nextInt(alphabet.length)],
    ).join();
  }

  String _randomToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
