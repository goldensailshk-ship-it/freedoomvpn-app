import 'dart:async';

import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/platform.dart';

/// Underlying network for per-network node history (Android). Elsewhere
/// one "default" network until the desktop watch is added.
class FreedoomNetworkService implements FreedoomNetworkFlutterApi {
  FreedoomNetworkService._();

  static final instance = FreedoomNetworkService._();

  static const fallback = (kind: 'other', key: 'default');

  final _changes = StreamController<({String kind, String key})>.broadcast();
  bool _listening = false;

  /// Network changes (Wi-Fi ↔ mobile, another Wi-Fi, operator, IP, DNS...).
  Stream<({String kind, String key})> get changes {
    _listen();
    return _changes.stream;
  }

  void _listen() {
    if (_listening || !AppPlatform.isAndroid) return;
    _listening = true;
    FreedoomNetworkFlutterApi.setUp(this);
  }

  /// The current network with the mobile operator name, for reports.
  Future<({String kind, String key, String? operator})> details() async {
    if (!AppPlatform.isAndroid) {
      return (kind: fallback.kind, key: fallback.key, operator: null);
    }
    try {
      final info = await FreedoomNetworkHostApi().current();
      return (kind: info.kind, key: info.key, operator: info.operatorName);
    } on Exception {
      return (kind: fallback.kind, key: fallback.key, operator: null);
    }
  }

  Future<({String kind, String key})> current() async {
    if (!AppPlatform.isAndroid) return fallback;
    _listen();
    try {
      final info = await FreedoomNetworkHostApi().current();
      return (kind: info.kind, key: info.key);
    } on Exception {
      return fallback;
    }
  }

  @override
  void changed(FreedoomNetworkInfo info) =>
      _changes.add((kind: info.kind, key: info.key));
}
