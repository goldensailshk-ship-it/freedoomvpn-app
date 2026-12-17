import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/switch_policy.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/api_socket.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';

/// Suggestion in manual mode: the chosen node is limited, [better] works.
class FreedoomSwitchSuggestion {
  const FreedoomSwitchSuggestion(this.current, this.better);

  final String current;
  final String better;
}

/// Automatic node choice while the VPN runs (plan п. 7.3): on connect the
/// best node of this network by history; then a background check every
/// `background_minutes` (random in the range) and a switch by
/// [FreedoomSwitchPolicy] through the private Xray API, without a restart.
/// In manual mode it only suggests another node. Android for now.
class FreedoomAutoSwitchService {
  FreedoomAutoSwitchService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    FreedoomCoreClient? core,
    Future<String?> Function()? socket,
    this._connection,
    DateTime Function()? now,
    math.Random? random,
  }) : _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _core = core ?? FreedoomCoreClient(),
       _socket = socket ?? FreedoomApiSocket.path,
       _now = now ?? DateTime.now,
       _random = random ?? math.Random();

  static final instance = FreedoomAutoSwitchService();

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final FreedoomCoreClient _core;
  final Future<String?> Function() _socket;
  final ValueListenable<ConnectionView>? _connection;
  final DateTime Function() _now;
  final math.Random _random;

  final _suggestions = StreamController<FreedoomSwitchSuggestion>.broadcast();
  Stream<FreedoomSwitchSuggestion> get suggestions => _suggestions.stream;

  var _state = const FreedoomSwitchState();
  List<int> _backgroundMinutes = const [10, 15];
  Timer? _timer;
  bool _connected = false;
  Future<void>? _running;
  ValueListenable<ConnectionView>? _listening;

  void start() {
    if (_listening != null || !_core.supported) return;
    final connection = _connection ?? ConnectionCoordinator.instance.state;
    _listening = connection;
    connection.addListener(_onConnection);
    _onConnection();
  }

  void stop() {
    _listening?.removeListener(_onConnection);
    _listening = null;
    _timer?.cancel();
    _timer = null;
  }

  void _onConnection() {
    final connected = _listening?.value.phase == ConnectionPhase.connected;
    if (connected == _connected) return;
    _connected = connected;
    _timer?.cancel();
    _timer = null;
    if (!connected) return;
    _state = const FreedoomSwitchState();
    unawaited(_run(initial: true));
  }

  void _schedule() {
    _timer?.cancel();
    final low = _backgroundMinutes.first;
    final high = _backgroundMinutes.last;
    final minutes = low + _random.nextInt(math.max(1, high - low + 1));
    _timer = Timer(Duration(minutes: minutes), () => unawaited(_run()));
  }

  /// One automatic step now (tests and the timer).
  Future<void> check({bool initial = false}) => _run(initial: initial);

  /// The traffic of the current node looks bad (plan п. 7.2, «Наблюдение
  /// за текущей нодой»): step 1 for all, step 2 for the current node and
  /// the [watchTop] best, then the usual decision.
  Future<void> checkNow() => _run(top: watchTop);

  static const watchTop = 2;

  Future<void> _run({bool initial = false, int? top}) =>
      _running ??= _step(initial: initial, top: top)
          .catchError((Object _) {})
          .whenComplete(() {
            _running = null;
            if (_connected) _schedule();
          });

  Future<void> _step({required bool initial, int? top}) async {
    final nodes = _nodes();
    final socket = await _socket();
    if (socket == null) return;
    final groups = FreedoomRouteGroups.build(await nodes.xray());
    if (groups.isEmpty) return;
    final choice = await nodes.choice();
    final settings = await nodes.settings();
    _backgroundMinutes = settings.backgroundMinutes;

    // The running profile is the first group (automatic) or the pinned
    // node's group (manual); its members are the switch candidates.
    final members = choice == null
        ? groups.first.members
        : [
            for (final group in groups)
              for (final member in group.members)
                if (member.name == choice) member,
          ];
    if (members.isEmpty) return;
    final tagOf = {for (final m in members) m.name: m.tag};
    final nameOf = {for (final m in members) m.tag: m.name};
    // Manual mode compares the chosen node with every node (a suggestion
    // means a reconnect anyway); automatic mode with its own group.
    final checked = choice == null
        ? tagOf.keys.toList()
        : [
            for (final group in groups)
              for (final member in group.members) member.name,
          ];

    String? current;
    if (choice != null) {
      current = choice;
    } else {
      final info = await _core.balancerInfo(
        socket: socket,
        tag: FreedoomRouteGroups.balancerTag,
      );
      current = nameOf[info?.override ?? info?.principle];
    }

    if (!initial) {
      final delays = await nodes.quickTest();
      final ranked = [
        for (final name in checked)
          if (delays[name] != null) name,
      ]..sort((a, b) => delays[a]!.compareTo(delays[b]!));
      final probeNames = {
        ...(top == null ? ranked : ranked.where((n) => n != current)).take(
          top ?? settings.topN,
        ),
        ?current,
      };
      final downloads = await nodes.speedTest(names: probeNames);
      await _history.record({
        for (final name in checked)
          name: FreedoomNodeQuality(
            measured: delays.containsKey(name),
            delayMs: delays[name],
            download: downloads[name],
          ),
      }, settings);
    }

    final records = await _history.current();
    final scores = {
      for (final name in checked)
        name: records[name]?.limited ?? false
            ? 0.0
            : records[name]?.score ?? 0.0,
    };

    if (choice != null) {
      final limited = records[choice]?.limited ?? false;
      final better = scores.entries
          .where((e) => e.key != choice && e.value > 0)
          .fold<MapEntry<String, double>?>(
            null,
            (best, e) => best == null || e.value > best.value ? e : best,
          );
      if (limited && better != null) {
        _suggestions.add(FreedoomSwitchSuggestion(choice, better.key));
      }
      return;
    }

    if (initial) {
      // On connect: the best node of this network by history, if known.
      final best = scores.entries
          .where((e) => e.value > 0)
          .fold<MapEntry<String, double>?>(
            null,
            (best, e) => best == null || e.value > best.value ? e : best,
          );
      if (best != null && best.key != current) {
        await _switch(socket, tagOf[best.key]!);
        _state = FreedoomSwitchState(lastSwitchAt: _now());
      }
      return;
    }

    if (current == null) return;
    final decision = FreedoomSwitchPolicy.decide(
      current: current,
      currentLimited: records[current]?.limited ?? false,
      scores: scores,
      state: _state,
      settings: settings,
      now: _now(),
    );
    _state = decision.state;
    final target = decision.target;
    if (target != null) await _switch(socket, tagOf[target]!);
  }

  Future<void> _switch(String socket, String tag) => _core.overrideBalancer(
    socket: socket,
    tag: FreedoomRouteGroups.balancerTag,
    target: tag,
  );
}
