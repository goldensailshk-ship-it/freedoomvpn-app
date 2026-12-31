import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/core/freedoom/traffic_watch.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/api_socket.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/link_service.dart';
import 'package:onexray/service/freedoom/net_map_service.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// «Автовыбор» while the VPN runs (owner, 21–25.12.2026, notes п. 21–41).
///
/// - While a check ([FreedoomServersCheckService.autoCheck]) runs, nothing
///   is switched; a VPN connected meanwhile takes the best of the nodes
///   measured so far. When the check decides, the node in use is compared
///   with the best one: after a first check the best one is used whatever
///   the gain; otherwise a node better by [gain] (score) takes over.
/// - Checks: any press of «Автовыбор»; the VPN connected and a change of
///   network go by scheme 2 ([FreedoomServersCheckService.networkCheck]:
///   the network's saved results, or a whole check). A change of network
///   pauses a running check; the new network counts after [networkSettle]
///   (the old one back: the check goes on); after a whole check for a
///   change of network the next one waits [networkGap].
/// - The traffic of the node in use looks bad ([checkNow], from
///   [FreedoomNodeWatchService], at most every 2 minutes) — scheme 3: the
///   connection first (Android's «стало хуже», a «разведка»); while it is
///   below [dropKeep] of the node's speed when chosen, the node is not
///   blamed and the connection is waited for; then the node is measured,
///   the result counts as a normal one, and at [dropRatio] or less a node
///   better by [gain] takes over.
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
    this._link,
    this.networkSettle = const Duration(seconds: 30),
    Future<FreedoomNetMap?> Function(String network)? netMap,
  }) : _netMap = netMap ?? _zoneMap,
       _nodes = nodes ?? FreedoomNodesService.new,
       _checkService = check,
       _core = core ?? FreedoomCoreClient(),
       _socket = socket ?? FreedoomApiSocket.path,
       _moveToGroup = moveToGroup ?? FreedoomSubscriptionSource.chooseGroup,
       _network = network ?? FreedoomNetworkService.instance.current,
       _now = now ?? DateTime.now;

  static final instance = FreedoomAutoSwitchService(
    store: FreedoomServices.instance.store,
    link: FreedoomLinkService.instance,
  );

  /// Android's «стало хуже» (scheme 3); `null` in tests.
  final FreedoomLinkService? _link;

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

  /// A new network counts when it holds this long (notes п. 41).
  final Duration networkSettle;

  /// After a whole check for a change of network, the next one waits.
  static const networkGap = Duration(minutes: 3);

  /// Scheme 3: the connection must be at least this share of the node's
  /// speed when chosen before the node is measured.
  static const dropKeep = 0.8;

  /// Scheme 3: Android's «стало хуже» this recent blames the connection.
  static const worseWindow = Duration(seconds: 30);

  /// Scheme 3: waiting for the connection, a «разведка» this often.
  static const dropWait = Duration(minutes: 2);

  /// The node in use is asked again until the VPN answers.
  static const askAgain = Duration(seconds: 30);

  /// Another node takes over when its score is this much better.
  static const gain = 0.25;

  /// The speed of the node in use counts as dropped at this share of the
  /// speed it had when chosen.
  static const dropRatio = 0.5;

  final FreedoomNodesService Function() _nodes;

  /// The map of working servers of the zone (`GET /app/net-map`).
  final Future<FreedoomNetMap?> Function(String network) _netMap;

  /// Only a zone of the mobile network (location permission): without it
  /// «Автовыбор» works as before (owner, 27.12.2026).
  static Future<FreedoomNetMap?> _zoneMap(String network) =>
      netMapQuery(network)?.containsKey('zone') ?? false
      ? FreedoomNetMapService.instance.forNetwork(network)
      : Future.value();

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
  Timer? _ask;

  /// A change of network waits [networkSettle]; the network before it.
  Timer? _settle;
  String? _pausedFrom;
  DateTime? _networkSince;

  /// When the last whole check for a change of network started.
  DateTime? _fullAt;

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

  /// Connected with no node assigned yet (notes п. 42).
  bool _unassigned = false;

  /// Pinged nodes that let a VPN connected without a node get one.
  static const firstNodes = 5;

  /// «Авария» (owner, 28.12.2026, notes п. 46): a «разведка» from this
  /// (50 КБ/с, kilobits per second) up to
  /// [FreedoomServersCheckService.slowKbps] (500 КБ/с) is too slow for the
  /// speed of the nodes but enough to find one that is alive: a ping of all
  /// and a «проба жизни» of the [emergencyTries] best by ping. Below it the
  /// connection is waited for.
  static const emergencyKbps = 400;
  static const emergencyTries = 6;

  /// At most one «Авария» per this.
  static const emergencyGap = Duration(minutes: 2);

  /// After this many searches in a row found no live node, the next one
  /// waits for Android's «стало лучше».
  static const searchTries = 10;

  /// A stall of the traffic this recent means the node in use does not work.
  static const deadWindow = Duration(minutes: 2);

  /// The last event of [FreedoomNodeWatchService] and when.
  FreedoomWatchEvent? _watchEvent;
  DateTime? _watchAt;
  DateTime? _emergencyAt;
  int _failedSearches = 0;
  DateTime? _failedAt;

  void _onCheck() {
    if (!_unassigned || !_isConnected) return;
    final delays = _check.state.value.delays;
    final answered = [
      for (final entry in delays.entries)
        if (entry.value != null && _check.inMode(entry.key)) entry.key,
    ];
    if (answered.length < firstNodes) return;
    _unassigned = false;
    final best = _check.best(null, answered) ?? _check.lowestPing();
    if (best == null) return;
    unawaited(() async {
      if (await _nodes().choice() != null || !_isConnected) return;
      await _switchTo(best, reason: 'first_five');
    }());
  }

  void start() {
    if (_listening != null || !_core.supported) return;
    final connection = _connection ?? ConnectionCoordinator.instance.state;
    _listening = connection;
    _check.state.addListener(_onCheck);
    _check.inUseNode = () => active.value;
    _subscriptions
      ..add(_check.autoDone.listen((first) => unawaited(_onDone(first))))
      ..add(_check.lowLink.listen((kbps) => unawaited(_onLowLink(kbps))))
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
    _check.state.removeListener(_onCheck);
    _listening?.removeListener(_onConnection);
    _listening = null;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _settle?.cancel();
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
    _ask?.cancel();
    if (!now) {
      _unassigned = false;
      active.value = null;
      _watchEvent = null;
      _failedSearches = 0;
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
    // A node tapped with the VPN off: the person chose it.
    final tapped = !same && _moving == null && _check.preferred != null;
    _moving = null;
    _check.prefer(null);
    if (same) {
      _log('auto_restore', {'node': saved.node, 'session': session});
      await _switchTo(saved.node, reason: 'restore');
    } else if (target != null) {
      await _switchTo(target, reason: 'connect');
    } else {
      // Connected before the check had results: the best of the first
      // [firstNodes] pinged nodes is assigned once (notes п. 42).
      _unassigned = true;
      await readActive();
      _onCheck();
    }
    // The App restarted in the same session and network: its results are
    // back, no check.
    final network = await _currentNetwork();
    if (tapped) {
      _guardedUntil = _now().add(tapGuard);
      return;
    }
    if (same && _check.hasResults && network == _checkedNetwork) return;
    if (_check.running == FreedoomCheckKind.auto || network == null) return;
    // Scheme 2 (owner, 25.12.2026): the network's saved results, or a
    // whole first check.
    if (await _mapFirst(network)) return;
    _log('auto_connect_check', {'network': network});
    await _networkCheck(network);
  }

  /// The map of the zone (owner, 27.12.2026): a server working now for
  /// other devices here needs only a «проба жизни», not a whole check.
  /// The node in use works and the map has it as working — nothing to do.
  /// `true`: the map decided; `false`: as before (no map, no server of the
  /// mode working in it, none alive).
  Future<bool> _mapFirst(String network) async {
    if (!_isConnected || await _nodes().choice() != null) return false;
    final FreedoomNetMap? map;
    try {
      map = await _netMap(network);
    } on Object {
      return false;
    }
    if (map == null) return false;
    final names = await _nodes().names();
    final working = map.order([
      for (final name in names)
        if (_check.inMode(name) && map.stateOf(name) == FreedoomNetMapState.ok)
          name,
    ]);
    _log('net_map', {
      'network': network,
      'scope': map.scope,
      'ok': working.length,
      'nodes': map.nodes.length,
    });
    if (working.isEmpty) return false;
    final current = active.value;
    if (current != null && working.contains(current) && !_dead(current)) {
      _log('auto_stay', {'node': current, 'reason': 'net_map', 'works': true});
      return true;
    }
    return _probeInOrder(current, working.take(aliveTries), reason: 'net_map');
  }

  Future<void> _networkCheck(String network, {bool decide = true}) async {
    final how = await _check.networkCheck(
      network,
      inUse: active.value,
      decide: decide,
    );
    if (how == FreedoomNetworkCheck.full) {
      _fullAt = _now();
    } else if (!decide) {
      await _afterSaved();
    }
  }

  Future<String?> _currentNetwork() async {
    try {
      return _networkNow = (await _network()).key;
    } on Object {
      return _networkNow;
    }
  }

  /// Another network (Wi-Fi ↔ mobile, another Wi-Fi, none): a running
  /// check pauses; the new network counts after [networkSettle] (owner,
  /// 25.12.2026). With the VPN off, connecting decides.
  Future<void> _onNetwork(String key) async {
    final previous = _networkNow;
    _networkNow = key;
    if (previous == null || previous == key) return;
    _networkSince = _now();
    if (_pausedFrom == key) {
      // The old network is back in time: the check goes on.
      _settle?.cancel();
      _pausedFrom = null;
      _check.resume();
      _log('auto_network', {'back': key});
      return;
    }
    if (_check.running != null) {
      _pausedFrom ??= previous;
      _check.pause();
    }
    _log('auto_network', {'from': previous, 'to': key});
    _settle?.cancel();
    _settle = Timer(networkSettle, () => unawaited(_settled(key)));
  }

  Future<void> _settled(String key) async {
    if (_networkNow != key) return;
    // Another network: the searches count again, the old stall is not of
    // this network.
    _failedSearches = 0;
    _watchEvent = null;
    if (_pausedFrom != null) {
      _pausedFrom = null;
      _check.stop();
    }
    if (key == 'none' || !_isConnected || await _nodes().choice() != null) {
      return;
    }
    if (await _mapFirst(key)) return;
    // At most one whole check for a change of network per [networkGap].
    final full = _fullAt;
    if (full != null) {
      final wait = networkGap - _now().difference(full);
      if (wait > Duration.zero) {
        final how = await _check.networkCheck(
          key,
          inUse: active.value,
          allowFull: false,
          decide: false,
        );
        if (how == FreedoomNetworkCheck.deferred) {
          _settle = Timer(wait, () => unawaited(_afterGap()));
        } else {
          await _afterSaved();
        }
        return;
      }
    }
    await _networkCheck(key, decide: false);
  }

  /// Saved results of a new network were taken while the VPN runs: the best
  /// of them only after a «проба жизни» (owner, 26.12.2026, notes п. 44).
  Future<void> _afterSaved() async {
    final current = active.value;
    if (current == null) {
      final best = _check.best();
      if (best != null) await _switchTo(best, reason: 'network');
      return;
    }
    // The node in use works: only a node better by [gain]; it does not:
    // any node alive now (owner, 28.12.2026, notes п. 46).
    await _moveAlive(current, reason: 'network', better: !_dead(current));
  }

  /// The gap is over: the network now, once it has held [networkSettle].
  Future<void> _afterGap() async {
    final key = _networkNow;
    final since = _networkSince;
    if (key == null) return;
    final held = since == null ? networkSettle : _now().difference(since);
    if (held < networkSettle) {
      _settle = Timer(networkSettle - held, () => unawaited(_afterGap()));
      return;
    }
    _fullAt = null;
    await _settled(key);
  }

  /// The check decided: one comparison.
  Future<void> _onDone(bool first) async {
    final network = _checkedNetwork = await _currentNetwork();
    final store = _store;
    if (store != null && network != null) {
      unawaited(store.write(networkKey, network).catchError((Object _) {}));
    }
    if (!_isConnected || await _nodes().choice() != null) return;
    await _compare(first: first);
  }

  /// One comparison of the node in use with the best one.
  Future<void> _compare({required bool first}) async {
    // No node with a working speed: the lowest ping.
    final best = _check.best() ?? _check.lowestPing();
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
    if (!_searchAllowed()) {
      _log('auto_search_wait', {'node': current, 'failed': _failedSearches});
      return;
    }
    final base = _baseKbps;
    // Scheme 3 (owner, 25.12.2026): the connection first.
    bool good(int? kbps) =>
        !_check.reconAvailable ||
        (kbps != null && (base == null || kbps >= base * dropKeep));
    // The traffic stopped altogether and the connection is in the band of
    // the «Авария»: find a live node now (notes п. 46).
    bool crash(int? kbps) => _band(kbps) == _Band.emergency && _stalled();
    bool cancelled() =>
        !_isConnected || active.value != current || _check.running != null;
    int? recon;
    var wait = _link?.worseWithin(worseWindow) ?? false;
    if (!wait) {
      recon = await _check.reconNow(stage: 'спад');
      wait = !good(recon);
    }
    if (wait && !crash(recon)) {
      _log('auto_drop_link', {'node': current, 'recon': recon, 'base': base});
      recon = await _check.waitLink(
        every: dropWait,
        ok: (kbps) => good(kbps) || crash(kbps),
        cancelled: cancelled,
        stage: 'спад',
      );
      if (recon == null || cancelled()) return;
    }
    if (!good(recon) && crash(recon)) {
      await _emergency(current, reason: 'drop', recon: recon);
      return;
    }
    final speeds = await nodes.speedTest(names: [current]);
    final result = speeds[current];
    if (result == null || cancelled()) return;
    final dropped =
        !result.works ||
        (base != null && base > 0 && result.kbps <= base * dropRatio);
    _log('auto_drop', {
      'node': current,
      'kbps': result.kbps,
      'base': base,
      'recon': recon,
      'dropped': dropped,
    });
    if (!dropped) {
      // A normal result of the node (owner, 24.12.2026, notes п. 40).
      await _check.record(current, result);
      return;
    }
    // Only to a node alive now (owner, 26.12.2026, notes п. 44); none: the
    // node stays, unmarked — the last one that carried the traffic.
    final moved = await _moveAlive(current, reason: 'drop', better: false);
    if (moved) await _check.record(current, result);
  }

  /// At most this many candidates by score get a «проба жизни» first.
  static const aliveTries = 3;

  /// The node in use does not work: none, no answer to the last ping in
  /// this zone, or its traffic stalled within [deadWindow].
  bool _dead(String? node) {
    if (node == null) return true;
    final delays = _check.state.value.delays;
    if (delays.containsKey(node) && delays[node] == null) return true;
    return _stalled();
  }

  bool _stalled() {
    final at = _watchAt;
    return _watchEvent == FreedoomWatchEvent.stall &&
        at != null &&
        _now().difference(at) <= deadWindow;
  }

  /// [FreedoomNodeWatchService] saw [event] on the node in use.
  void watchEvent(FreedoomWatchEvent event) {
    _watchEvent = event;
    _watchAt = _now();
    if (event != FreedoomWatchEvent.healthy) return;
    _failedSearches = 0;
    final current = active.value;
    if (current == null || !_isConnected) return;
    // It carries traffic: in this zone it works (owner, 28.12.2026).
    unawaited(
      () async {
        if (await _nodes().choice() != null) return;
        await _check.markWorking(current);
      }().catchError((Object _) {}),
    );
  }

  _Band _band(int? kbps) {
    if (!_check.reconAvailable) return _Band.normal;
    final value = kbps ?? 0;
    if (value >= FreedoomServersCheckService.slowKbps) return _Band.normal;
    if (value >= emergencyKbps) return _Band.emergency;
    return _Band.wait;
  }

  /// After [searchTries] fruitless searches in a row, only Android's
  /// «стало лучше» lets the next one run.
  bool _searchAllowed() {
    if (_failedSearches < searchTries) return true;
    final better = _link?.betterAt;
    final failed = _failedAt;
    return better != null && failed != null && better.isAfter(failed);
  }

  bool _searched(bool moved) {
    if (moved) {
      _failedSearches = 0;
    } else {
      _failedSearches++;
      _failedAt = _now();
    }
    return moved;
  }

  /// «Разведка» 2 of a check was below 500 КБ/с: an «Авария» when the VPN
  /// runs and its node does not work; otherwise nothing (notes п. 46).
  Future<void> _onLowLink(int? kbps) async {
    if (!_isConnected || await _nodes().choice() != null) return;
    final current = active.value;
    if (_band(kbps) != _Band.emergency || !_dead(current)) return;
    await _emergency(current, reason: 'low_link', recon: kbps);
  }

  /// «Авария» (owner, 28.12.2026, notes п. 46): a ping of the nodes of the
  /// mode not [tried], then a «проба жизни» of at most [emergencyTries] of
  /// them by ping; the first alive takes over. At most once per
  /// [emergencyGap]. Its results are not the network's history.
  Future<bool> _emergency(
    String? current, {
    required String reason,
    int? recon,
    Set<String> tried = const {},
  }) async {
    final at = _emergencyAt;
    if (at != null && _now().difference(at) < emergencyGap) {
      _log('emergency_skip', {'reason': reason});
      return false;
    }
    _emergencyAt = _now();
    final answered = await _pingAnswered(current, tried, recon);
    _log('emergency', {
      'reason': reason,
      'node': current,
      'КБ/с': recon == null ? null : (recon / 8).round(),
      'answered': answered.length,
    });
    final moved = await _probeInOrder(
      current,
      answered.take(emergencyTries),
      reason: 'emergency',
    );
    if (moved) _check.markFirst();
    return moved;
  }

  /// A quick ping of the nodes of the mode other than [current] and
  /// [tried]: those that answered, the best ping first.
  Future<List<String>> _pingAnswered(
    String? current,
    Set<String> tried,
    int? recon,
  ) async {
    final names = [
      for (final name in await _nodes().names())
        if (name != current && !tried.contains(name) && _check.inMode(name))
          name,
    ];
    final delays = await _check.pingNodes(names, reconKbps: recon);
    return [
      for (final entry in delays.entries)
        if (entry.value != null) entry.key,
    ]..sort((a, b) => delays[a]!.compareTo(delays[b]!));
  }

  /// A «проба жизни» (16 КБ in 8 s) of [candidates] one by one; the first
  /// alive takes over. [tried] gets every node probed.
  Future<bool> _probeInOrder(
    String? current,
    Iterable<String> candidates, {
    required String reason,
    Set<String>? tried,
  }) async {
    final nodes = _nodes();
    for (final candidate in candidates) {
      if (!_isConnected || active.value != current) return false;
      tried?.add(candidate);
      final probe = await nodes.aliveTest(candidate);
      final alive = FreedoomNodesService.isAlive(probe);
      _log('alive_probe', {
        'node': candidate,
        'alive': alive,
        'КБ': probe == null ? null : probe.bytes ~/ 1024,
        'ms': probe?.firstByteMs,
        'error': probe?.error,
        'reason': reason,
      });
      if (alive) {
        await _switchTo(candidate, reason: reason);
        return true;
      }
    }
    return false;
  }

  /// Moves from [current] to a node alive now (owner, 26–28.12.2026, notes
  /// п. 44, 46). [better]: the node in use works — only a node better by
  /// [gain], of the [aliveTries] best by score. Otherwise any live node:
  /// the [aliveTries] best by score; none alive and the connection good —
  /// a ping of all the others and a «проба жизни» of those that answered,
  /// the best ping first; the connection in the band of the «Авария» — an
  /// «Авария». `false`: none is alive, nothing moves.
  Future<bool> _moveAlive(
    String current, {
    required String reason,
    required bool better,
  }) async {
    final tried = <String>{current};
    final now = _check.scoreOf(current);
    if (better && now <= 0) {
      // It works and this zone has no score of it: nothing to compare with.
      _log('auto_stay', {'node': current, 'reason': reason, 'works': true});
      return false;
    }
    final candidates = [
      for (final name in _check.ranked())
        if (name != current &&
            (!better || _check.scoreOf(name) >= now * (1 + gain)))
          name,
    ].take(aliveTries).toList();
    if (await _probeInOrder(
      current,
      candidates,
      reason: reason,
      tried: tried,
    )) {
      return _searched(true);
    }
    if (better) {
      _log('auto_stay', {'node': current, 'reason': reason, 'works': true});
      return false;
    }
    if (!_isConnected || active.value != current) return false;
    // The connection or the nodes (notes п. 46, Н2).
    final recon = await _check.reconNow(stage: 'поиск');
    if (!_isConnected || active.value != current) return false;
    final band = _band(recon);
    var moved = false;
    if (band == _Band.normal) {
      final answered = await _pingAnswered(current, tried, recon);
      _log('auto_search', {
        'node': current,
        'reason': reason,
        'answered': answered.length,
      });
      moved = await _probeInOrder(
        current,
        answered,
        reason: 'search',
        tried: tried,
      );
    } else if (band == _Band.emergency) {
      moved = await _emergency(
        current,
        reason: reason,
        recon: recon,
        tried: tried,
      );
    }
    if (!moved) {
      _log('auto_stay', {
        'node': current,
        'reason': reason,
        'КБ/с': recon == null ? null : (recon / 8).round(),
      });
    }
    return _searched(moved);
  }

  /// Moves the VPN to [node]: within the running group through the private
  /// Xray API, else into its group with a short restart.
  Future<void> _switchTo(String node, {required String reason}) async {
    _unassigned = false;
    final nodes = _nodes();
    final socket = await _socket();
    final groups = FreedoomRouteGroups.build(await nodes.xray());
    if (socket == null || groups.isEmpty) {
      // Test build: why the VPN did not move (notes п. 46, Т6).
      _log('switch_failed', {
        'to': node,
        'reason': reason,
        'socket': socket != null,
        'groups': groups.length,
      });
      return;
    }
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
    final done = await _core.overrideBalancer(
      socket: socket,
      tag: FreedoomRouteGroups.balancerTag,
      target: tag,
    );
    if (!done) {
      _log('switch_failed', {'to': node, 'reason': reason, 'override': false});
    }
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

/// The connection by a «разведка» (notes п. 46): speeds can be measured;
/// an «Авария» can find a live node; only waiting.
enum _Band { normal, emergency, wait }
