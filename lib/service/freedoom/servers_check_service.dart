import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';

/// Which check runs: the buttons of «Ручной выбор» stay green while their
/// own check runs (owner, 21.12.2026).
enum FreedoomCheckKind {
  /// «Пинг»: green until the ping sorting is done.
  ping,

  /// «Пинг и скорость»: green until ping and speed are done.
  pingAndSpeed,

  /// «Автовыбор»: ping and the speed of the current mode, no button.
  auto,
}

/// What the servers screen shows of the current check.
@immutable
class FreedoomServersCheckState {
  const FreedoomServersCheckState({
    this.delays = const {},
    this.speeds = const {},
    this.pinging = false,
    this.speedNode,
    this.measuring = false,
    this.speedPending = false,
    this.kind,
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

  /// The check that runs now; `null` when none does.
  final FreedoomCheckKind? kind;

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
    FreedoomCheckKind? Function()? kind,
    DateTime? Function()? finishedAt,
    Object? Function()? error,
  }) => FreedoomServersCheckState(
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    pinging: pinging ?? this.pinging,
    speedNode: speedNode == null ? this.speedNode : speedNode(),
    measuring: measuring ?? this.measuring,
    speedPending: speedPending ?? this.speedPending,
    kind: kind == null ? this.kind : kind(),
    finishedAt: finishedAt == null ? this.finishedAt : finishedAt(),
    error: error == null ? this.error : error(),
  );
}

