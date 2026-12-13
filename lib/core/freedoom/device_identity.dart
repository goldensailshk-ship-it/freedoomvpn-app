import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:onexray/core/freedoom/constants.dart';

/// Identity of this installation for the FreedoomVPN API and Remnawave's
/// device limit (headers agreed by the main chat on 12.12.2026).
class DeviceIdentity {
  const DeviceIdentity({
    required this.hwid,
    required this.platform,
    required this.osVersion,
    required this.model,
    required this.installId,
  });

  /// `sha256(<raw device id> + "freedoomvpn")`, first 32 hex characters.
  final String hwid;

  /// `android`, `windows`, `macos` or `linux`.
  final String platform;
  final String osVersion;
  final String model;

  /// Random id of this installation; a reinstall gets a new one.
  final String installId;

  static const _salt = 'freedoomvpn';

  /// HWID from the raw device id (ANDROID_ID, Windows MachineGuid...).
  static String hashHwid(String rawDeviceId) {
    final digest = sha256.convert(utf8.encode('$rawDeviceId$_salt'));
    return digest.toString().substring(0, 32);
  }

  /// Headers for every API request.
  Map<String, String> headers({
    required String appVersion,
    required String xrayVersion,
  }) => {
    'User-Agent': FreedoomConstants.userAgent(
      appVersion: appVersion,
      os: '$_osName $osVersion'.trim(),
      xrayVersion: xrayVersion,
    ),
    FreedoomConstants.headerHwid: hwid,
    FreedoomConstants.headerDeviceOs: _osName,
    FreedoomConstants.headerOsVersion: osVersion,
    FreedoomConstants.headerDeviceModel: model,
    FreedoomConstants.headerInstallId: installId,
  };

  String get _osName => switch (platform) {
    'android' => 'Android',
    'windows' => 'Windows',
    'macos' => 'macOS',
    'linux' => 'Linux',
    _ => platform,
  };
}
