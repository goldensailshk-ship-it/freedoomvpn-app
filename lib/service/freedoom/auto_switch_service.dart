import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/switch_policy.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/api_socket.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/test_log.dart';
import 'package:onexray/core/freedoom/test_build.dart';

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
/// When the best node is in another group (other panel rules), the App
/// moves to that group with a short restart, at most every
/// `switch_back_minutes`. In manual mode it only suggests another node.
/// Android for now.
class FreedoomAutoSwitchService {
  FreedoomAutoSwitchService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    FreedoomCoreClient? core,
    Future<String?> Function()? socket,
    Future<void> Function(String node)? moveToGroup,
    this._connection,
    DateTime Function()? now,
    math.Random? random,
    void Function(
      Map<String, int?> delays,
      Map<String, FreedoomProbeResult> speeds,
    )?
    onResults,
  }) : _onResults = onResults ?? FreedoomServersCheckService.instance.adopt,
       _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _core = core ?? FreedoomCoreClient(),
       _socket = socket ?? FreedoomApiSocket.path,
       _moveToGroup = moveToGroup ?? FreedoomSubscriptionSource.chooseGroup,
       _now = now ?? DateTime.now,
       _random = random ?? math.Random();

  static final instance = FreedoomAutoSwitchService();

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final FreedoomCoreClient _core;
  final Future<String?> Function() _socket;
  final Future<void> Function(String node) _moveToGroup;
  final ValueListenable<ConnectionView>? _connection;
  final DateTime Function() _now;
  final math.Random _random;

  /// The servers screen shows the latest background check («Автовыбор»).
  final void Function(
    Map<String, int?> delays,
    Map<String, FreedoomProbeResult> speeds,
  )
  _onResults;

  /// The node the VPN uses now (automatic or manual); `null` while
  /// disconnected or not known yet. The servers screen marks it.
  final active = ValueNotifier<String?>(null);

  final _suggestions = StreamController<FreedoomSwitchSuggestion>.broadcast();
  Stream<FreedoomSwitchSuggestion> get suggestions => _suggestions.stream;

  var _state = const FreedoomSwitchState();
  DateTime? _groupSwitchAt;
  List<int> _backgroundMinutes = const [10, 15];
  Timer? _timer;
  bool _connected = false;
  Future<void>? _running;
  ValueListenable<ConnectionView>? _listening;
  Map<String, String> _nameOfTag = const {};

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
    if (!connected) {
      active.value = null;
      return;
    }
    _state = const FreedoomSwitchState();
    unawaited(_run(initial: true));
    unawaited(_readActiveSoon());
  }

  /// After (re)connecting the VPN's API needs a moment; the node in use is
  /// asked a few times so the screens show it (trial run 21.12.2026: the
  /// mark disappeared after a reconnect).
  Future<void> _readActiveSoon() async {
    for (final seconds in const [1, 3, 8, 20]) {
      await Future<void>.delayed(Duration(seconds: seconds));
      if (!_connected) return;
      if (await readActive() != null) return;
    }
  }

  void _schedule() {
    _timer?.cancel();
    final low = _backgroundMinutes.first;
    final high = _backgroundMinutes.last;
    final minutes = low + _random.nextInt(math.max(1, high - low + 1));
    _timer = Timer(Duration(minutes: minutes), () => unawaited(_run()));
  }

  /// Asks the running VPN which node it uses and updates [active].
  Future<String?> readActive() async {
    if (!_connected || !_core.supported) return active.value = null;
    try {
      final nodes = _nodes();
      final choice = await nodes.choice();
      if (choice != null) return active.value = choice;
      final socket = await _socket();
      if (socket == null) return active.value;
      final groups = FreedoomRouteGroups.build(await nodes.xray());
      if (groups.isEmpty) return active.value;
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
      final name = nameOf[info?.override ?? info?.principle];
      if (name != null) active.value = name;
    } on Object {
      // The mark is a hint; the last known node stays.
    }
    return active.value;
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

  static bool _yield() => FreedoomNodesService.foregroundBusy;

  Future<void> _step({required bool initial, int? top}) async {
    final nodes = _nodes();
    final socket = await _socket();
    if (socket == null) return;
    final groups = FreedoomRouteGroups.build(await nodes.xray());
    if (groups.isEmpty) return;
    final choice = await nodes.choice();
    final settings = await nodes.settings();
    _backgroundMinutes = settings.backgroundMinutes;

    // The running profile is the running group (automatic) or the pinned
    // node's group (manual); its members are switched without a restart.
    final running = FreedoomSubscriptionSource.runningGroup(
      groups,
      await nodes.groupChoice(),
      mode: await nodes.mode(),
    );
    final members = choice == null
        ? groups[running].members
        : [
            for (final group in groups)
              for (final member in group.members)
                if (member.name == choice) member,
          ];
    if (members.isEmpty) return;
    final tagOf = {for (final m in members) m.name: m.tag};
    final nameOf = {for (final m in members) m.tag: m.name};
    _nameOfTag = nameOf;
    // Only nodes of the running server group (owner decision of
    // 17.12.2026: «Зарубежный интернет» never moves to Russian servers and
    // back). Within it, both modes compare with every node: in manual mode
    // a suggestion means a reconnect anyway; in automatic mode another
    // route group is a short restart, used when the running one has
    // nothing better.
    final serverGroup = choice == null
        ? groups[running].serverGroup
        : groups
              .firstWhere(
                (group) => group.members.any((m) => m.name == choice),
                orElse: () => groups[running],
              )
              .serverGroup;
    final checked = [
      for (final group in groups)
        if (group.serverGroup == serverGroup)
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
    if (current != null) active.value = current;

    if (!initial) {
      // The person is checking on the servers screen: that check owns the
      // Xray lock now; this one is cut short and not recorded.
      if (_yield()) return;
      final delays = await nodes.quickTest(isCancelled: _yield);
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
      final downloads = await nodes.speedTest(
        names: probeNames,
        isCancelled: _yield,
      );
      if (_yield()) return;
      _onResults(delays, downloads);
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

    if (freedoomTestBuild) {
      unawaited(
        FreedoomTestLog.instance.add('auto_check', {
          'initial': initial,
          'watch': top != null,
          'manual': choice,
          'current': current,
          'scores': {
            for (final e in scores.entries)
              e.key: double.parse(e.value.toStringAsFixed(3)),
          },
          'limited': [
            for (final name in checked)
              if (records[name]?.limited ?? false) name,
          ],
        }),
      );
    }

    if (choice != null) {
      final limited = records[choice]?.limited ?? false;
      final better = scores.entries
          .where((e) => e.key != choice && e.value > 0)
          .fold<MapEntry<String, double>?>(
            null,
            (best, e) => best == null || e.value > best.value ? e : best,
          );
      if (limited && better != null) {
        if (freedoomTestBuild) {
          unawaited(
            FreedoomTestLog.instance.add('suggest', {
              'from': choice,
              'to': better.key,
            }),
          );
        }
        _suggestions.add(FreedoomSwitchSuggestion(choice, better.key));
      }
      return;
    }

    if (initial) {
      // On connect: the best node of the running group by history, if known.
      final best = scores.entries
          .where((e) => e.value > 0 && tagOf.containsKey(e.key))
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
    final target = decision.target;
    if (target == null || tagOf.containsKey(target)) {
      _state = decision.state;
      if (target != null) await _switch(socket, tagOf[target]!);
      return;
    }

    // The best node is in another group: a restart, so not more often than
    // `switch_back_minutes`; a limited node is left within its group then.
    final now = _now();
    final groupAllowed =
        _groupSwitchAt == null ||
        now.difference(_groupSwitchAt!) >=
            Duration(minutes: settings.switchBackMinutes);
    if (groupAllowed) {
      _groupSwitchAt = now;
      _state = decision.state;
      if (freedoomTestBuild) {
        unawaited(
          FreedoomTestLog.instance.add('group_move', {
            'from': current,
            'to': target,
          }),
        );
      }
      await _moveToGroup(target);
      return;
    }
    if (records[current]?.limited ?? false) {
      final inGroup = [
        for (final entry in scores.entries)
          if (entry.key != current &&
              entry.value > 0 &&
              tagOf.containsKey(entry.key))
            entry,
      ]..sort((a, b) => b.value.compareTo(a.value));
      if (inGroup.isNotEmpty) {
        _state = FreedoomSwitchState(
          lastSwitchAt: now,
          leftNode: current,
          leftAt: now,
        );
        await _switch(socket, tagOf[inGroup.first.key]!);
      }
    }
  }

  Future<void> _switch(String socket, String tag) async {
    final name = _nameOfTag[tag];
    if (freedoomTestBuild) {
      unawaited(FreedoomTestLog.instance.add('switch', {'to_tag': tag}));
    }
    await _core.overrideBalancer(
      socket: socket,
      tag: FreedoomRouteGroups.balancerTag,
      target: tag,
    );
    if (name != null) active.value = name;
  }
}
