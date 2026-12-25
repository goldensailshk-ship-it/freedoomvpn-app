import 'package:flutter/services.dart';
import 'package:onexray/core/tools/platform.dart';

/// Another app's VPN (INCY and the like) on Android: it carries the App's own
/// traffic, so server checks would measure that VPN (owner, trial run
/// 21.12.2026). See android `freedoom/VpnGuard.kt`.
class FreedoomVpnGuardClient {
  const FreedoomVpnGuardClient();

  static const _channel = MethodChannel(
    'net.yuandev.onexray/freedoom_vpn_guard',
  );

  /// A VPN serves the App process (ours or another app's).
  Future<bool> vpnActive() async {
    if (!AppPlatform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('vpnActive') ?? false;
    } on Object {
      return false;
    }
  }

  /// Takes the VPN slot for a moment so Android stops the other VPN, and
  /// gives it back. Whether the other VPN is gone.
  Future<bool> clearForeignVpn() async {
    if (!AppPlatform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('clearForeignVpn') ?? false;
    } on Object {
      return false;
    }
  }
}
