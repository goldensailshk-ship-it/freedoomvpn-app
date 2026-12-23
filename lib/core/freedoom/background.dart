import 'dart:convert';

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

  /// The speed service in the foreground while a check of the person runs
  /// (started while the App is open; the notification «Идёт проверка
  /// серверов»).
  Future<bool> speedPrepare() async =>
      await _call<bool>('speedPrepare') ?? false;

  /// The job ([FreedoomSpeedJob]) is measured after [delay] (at once when
  /// the App goes to the background or is closed).
  Future<bool> speedStart(Map<String, Object?> job) async =>
      await _call<bool>('speedStart', jsonEncode(job)) ?? false;

  /// The waiting job starts now.
  Future<void> speedNow() => _call<void>('speedNow');

  /// Stops the job and the service.
  Future<void> speedStop() => _call<void>('speedStop');

  /// The progress of the last job: `{id, started, done, current,
  /// results: [{name, url, result}]}`; `null` when there is none.
  Future<Map<String, Object?>?> speedRead() async {
    final raw = await _call<String>('speedRead');
    if (raw == null || raw.isEmpty) return null;
    try {
      return Map<String, Object?>.from(jsonDecode(raw) as Map);
    } on Object {
      return null;
    }
  }
}