/// The server checks the person sees (owner, trial run 20–21.12.2026). They
/// live outside the screen: leaving the screen does not stop them.
///
/// «Ручной выбор»: «Пинг» measures the ping of all nodes; the speed of the
/// working nodes of the current mode follows [speedDelay] later or at once
/// when the App goes to the background. «Пинг и скорость» measures both at
/// once. «Автовыбор»: ping and at once the speed of the current mode.
///
/// Another app's VPN carries the App's traffic and would be measured
/// instead: before «Пинг», «Пинг и скорость» and the «Автовыбор» check it is
/// stopped by taking the VPN slot for a moment ([FreedoomVpnGuardClient]).
class FreedoomServersCheckService {
  FreedoomServersCheckService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    this.speedDelay = const Duration(seconds: 20),
    bool listenLifecycle = true,
    FreedoomVpnGuardClient? guard,
    bool Function()? ownVpnRunning,
    Future<FreedoomPingMethod> Function()? pingMethod,
  }) : _pingMethod = pingMethod ?? FreedoomModeService.instance.pingMethod,
       _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _listenLifecycle = listenLifecycle,
       _guard = guard ?? const FreedoomVpnGuardClient(),
       _ownVpnRunning = ownVpnRunning ?? _coordinatorRunning;

  static final instance = FreedoomServersCheckService();

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final Duration speedDelay;
  final bool _listenLifecycle;
  final FreedoomVpnGuardClient _guard;
  final bool Function() _ownVpnRunning;
  final Future<FreedoomPingMethod> Function() _pingMethod;
  AppLifecycleListener? _lifecycle;

  static bool _coordinatorRunning() {
    try {
      final phase = ConnectionCoordinator.instance.state.value.phase;
      return phase != ConnectionPhase.disconnected &&
          phase != ConnectionPhase.failed;
    } on Object {
      return false;
    }
  }

  /// Created with the first check: the App binding exists by then.
  void _listen() {
    if (_listenLifecycle && _lifecycle == null) {
      _lifecycle = AppLifecycleListener(onHide: _onBackground);
    }
  }

  final state = ValueNotifier(const FreedoomServersCheckState());

  /// «Автовыбор» while the VPN is off: the node it would choose now (best
  /// score of the current mode). One source for «будет выбран» on «Серверы»
  /// and «Главная».
  final predicted = ValueNotifier<String?>(null);

  Timer? _speedTimer;
  FreedoomNodesService? _pendingNodes;
  int _run = 0;
  FreedoomProbeSettings _settings = const FreedoomProbeSettings();
  Map<String, String> _groups = const {};
  String _mode = FreedoomServerGroup.foreign;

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

  void _set(FreedoomServersCheckState next) {
    state.value = next;
    predicted.value = _predict(next);
  }

  String? _predict(FreedoomServersCheckState value) {
    final russian = _groups.values.contains(FreedoomServerGroup.ru);
    String? best;
    var bestScore = 0.0;
    var bestDelay = 0;
    for (final entry in value.delays.entries) {
      final name = entry.key;
      if (russian && (_groups[name] ?? FreedoomServerGroup.foreign) != _mode) {
        continue;
      }
      final score = FreedoomNodeQuality(
        measured: true,
        delayMs: entry.value,
        download: value.speeds[name],
      ).score(_settings);
      if (score <= 0) continue;
      final delay = entry.value ?? 1 << 30;
      if (best == null ||
          score > bestScore ||
          (score == bestScore && delay < bestDelay)) {
        best = name;
        bestScore = score;
        bestDelay = delay;
      }
    }
    return best;
  }

  /// «Пинг»: stops another app's VPN first.
  Future<void> ping() => _check(FreedoomCheckKind.ping, clearForeign: true);

  /// «Пинг и скорость»: stops another app's VPN first.
  Future<void> pingAndSpeed() =>
      _check(FreedoomCheckKind.pingAndSpeed, clearForeign: true);

  /// «Автовыбор»: ping and at once the speed of the current mode; another
  /// app's VPN is stopped first.
  Future<void> autoCheck() =>
      _check(FreedoomCheckKind.auto, clearForeign: true);

  /// Another app's VPN would be measured instead of our servers: take the
  /// VPN slot for a moment so Android stops it. Never while ours runs.
  Future<void> _clearForeignVpn() async {
    if (_ownVpnRunning()) return;
    if (!await _guard.vpnActive()) return;
    await _guard.clearForeignVpn();
  }

  Future<void> _check(
    FreedoomCheckKind kind, {
    required bool clearForeign,
  }) async {
    if (state.value.measuring) return;
    _listen();
    _cancelPending();
    final run = ++_run;
    final nodes = _nodes();
    _set(FreedoomServersCheckState(measuring: true, pinging: true, kind: kind));
    try {
      _settings = await nodes.settings();
      _groups = await nodes.serverGroups();
      _mode = await nodes.mode();
      // «Ручной выбор»: the chosen method («Ping Freedoom» by default);
      // «Автовыбор»: the method used so far (owner, 21.12.2026).
      final method = kind == FreedoomCheckKind.auto
          ? FreedoomPingMethod.classic
          : await _pingMethod();
      if (clearForeign) await _clearForeignVpn();
      if (run != _run) return;
      final delays = await FreedoomNodesService.foreground(
        () => nodes.quickTest(
          method: method,
          onProgress: (delays) {
            if (run == _run) _set(state.value.copyWith(delays: delays));
          },
          isCancelled: () => run != _run,
        ),
      );
      if (run != _run) return;
      _set(state.value.copyWith(delays: delays, pinging: false));
      if (!nodes.canTestSpeed) {
        await _finish(run);
        return;
      }
      switch (kind) {
        case FreedoomCheckKind.pingAndSpeed:
          await _speed(nodes, run, all: true);
        case FreedoomCheckKind.auto:
          await _speed(nodes, run, all: false);
        case FreedoomCheckKind.ping:
          // «Пинг» is done: its button turns back; the speed comes later.
          _pendingNodes = nodes;
          _set(
            state.value.copyWith(
              measuring: false,
              speedPending: true,
              kind: () => null,
            ),
          );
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
          kind: () => null,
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
    final russian = _groups.values.contains(FreedoomServerGroup.ru);
    final delays = state.value.delays;
    final names = [
      for (final entry in delays.entries)
        if (entry.value != null &&
            (all ||
                !russian ||
                (_groups[entry.key] ?? FreedoomServerGroup.foreign) == _mode))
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
    if (run == _run) await _finish(run);
  }

  Future<void> _finish(int run) async {
    final value = state.value;
    try {
      await _history.record({
        for (final name in value.delays.keys)
          name: FreedoomNodeQuality(
            measured: true,
            delayMs: value.delays[name],
            download: value.speeds[name],
          ),
      }, _settings);
    } on Exception {
      // The history is a hint; the results on the screen stay.
    }
    if (run != _run) return;
    _set(
      state.value.copyWith(
        measuring: false,
        pinging: false,
        speedNode: () => null,
        kind: () => null,
        finishedAt: DateTime.now,
      ),
    );
  }

  /// App start (owner, 21.12.2026). The last mode decides:
  /// - «Автовыбор»: another app's VPN is stopped, then ping and speed;
  /// - «Ручной выбор»: ping, but only while no other app's VPN runs (that
  ///   one stays on until «Подключение», «Пинг» or «Пинг и скорость»).
  Future<void> startupCheck({Future<String?> Function()? choice}) async {
    try {
      final node = await (choice ?? _nodes().choice)();
      final names = await _nodes().names();
      if (names.isEmpty) return;
      if (node == null) {
        await autoCheck();
        return;
      }
      if (!_ownVpnRunning() && await _guard.vpnActive()) return;
      await _check(FreedoomCheckKind.ping, clearForeign: false);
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
