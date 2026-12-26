import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';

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
    Future<({String kind, String key, String? operator})> Function()? details,
    void Function(List<FreedoomProbeRecord> records)? onReport,
  }) : _details = details ?? FreedoomNetworkService.instance.details,
       _onReport = onReport ?? _report,
       _store = store ?? FreedoomServices.instance.store,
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
  final Future<({String kind, String key, String? operator})> Function()
  _details;
  final void Function(List<FreedoomProbeRecord> records) _onReport;

  static void _report(List<FreedoomProbeRecord> records) => unawaited(
    FreedoomTelemetryService.instance.report(records).catchError((_) {}),
  );

  /// Anonymous report records for these results (plan п. 7.4).
  Future<void> _enqueue(Map<String, FreedoomNodeQuality> results) async {
    if (results.isEmpty) return;
    final network = await _details();
    final protocols = <String, String?>{};
    final xray = await _nodes().xray();
    final groups = FreedoomRouteGroups.serverGroups(xray);
    for (final group in FreedoomRouteGroups.build(xray)) {
      for (final member in group.members) {
        final outbounds =
            FreedoomRouteGroups.probeConfig(group, member)['outbounds'] as List;
        protocols.putIfAbsent(
          member.name,
          () => describeProtocol(
            outbounds.isEmpty ? null : outbounds.first as Map<String, dynamic>,
          ),
        );
      }
    }
    final at = FreedoomProbeRecord.roundTime(_now());
    final mobile = network.kind == 'mobile';
    final query = netMapQuery(network.key);
    _onReport([
      for (final entry in results.entries)
        if (entry.value.measured)
          FreedoomProbeRecord(
            node: entry.key,
            group: groups[entry.key] ?? FreedoomServerGroup.foreign,
            connection: mobile || network.kind == 'wifi'
                ? network.kind
                : 'other',
            at: at,
            operatorCode: mobile && network.key.startsWith('mobile:')
                ? network.key.substring('mobile:'.length)
                : null,
            operatorName: mobile ? network.operator : null,
            protocol: protocols[entry.key],
            delayMs: entry.value.delayMs,
            kbps: entry.value.download?.works ?? false
                ? entry.value.download!.kbps
                : null,
            cutOff: entry.value.download?.cutOff ?? false,
            limited:
                entry.value.download != null && !entry.value.download!.works,
            net: query?['net'],
            mccMnc: query?['mcc_mnc'],
            zone: query?['zone'],
            ttfbMs: (entry.value.download?.firstByteMs ?? -1) >= 0
                ? entry.value.download!.firstByteMs
                : null,
            status: reportStatus(entry.value),
          ),
    ]);
  }

  /// `na` without a ping, `ok` / `limited` by the download, none for
  /// ping-only results.
  static String? reportStatus(FreedoomNodeQuality quality) {
    if (quality.delayMs == null) return 'na';
    final download = quality.download;
    if (download == null) return null;
    return download.works ? 'ok' : 'limited';
  }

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
    await _enqueue(results);
    return history.nodes(network);
  }

  /// Removes the «limited» mark of [node] in the current network.
  Future<void> confirm(String node) async {
    final network = (await _network()).key;
    final history = await load();
    final next = history.confirmed(network, node, _now());
    if (!identical(next, history)) await _save(next);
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
    if (!nodes.canTestSpeed || FreedoomNodesService.foregroundBusy) return;
    final network = (await _network()).key;
    final due = (await load()).due(network, _now());
    if (due.isEmpty) return;
    final settings = await nodes.settings();
    final downloads = await nodes.speedTest(
      names: due,
      retry: true,
      isCancelled: () => FreedoomNodesService.foregroundBusy,
    );
    final history = (await load()).recordRetries(
      network,
      downloads,
      settings,
      _now(),
    );
    await _save(history);
    await _enqueue({
      for (final entry in downloads.entries)
        entry.key: FreedoomNodeQuality(measured: true, download: entry.value),
    });
  }
}
