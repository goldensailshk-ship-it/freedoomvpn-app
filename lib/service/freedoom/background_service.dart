import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';

/// The App's work in the background (owner, 23.12.2026, notes п. 37): like
/// other VPN apps it asks Android for the battery-optimization exemption,
/// so the phone does not cut its network when it needs it.
///
/// Asked with the system window on «Подключение», «Пинг», «Пинг и
/// скорость» and «Автовыбор» while not granted; after a refusal again not
/// sooner than [askAgain]. Xiaomi / Redmi / POCO: «Автозапуск» and
/// «Контроль активности» can be set by hand only — one hint with a button
/// to the phone's screen for them.
class FreedoomBackgroundService {
  FreedoomBackgroundService({
    FreedoomBackgroundClient? client,
    FreedoomStore? store,
    DateTime Function()? now,
  }) : _client = client ?? const FreedoomBackgroundClient(),
       _storeOverride = store,
       _now = now ?? DateTime.now;

  static final instance = FreedoomBackgroundService();

  static const askAgain = Duration(days: 1);
  static const askedKey = 'background_asked_at';
  static const hintKey = 'background_hint_shown';

  final FreedoomBackgroundClient _client;
  final FreedoomStore? _storeOverride;
  final DateTime Function() _now;

  FreedoomStore get _store => _storeOverride ?? FreedoomServices.instance.store;

  bool get supported => _client.supported;

  Future<bool> unrestricted() => _client.unrestricted();

  /// Before a press: the system window when it is time. `true` when it was
  /// shown.
  Future<bool> askIfNeeded() async {
    if (!supported || await _client.unrestricted()) return false;
    try {
      final last = int.tryParse(await _store.read(askedKey) ?? '');
      final now = _now();
      if (last != null &&
          now.difference(DateTime.fromMillisecondsSinceEpoch(last)) <
              askAgain) {
        return false;
      }
      await _store.write(askedKey, '${now.millisecondsSinceEpoch}');
    } on Object {
      // Asked anyway.
    }
    return _client.askUnrestricted();
  }

  /// Xiaomi and its hint not shown yet.
  Future<bool> needsPhoneHint() async {
    if (!supported || !await _client.xiaomi()) return false;
    try {
      return await _store.read(hintKey) == null;
    } on Object {
      return false;
    }
  }

  Future<void> hintShown() async {
    try {
      await _store.write(hintKey, '1');
    } on Object {
      // Shown once more later.
    }
  }

  /// The system window (when not granted), else the phone's settings for
  /// the App (Xiaomi: «Автозапуск», «Контроль активности»).
  Future<void> openSettings() async {
    if (!await _client.unrestricted() && await _client.askUnrestricted()) {
      return;
    }
    await _client.openPhoneSettings();
  }

  Future<bool> xiaomi() => _client.xiaomi();

  Future<bool> openPhoneSettings() => _client.openPhoneSettings();
}
