import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/app_info.dart';
import 'package:music_sync/core/models/device.dart';
import 'package:music_sync/core/networking/protocol.dart';

void main() {
  group('isNewerRelease', () {
    test('one beta offers the next, which compareVersions cannot', () {
      // The reason this function exists. Every 1.2.0-beta.* is the same
      // version to compareVersions, so an update check built on that would
      // tell a beta tester they were current forever.
      expect(compareVersions('1.2.0-beta.6', '1.2.0-beta.5'), 0);
      expect(isNewerRelease('1.2.0-beta.6', '1.2.0-beta.5'), isTrue);
      expect(isNewerRelease('1.2.0-beta.5', '1.2.0-beta.6'), isFalse);
      expect(isNewerRelease('1.2.0-beta.5', '1.2.0-beta.5'), isFalse);
    });

    test('a point release on a beta is newer than the beta', () {
      expect(isNewerRelease('1.2.0-beta.5.1', '1.2.0-beta.5'), isTrue);
      expect(isNewerRelease('1.2.0-beta.5', '1.2.0-beta.5.1'), isFalse);
    });

    test('a finished release is newer than its own pre-releases', () {
      // The other half of the same bug: the people who tested 1.2.0 were the
      // only ones who would never be told it had shipped.
      expect(isNewerRelease('1.2.0', '1.2.0-beta.5'), isTrue);
      expect(isNewerRelease('1.2.0-beta.5', '1.2.0'), isFalse);
    });

    test('the numeric part still decides first', () {
      expect(isNewerRelease('1.3.0-beta.1', '1.2.0'), isTrue);
      expect(isNewerRelease('1.2.0', '1.3.0-beta.1'), isFalse);
      expect(isNewerRelease('2.0.0', '1.9.9-rc.9'), isTrue);
    });

    test('build metadata is not precedence', () {
      expect(isNewerRelease('1.2.0+9', '1.2.0+8'), isFalse);
      expect(isNewerRelease('1.2.0-beta.5+11', '1.2.0-beta.5+10'), isFalse);
      expect(isNewerRelease('1.2.0-beta.6+1', '1.2.0-beta.5+99'), isTrue);
    });

    test('a leading v is still ignored, so a tag compares against a build', () {
      expect(isNewerRelease('v1.2.0-beta.6', '1.2.0-beta.5'), isTrue);
      expect(isNewerRelease('v1.2.0-beta.5', '1.2.0-beta.5'), isFalse);
    });

    test('numeric identifiers rank below alphanumeric ones', () {
      // semver §11: 1.0.0-alpha < 1.0.0-alpha.1 < 1.0.0-beta < 1.0.0.
      expect(isNewerRelease('1.0.0-alpha.1', '1.0.0-alpha'), isTrue);
      expect(isNewerRelease('1.0.0-beta', '1.0.0-alpha.1'), isTrue);
      expect(isNewerRelease('1.0.0-alpha.beta', '1.0.0-alpha.1'), isTrue);
      expect(isNewerRelease('1.0.0', '1.0.0-beta'), isTrue);
    });

    test('junk compares rather than throwing', () {
      expect(() => isNewerRelease('', '1.0.0'), returnsNormally);
      expect(() => isNewerRelease('not-a-version', '1.0.0'), returnsNormally);
      expect(() => isNewerRelease('1.0.0', ''), returnsNormally);
      expect(isNewerRelease('', '0.0.0'), isFalse);
    });
  });

  group('compareVersions', () {
    test('orders by each numeric component', () {
      expect(compareVersions('1.0.0', '1.0.1'), lessThan(0));
      expect(compareVersions('1.2.0', '1.10.0'), lessThan(0));
      expect(compareVersions('2.0.0', '1.9.9'), greaterThan(0));
      expect(compareVersions('1.4.2', '1.4.2'), 0);
    });

    test('treats missing components as zero', () {
      expect(compareVersions('1.2', '1.2.0'), 0);
      expect(compareVersions('1', '1.0.0'), 0);
      expect(compareVersions('1.2', '1.2.1'), lessThan(0));
    });

    test('ignores a leading v, so a git tag compares against a build', () {
      expect(compareVersions('v1.3.0', '1.3.0'), 0);
      expect(compareVersions('V2.0.0', '1.9.0'), greaterThan(0));
    });

    test('compares the release part of a pre-release tag', () {
      expect(compareVersions('1.4.0-beta.2', '1.4.0'), 0);
      expect(compareVersions('1.4.0+7', '1.4.0'), 0);
      expect(compareVersions('1.5.0-rc1', '1.4.9'), greaterThan(0));
    });

    test('survives junk rather than throwing', () {
      // A release tag is whatever someone typed; this must never crash the app.
      expect(() => compareVersions('', '1.0.0'), returnsNormally);
      expect(() => compareVersions('not-a-version', '1.0.0'), returnsNormally);
      expect(compareVersions('', '0.0.0'), 0);
    });

    test('isNewerVersion is strict', () {
      expect(isNewerVersion('1.1.0', '1.0.0'), isTrue);
      expect(isNewerVersion('1.0.0', '1.0.0'), isFalse);
      expect(isNewerVersion('0.9.0', '1.0.0'), isFalse);
    });
  });

  group('checkCompatibility', () {
    test('matching builds work together', () {
      expect(
        checkCompatibility(
          peerProtocol: 3,
          peerMinProtocol: 3,
          ourProtocol: 3,
          ourMinProtocol: 3,
        ),
        Compatibility.ok,
      );
    });

    test('a newer peer that still accepts us is fine', () {
      // The usual case for a careful release: protocol moves, minimum doesn't.
      expect(
        checkCompatibility(
          peerProtocol: 4,
          peerMinProtocol: 1,
          ourProtocol: 2,
          ourMinProtocol: 1,
        ),
        Compatibility.ok,
      );
    });

    test('a peer demanding more than we speak means update this device', () {
      expect(
        checkCompatibility(
          peerProtocol: 5,
          peerMinProtocol: 5,
          ourProtocol: 3,
          ourMinProtocol: 1,
        ),
        Compatibility.updateThisDevice,
      );
    });

    test('a peer older than we accept means update the peer', () {
      expect(
        checkCompatibility(
          peerProtocol: 1,
          peerMinProtocol: 1,
          ourProtocol: 5,
          ourMinProtocol: 4,
        ),
        Compatibility.updatePeer,
      );
    });

    test(
      'when both are too old for each other, this device is named first',
      () {
        // Whoever is looking at the screen can act on their own device now;
        // telling them to go and update the other one first is worse advice.
        expect(
          checkCompatibility(
            peerProtocol: 1,
            peerMinProtocol: 9,
            ourProtocol: 2,
            ourMinProtocol: 9,
          ),
          Compatibility.updateThisDevice,
        );
      },
    );

    test('the shipping constants are self-consistent', () {
      // A build must always be able to talk to another copy of itself.
      expect(kMinCompatibleProtocol, lessThanOrEqualTo(kProtocolVersion));
      expect(
        checkCompatibility(
          peerProtocol: kProtocolVersion,
          peerMinProtocol: kMinCompatibleProtocol,
        ),
        Compatibility.ok,
      );
    });
  });

  group('ServerStatus', () {
    test('round-trips the compatibility fields', () {
      const status = ServerStatus(
        deviceId: 'pc-1',
        deviceName: 'Studio PC',
        libraryVersion: 12,
        trackCount: 340,
        protocolVersion: 3,
        minClientProtocol: 2,
        appVersion: '1.4.0',
      );

      final decoded = ServerStatus.fromJson(status.toJson());

      expect(decoded.protocolVersion, 3);
      expect(decoded.minClientProtocol, 2);
      expect(decoded.appVersion, '1.4.0');
      expect(decoded.deviceName, 'Studio PC');
    });

    test(
      'a desktop too old to advertise a minimum is assumed to serve all',
      () {
        // Forward compatibility: builds that predate the gate must not be read
        // as demanding protocol 0 or locking anyone out.
        final decoded = ServerStatus.fromJson({
          'deviceId': 'pc-1',
          'deviceName': 'Old PC',
          'libraryVersion': 1,
          'trackCount': 1,
          'protocol': 1,
        });

        expect(decoded.minClientProtocol, 1);
        expect(decoded.appVersion, '');
        expect(
          checkCompatibility(
            peerProtocol: decoded.protocolVersion,
            peerMinProtocol: decoded.minClientProtocol,
            ourProtocol: 1,
            ourMinProtocol: 1,
          ),
          Compatibility.ok,
        );
      },
    );
  });
}
