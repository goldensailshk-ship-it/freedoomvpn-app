import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/api_socket.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// «Автовыбор» while the VPN runs (owner, 21.12.2026, notes п. 21–28).
///
/// - While the diagnostics ([FreedoomServersCheckService.autoCheck]) run,
///   nothing is switched; a VPN connected meanwhile takes the best of the
///   nodes measured so far. When they are complete, the node in use is
///   compared with the best one once (owner, 21–22.12.2026): after a first
///   check (the person pressed «Автовыбор», the App opened, the VPN
///   connected, the network changed) the best one is used whatever the
///   gain; after the others a node better by [gain] (score) takes over.
/// - The next diagnostics: [recheck] after the last one (VPN on), when the
///   network changes between mobile and Wi-Fi, and [retryEmpty] after one
///   that found no node with a measured speed (then the node with the
///   lowest ping is used meanwhile).
/// - The traffic of the node in use looks bad ([checkNow], from
///   [FreedoomNodeWatchService]): its speed is measured; at [dropRatio] of
///   the speed it had when chosen or less, it keeps that lower score, and a
///   node better by [gain] takes over.
/// - After every switch the node is kept for [hold]; a comparison that
///   falls into it is made when it ends.
/// - A node tapped in the list is used as if chosen here ([useNode]).
///
/// In «Ручной выбор» nothing is switched: the person decides. The node in
/// use ([active]) is the one switched to here; the VPN is asked only when
/// that is not known, again every [askAgain] until it answers. Android for
/// now.
class FreedoomAutoSwitchService {
  FreedoomAutoSwitchService({
    FreedoomNodesService Function()? nodes,
    FreedoomServersCheckService? check,
    FreedoomCoreClient? core,
    Future<String?> Function()? socket,
    Future<void> Function(String node)? moveToGroup,
    this._connection,
    this._networkChanges,
    Future<({String kind, String key})> Function()? network,
    DateTime Function()? now,
  }) : _nodes = nodes ?? FreedoomNodesService.new,
       _checkService = check,
       _core = core ?? FreedoomCoreClient(),
       _socket = socket ?? FreedoomApiSocket.path,
       _moveToGroup = moveToGroup ?? FreedoomSubscriptionSource.chooseGroup,
       _network = network ?? FreedoomNetworkService.instance.current,
       _now = now ?? DateTime.now;

  static final instance = FreedoomAutoSwitchService();

  /// A switch is kept this long (owner, 21.12.2026).
  static const hold = Duration(minutes: 2);

  /// Diagnostics again while the VPN is on.
  static const recheck = Duration(minutes: 15);

  /// Diagnostics again after one that measured no speed.
  static const retryEmpty = Duration(minutes: 2);

  /// The node in use is asked again until the VPN answers.
  static const askAgain = Duration(seconds: 30);

  /// Another node takes over when its score is this much better.
  static const gain = 0.25;

  /// The speed of the node in use counts as dropped at this share of the
  /// speed it had when chosen.
  static const dropRatio = 0.5;

  final FreedoomNodesService Function() _nodes;
  final FreedoomServersCheckService? _checkService;
  final FreedoomCoreClient _core;
  final Future<String?> Function() _socket;
  final Future<void> Function(String node) _moveToGroup;
  final ValueListenable<ConnectionView>? _connection;
  final Stream<({String kind, String key})>? _networkChanges;
  final Future<({String kind, String key})> Function() _network;
  final DateTime Function() _now;

  FreedoomServersCheckService get _check =>
      _checkService ?? FreedoomServersCheckService.instance;

  /// The node the VPN uses now (automatic or manual); `null` while
  /// disconnected or not known yet. «Главная», «Серверы» and the widget
  /// show it.
  final active = ValueNotifier<String?>(null);

  /// The VPN is connected: the screens show [active] (or «определяется…»)
  /// instead of the node that would be chosen.
  final connected = ValueNotifier<bool>(false);

  ValueListenable<ConnectionView>? _listening;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _next;
  Timer? _ask;
  Timer? _afterHold;
  String? _networkKind;

  /// The node switched to here.
  String? _chosen;

  /// The node a restart into its group was for: used when it reconnects.
  String? _moving;
  DateTime? _heldUntil;

  /// The speed the node in use had when it was chosen.
  int? _baseKbps;
  Future<void>? _dropCheck;

