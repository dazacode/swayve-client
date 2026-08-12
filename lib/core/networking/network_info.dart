import 'dart:io';

/// Finds the address other devices on the Wi-Fi should use to reach this
/// machine.
///
/// A desktop typically has several interfaces (Ethernet, Wi-Fi, virtual
/// adapters from VMs and VPNs). We prefer ordinary private LAN ranges and push
/// well-known virtual adapters to the back, because handing the phone a Hyper-V
/// or VirtualBox address is the classic reason "pairing worked but sync
/// didn't".
Future<List<String>> localIPv4Addresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );

  final scored = <({String address, int score})>[];
  for (final interface in interfaces) {
    final penalty = _isVirtualAdapter(interface.name) ? 100 : 0;
    for (final address in interface.addresses) {
      final ip = address.address;
      if (ip.startsWith('169.254.')) continue; // APIPA — no real connectivity.
      scored.add((address: ip, score: penalty + _rangeScore(ip)));
    }
  }

  scored.sort((a, b) => a.score.compareTo(b.score));
  return scored.map((e) => e.address).toList();
}

/// The single best guess for this machine's LAN address.
Future<String?> primaryLocalAddress() async {
  final addresses = await localIPv4Addresses();
  return addresses.isEmpty ? null : addresses.first;
}

/// True when [ip] is an address another device on the LAN could actually use.
///
/// Rules out loopback and APIPA/link-local addresses, which Windows hands out
/// on unconfigured adapters and which a phone can never route to.
bool isUsableLanAddress(String? ip) {
  if (ip == null || ip.isEmpty) return false;
  if (ip.startsWith('127.') || ip == '0.0.0.0') return false;
  if (ip.startsWith('169.254.')) return false;
  return true;
}

int _rangeScore(String ip) {
  if (ip.startsWith('192.168.')) return 0;
  if (ip.startsWith('10.')) return 1;
  if (_isCarrierGrade172(ip)) return 2;
  return 10;
}

bool _isCarrierGrade172(String ip) {
  if (!ip.startsWith('172.')) return false;
  final second = int.tryParse(ip.split('.')[1]) ?? 0;
  return second >= 16 && second <= 31;
}

bool _isVirtualAdapter(String name) {
  final lower = name.toLowerCase();
  const markers = [
    'vethernet',
    'virtualbox',
    'vmware',
    'hyper-v',
    'docker',
    'wsl',
    'tailscale',
    'zerotier',
    'loopback',
    'tap-',
    'tun',
  ];
  return markers.any(lower.contains);
}

/// Best-effort broadcast addresses to probe for a computer.
///
/// The global broadcast address works on most home networks; subnet-directed
/// broadcasts are added as a fallback for setups that filter it.
Future<List<InternetAddress>> broadcastTargets() async {
  final targets = <InternetAddress>{InternetAddress('255.255.255.255')};
  for (final ip in await localIPv4Addresses()) {
    final parts = ip.split('.');
    if (parts.length == 4) {
      targets.add(InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'));
    }
  }
  return targets.toList();
}
