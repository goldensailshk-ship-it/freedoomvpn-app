import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/freedoom/share_addresses.dart';

void main() {
  test('local network addresses, without the VPN tunnel', () async {
    final found = await FreedoomShareAddresses.list(
      interfaces: () async => [
        (name: 'wlan0', addresses: ['192.168.1.5']),
        (name: 'ap0', addresses: ['10.92.13.1']),
        (name: 'tun0', addresses: ['172.19.0.1']),
        (name: 'rmnet0', addresses: ['100.64.3.7']),
        (name: 'lo', addresses: ['127.0.0.1']),
      ],
    );
    expect(found, ['192.168.1.5', '10.92.13.1']);
  });
}