  void start() {
    if (_listening != null || !_core.supported) return;
    final connection = _connection ?? ConnectionCoordinator.instance.state;
    _listening = connection;
    connection.addListener(_onConnection);
    _subscriptions
      ..add(_check.autoDone.listen((first) => unawaited(_onDone(first))))
      ..add(
        (_networkChanges ?? FreedoomNetworkService.instance.changes).listen(
          (info) => unawaited(_onNetwork(info.kind)),
        ),
      );
    unawaited(
      _network()
          .then((info) => _networkKind ??= info.kind)
          .catchError((Object _) => ''),
    );
    _onConnection();
  }

  void stop() {
    _listening?.removeListener(_onConnection);
    _listening = null;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _next?.cancel();
    _ask?.cancel();
    _afterHold?.cancel();
  }

  bool get _isConnected => _listening?.value.phase == ConnectionPhase.connected;

  bool get _held => _heldUntil != null && _now().isBefore(_heldUntil!);

  void _log(String event, Map<String, Object?> data) {
    if (freedoomTestBuild) {
      unawaited(FreedoomTestLog.instance.add(event, data));
    }
  }

  void _onConnection() {
    final now = _isConnected;
    if (now == connected.value) return;
    connected.value = now;
    _next?.cancel();
    _ask?.cancel();
    _afterHold?.cancel();
    if (!now) {
      active.value = null;
      return;
    }
    unawaited(_onConnected().catchError((Object _) {}));
  }

  Future<void> _onConnected() async {
    final choice = await _nodes().choice();
    if (choice != null) {
      active.value = choice;
      return;
    }
    // «Автовыбор»: the node it would choose (or the one a restart into its
    // group was for).
    final target = _moving ?? _check.predicted.value;
    _moving = null;
    _check.prefer(null);
    if (target != null) {
      // Connecting is not a switch: no hold starts.
      await _switchTo(target, reason: 'connect', keep: true);
    } else {
      await readActive();
    }
    // The checks after connecting are first checks (owner, 22.12.2026).
    if (_check.running == FreedoomCheckKind.auto || !_check.hasResults) {
      unawaited(_check.autoCheck(first: true));
    }
    _schedule(recheck);
  }

  void _schedule(Duration after) {
    _next?.cancel();
    if (!_isConnected) return;
    _next = Timer(after, () => unawaited(_recheck()));
  }

  Future<void> _recheck() async {
    if (!_isConnected || await _nodes().choice() != null) return;
    await _check.autoCheck();
  }

  Future<void> _onNetwork(String kind) async {
    final previous = _networkKind;
    _networkKind = kind;
    if (previous == null || previous == kind) return;
    // Scores of nodes in use belong to the old network.
    _check.clearOverrides();
    if (!_isConnected || await _nodes().choice() != null) return;
    _log('auto_network', {'from': previous, 'to': kind});
    await _check.autoCheck(first: true);
  }

  /// The diagnostics are complete: one comparison, then the next one later.
  Future<void> _onDone(bool first) async {
    if (!_isConnected || await _nodes().choice() != null) return;
    final value = _check.state.value;
    final measured = [
      for (final entry in value.speeds.entries)
        if (entry.value.works && _check.inMode(entry.key)) entry.key,
    ];
    if (measured.isEmpty) {
      // No speed anywhere: the lowest ping meanwhile, and soon again.
      final answered = [
        for (final entry in value.delays.entries)
          if (entry.value != null && _check.inMode(entry.key)) entry,
      ]..sort((a, b) => a.value!.compareTo(b.value!));
      if (answered.isNotEmpty && answered.first.key != active.value) {
        await _switchTo(answered.first.key, reason: 'lowest_ping');
      }
      _schedule(retryEmpty);
      return;
    }
    await _compare(first: first);
    _schedule(recheck);
  }

  /// One comparison of the node in use with the best one.
  Future<void> _compare({required bool first}) async {
    final best = _check.best();
    final current = active.value;
    final held = !first && _held;
    _log('auto_compare', {
      'first': first,
      'current': current,
      'currentScore': current == null ? null : _check.scoreOf(current),
      'best': best,
      'bestScore': best == null ? null : _check.scoreOf(best),
      'held': held,
    });
    if (best == null || best == current) return;
    if (!first && !_better(best, current)) return;
    if (held) {
      // Made when the hold ends, on the results of this check.
      _afterHold?.cancel();
      _afterHold = Timer(
        _heldUntil!.difference(_now()),
        () => unawaited(_compareAfterHold()),
      );
      return;
    }
    await _switchTo(best, reason: first ? 'first_check' : 'better');
  }

