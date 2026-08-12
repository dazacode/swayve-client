import 'dart:convert';

/// A computer the phone has paired with (or a phone the desktop has approved).
class PairedDevice {
  const PairedDevice({
    required this.id,
    required this.name,
    required this.token,
    required this.pairedAt,
    this.host,
    this.port,
    this.lastSeen,
  });

  /// Stable identifier generated once per install.
  final String id;
  final String name;

  /// Long-lived bearer token used for every authenticated request.
  final String token;

  /// Last known address. Re-discovered over UDP when it changes.
  final String? host;
  final int? port;

  final DateTime pairedAt;
  final DateTime? lastSeen;

  Uri baseUri({String? overrideHost, int? overridePort}) {
    return Uri(
      scheme: 'http',
      host: overrideHost ?? host ?? '127.0.0.1',
      port: overridePort ?? port ?? 45777,
    );
  }

  PairedDevice copyWith({
    String? name,
    String? token,
    String? host,
    int? port,
    DateTime? lastSeen,
  }) {
    return PairedDevice(
      id: id,
      name: name ?? this.name,
      token: token ?? this.token,
      host: host ?? this.host,
      port: port ?? this.port,
      pairedAt: pairedAt,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}

/// Everything the phone needs to reach a computer, encoded into the QR code.
///
/// Kept deliberately small so the QR stays easy to scan across a room.
class PairingPayload {
  const PairingPayload({
    required this.deviceId,
    required this.deviceName,
    required this.host,
    required this.port,
    required this.code,
  });

  static const version = 1;

  final String deviceId;
  final String deviceName;
  final String host;
  final int port;

  /// Short-lived pairing code. Exchanged once for a long-lived device token.
  final String code;

  String encode() => jsonEncode({
        'v': version,
        'id': deviceId,
        'n': deviceName,
        'h': host,
        'p': port,
        'c': code,
      });

  /// Parses a scanned QR payload. Returns null when the code isn't ours.
  static PairingPayload? tryDecode(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return null;
      if (json['v'] != version) return null;
      return PairingPayload(
        deviceId: json['id']! as String,
        deviceName: (json['n'] as String?) ?? 'Computer',
        host: json['h']! as String,
        port: (json['p'] as num).toInt(),
        code: json['c']! as String,
      );
    } catch (_) {
      return null;
    }
  }
}

/// The desktop's advertised state, returned by `GET /api/status` and by the
/// UDP discovery responder.
class ServerStatus {
  const ServerStatus({
    required this.deviceId,
    required this.deviceName,
    required this.libraryVersion,
    required this.trackCount,
    required this.protocolVersion,
    this.minClientProtocol = 1,
    this.appVersion = '',
    this.host,
    this.port,
  });

  final String deviceId;
  final String deviceName;
  final int libraryVersion;
  final int trackCount;
  final int protocolVersion;

  /// The oldest phone this computer will serve. A phone below it is turned
  /// away, and told to update rather than left guessing.
  final int minClientProtocol;

  /// Human-facing version of the desktop build, for display only.
  final String appVersion;

  final String? host;
  final int? port;

  Map<String, Object?> toJson() => {
        'deviceId': deviceId,
        'deviceName': deviceName,
        'libraryVersion': libraryVersion,
        'trackCount': trackCount,
        'protocol': protocolVersion,
        'minProtocol': minClientProtocol,
        if (appVersion.isNotEmpty) 'appVersion': appVersion,
        if (host != null) 'host': host,
        if (port != null) 'port': port,
      };

  static ServerStatus fromJson(Map<String, Object?> json) => ServerStatus(
        deviceId: (json['deviceId'] as String?) ?? '',
        deviceName: (json['deviceName'] as String?) ?? 'Computer',
        libraryVersion: (json['libraryVersion'] as num?)?.toInt() ?? 0,
        trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
        protocolVersion: (json['protocol'] as num?)?.toInt() ?? 1,
        // A build old enough not to publish this served everyone, so 1.
        minClientProtocol: (json['minProtocol'] as num?)?.toInt() ?? 1,
        appVersion: (json['appVersion'] as String?) ?? '',
        host: json['host'] as String?,
        port: (json['port'] as num?)?.toInt(),
      );
}
