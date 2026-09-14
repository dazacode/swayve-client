import 'dart:convert';
import 'dart:math';

import '../../core/database/app_database.dart';
import '../../core/models/device.dart';
import '../../core/models/music_library.dart';
import '../../core/networking/protocol.dart';

/// A pairing code that is currently valid.
class PairingSession {
  PairingSession({required this.code, required this.expiresAt});

  final String code;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  Duration get remaining {
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

/// Issues short-lived pairing codes and exchanges them for long-lived device
/// tokens.
///
/// The code is what appears in the QR; it expires so a photo of an old QR can't
/// be used later. The token it produces is stored on both devices and is what
/// authenticates every subsequent request.
class PairingManager {
  PairingManager(this._db);

  final AppDatabase _db;
  final Random _random = Random.secure();

  PairingSession? _session;

  PairingSession? get session {
    final current = _session;
    if (current == null) return null;
    if (current.isExpired) {
      _session = null;
      return null;
    }
    return current;
  }

  /// Starts (or restarts) a pairing window.
  PairingSession begin() {
    final session = PairingSession(
      code: _randomCode(),
      expiresAt: DateTime.now().add(kPairingCodeTtl),
    );
    _session = session;
    return session;
  }

  void cancel() => _session = null;

  /// Exchanges a pairing code for a device token.
  ///
  /// Returns null when the code is wrong or has expired — the caller turns that
  /// into a 401 rather than leaking which of the two it was.
  /// Exchanges a valid code for a device token, on the terms in [grant].
  ///
  /// [grant] is the seam sharing will arrive through, and it is a parameter
  /// now rather than later so that the rest of the path is already built and
  /// exercised. Everything downstream of here — the pairing reply, the `403`
  /// on a refused download, the phone's own gating of its download buttons —
  /// reads whatever is stored, so narrowing access becomes a question of what
  /// this computer decides to hand out rather than a change to the protocol.
  ///
  /// It defaults to [LibraryGrant.full] because that is what this computer
  /// does today: a person pairing their own phone with their own machine is
  /// granting themselves everything, and there is no interface here yet for
  /// saying anything else.
  PairedDevice? redeem({
    required String code,
    required String deviceId,
    required String deviceName,
    LibraryGrant grant = LibraryGrant.full,
    String? platform,
  }) {
    final current = session;
    if (current == null) return null;
    if (!_constantTimeEquals(current.code, code.trim().toUpperCase())) {
      return null;
    }

    final device = PairedDevice(
      id: deviceId,
      name: deviceName,
      token: _randomToken(),
      pairedAt: DateTime.now(),
      lastSeen: DateTime.now(),
      grant: grant,
      platform: platform,
    );
    _db.upsertDevice(device);

    // A code is single-use: once redeemed the window closes.
    _session = null;
    return device;
  }

  PairedDevice? deviceForToken(String token) => _db.deviceByToken(token);

  List<PairedDevice> pairedDevices() => _db.devices();

  void forget(String deviceId) => _db.deleteDevice(deviceId);

  /// Records that a device was just heard from, and adopts a new name if it
  /// has been renamed since pairing.
  void touch(PairedDevice device, {String? name}) {
    final renamed = name?.trim();
    _db.upsertDevice(
      device.copyWith(
        lastSeen: DateTime.now(),
        name: renamed == null || renamed.isEmpty ? null : renamed,
      ),
    );
  }

  /// Six characters from an alphabet without look-alikes (no O/0, I/1).
  String _randomCode() {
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

  /// Comparison that doesn't leak how much of the code matched.
  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