  Future<void> _compareAfterHold() async {
    if (!_isConnected || await _nodes().choice() != null) return;
    if (_check.running != null) return;
    await _compare(first: false);
  }

  bool _better(String node, String? current) {
    if (current == null) return true;
    final now = _check.scoreOf(current);
    return now <= 0 || _check.scoreOf(node) >= now * (1 + gain);
  }

  /// A node tapped in the list in «Автовыбор»: used as if chosen here, kept
  /// for [hold]. With the VPN off it is the one the VPN connects to.
  Future<void> useNode(String node) async {
    if (!_isConnected) {
      _check.prefer(node);
      return;
    }
    await _switchTo(node, reason: 'tap');
  }

  /// The traffic of the node in use looks bad ([FreedoomNodeWatchService]).
  Future<void> checkNow() => _dropCheck ??= _checkDrop()
      .catchError((Object _) {})
      .whenComplete(() => _dropCheck = null);

  Future<void> _checkDrop() async {
    if (!_isConnected || _held || _check.running != null) return;
    final nodes = _nodes();
    if (await nodes.choice() != null) return;
    final current = active.value;
    if (current == null) return;
    final speeds = await nodes.speedTest(names: [current]);
    final result = speeds[current];
    if (result == null) return;
    final base = _baseKbps;
    final dropped =
        !result.works ||
        (base != null && base > 0 && result.kbps <= base * dropRatio);
    _log('auto_drop', {
      'node': current,
      'kbps': result.kbps,
      'base': base,
      'dropped': dropped,
    });
    if (!dropped) return;
    // The node keeps the score it got while in use (owner, 21.12.2026).
    final settings = await nodes.settings();
    _check.setOverride(
      current,
      FreedoomNodeQuality(
        measured: true,
        delayMs: _check.state.value.delays[current],
        download: result,
      ).score(settings),
    );
    final best = _check.best();
    if (best != null && best != current && _better(best, current)) {
      await _switchTo(best, reason: 'drop');
    }
  }

  /// Moves the VPN to [node]: within the running group through the private
  /// Xray API, else into its group with a short restart.
  Future<void> _switchTo(
    String node, {
    required String reason,
    bool keep = false,
  }) async {
    final nodes = _nodes();
    final socket = await _socket();
    final groups = FreedoomRouteGroups.build(await nodes.xray());
    if (socket == null || groups.isEmpty) return;
    final running = FreedoomSubscriptionSource.runningGroup(
      groups,
      await nodes.groupChoice(),
      mode: await nodes.mode(),
    );
    String? tag;
    for (final member in groups[running].members) {
      if (member.name == node) tag = member.tag;
    }
    _chosen = node;
    if (!keep) _heldUntil = _now().add(hold);
    final speed = _check.state.value.speeds[node];
    _baseKbps = speed != null && speed.works ? speed.kbps : null;
    _log('switch', {'to': node, 'reason': reason, 'restart': tag == null});
    if (tag == null) {
      // Another group: other panel rules, so the profile differs.
      _moving = node;
      await _moveToGroup(node);
      return;
    }
    await _core.overrideBalancer(
      socket: socket,
      tag: FreedoomRouteGroups.balancerTag,
      target: tag,
    );
    active.value = node;
    _ask?.cancel();
  }

  /// The node in use: the manual one, the one switched to here, or asked
  /// from the running VPN (again every [askAgain] until it answers).
  Future<String?> readActive() async {
    if (!_isConnected || !_core.supported) return active.value = null;
    try {
      final nodes = _nodes();
      final choice = await nodes.choice();
      if (choice != null) return active.value = choice;
      final chosen = _chosen;
      if (chosen != null && active.value == chosen) return chosen;
      final socket = await _socket();
      final groups = FreedoomRouteGroups.build(await nodes.xray());
      String? name;
      if (socket != null && groups.isNotEmpty) {
        final running = FreedoomSubscriptionSource.runningGroup(
          groups,
          await nodes.groupChoice(),
          mode: await nodes.mode(),
        );
        final nameOf = {for (final m in groups[running].members) m.tag: m.name};
        final info = await _core.balancerInfo(
          socket: socket,
          tag: FreedoomRouteGroups.balancerTag,
        );
        name = nameOf[info?.override ?? info?.principle];
      }
      if (name != null) {
        active.value = name;
        _ask?.cancel();
      } else if (_isConnected && (_ask == null || !_ask!.isActive)) {
        _ask = Timer(askAgain, () => unawaited(readActive()));
      }
    } on Object {
      // The mark is a hint; the last known node stays.
    }
    return active.value;
  }
}
