import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/device.dart';
import 'network_info.dart';
import 'protocol.dart';

/// Answers "where is the music library?" broadcasts. Runs on the desktop.
///
/// A plain UDP beacon is used instead of mDNS/Bonjour: it needs no plugin, it
/// behaves identically on every platform, and it keeps working when the phone's
/// IP changes because the computer is re-found by device id rather than by a
/// remembered address.
class DiscoveryResponder {
  DiscoveryResponder({required this.statusProvider});

  /// Called for each probe so the reply always carries the current library
  /// version and track count.
  final ServerStatus Function() statusProvider;

  RawDatagramSocket? _socket;

  bool get isRunning => _socket != null;

  Future<void> start() async {
    if (_socket != null) return;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      kDiscoveryPort,
      reuseAddress: true,
    );
    socket.broadcastEnabled = true;
    _socket = socket;

    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;

        final message = utf8.decode(datagram.data, allowMalformed: true);
        if (!message.startsWith(kDiscoveryProbe)) return;

        try {
          final payload = jsonEncode(statusProvider().toJson());
          socket.send(
            utf8.encode('$kDiscoveryReply$payload'),
            datagram.address,
            datagram.port,
          );
        } catch (_) {
          // A malformed probe must never take the beacon down.
        }
      },
      // A UDP socket surfaces some send failures on the stream rather than
      // at the call that caused them — a broadcast to an interface with no
      // route back arrives here as a stream error, not an exception at
      // `socket.send`. Without a handler that is an uncaught zone error and
      // the beacon goes down with it.
      onError: (_) {},
    );
  }

  Future<void> stop() async {
    _socket?.close();
    _socket = null;
  }
}

/// A computer found on the local network.
class DiscoveredServer {
  const DiscoveredServer({required this.status, required this.host});

  final ServerStatus status;

  /// Address the reply came from — authoritative, unlike a self-reported IP.
  final String host;

  int get port => status.port ?? kDefaultServerPort;

  Uri get baseUri => Uri(scheme: 'http', host: host, port: port);
}

/// Broadcasts for computers running the desktop app. Runs on the phone.
class DiscoveryClient {
  const DiscoveryClient();

  /// Sends probes and collects replies until [timeout] elapses.
  ///
  /// Probes are repeated a few times because a single UDP packet is easy to
  /// lose on a busy Wi-Fi network.
  Future<List<DiscoveredServer>> find({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    } on SocketException {
      return const [];
    }
    socket.broadcastEnabled = true;

    final found = <String, DiscoveredServer>{};
    final completer = Completer<List<DiscoveredServer>>();

    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;

        final message = utf8.decode(datagram.data, allowMalformed: true);
        if (!message.startsWith(kDiscoveryReply)) return;

        try {
          final json = jsonDecode(message.substring(kDiscoveryReply.length));
          if (json is! Map<String, Object?>) return;
          final status = ServerStatus.fromJson(json);
          found[status.deviceId] = DiscoveredServer(
            status: status,
            // The reply's source address is whichever interface the OS happened
            // to answer on, which on Windows is often an unusable APIPA address.
            // The computer's own pick is better when it looks routable.
            host: isUsableLanAddress(status.host)
                ? status.host!
                : datagram.address.address,
          );
        } catch (_) {
          // Ignore anything that isn't one of ours.
        }
      },
      // Same reasoning as the responder's socket: a probe to an unreachable
      // interface (no Wi-Fi, cellular-only, a VPN with no broadcast route)
      // can surface as a stream error here instead of at `socket.send`, and
      // an unguarded one kills discovery with an uncaught zone error — which
      // is what the "No route to host" crash in the field was.
      onError: (_) {},
    );

    final targets = await broadcastTargets();
    final probe = utf8.encode(kDiscoveryProbe);

    Timer? repeater;
    void sendProbes() {
      for (final target in targets) {
        try {
          socket.send(probe, target, kDiscoveryPort);
        } on SocketException {
          // Some interfaces refuse broadcast; others will still answer.
        }
      }
    }

    sendProbes();
    repeater = Timer.periodic(
      const Duration(milliseconds: 700),
      (_) => sendProbes(),
    );

    Timer(timeout, () {
      repeater?.cancel();
      socket.close();
      if (!completer.isCompleted) {
        completer.complete(found.values.toList());
      }
    });

    return completer.future;
  }

  /// Looks for one specific computer, matching on its device id.
  Future<DiscoveredServer?> findById(
    String deviceId, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final servers = await find(timeout: timeout);
    for (final server in servers) {
      if (server.status.deviceId == deviceId) return server;
    }
    return null;
  }
}
