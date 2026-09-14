import 'dart:convert';

import 'music_library.dart';

/// A computer the phone has paired with (or a phone the desktop has approved).
///
/// The credential half of a library: an address, a token, and the terms the
/// far end agreed to. What a person sees — the name, the size, whether it is
/// answering — is [MusicLibrary], which is built from this plus a link state
/// the database has no business holding.
class PairedDevice {
  const PairedDevice({
    required this.id,
    required this.name,
    required this.token,
    required this.pairedAt,
    this.host,
    this.port,
    this.lastSeen,
    this.kind = LibraryKind.myComputer,
    this.grant = LibraryGrant.full,
    this.trackCount = 0,
    this.hidden = false,
    this.platform,
    this.scheme = 'http',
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

  /// Whose library this is.
  ///
  /// Defaults to [LibraryKind.myComputer] because that is what every pairing
  /// made before sharing existed was, and a default that guessed otherwise
  /// would demote somebody's own PC on the first launch after an upgrade.
  final LibraryKind kind;

  /// What this computer allows the phone to do with its music.
  final LibraryGrant grant;

  /// How many songs it said it had, last time it was asked.
  ///
  /// Kept so a library can still say how big it is with its computer asleep.
  /// The mirror in `tracks` can answer this too, but only for music this phone
  /// has already been told about — a library that has never finished a first
  /// sync would read as empty rather than as unread.
  final int trackCount;

  /// Whether this library's music is kept out of the browsing lists.
  ///
  /// A tidying choice, not a disconnection: the pairing is intact, the token
  /// still works, and anything already downloaded from here still plays. What
  /// it changes is how much of somebody else's shelf is mixed into yours when
  /// you are looking for something of your own.
  ///
  /// Stored rather than held in memory because the reason for hiding a library
  /// — there are three of them and two are noise most of the time — does not
  /// stop being true when the app is closed.
  final bool hidden;

  /// What kind of machine this is — `"macos"`, `"windows"`, `"linux"`,
  /// `"ios"` or `"android"` — for the icon a connected-computers list draws.
  ///
  /// Null for any pairing made before this existed, and for a peer running a
  /// build too old to send it, both of which read the same way: unknown
  /// rather than guessed at. See `DeviceIdentity.currentPlatform`.
  final String? platform;

  /// `'http'` for a LAN pairing, `'https'` for one made through an off-Wi‑Fi
  /// relay link — a quick-tunnel address is TLS-only, so requests built with
  /// the wrong scheme reach nothing rather than the wrong thing.
  ///
  /// Defaults to `'http'` for every row paired before this existed and for
  /// every row in `devices`, the inbound table, which never dials back out
  /// and so never needed to remember one.
  final String scheme;

  Uri baseUri({String? overrideHost, int? overridePort}) {
    return Uri(
      scheme: scheme,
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
    LibraryKind? kind,
    LibraryGrant? grant,
    int? trackCount,
    bool? hidden,
    String? platform,
    String? scheme,
  }) {
    return PairedDevice(
      id: id,
      name: name ?? this.name,
      token: token ?? this.token,
      host: host ?? this.host,
      port: port ?? this.port,
      pairedAt: pairedAt,
      lastSeen: lastSeen ?? this.lastSeen,
      kind: kind ?? this.kind,
      grant: grant ?? this.grant,
      trackCount: trackCount ?? this.trackCount,
      hidden: hidden ?? this.hidden,
      // Nullable like every other field here that a caller may not know yet,
      // and following the same convention: `??` keeps whatever was already
      // known when a caller has nothing new to say, rather than a sentinel
      // that could tell "not asked" apart from "asked, and it's unknown" —
      // a distinction this field has no use for.
      platform: platform ?? this.platform,
      scheme: scheme ?? this.scheme,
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
