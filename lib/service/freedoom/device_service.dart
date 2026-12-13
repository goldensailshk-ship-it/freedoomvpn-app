import 'dart:io';

import 'package:onexray/core/freedoom/device_identity.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:uuid/uuid.dart';

/// Raw device data of one platform.
class RawDevice {
  const RawDevice({
    required this.deviceId,
    required this.model,
    required this.osVersion,
  });

  /// Stable device id (ANDROID_ID, Windows MachineGuid...); empty if unknown.
  final String deviceId;
  final String model;
  final String osVersion;
}

/// Builds the [DeviceIdentity] of this installation.
class FreedoomDeviceService {
  FreedoomDeviceService({required this.store, String? platform, this._readRaw})
    : platform = platform ?? Platform.operatingSystem;

  final FreedoomStore store;
  final String platform;
  final Future<RawDevice> Function()? _readRaw;

  static const _installIdKey = 'install_id';
  static const _fallbackIdKey = 'fallback_device_id';

  DeviceIdentity? _cached;

  Future<DeviceIdentity> identity() async {
    final cached = _cached;
    if (cached != null) {
      return cached;
    }
    final raw = await (_readRaw ?? _readPlatform)();
    var deviceId = raw.deviceId.trim();
    if (deviceId.isEmpty) {
      // No stable id: keep a random one. A reinstall then looks like a new
      // device, which the backend's per-IP trial limit still bounds.
      deviceId = await _stored(_fallbackIdKey);
    }
    return _cached = DeviceIdentity(
      hwid: DeviceIdentity.hashHwid(deviceId),
      platform: platform,
      osVersion: raw.osVersion,
      model: raw.model,
      installId: await _stored(_installIdKey),
    );
  }

  Future<String> _stored(String key) async {
    final existing = await store.read(key);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final created = const Uuid().v4();
    await store.write(key, created);
    return created;
  }

  Future<RawDevice> _readPlatform() async {
    switch (platform) {
      case 'android':
        final info = await FreedoomDeviceHostApi().read();
        return RawDevice(
          deviceId: info.deviceId,
          model: info.model,
          osVersion: info.osVersion,
        );
      case 'windows':
        return RawDevice(
          deviceId: await _windowsMachineGuid(),
          model: 'PC',
          osVersion: Platform.operatingSystemVersion,
        );
      case 'linux':
        return RawDevice(
          deviceId: await _readFirstLine('/etc/machine-id'),
          model: 'PC',
          osVersion: Platform.operatingSystemVersion,
        );
      default:
        return RawDevice(
          deviceId: '',
          model: platform,
          osVersion: Platform.operatingSystemVersion,
        );
    }
  }

  static Future<String> _windowsMachineGuid() async {
    try {
      final result = await Process.run('reg', [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]);
      return parseMachineGuid('${result.stdout}');
    } on ProcessException {
      return '';
    }
  }

  /// Extracts the value from `reg query ... /v MachineGuid` output.
  static String parseMachineGuid(String output) {
    final match = RegExp(r'MachineGuid\s+REG_SZ\s+([0-9A-Fa-f-]{36})')
        .firstMatch(output);
    return match?.group(1)?.toLowerCase() ?? '';
  }

  static Future<String> _readFirstLine(String path) async {
    try {
      return (await File(path).readAsLines()).first.trim();
    } on Object {
      return '';
    }
  }
}
