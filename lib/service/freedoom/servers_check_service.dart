import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';

/// What the servers screen shows of the check the person started.
@immutable
class FreedoomServersCheckState {
  const FreedoomServersCheckState({
    this.delays = const {},
    this.speeds = const {},
    this.pinging = false,
    this.speedNode,
    this.measuring = false,
    this.speedPending = false,
    this.finishedAt,
    this.error,
  });

  /// Step 1 medians; a present key with `null` = no answer.
  final Map<String, int?> delays;

  /// Step 2 downloads.
  final Map<String, FreedoomProbeResult> speeds;

  /// Step 1 runs.
  final bool pinging;

  /// The node whose speed is measured now.
  final String? speedNode;

  /// Step 1 or step 2 runs.
  final bool measuring;

  /// «Пинг» is done; the speed waits for [FreedoomServersCheckService.speedDelay]
  /// or for the App to go to the background.
  final bool speedPending;

  /// When the last check ended (results are fresh for a while).
  final DateTime? finishedAt;
  final Object? error;

  FreedoomServersCheckState copyWith({
    Map<String, int?>? delays,
    Map<String, FreedoomProbeResult>? speeds,
    bool? pinging,
    String? Function()? speedNode,
    bool? measuring,
    bool? speedPending,
    DateTime? Function()? finishedAt,
    Object? Function()? error,
  }) => FreedoomServersCheckState(
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    pinging: pinging ?? this.pinging,
    speedNode: speedNode == null ? this.speedNode : speedNode(),
    measuring: measuring ?? this.measuring,
    speedPending: speedPending ?? this.speedPending,
    finishedAt: finishedAt == null ? this.finishedAt : finishedAt(),
    error: error == null ? this.error : error(),
  );
}

