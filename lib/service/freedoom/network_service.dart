import 'dart:async';

import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/platform.dart';

/// Underlying network for per-network node history (Android). Elsewhere
/// one "default" network until the desktop watch is added.
///
/// Mobile networks are split by the zone of the cell (TAC / LAC: a group of
/// neighbouring cells, owner 27.12.2026, notes п. 44): another zone of the
/// same operator is another network, a cell within the zone is not. Android
/// gives the zone only with the location permission; without it the key is
/// the operator's, as before.
class FreedoomNetworkService implements FreedoomNetworkFlutterApi {
  FreedoomNetworkService._();

  static final instance = FreedoomNetworkService._();

  static const fallback = (kind: 'other', key: 'default');

  final _changes = StreamController<({String kind, String key})>.broadcast();
  bool _listening = false;
  final _background = const FreedoomBackgroundClient();

  /// The zone is read this often while the network is mobile.
  static const zoneEvery = Duration(seconds: 30);
  ({String kind, String key})? _last;

  /// Network changes (Wi-Fi ↔ mobile, another Wi-Fi, operator, IP, DNS...).
  Stream<({String kind, String key})> get changes {
    _listen();
    return _changes.stream;
  }

  void _listen() {
    if (_listening || !AppPlatform.isAndroid) return;
    _listening = true;
    FreedoomNetworkFlutterApi.setUp(this);
    Timer.periodic(zoneEvery, (_) => unawaited(_checkZone()));
  }

  Future<String> _withZone(String kind, String key) async {
    if (kind != 'mobile') return key;
    final zone = await _background.zone();
    return zone == null ? key : '$key:$zone';
  }

  Future<void> _checkZone() async {
    final last = _last;
    if (last == null || last.kind != 'mobile') return;
    final now = await current();
    if (now.key != last.key) {
      _last = now;
      _changes.add(now);
    }
  }

  /// The current network with the mobile operator name, for reports.
  Future<({String kind, String key, String? operator})> details() async {
    if (!AppPlatform.isAndroid) {
      return (kind: fallback.kind, key: fallback.key, operator: null);
    }
    try {
      final info = await FreedoomNetworkHostApi().current();
      return (
        kind: info.kind,
        key: await _withZone(info.kind, info.key),
        operator: info.operatorName,
      );
    } on Exception {
      return (kind: fallback.kind, key: fallback.key, operator: null);
    }
  }

  Future<({String kind, String key})> current() async {
    if (!AppPlatform.isAndroid) return fallback;
    _listen();
    try {
      final info = await FreedoomNetworkHostApi().current();
      return _last = (
        kind: info.kind,
        key: await _withZone(info.kind, info.key),
      );
    } on Exception {
      return fallback;
    }
  }

  @override
  void changed(FreedoomNetworkInfo info) => unawaited(() async {
    final now = (kind: info.kind, key: await _withZone(info.kind, info.key));
    _last = now;
    _changes.add(now);
  }());
}
