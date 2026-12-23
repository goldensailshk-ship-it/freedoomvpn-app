import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';
import 'package:onexray/service/freedoom/test_log.dart';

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
/// once. Pressing the green button of the running check stops it; the
/// other button stops it and starts its own check.
///
/// «Автовыбор» (diagnostics, owner, 21.12.2026): «Ping Freedoom» of all
/// nodes; as soon as 5 nodes of the current mode answered, their speed is
/// measured and the best of them is announced ([picks]: the VPN moves to it
/// when connected); then the other nodes are checked, and [autoDone] tells
/// the automatic choice to compare the node in use with the best.
///
/// Another app's VPN carries the App's traffic and would be measured
/// instead: before «Пинг», «Пинг и скорость» and the «Автовыбор» check it is
/// stopped by taking the VPN slot for a moment ([FreedoomVpnGuardClient]).
class FreedoomServersCheckService {
  FreedoomServersCheckService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    this.speedDelay = const Duration(seconds: 20),
    this._listenLifecycle = true,
    FreedoomVpnGuardClient? guard,
    bool Function()? ownVpnRunning,
    Future<FreedoomPingMethod> Function()? pingMethod,
    this.autoPingMethod = FreedoomPingMethod.freedoom,
    this._store,
    FreedoomBackgroundClient? background,
  }) : _background = background ?? const FreedoomBackgroundClient(),
       _pingMethod = pingMethod ?? FreedoomModeService.instance.pingMethod,
       _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _guard = guard ?? const FreedoomVpnGuardClient(),
       _ownVpnRunning = ownVpnRunning ?? _coordinatorRunning;

  static final instance = FreedoomServersCheckService(
    store: FreedoomServices.instance.store,
  );

  /// The last results on the phone (owner, 24.12.2026, notes п. 39): after
  /// Android restarts the App they are shown again at once and «Автовыбор»
  /// needs no new check in the same network. `null`: kept in memory only.
  final FreedoomStore? _store;
  static const lastKey = 'servers_last_check';

  /// Android: the speed step of «Пинг» runs in a foreground service, so it
  /// finishes when the App is minimized or closed (owner, 23.12.2026, notes
  /// п. 37). Elsewhere (and when the service cannot start) the App measures
  /// it itself.
  final FreedoomBackgroundClient _background;

  /// The job of the speed service now: its id, the nodes service that made
  /// it, how many of its results are taken, the poll.
  String? _jobId;
  FreedoomNodesService? _jobNodes;
  int _jobTaken = 0;
  Timer? _jobPoll;
  static const jobPoll = Duration(seconds: 1);

  /// A job whose progress is older than this has stopped (one node takes
  /// at most about a minute: the test addresses in turn).
  static const jobStale = Duration(minutes: 3);

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final Duration speedDelay;
  final bool _listenLifecycle;
  final FreedoomVpnGuardClient _guard;
  final bool Function() _ownVpnRunning;
  final Future<FreedoomPingMethod> Function() _pingMethod;

  /// «Автовыбор» measures the ping by «Ping Freedoom» (owner, 21.12.2026).
  final FreedoomPingMethod autoPingMethod;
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

  /// «Автовыбор»: its check is complete; `true` for a first check (after
  /// «Автовыбор» was pressed, the App opened, the VPN connected or the
  /// network changed): its best node is used whatever the gain (owner,
  /// 22.12.2026).
  Stream<bool> get autoDone => _autoDone.stream;
  final _autoDone = StreamController<bool>.broadcast();

  /// The running diagnostics is a first check.
  bool _first = false;

  /// Scores a node got while in use (its speed dropped): they stand in for
  /// the check's score (owner, 21.12.2026), until the network changes.
  final Map<String, double> _overrides = {};

  /// A node chosen by hand in «Автовыбор» while the VPN is off: it is the
  /// one the VPN connects to.
  String? _preferred;

  Timer? _speedTimer;
  FreedoomNodesService? _pendingNodes;
  int _run = 0;
  FreedoomProbeSettings _settings = const FreedoomProbeSettings();
  Map<String, String> _groups = const {};
  String _mode = FreedoomServerGroup.foreign;

  /// Whether any check has results (or one runs now).
  bool get hasResults =>
      state.value.measuring ||
      state.value.speedPending ||
      state.value.delays.isNotEmpty;

  /// The nodes «Автовыбор» chooses from: those of the current mode (all
  /// when the configuration has no Russian servers).
  bool inMode(String name) {
    final russian = _groups.values.contains(FreedoomServerGroup.ru);
    return !russian || (_groups[name] ?? FreedoomServerGroup.foreign) == _mode;
  }

  /// Score 0–1 of [name] by the last check (or its score while in use).
  double scoreOf(String name) {
    final override = _overrides[name];
    if (override != null) return override;
    final value = state.value;
    if (!value.delays.containsKey(name)) return 0;
    return FreedoomNodeQuality(
      measured: true,
      delayMs: value.delays[name],
      download: value.speeds[name],
    ).score(_settings);
  }

  /// Scores of every checked node.
  Map<String, double> scores() => {
    for (final name in state.value.delays.keys) name: scoreOf(name),
  };

  /// The score [name] got while in use; `null` forgets it.
  void setOverride(String name, double? score) {
    if (score == null) {
      _overrides.remove(name);
    } else {
      _overrides[name] = score;
    }
    _set(state.value);
  }

  /// A new network: the scores of nodes in use are forgotten.
  void clearOverrides() {
    if (_overrides.isEmpty) return;
    _overrides.clear();
    _set(state.value);
  }

  /// «Автовыбор», VPN off: a node tapped in the list is the one to use.
  void prefer(String? name) {
    _preferred = name;
    predicted.value = _predict(state.value);
  }

  void _set(FreedoomServersCheckState next) {
    state.value = next;
    predicted.value = _predict(next);
  }

  String? _predict(FreedoomServersCheckState value) {
    final preferred = _preferred;
    if (preferred != null) return preferred;
    return best(value);
  }

  /// The node of the current mode with the best score; among equal scores
  /// the lower ping. [among]: only these.
  String? best([FreedoomServersCheckState? value, Iterable<String>? among]) {
    value ??= state.value;
    final only = among?.toSet();
    String? best;
    var bestScore = 0.0;
    var bestDelay = 0;
    for (final entry in value.delays.entries) {
      final name = entry.key;
      if (!inMode(name) || (only != null && !only.contains(name))) continue;
      final score = scoreOf(name);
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

  /// «Пинг»: stops another app's VPN first. Pressed again while its check
  /// runs (the button is green): stops it.
  Future<void> ping() => _press(FreedoomCheckKind.ping);

  /// «Пинг и скорость»: as [ping].
  Future<void> pingAndSpeed() => _press(FreedoomCheckKind.pingAndSpeed);

  Future<void> _press(FreedoomCheckKind kind) async {
    if (state.value.measuring && state.value.kind == kind) {
      stop();
      return;
    }
    if (kind == FreedoomCheckKind.ping && _background.supported) {
      // Started while the App is open: Android allows it only then.
      unawaited(_background.speedPrepare());
    }
    await _check(kind, clearForeign: true);
  }

  /// «Автовыбор» diagnostics; another app's VPN is stopped first. Another
  /// running check gives way; a running diagnostics goes on ([first] marks
  /// it as a first check).
  Future<void> autoCheck({bool first = false}) async {
    if (state.value.measuring && state.value.kind == FreedoomCheckKind.auto) {
      _first = _first || first;
      return;
    }
    _first = first;
    await _check(FreedoomCheckKind.auto, clearForeign: true);
  }

  /// The kind of the check that runs now, if any.
  FreedoomCheckKind? get running =>
      state.value.measuring ? state.value.kind : null;

  /// Stops the running check (and a waiting speed step); the results so far
  /// stay on the screen.
  void stop() {
    final value = state.value;
    if (!value.measuring && !value.speedPending) return;
    _run++;
    _cancelPending();
    _set(
      value.copyWith(
        measuring: false,
        pinging: false,
        speedPending: false,
        speedNode: () => null,
        kind: () => null,
      ),
    );
    unawaited(_save());
  }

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
    stop();
    _listen();
    _cancelPending();
    final run = ++_run;
    unawaited(_startTraffic());
    final nodes = _nodes();
    final previous = state.value;
    _set(
      FreedoomServersCheckState(
        measuring: true,
        pinging: true,
        kind: kind,
        finishedAt: previous.finishedAt,
      ),
    );
    try {
      _settings = await nodes.settings();
      _groups = await nodes.serverGroups();
      _mode = await nodes.mode();
      // «Ручной выбор»: the chosen method («Ping Freedoom» by default);
      // «Автовыбор»: «Ping Freedoom» (owner, 21.12.2026).
      final method = kind == FreedoomCheckKind.auto
          ? autoPingMethod
          : await _pingMethod();
      if (clearForeign) await _clearForeignVpn();
      if (run != _run) return;
      if (kind == FreedoomCheckKind.auto) {
        await _diagnose(nodes, run, method);
        return;
      }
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
          break;
        case FreedoomCheckKind.ping:
          // «Пинг» is done: its button turns back; the speed comes later.
          if (await _startJob(nodes, run)) return;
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
      _stopJob();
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
    if (_jobId != null) {
      await _background.speedNow();
      return;
    }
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
    _stopJob();
  }

  void _stopJob() {
    _jobPoll?.cancel();
    _jobPoll = null;
    if (_jobId == null) return;
    _jobId = null;
    _jobNodes = null;
    unawaited(_background.speedStop());
  }

  /// «Пинг»: its speed step goes to the speed service (Android). `false`:
  /// the App measures it itself.
  Future<bool> _startJob(FreedoomNodesService nodes, int run) async {
    if (!_background.supported) return false;
    final names = _answered(all: false);
    if (names.isEmpty) {
      await _background.speedStop();
      await _finish(run);
      return true;
    }
    final job = await nodes.speedJob(names);
    if (run != _run) return true;
    final id = '${DateTime.now().microsecondsSinceEpoch}';
    _jobId = id;
    _jobNodes = nodes;
    _jobTaken = 0;
    _set(
      state.value.copyWith(
        measuring: false,
        speedPending: true,
        kind: () => null,
      ),
    );
    await _save();
    final started = await _background.speedStart({
      ...job,
      'id': id,
      'delayMs': speedDelay.inMilliseconds,
    });
    if (!started) {
      _jobId = null;
      _jobNodes = null;
      return false;
    }
    _watchJob(run);
    return true;
  }

  void _watchJob(int run) {
    _jobPoll?.cancel();
    _jobPoll = Timer.periodic(jobPoll, (_) => unawaited(_readJob(run)));
  }

  bool _reading = false;

  Future<void> _readJob(int run) async {
    if (_reading) return;
    _reading = true;
    try {
      final id = _jobId;
      final nodes = _jobNodes;
      if (id == null || nodes == null || run != _run) {
        _jobPoll?.cancel();
        return;
      }
      final progress = await _background.speedRead();
      if (progress == null || progress['id'] != id || run != _run) return;
      _takeResults(progress, nodes);
      if (progress['started'] == true && state.value.speedPending) {
        _set(state.value.copyWith(measuring: true, speedPending: false));
      }
      final current = progress['current'] as String?;
      if (state.value.speedNode != current) {
        _set(state.value.copyWith(speedNode: () => current));
      }
      // The service ended without finishing (Android stopped it): what
      // came is the result.
      final at = progress['at'];
      final stale =
          at is int &&
          DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)) >
              jobStale;
      if (progress['done'] == true || stale) {
        _jobPoll?.cancel();
        _jobPoll = null;
        _jobId = null;
        _jobNodes = null;
        await _finish(run);
      }
    } on Object {
      // Read again on the next tick.
    } finally {
      _reading = false;
    }
  }

  /// New results of the job into the check, counted as check traffic.
  void _takeResults(Map<String, Object?> progress, FreedoomNodesService nodes) {
    final results = (progress['results'] as List?) ?? const [];
    if (results.length <= _jobTaken) return;
    final speeds = {...state.value.speeds};
    for (final raw in results.skip(_jobTaken)) {
      final entry = Map<String, Object?>.from(raw as Map);
      final name = entry['name'] as String;
      final result = FreedoomCoreClient.probeResponse(entry['response']);
      nodes.countTraffic(result.bytes);
      final url = entry['url'];
      if (!result.noData && url is String) nodes.confirmDownloadUrl(url);
      final previous = speeds[name];
      if (previous == null ||
          (result.works && (!previous.works || result.kbps > previous.kbps))) {
        speeds[name] = result;
      }
    }
    _jobTaken = results.length;
    _set(state.value.copyWith(speeds: speeds));
  }

  /// Speed of the nodes that answered step 1, the best ping first: every
  /// node with [all], else those of the current mode.
  Future<void> _speed(
    FreedoomNodesService nodes,
    int run, {
    required bool all,
  }) async {
    await _measureSpeed(nodes, run, _answered(all: all));
    if (run == _run) await _finish(run);
  }

  /// Nodes that answered step 1 (of the current mode unless [all]), the
  /// best ping first.
  List<String> _answered({required bool all, Set<String> skip = const {}}) {
    final delays = state.value.delays;
    return [
      for (final entry in delays.entries)
        if (entry.value != null &&
            !skip.contains(entry.key) &&
            (all || inMode(entry.key)))
          entry.key,
    ]..sort((a, b) => delays[a]!.compareTo(delays[b]!));
  }

  Future<void> _measureSpeed(
    FreedoomNodesService nodes,
    int run,
    List<String> names,
  ) async {
    if (names.isEmpty) return;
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
  }

  /// How many nodes answer before «Автовыбор» measures their speed and
  /// picks one (owner, 21.12.2026).
  static const firstNodes = 5;

  /// «Автовыбор» diagnostics (see the class description).
  Future<void> _diagnose(
    FreedoomNodesService nodes,
    int run,
    FreedoomPingMethod method,
  ) async {
    void progress(Map<String, int?> delays) {
      if (run == _run) {
        _set(state.value.copyWith(delays: {...state.value.delays, ...delays}));
      }
    }

    int answered(Map<String, int?> delays) => [
      for (final entry in delays.entries)
        if (entry.value != null && inMode(entry.key)) entry.key,
    ].length;

    final all = await nodes.names();
    final first = await FreedoomNodesService.foreground(
      () => nodes.quickTest(
        method: method,
        onProgress: progress,
        isCancelled: () => run != _run,
        enough: (delays) => answered(delays) >= firstNodes,
      ),
    );
    if (run != _run) return;
    final rest = [
      for (final name in all)
        if (!first.containsKey(name)) name,
    ];
    if (rest.isEmpty) _set(state.value.copyWith(pinging: false));
    if (nodes.canTestSpeed) {
      // The VPN connected meanwhile takes the best of these ([predicted]);
      // a working VPN is switched only when the check is complete.
      final early = _answered(all: false).take(firstNodes).toList();
      await _measureSpeed(nodes, run, early);
      if (run != _run) return;
      if (rest.isNotEmpty) {
        _set(state.value.copyWith(pinging: true, speedNode: () => null));
        await FreedoomNodesService.foreground(
          () => nodes.quickTest(
            method: method,
            names: rest,
            onProgress: progress,
            isCancelled: () => run != _run,
          ),
        );
        if (run != _run) return;
        _set(state.value.copyWith(pinging: false));
      }
      await _measureSpeed(
        nodes,
        run,
        _answered(all: false, skip: {...state.value.speeds.keys, ...early}),
      );
      if (run != _run) return;
    } else if (rest.isNotEmpty) {
      await FreedoomNodesService.foreground(
        () => nodes.quickTest(
          method: method,
          names: rest,
          onProgress: progress,
          isCancelled: () => run != _run,
        ),
      );
      if (run != _run) return;
    }
    _set(state.value.copyWith(pinging: false));
    await _finish(run);
    if (run == _run) _autoDone.add(_first);
  }

  /// Test build: bytes and time of each check, in the journal (notes п. 36).
  DateTime? _startedAt;
  int? _startBytes;

  Future<void> _startTraffic() async {
    _startedAt = DateTime.now();
    _startBytes = null;
    if (!freedoomTestBuild) return;
    try {
      _startBytes =
          (await FreedoomTelemetryService.instance.traffic()).dayBytes;
    } on Object {
      // The journal line goes without the bytes.
    }
  }

  Future<void> _logTraffic(FreedoomServersCheckState value) async {
    if (!freedoomTestBuild) return;
    try {
      final started = _startedAt;
      final before = _startBytes;
      final after =
          (await FreedoomTelemetryService.instance.traffic()).dayBytes;
      await FreedoomTestLog.instance.add('check_traffic', {
        'kind': value.kind?.name,
        if (value.kind == FreedoomCheckKind.auto) 'first': _first,
        'bytes': before == null || after < before ? null : after - before,
        'seconds': started == null
            ? null
            : DateTime.now().difference(started).inSeconds,
        'pinged': value.delays.length,
        'speeds': value.speeds.length,
      });
    } on Object {
      // The journal is a hint.
    }
  }

  Future<void> _finish(int run) async {
    final value = state.value;
    unawaited(_logTraffic(value));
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
    await _save();
  }

  Future<void> _save() async {
    final store = _store;
    final value = state.value;
    if (store == null || value.delays.isEmpty) return;
    try {
      await store.write(
        lastKey,
        jsonEncode({
          'delays': value.delays,
          'speeds': {
            for (final entry in value.speeds.entries)
              entry.key: entry.value.toJson(),
          },
          'finishedAt': value.finishedAt?.millisecondsSinceEpoch,
          'job': ?_jobId,
          'jobTaken': _jobTaken,
        }),
      );
    } on Object {
      // Kept in memory.
    }
  }

  /// The results saved last, shown again after the App restarted; nothing
  /// when a check runs or results are on the screen already.
  Future<void> restore() async {
    final store = _store;
    if (store == null || hasResults) return;
    try {
      final raw = await store.read(lastKey);
      if (raw == null || hasResults) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final delays = {
        for (final entry in (json['delays'] as Map).entries)
          entry.key as String: (entry.value as num?)?.toInt(),
      };
      final speeds = {
        for (final entry in ((json['speeds'] as Map?) ?? const {}).entries)
          entry.key as String: FreedoomProbeResult.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          ),
      };
      final finished = json['finishedAt'];
      final nodes = _nodes();
      _settings = await nodes.settings();
      _groups = await nodes.serverGroups();
      _mode = await nodes.mode();
      if (hasResults) return;
      _set(
        FreedoomServersCheckState(
          delays: delays,
          speeds: speeds,
          finishedAt: finished is int
              ? DateTime.fromMillisecondsSinceEpoch(finished)
              : null,
        ),
      );
      final job = json['job'];
      if (job is String) {
        await _resumeJob(job, nodes, (json['jobTaken'] as num?)?.toInt() ?? 0);
      }
    } on Object {
      // Nothing saved, or another format: the next check fills the list.
    }
  }

  /// The App was closed while the speed service measured «Пинг»: its
  /// results so far, and the rest as it goes on.
  Future<void> _resumeJob(
    String id,
    FreedoomNodesService nodes,
    int taken,
  ) async {
    if (!_background.supported) return;
    final progress = await _background.speedRead();
    if (progress == null || progress['id'] != id) return;
    final run = ++_run;
    _jobId = id;
    _jobNodes = nodes;
    _jobTaken = taken;
    _set(
      state.value.copyWith(
        measuring: progress['started'] == true,
        speedPending: progress['started'] != true,
      ),
    );
    await _readJob(run);
    if (_jobId != null) _watchJob(run);
  }

  /// App start (owner, 21–22.12.2026). The last mode decides:
  /// - «Автовыбор»: nothing;
  /// - «Ручной выбор»: ping, but only while no other app's VPN runs (that
  ///   one stays on until «Подключение», «Пинг» or «Пинг и скорость»).
  Future<void> startupCheck({Future<String?> Function()? choice}) async {
    try {
      final node = await (choice ?? _nodes().choice)();
      final names = await _nodes().names();
      if (names.isEmpty) return;
      // «Автовыбор»: no check when the App opens (owner, 22.12.2026); it
      // runs on «Автовыбор», on connecting in another network and on a
      // change of network.
      if (node == null) return;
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
