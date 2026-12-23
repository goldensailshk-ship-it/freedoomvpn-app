import 'dart:async';
import 'dart:convert';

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
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// «Автовыбор» while the VPN runs (owner, 21–22.12.2026, notes п. 21–36).
///
/// - While the diagnostics ([FreedoomServersCheckService.autoCheck]) run,
///   nothing is switched; a VPN connected meanwhile takes the best of the
///   nodes measured so far. When they are complete, the node in use is
///   compared with the best one once: after a first check (any press of
///   «Автовыбор», connecting in another network than the last check's, a
///   change of network while connected) the best one is used whatever the
///   gain; after the others a node better by [gain] (score) takes over.
/// - Diagnostics run on those events only (no timer, none when the App
///   opens), and again after [retryEmpty] when one found no node with a
///   measured speed (then the node with the lowest ping is used meanwhile).
/// - The traffic of the node in use looks bad ([checkNow], from
///   [FreedoomNodeWatchService], at most every 2 minutes): its speed is
///   measured; at [dropRatio] of the speed it had when chosen or less, it
///   keeps that lower score, and a node better by [gain] takes over.
/// - A node tapped in the list is used as if chosen here ([useNode]); for
///   [tapGuard] a traffic drop does not move away from it.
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
    this._store,
  }) : _nodes = nodes ?? FreedoomNodesService.new,
       _checkService = check,
       _core = core ?? FreedoomCoreClient(),
       _socket = socket ?? FreedoomApiSocket.path,
       _moveToGroup = moveToGroup ?? FreedoomSubscriptionSource.chooseGroup,
       _network = network ?? FreedoomNetworkService.instance.current,
       _now = now ?? DateTime.now;

  static final instance = FreedoomAutoSwitchService(
    store: FreedoomServices.instance.store,
  );

  /// On the phone (owner, 24.12.2026, notes п. 39): the node in use for the
  /// VPN session that runs and the network of the last check, so that
  /// after Android restarts the App the node is known at once and the same
  /// network needs no new check. `null`: memory only.
  final FreedoomStore? _store;
  static const activeKey = 'auto_active';
  static const networkKey = 'auto_checked_network';

  /// A node tapped in «Автовыбор» is not left for a traffic drop this long
  /// (owner, 22.12.2026).
  static const tapGuard = Duration(minutes: 2);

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

  /// The network now and the one of the last complete diagnostics (a Wi-Fi
  /// or a mobile operator, [FreedoomNetworkService] keys).
  String? _networkNow;
  String? _checkedNetwork;

  /// The node switched to here.
  String? _chosen;

  /// The node a restart into its group was for: used when it reconnects.
  String? _moving;
  DateTime? _guardedUntil;

  /// The speed the node in use had when it was chosen.
  int? _baseKbps;
  Future<void>? _dropCheck;

  void start() {
    if (_listening != null || !_core.supported) return;
    final connection = _connection ?? ConnectionCoordinator.instance.state;
    _listening = connection;
    _subscriptions
      ..add(_check.autoDone.listen((first) => unawaited(_onDone(first))))
      ..add(
        (_networkChanges ?? FreedoomNetworkService.instance.changes).listen(
          (info) => unawaited(_onNetwork(info.key)),
        ),
      );
    unawaited(
      _network()
          .then((info) => _networkNow ??= info.key)
          .catchError((Object _) => ''),
    );
    // Test build: when the App (re)started, for the journal (notes п. 39).
    _log('app_start', {'phase': connection.value.phase.name});
    if (_store == null) {
      connection.addListener(_onConnection);
      _onConnection();
      return;
    }
    unawaited(
      _restore().whenComplete(() {
        if (_listening != connection) return;
        connection.addListener(_onConnection);
        _onConnection();
      }),
    );
  }

  /// The saved node in use: ([session], node).
  ({int? session, String node})? _saved;

  Future<void> _restore() async {
    final store = _store!;
    try {
      await _check.restore();
      _checkedNetwork ??= await store.read(networkKey);
      final raw = await store.read(activeKey);
      if (raw != null) {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        final node = json['node'];
        if (node is String) {
          _saved = (session: (json['session'] as num?)?.toInt(), node: node);
        }
      }
    } on Object {
      // Nothing saved: the VPN is asked, and a check runs as before.
    }
  }

  /// The VPN session: when it started (kept by the coordinator across App
  /// restarts).
  int? get _session =>
      _listening?.value.runtime?.startedAt.microsecondsSinceEpoch;

  void _saveActive(String node) {
    final store = _store;
    if (store == null) return;
    _saved = (session: _session, node: node);
    unawaited(
      store
          .write(activeKey, jsonEncode({'session': _session, 'node': node}))
          .catchError((Object _) {}),
    );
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
  }

  bool get _isConnected => _listening?.value.phase == ConnectionPhase.connected;

  bool get _guarded => _guardedUntil != null && _now().isBefore(_guardedUntil!);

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
    if (!now) {
      active.value = null;
      return;
    }
    unawaited(_onConnected().catchError((Object _) {}));
  }

  Future<void> _onConnected() async {
    final nodes = _nodes();
    final choice = await nodes.choice();
    if (choice != null) {
      active.value = choice;
      return;
    }
    // The App restarted while this VPN session ran: its saved node, set
    // again in the VPN (notes п. 39).
    final saved = _saved;
    final session = _session;
    final same =
        _moving == null &&
        saved != null &&
        (session == null || saved.session == session) &&
        (await nodes.names()).contains(saved.node);
    // «Автовыбор»: the node it would choose (or the one a restart into its
    // group was for).
    final target = same ? saved.node : _moving ?? _check.predicted.value;
    _moving = null;
    _check.prefer(null);
    if (same) {
      _log('auto_restore', {'node': saved.node, 'session': session});
      await _switchTo(saved.node, reason: 'restore');
    } else if (target != null) {
      await _switchTo(target, reason: 'connect');
    } else {
      await readActive();
    }
    // A check only in another network than the last one's (owner,
    // 22.12.2026): the same network gives the same results.
    final network = await _currentNetwork();
    final stale = !_check.hasResults || network != _checkedNetwork;
    if (_check.running == FreedoomCheckKind.auto || stale) {
      _log('auto_connect_check', {
        'network': network,
        'checked': _checkedNetwork,
      });
      unawaited(_check.autoCheck(first: true));
    }
  }

  Future<String?> _currentNetwork() async {
    try {
      return _networkNow = (await _network()).key;
    } on Object {
      return _networkNow;
    }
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

  /// Another network (Wi-Fi ↔ mobile, or another Wi-Fi): a first check
  /// while connected; with the VPN off, connecting checks (owner,
  /// 22.12.2026).
  Future<void> _onNetwork(String key) async {
    final previous = _networkNow;
    _networkNow = key;
    if (previous == null || previous == key) return;
    // Scores of nodes in use belong to the old network.
    _check.clearOverrides();
    if (!_isConnected || await _nodes().choice() != null) return;
    _log('auto_network', {'from': previous, 'to': key});
    await _check.autoCheck(first: true);
  }

  /// The diagnostics are complete: one comparison, then the next one later.
  Future<void> _onDone(bool first) async {
    final network = _checkedNetwork = await _currentNetwork();
    final store = _store;
    if (store != null && network != null) {
      unawaited(store.write(networkKey, network).catchError((Object _) {}));
    }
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
  }

  /// One comparison of the node in use with the best one.
  Future<void> _compare({required bool first}) async {
    final best = _check.best();
    final current = active.value;
    _log('auto_compare', {
      'first': first,
      'current': current,
      'currentScore': current == null ? null : _check.scoreOf(current),
      'best': best,
      'bestScore': best == null ? null : _check.scoreOf(best),
    });
    if (best == null || best == current) return;
    if (!first && !_better(best, current)) return;
    await _switchTo(best, reason: first ? 'first_check' : 'better');
  }

  bool _better(String node, String? current) {
    if (current == null) return true;
    final now = _check.scoreOf(current);
    return now <= 0 || _check.scoreOf(node) >= now * (1 + gain);
  }

  /// A node tapped in the list in «Автовыбор»: used as if chosen here; for
  /// [tapGuard] a traffic drop does not move away from it. With the VPN off
  /// it is the one the VPN connects to.
  Future<void> useNode(String node) async {
    if (!_isConnected) {
      _check.prefer(node);
      return;
    }
    await _switchTo(node, reason: 'tap');
    _guardedUntil = _now().add(tapGuard);
  }

  /// The traffic of the node in use looks bad ([FreedoomNodeWatchService]).
  Future<void> checkNow() => _dropCheck ??= _checkDrop()
      .catchError((Object _) {})
      .whenComplete(() => _dropCheck = null);

  Future<void> _checkDrop() async {
    if (!_isConnected || _guarded || _check.running != null) return;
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
  Future<void> _switchTo(String node, {required String reason}) async {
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
    _guardedUntil = null;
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
    _saveActive(node);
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
      int? running;
      ({String? override, String? principle})? info;
      if (socket != null && groups.isNotEmpty) {
        running = FreedoomSubscriptionSource.runningGroup(
          groups,
          await nodes.groupChoice(),
          mode: await nodes.mode(),
        );
        final nameOf = {for (final m in groups[running].members) m.tag: m.name};
        info = await _core.balancerInfo(
          socket: socket,
          tag: FreedoomRouteGroups.balancerTag,
        );
        name = nameOf[info?.override ?? info?.principle];
      }
      // Test build: why the node in use is (not) known (notes п. 39).
      _log('active_read', {
        'socket': socket != null,
        'groups': groups.length,
        'group': running,
        'answered': info != null,
        'override': info?.override,
        'principle': info?.principle,
        'node': name,
      });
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
