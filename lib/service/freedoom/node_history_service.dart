import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';

typedef FreedoomNetworkReader = Future<({String kind, String key})> Function();

/// Stores per-network node history and retries limited nodes: at once on a
/// network change, otherwise after `retry_minutes` (5 → 10 → 20 → 30, then
/// every 30). Runs while the App process lives; download tests run outside
/// the tunnel like every node check.
class FreedoomNodeHistoryService {
  FreedoomNodeHistoryService({
    FreedoomStore? store,
    FreedoomNetworkReader? network,
    this._changes,
    FreedoomNodesService Function()? nodes,
    DateTime Function()? now,
  }) : _store = store ?? FreedoomServices.instance.store,
       _network = network ?? FreedoomNetworkService.instance.current,
       _nodes = nodes ?? FreedoomNodesService.new,
       _now = now ?? DateTime.now;

  static final instance = FreedoomNodeHistoryService();

  static const storeKey = 'node_history';

  final FreedoomStore _store;
  final FreedoomNetworkReader _network;
  final Stream<({String kind, String key})>? _changes;
  final FreedoomNodesService Function() _nodes;
  final DateTime Function() _now;

  StreamSubscription<({String kind, String key})>? _subscription;
  Timer? _timer;
  Future<void>? _running;

  Future<FreedoomNodeHistory> load() async {
    final raw = await _store.read(storeKey);
    if (raw == null) return const FreedoomNodeHistory();
    try {
      return FreedoomNodeHistory.fromJson(jsonDecode(raw));
    } on FormatException {
      return const FreedoomNodeHistory();
    }
  }

  Future<void> _save(FreedoomNodeHistory history) =>
      _store.write(storeKey, jsonEncode(history.toJson()));

  /// Records a check of the current network; returns its node records.
  Future<Map<String, FreedoomNodeRecord>> record(
    Map<String, FreedoomNodeQuality> results,
    FreedoomProbeSettings settings,
  ) async {
    final network = (await _network()).key;
    final history = (await load()).record(network, results, settings, _now());
    await _save(history);
    return history.nodes(network);
  }

  /// Records of the current network.
  Future<Map<String, FreedoomNodeRecord>> current() async =>
      (await load()).nodes((await _network()).key);

  /// Starts the network watch and the minute timer (idempotent).
  void start() {
    if (_timer != null) return;
    _subscription = (_changes ?? FreedoomNetworkService.instance.changes)
        .listen((info) async {
          final history = (await load()).networkChanged(info.key, _now());
          await _save(history);
          unawaited(retryDue());
        });
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => retryDue());
    unawaited(retryDue());
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _subscription?.cancel();
    _subscription = null;
  }

  /// Retries the limited nodes of the current network whose time has come.
  Future<void> retryDue() => _running ??= _retryDue().whenComplete(() {
    _running = null;
  });

  Future<void> _retryDue() async {
    final nodes = _nodes();
    if (!nodes.canTestSpeed) return;
    final network = (await _network()).key;
    final due = (await load()).due(network, _now());
    if (due.isEmpty) return;
    final settings = await nodes.settings();
    final downloads = await nodes.speedTest(names: due, retry: true);
    final history = (await load()).recordRetries(
      network,
      downloads,
      settings,
      _now(),
    );
    await _save(history);
  }
}
