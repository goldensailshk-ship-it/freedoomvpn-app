import 'dart:async';

import 'package:flutter/services.dart';
import 'package:onexray/core/tools/platform.dart';

/// The App's work in the background on Android (owner, 23.12.2026, notes
/// п. 37): the phone must not cut the App's network when it needs it, and
/// the speed step of «Пинг» must finish even when the App is minimized or
/// closed. See android `freedoom/Background.kt`.
class FreedoomBackgroundClient {
  const FreedoomBackgroundClient();

  static const _channel = MethodChannel(
    'net.yuandev.onexray/freedoom_background',
  );

  bool get supported => AppPlatform.isAndroid;

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on Object {
      return null;
    }
  }

  /// The App is on the battery-optimization exemption list.
  Future<bool> unrestricted() async =>
      await _call<bool>('unrestricted') ?? true;

  /// The system window «Allow the App to run in the background without
  /// restrictions?».
  Future<bool> askUnrestricted() async =>
      await _call<bool>('askUnrestricted') ?? false;

  /// Xiaomi, Redmi, POCO: «Автозапуск» and «Контроль активности» are set
  /// by hand only.
  Future<bool> xiaomi() async => await _call<bool>('xiaomi') ?? false;

  /// The phone's screen for those settings (or the App's settings).
  Future<bool> openPhoneSettings() async =>
      await _call<bool>('openPhoneSettings') ?? false;

  /// A check starts: the App keeps working in the background until
  /// [release] (a foreground service with the notification «Идёт проверка
  /// серверов»). Android allows starting it while the App is open, or when
  /// the App is exempt from battery optimization.
  Future<bool> keepAlive() async => await _call<bool>('speedPrepare') ?? false;

  /// The zone of the mobile cell in use (`tac12345` / `lac123`); `null`
  /// without the location permission or a mobile cell.
  Future<String?> zone() => _call<String>('zone');

  /// The check ended.
  Future<void> release() => _call<void>('speedStop');

  /// Android's view of the App's network now (outside the VPN): see
  /// [links].
  Future<Map<String, Object?>?> link() async {
    final raw = await _call<Map<Object?, Object?>>('link');
    return raw == null ? null : Map<String, Object?>.from(raw);
  }

  /// Android's messages about the App's network: `kind` (mobile, wifi,
  /// ethernet, other, none), `validated` (internet checked), `roaming`,
  /// `suspended`, `metered`, `downKbps` / `upKbps` (its estimate of the
  /// speed), `signal` (dBm, Wi-Fi), `lost`.
  Stream<Map<String, Object?>> get links {
    if (!supported) return const Stream.empty();
    _links ??= StreamController<Map<String, Object?>>.broadcast(
      onListen: () => _channel.setMethodCallHandler((call) async {
        if (call.method == 'link' && call.arguments is Map) {
          _links?.add(Map<String, Object?>.from(call.arguments as Map));
        }
      }),
    );
    return _links!.stream;
  }

  static StreamController<Map<String, Object?>>? _links;
}
