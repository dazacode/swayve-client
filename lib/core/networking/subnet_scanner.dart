import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/device.dart';
import 'discovery.dart';
import 'network_info.dart';
import 'protocol.dart';

/// Finds computers by probing every address on the local /24.
///
/// This exists because iOS restricts UDP broadcast: sending to a broadcast
/// address needs Apple's multicast entitlement, so the fast discovery path can
/// silently find nothing on an iPhone. Ordinary unicast requests need only the
/// local-network permission, so sweeping the subnet always works — it's just
/// slower, which is why it runs as a fallback rather than first.
class SubnetScanner {
  const SubnetScanner();

  Future<List<DiscoveredServer>> scan({
    List<int> ports = const [kDefaultServerPort],
    Duration perHostTimeout = const Duration(milliseconds: 600),
    int concurrency = 24,
  }) async {
    final localAddresses = await localIPv4Addresses();
    if (localAddresses.isEmpty) return const [];

    final self = localAddresses.first;
    final parts = self.split('.');
    if (parts.length != 4) return const [];
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';

    final candidates = <String>[
      for (var host = 1; host <= 254; host++)
        if ('$prefix.$host' != self) '$prefix.$host',
    ];

    final found = <String, DiscoveredServer>{};
    final queue = List<String>.from(candidates);

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final host = queue.removeLast();
        for (final port in ports) {
          final status = await _probe(host, port, perHostTimeout);
          if (status != null) {
            found[status.deviceId] = DiscoveredServer(
              status: status,
              host: host,
            );
            break;
          }
        }
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);

    return found.values.toList();
  }

  /// Looks for one known computer and stops as soon as it's found.
  Future<DiscoveredServer?> findById(
    String deviceId, {
    List<int> ports = const [kDefaultServerPort],
  }) async {
    final servers = await scan(ports: ports);
    for (final server in servers) {
      if (server.status.deviceId == deviceId) return server;
    }
    return null;
  }

  Future<ServerStatus?> _probe(String host, int port, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(
            Uri(scheme: 'http', host: host, port: port, path: ApiRoutes.status),
          )
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      final json = jsonDecode(body);
      if (json is! Map<String, Object?>) return null;
      final status = ServerStatus.fromJson(json);
      return status.deviceId.isEmpty ? null : status;
    } catch (_) {
      // Almost every address will refuse or time out; that's the normal case.
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
