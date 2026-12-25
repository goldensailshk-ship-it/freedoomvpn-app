import 'dart:io';

/// One network interface: its name and IPv4 addresses.
typedef FreedoomShareInterface = ({String name, List<String> addresses});

/// «Раздать VPN» (notes п. 34): the addresses another device in the same
/// Wi-Fi network or on this phone's hotspot reaches the phone at. The VPN's
/// own tunnel and loopback are left out.
class FreedoomShareAddresses {
  FreedoomShareAddresses._();

  static Future<List<String>> list({
    Future<List<FreedoomShareInterface>> Function()? interfaces,
  }) async {
    try {
      final all = await (interfaces ?? _system)();
      return [
        for (final interface in all)
          if (!_tunnel(interface.name))
            for (final address in interface.addresses)
              if (_private(address)) address,
      ];
    } on Object {
      return const [];
    }
  }

  static Future<List<FreedoomShareInterface>> _system() async => [
    for (final interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    ))
      (
        name: interface.name,
        addresses: [for (final a in interface.addresses) a.address],
      ),
  ];

  static bool _tunnel(String name) =>
      name.startsWith('tun') || name.startsWith('ppp') || name == 'lo';

  /// Local network ranges (10/8, 172.16/12, 192.168/16); the VPN's own TUN
  /// interface is left out by name above.
  static bool _private(String address) {
    final parts = address.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.contains(null)) return false;
    final a = parts[0]!, b = parts[1]!;
    return a == 10 || (a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168);
  }
}