/// The check of the servers screen (owner, trial run 20.12.2026). It lives
/// outside the screen: leaving the screen does not stop it.
///
/// «Пинг»: step 1 for all nodes; the person can choose at once. The speed of
/// every working node of the current mode follows [speedDelay] later, or at
/// once when the App goes to the background, so the colours become those
/// of the full score. «Пинг и скорость»: step 1, then the speed at once.
class FreedoomServersCheckService {
  FreedoomServersCheckService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    this.speedDelay = const Duration(seconds: 20),
    bool listenLifecycle = true,
  }) : _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _listenLifecycle = listenLifecycle;

  static final instance = FreedoomServersCheckService();

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final Duration speedDelay;
  final bool _listenLifecycle;
  AppLifecycleListener? _lifecycle;

  /// Created with the first check: the App binding exists by then.
  void _listen() {
    if (_listenLifecycle && _lifecycle == null) {
      _lifecycle = AppLifecycleListener(onHide: _onBackground);
    }
  }

  final state = ValueNotifier(const FreedoomServersCheckState());

  Timer? _speedTimer;
  FreedoomNodesService? _pendingNodes;
  int _run = 0;

  /// «Автовыбор»: results younger than this are shown instead of a new
  /// check on entering the servers screen.
  static const fresh = Duration(minutes: 10);

  bool get isFresh {
    final at = state.value.finishedAt;
    return state.value.measuring ||
        state.value.speedPending ||
        (at != null && DateTime.now().difference(at) < fresh);
  }

  /// A background check of «Автовыбор» finished: the screen shows it,
  /// unless the person's own check runs or waits.
  void adopt(
    Map<String, int?> delays,
    Map<String, FreedoomProbeResult> speeds,
  ) {
    final value = state.value;
    if (value.measuring || value.speedPending) return;
    _set(
      value.copyWith(
        delays: {...value.delays, ...delays},
        speeds: {...value.speeds, ...speeds},
        finishedAt: DateTime.now,
        error: () => null,
      ),
    );
  }

  void _set(FreedoomServersCheckState next) => state.value = next;

  /// «Пинг».
  Future<void> ping() => _check(speedNow: false);

  /// «Пинг и скорость».
  Future<void> pingAndSpeed() => _check(speedNow: true);

  /// «Автовыбор» without fresh results: one quick ping, no speed.
  Future<void> pingOnly() => _check(speedNow: false, speed: false);

  Future<void> _check({required bool speedNow, bool speed = true}) async {
    if (state.value.measuring) return;
    _listen();
    _cancelPending();
    final run = ++_run;
    final nodes = _nodes();
    _set(const FreedoomServersCheckState(measuring: true, pinging: true));
    try {
      final delays = await FreedoomNodesService.foreground(
        () => nodes.quickTest(
          onProgress: (delays) {
            if (run == _run) _set(state.value.copyWith(delays: delays));
          },
          isCancelled: () => run != _run,
        ),
      );
      if (run != _run) return;
      _set(state.value.copyWith(delays: delays, pinging: false));
      if (!nodes.canTestSpeed || !speed) {
        await _finish(nodes, run);
        return;
      }
      if (speedNow) {
        await _speed(nodes, run, all: true);
      } else {
        _pendingNodes = nodes;
        _set(state.value.copyWith(measuring: false, speedPending: true));
        _speedTimer = Timer(speedDelay, startPendingSpeed);
      }
    } on Exception catch (error) {
      if (run != _run) return;
      _set(
        state.value.copyWith(
          measuring: false,
          pinging: false,
          speedPending: false,
          speedNode: () => null,
          finishedAt: DateTime.now,
          error: () => error,
        ),
      );
    }
  }

  void _onBackground() {
    if (state.value.speedPending) unawaited(startPendingSpeed());
  }

  /// The delayed speed step of «Пинг», now (timer, App in background).
  Future<void> startPendingSpeed() async {
    final nodes = _pendingNodes;
    if (nodes == null || !state.value.speedPending) return;
    _cancelPending();
    final run = _run;
    _set(state.value.copyWith(measuring: true, speedPending: false));
    try {
      await _speed(nodes, run, all: false);
    } on Exception catch (error) {
      if (run != _run) return;
      _set(
        state.value.copyWith(
          measuring: false,
          speedNode: () => null,
          finishedAt: DateTime.now,
          error: () => error,
        ),
      );
    }
  }

  void _cancelPending() {
    _speedTimer?.cancel();
    _speedTimer = null;
    _pendingNodes = null;
  }

  /// Speed of the nodes that answered step 1, the best ping first: every
  /// node with [all], else those of the current mode.
  Future<void> _speed(
    FreedoomNodesService nodes,
    int run, {
    required bool all,
  }) async {
    final groups = await nodes.serverGroups();
    final mode = await nodes.mode();
    final russian = groups.values.contains(FreedoomServerGroup.ru);
    final delays = state.value.delays;
    final names = [
      for (final entry in delays.entries)
        if (entry.value != null &&
            (all ||
                !russian ||
                (groups[entry.key] ?? FreedoomServerGroup.foreign) == mode))
          entry.key,
    ]..sort((a, b) => delays[a]!.compareTo(delays[b]!));
    await FreedoomNodesService.foreground(
      () => nodes.speedTest(
        names: names,
        onStart: (name) {
          if (run == _run) _set(state.value.copyWith(speedNode: () => name));
        },
        onResult: (name, result) {
          if (run == _run) {
            _set(
              state.value.copyWith(
                speeds: {...state.value.speeds, name: result},
              ),
            );
          }
        },
        isCancelled: () => run != _run,
      ),
    );
    if (run == _run) await _finish(nodes, run);
  }

  Future<void> _finish(FreedoomNodesService nodes, int run) async {
    final value = state.value;
    try {
      final settings = await nodes.settings();
      await _history.record({
        for (final name in value.delays.keys)
          name: FreedoomNodeQuality(
            measured: true,
            delayMs: value.delays[name],
            download: value.speeds[name],
          ),
      }, settings);
    } on Exception {
      // The history is a hint; the results on the screen stay.
    }
    if (run != _run) return;
    _set(
      state.value.copyWith(
        measuring: false,
        pinging: false,
        speedNode: () => null,
        finishedAt: DateTime.now,
      ),
    );
  }

  /// App start in «Ручной выбор» (owner, 21.12.2026): the servers are
  /// measured when the App opens, not on entering the servers screen.
  /// «Автовыбор» measures in the background by itself.
  Future<void> startupCheck({Future<String?> Function()? choice}) async {
    try {
      final node = await (choice ?? _nodes().choice)();
      if (node == null) return;
      final names = await _nodes().names();
      if (names.isEmpty) return;
      await ping();
    } on Object {
      // The person can still press «Пинг».
    }
  }

  /// Stops the check (a new subscription, tests).
  void reset() {
    _run++;
    _cancelPending();
    _set(const FreedoomServersCheckState());
  }

  @visibleForTesting
  void dispose() {
    reset();
    _lifecycle?.dispose();
  }
}
