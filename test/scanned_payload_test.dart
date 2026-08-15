import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/models/invite.dart';

/// The one seam every capture source — a live camera frame, a chosen photo —
/// funnels through. If this stops telling a live pairing code from a shared
/// invite correctly, both ways of reading a QR break at once, silently.
void main() {
  group('ScannedPayload.tryDecode', () {
    test('a live pairing code decodes as ScannedPairing', () {
      const payload = PairingPayload(
        deviceId: 'pc-1',
        deviceName: "Sean's PC",
        host: '192.168.1.20',
        port: 45777,
        code: 'K7M2QX',
      );

      final scanned = ScannedPayload.tryDecode(payload.encode());

      expect(scanned, isA<ScannedPairing>());
      expect((scanned as ScannedPairing).payload.code, 'K7M2QX');
    });

    test('a shared invite decodes as ScannedInvite', () {
      const payload = InvitePayload(
        deviceId: 'pc-1',
        deviceName: "Sean's Library",
        host: '192.168.1.20',
        port: 45777,
        inviteId: 'inv_abc123',
      );

      final scanned = ScannedPayload.tryDecode(payload.encode());

      expect(scanned, isA<ScannedInvite>());
      expect((scanned as ScannedInvite).payload.inviteId, 'inv_abc123');
    });

    test(
      'carries an optional relay URL, omitted entirely when there is none',
      () {
        const withRelay = InvitePayload(
          deviceId: 'pc-1',
          deviceName: "Sean's Library",
          host: '192.168.1.20',
          port: 45777,
          inviteId: 'inv_abc123',
          relayUrl: 'https://random-words.trycloudflare.com',
        );
        const withoutRelay = InvitePayload(
          deviceId: 'pc-1',
          deviceName: "Sean's Library",
          host: '192.168.1.20',
          port: 45777,
          inviteId: 'inv_abc123',
        );

        expect(withRelay.encode(), contains('trycloudflare'));
        expect(withoutRelay.encode(), isNot(contains('"r"')));

        final decoded = InvitePayload.tryDecode(withRelay.encode());
        expect(decoded!.relayUrl, 'https://random-words.trycloudflare.com');
        expect(
          InvitePayload.tryDecode(withoutRelay.encode())!.relayUrl,
          isNull,
        );
      },
    );

    test('anything unrecognisable decodes as neither', () {
      expect(ScannedPayload.tryDecode('not json at all'), isNull);
      expect(ScannedPayload.tryDecode('{"hello":"world"}'), isNull);
    });

    test('a pairing payload and an invite payload never both match', () {
      // Each has a key the other's decoder requires and the wrong one lacks —
      // `c` for a pairing code, `i` for an invite id — so a QR can never be
      // read as both at once.
      const pairing = PairingPayload(
        deviceId: 'pc-1',
        deviceName: 'PC',
        host: 'h',
        port: 1,
        code: 'ABCDEF',
      );
      const invite = InvitePayload(
        deviceId: 'pc-1',
        deviceName: 'PC',
        host: 'h',
        port: 1,
        inviteId: 'inv_1',
      );

      expect(InvitePayload.tryDecode(pairing.encode()), isNull);
      expect(PairingPayload.tryDecode(invite.encode()), isNull);
    });
  });

  group('Invite', () {
    Invite makeInvite({
      DateTime? expiresAt,
      int? maxRedemptions,
      int redemptionCount = 0,
      bool revoked = false,
    }) => Invite(
      id: 'inv_1',
      shortCode: 'K7M2QX',
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
      maxRedemptions: maxRedemptions,
      redemptionCount: redemptionCount,
      revoked: revoked,
    );

    test('a fresh invite with no limits is redeemable', () {
      final invite = makeInvite();
      expect(invite.isRedeemable, isTrue);
      expect(invite.invalidReason, isNull);
    });

    test('revoked wins over everything else', () {
      final invite = makeInvite(revoked: true);
      expect(invite.isRedeemable, isFalse);
      expect(invite.invalidReason, 'revoked');
    });

    test('past its own expiry, regardless of redemption count', () {
      final invite = makeInvite(
        expiresAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      expect(invite.isRedeemable, isFalse);
      expect(invite.invalidReason, 'expired');
    });

    test('exhausted once redemptions meet the limit, not before', () {
      final atLimit = makeInvite(maxRedemptions: 3, redemptionCount: 3);
      final underLimit = makeInvite(maxRedemptions: 3, redemptionCount: 2);

      expect(atLimit.isRedeemable, isFalse);
      expect(atLimit.invalidReason, 'exhausted');
      expect(underLimit.isRedeemable, isTrue);
    });

    test('unlimited redemptions never exhaust', () {
      final invite = makeInvite(redemptionCount: 10000);
      expect(invite.isRedeemable, isTrue);
    });
  });
}
