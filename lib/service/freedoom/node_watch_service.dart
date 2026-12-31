import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/core/freedoom/traffic_watch.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/test_log.dart';
import 'package:onexray/service/freedoom/core_client.dart';

/// Reads the Xray metrics of the running core (`/debug/vars`) on [port].
typedef FreedoomMetricsReader = Future<Map<String, dynamic>> Function(int port);

/// Watches the traffic of the running node (plan п. 7.2, «Наблюдение за
/// текущей нодой»): every [interval] the byte counters of the node
/// outbounds (`fv-n…`) from the core's metrics. A stall (requests go out,
/// nothing for 8 s) or a 5× drop in a minute makes «Автовыбор» measure the
/// speed of the node in use ([FreedoomAutoSwitchService.checkNow]), at most
/// once per [cooldown]. 2 MB in 2 minutes without a stall removes the «limited»
/// mark of a manually chosen node (plan п. 7.3). Runs while the App process
/// lives and the VPN is connected; Android for now.
class FreedoomNodeWatchService {
  FreedoomNodeWatchService({
    this._connection,
    FreedoomMetricsReader? metrics,
    Future<void> Function()? check,
    Future<String?> Function()? choice,
    Future<void> Function(String node)? confirm,
    void Function(FreedoomWatchEvent event)? onEvent,
    DateTime Function()? now,
    bool? supported,
    this.interval = const Duration(seconds: 2),
  }) : _metrics = metrics ?? readMetrics,
       _check = check ?? FreedoomAutoSwitchService.instance.checkNow,
       _choice = choice ?? (() => FreedoomNodesService().choice()),
       _confirm = confirm ?? FreedoomNodeHistoryService.instance.confirm,
       _onEvent = onEvent ?? FreedoomAutoSwitchService.instance.watchEvent,
       _now = now ?? DateTime.now,
       _supported = supported ?? FreedoomCoreClient().supported;

  static final instance = FreedoomNodeWatchService();

  static const cooldown = Duration(minutes: 2);

  final ValueListenable<ConnectionView>? _connection;
  final FreedoomMetricsReader _metrics;
  final Future<void> Function() _check;
  final Future<String?> Function() _choice;
  final Future<void> Function(String node) _confirm;

  /// Every event goes to «Автовыбор» first (a stall or a working node,
  /// notes п. 46).
  final void Function(FreedoomWatchEvent event) _onEvent;
  final DateTime Function() _now;
  final bool _supported;
  final Duration interval;

  final _watch = FreedoomTrafficWatch();
  ValueListenable<ConnectionView>? _listening;
  Timer? _timer;
  int? _port;
  bool _reading = false;
  DateTime? _checkedAt;

  void start() {
    if (_listening != null || !_supported) return;
    final connection = _connection ?? ConnectionCoordinator.instance.state;
    _listening = connection;
    connection.addListener(_onConnection);
    _onConnection();
  }

  void stop() {
    _listening?.removeListener(_onConnection);
    _listening = null;
    _stopTimer();
  }

  void _onConnection() {
    final view = _listening?.value;
    final port = view?.phase == ConnectionPhase.connected
        ? int.tryParse(view?.runtime?.request.metricsPort ?? '')
        : null;
    if (port == _port) return;
    _stopTimer();
    _port = port;
    if (port == null) return;
    _timer = Timer.periodic(interval, (_) => unawaited(sample()));
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _port = null;
    _watch.reset();
  }

  /// Watches [port] without the connection listener and timer.
  @visibleForTesting
  void debugWatch({required int port}) {
    _stopTimer();
    _port = port;
  }

  /// Reads the counters once and reacts (the timer and tests).
  Future<void> sample() async {
    final port = _port;
    if (port == null || _reading) return;
    _reading = true;
    try {
      final counters = nodeTraffic(await _metrics(port));
      if (counters == null || port != _port) return;
      final event = _watch.add(
        FreedoomTrafficSample(_now(), counters.uplink, counters.downlink),
      );
      if (freedoomTestBuild && event != null) {
        unawaited(
          FreedoomTestLog.instance.add('watch', {
            'event': event.name,
            'up': counters.uplink,
            'down': counters.downlink,
          }),
        );
      }
      if (event != null) _onEvent(event);
      switch (event) {
        case FreedoomWatchEvent.stall || FreedoomWatchEvent.drop:
          final at = _now();
          if (_checkedAt != null && at.difference(_checkedAt!) < cooldown) {
            return;
          }
          _checkedAt = at;
          unawaited(_check().catchError((Object _) {}));
        case FreedoomWatchEvent.healthy:
          final node = await _choice();
          if (node != null) await _confirm(node);
        case null:
          break;
      }
    } catch (_) {
      // Metrics are best effort: the next sample tries again.
    } finally {
      _reading = false;
    }
  }

  /// Sum of the node outbound counters in `/debug/vars`; `null` when the
  /// running profile has none (not a FreedoomVPN profile, or no traffic
  /// yet: Xray creates counters with the first connection).
  static ({int uplink, int downlink})? nodeTraffic(Map<String, dynamic> vars) {
    final outbound = (vars['stats'] as Map?)?['outbound'];
    if (outbound is! Map) return null;
    var found = false;
    var up = 0, down = 0;
    for (final entry in outbound.entries) {
      final tag = entry.key;
      final value = entry.value;
      if (tag is! String || !FreedoomRouteGroups.isNodeTag(tag)) continue;
      if (value is! Map) continue;
      found = true;
      up += (value['uplink'] as num?)?.toInt() ?? 0;
      down += (value['downlink'] as num?)?.toInt() ?? 0;
    }
    return found ? (uplink: up, downlink: down) : null;
  }

  static const _maximumBytes = 1024 * 1024;

  static Future<Map<String, dynamic>> readMetrics(int port) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(
        Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/debug/vars'),
      );
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      if (response.statusCode != HttpStatus.ok) {
        throw const HttpException('metrics unavailable');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 2))) {
        bytes.addAll(chunk);
        if (bytes.length > _maximumBytes) {
          throw const FormatException('metrics response too large');
        }
      }
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) {
        throw const FormatException('metrics response');
      }
      return json;
    } finally {
      client.close(force: true);
    }
  }
}
