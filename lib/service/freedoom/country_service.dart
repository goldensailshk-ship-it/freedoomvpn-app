import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/freedoom/country_watch.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// Answer to «Вы за пределами России. Переключиться на российские
/// серверы…?».
enum FreedoomModeAnswer { yes, no, never }

/// Automatic mode choice by country (owner decision of 17.12.2026),
/// without the location permission: on a mobile network the MCC of the
/// registered network (so roaming counts as abroad), on Wi-Fi the country
/// by IP from the signed `mode` object of `GET /app/config` (the App is
/// excluded from the VPN, so the backend sees the real address). Every
/// [interval] and on network changes; a new country counts after it held
/// `country_stable_minutes`. In Russia
/// it switches to «Зарубежный интернет»; abroad it asks [onAsk] at most
/// every `ask_interval_hours`. Off when «Выбирать режим автоматически» is
/// off. Runs while the App process lives.
class FreedoomCountryService {
  FreedoomCountryService({
    FreedoomStore? store,
    FreedoomModeService? modes,
    Future<String?> Function()? country,
    Future<String> Function()? networkKey,
    Stream<Object?>? networkChanges,
    Future<FreedoomModeSettings> Function()? settings,
    DateTime Function()? now,
    this.interval = const Duration(minutes: 10),
  }) : _store = store ?? FreedoomServices.instance.store,
       _modes = modes ?? FreedoomModeService.instance,
       _country = country ?? _fetchCountry,
       _networkKey = networkKey ?? _currentNetwork,
       _networkChanges =
           networkChanges ?? FreedoomNetworkService.instance.changes,
       _settings = settings ?? FreedoomServices.instance.session.modeSettings,
       _now = now ?? DateTime.now;

  static final instance = FreedoomCountryService();

  static const watchKey = 'country_watch';
  static const askedKey = 'mode_asked_at';

  final FreedoomStore _store;
  final FreedoomModeService _modes;
  final Future<String?> Function() _country;
  final Future<String> Function() _networkKey;
  final Stream<Object?> _networkChanges;
  final Future<FreedoomModeSettings> Function() _settings;
  final DateTime Function() _now;
  final Duration interval;

  /// Shows the question; set by the main shell. Without it nothing is
  /// asked (and the interval does not start).
  Future<FreedoomModeAnswer?> Function()? onAsk;

  Timer? _timer;
  StreamSubscription<Object?>? _changes;
  Timer? _debounce;
  Future<void>? _running;

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(interval, (_) => unawaited(check()));
    _changes = _networkChanges.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 15), () => unawaited(check()));
    });
    unawaited(check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _debounce?.cancel();
    unawaited(_changes?.cancel());
    _changes = null;
  }

  /// FreedoomVPN Test only: the IP country set on the debug screen (there
  /// is no backend to tell it); empty = unknown.
  static const testCountryKey = 'test_ip_country';

  static Future<String?> _fetchCountry() async {
    if (freedoomTestBuild) {
      final value = await FreedoomServices.instance.store.read(testCountryKey);
      return value == null || value.isEmpty ? null : value;
    }
    final session = FreedoomServices.instance.session;
    await session.remoteConfig();
    return session.country;
  }

  static Future<String> _currentNetwork() async =>
      (await FreedoomNetworkService.instance.current()).key;

  /// One observation and its action (the timer, network changes, tests).
  Future<void> check() =>
      _running ??= _check().whenComplete(() => _running = null);

  Future<void> _check() async {
    try {
      final network = await _networkKey();
      final mobile = network.startsWith('mobile:');
      String? country;
      if (!mobile) {
        try {
          country = await _country();
        } on Object {
          country = null; // Offline or API down: no answer this time.
        }
      }
      final mcc = freedoomMcc(network);
      final settings = await _settings();
      final now = _now();
      final watch =
          FreedoomCountryWatch.fromJson(_decode(await _store.read(watchKey)))
              .observe(
                freedoomLocation(mobile: mobile, mcc: mcc, country: country),
                now,
                settings,
              );
      await _store.write(watchKey, jsonEncode(watch.toJson()));
      if (freedoomTestBuild) {
        unawaited(
          FreedoomTestLog.instance.add('country', {
            'network': network,
            'country': country,
            ...watch.toJson(),
          }),
        );
      }

      final mode = await _modes.load();
      final askedAt = DateTime.tryParse(await _store.read(askedKey) ?? '');
      final action = freedoomModeAction(
        location: watch.confirmed,
        automatic: mode.automatic,
        available: mode.available,
        russianMode: mode.mode == FreedoomServerGroup.ru,
        askedAt: askedAt?.toUtc(),
        now: now,
        settings: settings,
      );
      switch (action) {
        case FreedoomModeAction.useForeign:
          await _modes.setMode(FreedoomServerGroup.foreign, manual: false);
        case FreedoomModeAction.ask:
          final ask = onAsk;
          if (ask == null) return;
          await _store.write(askedKey, now.toUtc().toIso8601String());
          await answer(await ask());
        case FreedoomModeAction.none:
          break;
      }
    } on Object {
      // Best effort: the next check tries again.
    }
  }

  /// «Да» switches to «Российские сервисы» (automatic choice stays on);
  /// «Больше не спрашивать» turns automatic choice off; «Нет» or a closed
  /// question waits for the next interval.
  Future<void> answer(FreedoomModeAnswer? answer) async {
    switch (answer) {
      case FreedoomModeAnswer.yes:
        await _modes.setMode(FreedoomServerGroup.ru, manual: false);
      case FreedoomModeAnswer.never:
        await _modes.setAutomatic(false);
      case FreedoomModeAnswer.no || null:
        break;
    }
  }

  static Object? _decode(String? raw) {
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }
}
