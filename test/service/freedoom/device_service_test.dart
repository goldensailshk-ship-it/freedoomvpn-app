import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/device_identity.dart';
import 'package:onexray/service/freedoom/device_service.dart';
import 'package:onexray/service/freedoom/store.dart';

void main() {
  test('HWID is sha256(id + "freedoomvpn"), first 32 hex characters', () {
    // sha256("abc" + "freedoomvpn"), computed independently with Python.
    expect(DeviceIdentity.hashHwid('abc'), 'efb320156ab4c0cd64f85f00cd867c4e');
    expect(DeviceIdentity.hashHwid('abc'), hasLength(32));
    expect(
      DeviceIdentity.hashHwid('abc'),
      isNot(DeviceIdentity.hashHwid('abd')),
    );
  });

  test('the same device id gives the same HWID after a reinstall', () async {
    RawDevice raw() => const RawDevice(
      deviceId: 'f0e1d2c3b4a59687',
      model: 'Pixel',
      osVersion: '14',
    );
    final first = await FreedoomDeviceService(
      store: MemoryFreedoomStore(),
      platform: 'android',
      readRaw: () async => raw(),
    ).identity();
    // A reinstall starts with an empty store: new install id, same HWID.
    final second = await FreedoomDeviceService(
      store: MemoryFreedoomStore(),
      platform: 'android',
      readRaw: () async => raw(),
    ).identity();
    expect(second.hwid, first.hwid);
    expect(second.installId, isNot(first.installId));
  });

  test('without a device id a stored random id is used', () async {
    final store = MemoryFreedoomStore();
    RawDevice raw() =>
        const RawDevice(deviceId: '', model: 'X', osVersion: '1');
    final first = await FreedoomDeviceService(
      store: store,
      platform: 'android',
      readRaw: () async => raw(),
    ).identity();
    final again = await FreedoomDeviceService(
      store: store,
      platform: 'android',
      readRaw: () async => raw(),
    ).identity();
    expect(again.hwid, first.hwid);
    expect(
      store.values.keys,
      containsAll(['install_id', 'fallback_device_id']),
    );
  });

  test('headers carry the agreed names and User-Agent', () {
    final identity = DeviceIdentity(
      hwid: 'h' * 32,
      platform: 'android',
      osVersion: '14',
      model: 'Google Pixel 8',
      installId: 'i1',
    );
    final headers = identity.headers(
      appVersion: '1.0.0',
      xrayVersion: '26.11.9',
    );
    expect(
      headers['User-Agent'],
      'FreedoomVPN/1.0.0 (Android 14; xray 26.11.9)',
    );
    expect(headers[FreedoomConstants.headerHwid], 'h' * 32);
    expect(headers[FreedoomConstants.headerDeviceOs], 'Android');
    expect(headers[FreedoomConstants.headerOsVersion], '14');
    expect(headers[FreedoomConstants.headerDeviceModel], 'Google Pixel 8');
    expect(headers[FreedoomConstants.headerInstallId], 'i1');
  });

  test('parses the Windows MachineGuid from reg query output', () {
    const output = '''

HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Cryptography
    MachineGuid    REG_SZ    3F2A9C1E-5B7D-4E8A-9C21-7D4E5F6A8B90

''';
    expect(
      FreedoomDeviceService.parseMachineGuid(output),
      '3f2a9c1e-5b7d-4e8a-9c21-7d4e5f6a8b90',
    );
    expect(FreedoomDeviceService.parseMachineGuid('error'), '');
  });
}
