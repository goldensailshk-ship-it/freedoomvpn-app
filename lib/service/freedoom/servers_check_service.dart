import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/recon.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/link_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// Which check runs: the buttons of «Ручной выбор» stay green while their
/// own check runs (owner, 21.12.2026).
enum FreedoomCheckKind {
  /// «Пинг»: «разведка» 1 and the ping (owner, 25.12.2026).
  ping,

  /// «Пинг и скорость»: the whole check, as «Автовыбор».
  pingAndSpeed,

  /// «Автовыбор»: the whole check of the current mode, no button.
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
    this.waiting = false,
    this.reconning = false,
    this.kind,
    this.finishedAt,
    this.error,
  });

  /// Ping medians; a present key with `null` = no answer.
  final Map<String, int?> delays;

  /// Speed probes.
  final Map<String, FreedoomProbeResult> speeds;

  /// The ping runs.
  final bool pinging;

  /// The node whose speed is measured now.
  final String? speedNode;

  /// The check runs.
  final bool measuring;

  /// The connection is slow: the speed waits for it to get better (Android's
  /// «стало лучше» or a timer, then a «разведка»).
  final bool waiting;

  /// A «разведка» (the connection without the VPN) runs.
  final bool reconning;

  /// The check that runs now; `null` when none does.
  final FreedoomCheckKind? kind;

  /// When the last check ended.
  final DateTime? finishedAt;
  final Object? error;

  FreedoomServersCheckState copyWith({
    Map<String, int?>? delays,
    Map<String, FreedoomProbeResult>? speeds,
    bool? pinging,
    String? Function()? speedNode,
    bool? measuring,
    bool? waiting,
    bool? reconning,
    FreedoomCheckKind? Function()? kind,
    DateTime? Function()? finishedAt,
    Object? Function()? error,
  }) => FreedoomServersCheckState(
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    pinging: pinging ?? this.pinging,
    speedNode: speedNode == null ? this.speedNode : speedNode(),
    measuring: measuring ?? this.measuring,
    waiting: waiting ?? this.waiting,
    reconning: reconning ?? this.reconning,
    kind: kind == null ? this.kind : kind(),
    finishedAt: finishedAt == null ? this.finishedAt : finishedAt(),
    error: error == null ? this.error : error(),
  );
}

/// What [FreedoomServersCheckService.networkCheck] did.
enum FreedoomNetworkCheck {
  /// Results of this network younger than [FreedoomServersCheckService.freshAge].
  fresh,

  /// Results up to [FreedoomServersCheckService.usableAge] old, and a
  /// «разведка» showed the connection as it was.
  confirmed,

  /// A whole check.
  full,

  /// A whole check was needed but not allowed now.
  deferred,
}

/// The server checks (owner, trial run 20–25.12.2026, notes п. 41). They
/// live outside the screen: leaving the screen does not stop them.
///
/// A check: «разведка» 1 (the connection without the VPN) sizes the ping
/// window; the ping runs as a sliding window, every result at once (in a
/// known network the best nodes first, else at random); «Пинг» ends here.
/// «Разведка» 2: below [slowKbps] the speed is not measured (the choice is
/// by ping) until the connection gets better; then the speed of the node in
/// use and of the others by ping, one at a time; Android's «стало хуже»
/// pauses it for a «разведка». «Разведка» 3: below [poorKbps] nodes of
/// [poorKbps] and less are measured again later. The results are kept per
/// network ([networkCheck]).
///
/// Another app's VPN carries the App's traffic and would be measured
/// instead: before a check it is stopped by taking the VPN slot for a
/// moment ([FreedoomVpnGuardClient]).
class FreedoomServersCheckService {
  FreedoomServersCheckService({
    FreedoomNodesService Function()? nodes,
    FreedoomNodeHistoryService? history,
    FreedoomVpnGuardClient? guard,
    bool Function()? ownVpnRunning,
    Future<FreedoomPingMethod> Function()? pingMethod,
    this.autoPingMethod = FreedoomPingMethod.freedoom,
    this._store,
    FreedoomBackgroundClient? background,
    this._recon,
    this._link,
    this._network,
    DateTime Function()? now,
    math.Random? random,
  }) : _background = background ?? const FreedoomBackgroundClient(),
       _now = now ?? DateTime.now,
       _random = random ?? math.Random(),
       _pingMethod = pingMethod ?? FreedoomModeService.instance.pingMethod,
       _nodes = nodes ?? FreedoomNodesService.new,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _guard = guard ?? const FreedoomVpnGuardClient(),
       _ownVpnRunning = ownVpnRunning ?? _coordinatorRunning;

  static final instance = FreedoomServersCheckService(
    store: FreedoomServices.instance.store,
    recon: AppPlatform.isAndroid ? const FreedoomRecon() : null,
    link: FreedoomLinkService.instance,
    network: () async => (await FreedoomNetworkService.instance.current()).key,
  );

  /// The results per network on the phone (notes п. 39, 41).
  final FreedoomStore? _store;
  static const networksKey = 'servers_by_network';

  /// Networks whose results are kept.
  static const keptNetworks = 12;

  /// The App keeps working while a check runs (a foreground service).
  final FreedoomBackgroundClient _background;

  /// «Разведка»; `null` (tests, desktop): the connection counts as good.
  final FreedoomRecon? _recon;
  final FreedoomLinkService? _link;
  final Future<String> Function()? _network;
  final DateTime Function() _now;
  final math.Random _random;

  final FreedoomNodesService Function() _nodes;
  final FreedoomNodeHistoryService _history;
  final FreedoomVpnGuardClient _guard;
  final bool Function() _ownVpnRunning;
  final Future<FreedoomPingMethod> Function() _pingMethod;

  /// «Автовыбор» measures the ping by «Ping Freedoom» (owner, 21.12.2026).
  final FreedoomPingMethod autoPingMethod;

  /// The thresholds of the owner's scheme (25.12.2026), kilobits per
  /// second (as node probes): 500 КБ/с and 300 КБ/с.
  static const slowKbps = 4000;
  static const poorKbps = 2400;

  /// The ping window uses up to this share of the connection.
  static const windowShare = 0.7;

  /// One pinged node: about 8 КБ/с while it is measured.
  static const pingSlotKbps = 64;
  static const minWindow = 2;
  static const maxWindow = 16;

  /// «Разведка» 2 below this share of what the ping window needed: the n/a
  /// nodes are pinged again.
  static const repingShare = 0.95;

  /// After «стало хуже» the speed goes on at this share of «разведка» 2.
  static const keepShare = 0.75;

  /// Nodes of [poorKbps] and less are measured again when a «разведка»
  /// shows at least this share of the best node's speed.
  static const remeasureShare = 0.75;

  /// Waiting for the connection: a «разведка» on Android's «стало лучше»
  /// (not sooner than [signalGap] after the last one) or after the timer;
  /// after [maxTries] timers in a row only on «стало лучше».
  static const slowWait = Duration(minutes: 2);
  static const poorWait = Duration(minutes: 3);
  static const signalGap = Duration(seconds: 30);
  static const maxTries = 10;

  /// Kept results of a network: taken as they are when younger than
  /// [freshAge]; up to [usableAge] when a «разведка» shows at least
  /// [sameShare] of the one saved with them.
  static const freshAge = Duration(minutes: 5);
  static const usableAge = Duration(minutes: 30);
  static const sameShare = 0.75;

  static bool _coordinatorRunning() {
    try {
      final phase = ConnectionCoordinator.instance.state.value.phase;
      return phase != ConnectionPhase.disconnected &&
          phase != ConnectionPhase.failed;
    } on Object {
      return false;
    }
  }

  final state = ValueNotifier(const FreedoomServersCheckState());

  /// «Автовыбор» while the VPN is off: the node it would choose now (best
  /// score of the current mode). One source for «будет выбран» on «Серверы»
  /// and «Главная».
  final predicted = ValueNotifier<String?>(null);

  /// «Автовыбор»: its check reached a decision; `true` for the first
  /// decision of a first check: its best node is used whatever the gain
  /// (owner, 22.12.2026). Later decisions of the same check (the speed after
  /// a slow connection, nodes measured again) compare with the 25 % gain.
  Stream<bool> get autoDone => _autoDone.stream;
  final _autoDone = StreamController<bool>.broadcast();

  /// «Автовыбор»: «разведка» 2 was below [slowKbps] (kilobits per second):
  /// instead of a choice by ping alone «Автовыбор» decides whether an
  /// «Авария» is needed (owner, 28.12.2026, notes п. 46). The speed waits for
  /// the connection; the decision after it is that of a first check.
  Stream<int?> get lowLink => _lowLink.stream;
  final _lowLink = StreamController<int?>.broadcast();

  /// The node the VPN uses now (set by «Автовыбор»): its speed is measured
  /// first (notes п. 46, Н4).
  String? Function()? inUseNode;

  /// The next decision of the running «Автовыбор» check is that of a first
  /// check (an «Авария» chose meanwhile).
  void markFirst() => _first = true;

  bool _first = false;

  /// The node in use, measured first.
  String? _inUse;

  /// A node chosen by hand in «Автовыбор» while the VPN is off.
  String? _preferred;

  int _run = 0;
  FreedoomProbeSettings _settings = const FreedoomProbeSettings();
  Map<String, String> _groups = const {};
  String _mode = FreedoomServerGroup.foreign;

  /// The check is paused (another network for a moment, notes п. 41).
  Completer<void>? _paused;

  /// «Разведка» results of this check: 1, 2, the last one.
  int? _recon1;
  int? _recon2;
  int _window = FreedoomNodesService.defaultWindow;

  /// Android said «стало хуже» during this check, and when.
  DateTime? _worseAt;
  StreamSubscription<FreedoomLinkSignal>? _signals;

  /// When each node got its last result in this check.
  final Map<String, DateTime> _resultAt = {};

  bool get hasResults =>
      state.value.measuring ||
      state.value.waiting ||
      state.value.delays.isNotEmpty;

  /// The nodes «Автовыбор» chooses from: those of the current mode (all
  /// when the configuration has no Russian servers).
  bool inMode(String name) {
    final russian = _groups.values.contains(FreedoomServerGroup.ru);
    return !russian || (_groups[name] ?? FreedoomServerGroup.foreign) == _mode;
  }

  /// Score 0–1 of [name] by its last measurement.
  double scoreOf(String name) {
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

  /// Nodes of the current mode with a working speed, the best first.
  List<String> ranked() {
    final scores = {
      for (final name in state.value.delays.keys)
        if (inMode(name)) name: scoreOf(name),
    }..removeWhere((_, score) => score <= 0);
    return scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
  }

  /// The node tapped in «Автовыбор» while the VPN is off, if any.
  String? get preferred => _preferred;

  /// The node of the current mode with the lowest ping.
  String? lowestPing() {
    final answered = [
      for (final entry in state.value.delays.entries)
        if (entry.value != null && inMode(entry.key)) entry,
    ]..sort((a, b) => a.value!.compareTo(b.value!));
    return answered.isEmpty ? null : answered.first.key;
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

  /// The node of the current mode with the best score (the shortest page
  /// time); among equal scores the lower ping; with no working speed, the
  /// lowest ping of the nodes without a speed probe. [among]: only these.
  String? best([FreedoomServersCheckState? value, Iterable<String>? among]) {
    value ??= state.value;
    final only = among?.toSet();
    String? best;
    var bestScore = 0.0;
    var bestDelay = 0;
    for (final entry in value.delays.entries) {
      final name = entry.key;
      if (!inMode(name) || (only != null && !only.contains(name))) continue;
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
    if (best != null) return best;
    // No node with a working speed: the lowest ping (notes п. 43).
    String? lowest;
    for (final entry in value.delays.entries) {
      final delay = entry.value;
      if (delay == null || !inMode(entry.key)) continue;
      if (only != null && !only.contains(entry.key)) continue;
      if (value.speeds[entry.key] != null) continue;
      if (lowest == null || delay < value.delays[lowest]!) lowest = entry.key;
    }
    return lowest;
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
    await _check(kind, clearForeign: true);
  }

  /// «Автовыбор» check; another app's VPN is stopped first. Another running
  /// check gives way; a running «Автовыбор» check goes on ([first] marks it
  /// as a first check). [inUse]: the node the VPN uses, measured first.
  Future<void> autoCheck({bool first = false, String? inUse}) async {
    if (state.value.measuring && state.value.kind == FreedoomCheckKind.auto) {
      _first = _first || first;
      return;
    }
    _first = first;
    _inUse = inUse ?? inUseNode?.call();
    await _check(FreedoomCheckKind.auto, clearForeign: true);
  }

  /// The kind of the check that runs now, if any.
  FreedoomCheckKind? get running =>
      state.value.measuring ? state.value.kind : null;

  /// Stops the running check (and any waiting for the connection); the
  /// results so far stay on the screen.
  void stop() {
    final value = state.value;
    _run++;
    resume();
    unawaited(_signals?.cancel());
    _signals = null;
    if (!value.measuring && !value.waiting && !value.reconning) return;
    unawaited(_background.release());
    _set(
      value.copyWith(
        measuring: false,
        pinging: false,
        waiting: false,
        reconning: false,
        speedNode: () => null,
        kind: () => null,
      ),
    );
  }

  /// Another network for a moment (notes п. 41): the check waits at its
  /// next step until [resume].
  void pause() => _paused ??= Completer<void>();

  void resume() {
    final paused = _paused;
    _paused = null;
    if (paused != null && !paused.isCompleted) paused.complete();
  }

  bool get paused => _paused != null;

  Future<void> _gate() async {
    while (_paused != null) {
      await _paused!.future;
    }
  }

  /// Another app's VPN would be measured instead of our servers: take the
  /// VPN slot for a moment so Android stops it. Never while ours runs.
  Future<void> _clearForeignVpn() async {
    if (_ownVpnRunning()) return;
    if (!await _guard.vpnActive()) return;
    await _guard.clearForeignVpn();
  }

  Future<String?> _networkKey() async {
    try {
      return await _network?.call();
    } on Object {
      return null;
    }
  }

  /// The ping order: in a known network the nodes that were best first
  /// (the network's history), else at random.
  Future<List<String>> _order(List<String> names) async {
    try {
      final records = await _history.current();
      final known = [
        for (final name in names)
          if (records[name]?.score != null) name,
      ];
      if (known.isNotEmpty) {
        known.sort((a, b) => records[b]!.score!.compareTo(records[a]!.score!));
        return [
          ...known,
          for (final name in names)
            if (!known.contains(name)) name,
        ];
      }
    } on Object {
      // Unknown network.
    }
    return [...names]..shuffle(_random);
  }

  static int windowFor(int? reconKbps) {
    if (reconKbps == null) return FreedoomNodesService.defaultWindow;
    return (reconKbps * windowShare / pingSlotKbps).floor().clamp(
      minWindow,
      maxWindow,
    );
  }

  void _log(String event, Map<String, Object?> data) {
    if (freedoomTestBuild) unawaited(FreedoomTestLog.instance.add(event, data));
  }

  /// A «разведка»: the connection's speed without the VPN, kilobits per
  /// second; `null` without data. Without a «разведка» (tests, desktop)
  /// [reconAvailable] is false and callers treat the connection as good.
  Future<int?> reconNow({String stage = ''}) async {
    final recon = _recon;
    if (recon == null) return null;
    _set(state.value.copyWith(reconning: true));
    try {
      final result = await recon.measure();
      _nodes().countTraffic(result.bytes);
      _link?.markReference();
      _log('recon', {
        'stage': stage,
        'КБ/с': result.kbps == null ? null : (result.kbps! / 8).round(),
      });
      return result.kbps;
    } on Object {
      return null;
    } finally {
      _set(state.value.copyWith(reconning: false));
    }
  }

  bool get reconAvailable => _recon != null;

  /// Waits for the connection (notes п. 41): a «разведка» on Android's
  /// «стало лучше» (not sooner than [signalGap] after the last one) or every
  /// [every] (after [maxTries] such in a row only on «стало лучше»); returns
  /// its speed as soon as [ok]; `null` when [cancelled].
  Future<int?> waitLink({
    required Duration every,
    required bool Function(int? kbps) ok,
    required bool Function() cancelled,
    String stage = '',
  }) async {
    var tries = 0;
    var lastRecon = _now();
    while (!cancelled()) {
      final fired = Completer<bool>();
      void fire(bool timer) {
        if (!fired.isCompleted) fired.complete(timer);
      }

      final timer = tries < maxTries ? Timer(every, () => fire(true)) : null;
      Timer? gap;
      final watch = Timer.periodic(const Duration(seconds: 1), (_) {
        if (cancelled()) fire(false);
      });
      final subscription = _link?.signals.listen((signal) {
        if (signal != FreedoomLinkSignal.better) return;
        final wait = signalGap - _now().difference(lastRecon);
        if (wait <= Duration.zero) {
          fire(false);
        } else {
          gap ??= Timer(wait, () => fire(false));
        }
      });
      final byTimer = await fired.future;
      timer?.cancel();
      gap?.cancel();
      watch.cancel();
      unawaited(subscription?.cancel());
      if (cancelled()) return null;
      if (byTimer) tries++;
      final kbps = await reconNow(stage: stage);
      lastRecon = _now();
      if (cancelled()) return null;
      if (ok(kbps)) return kbps ?? 0;
    }
    return null;
  }

  Future<void> _check(
    FreedoomCheckKind kind, {
    required bool clearForeign,
  }) async {
    stop();
    final run = ++_run;
    unawaited(_startTraffic());
    unawaited(_background.keepAlive());
    final nodes = _nodes();
    final previous = state.value;
    _resultAt.clear();
    _worseAt = null;
    _recon1 = _recon2 = null;
    _set(
      FreedoomServersCheckState(
        measuring: true,
        kind: kind,
        finishedAt: previous.finishedAt,
      ),
    );
    _signals = _link?.signals.listen((signal) {
      if (signal == FreedoomLinkSignal.worse ||
          signal == FreedoomLinkSignal.lost) {
        _worseAt = _now();
        // The ping window shrinks with Android's estimate.
        final down = _link.latest?.downKbps;
        if (down != null && down > 0) _window = windowFor(down);
      }
    });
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
      await _pipeline(nodes, run, kind, method);
    } on Exception catch (error) {
      if (run != _run) return;
      unawaited(_background.release());
      _set(
        state.value.copyWith(
          measuring: false,
          pinging: false,
          waiting: false,
          reconning: false,
          speedNode: () => null,
          kind: () => null,
          finishedAt: _now,
          error: () => error,
        ),
      );
    }
  }

  Future<void> _pipeline(
    FreedoomNodesService nodes,
    int run,
    FreedoomCheckKind kind,
    FreedoomPingMethod method,
  ) async {
    bool cancelled() => run != _run;
    // «Разведка» 1: the ping window.
    _recon1 = await reconNow(stage: '1');
    if (cancelled()) return;
    _window = windowFor(_recon1);
    final names = await nodes.names();
    final order = await _order(names);
    await _ping(nodes, run, method, order, names);
    if (cancelled()) return;
    if (kind == FreedoomCheckKind.ping || !nodes.canTestSpeed) {
      await _finish(run, decide: kind == FreedoomCheckKind.auto);
      return;
    }
    // «Разведка» 2.
    await _gate();
    _recon2 = await reconNow(stage: '2');
    if (cancelled()) return;
    final need = _window * pingSlotKbps;
    final failed = [
      for (final entry in state.value.delays.entries)
        if (entry.value == null) entry.key,
    ];
    final worseDuringPing = [
      for (final name in failed)
        if (_worseAt != null && _resultAt[name]!.isAfter(_worseAt!)) name,
    ];
    final weak = reconAvailable && (_recon2 ?? 0) < need * repingShare;
    if (weak || worseDuringPing.isNotEmpty) {
      final again = weak ? failed : worseDuringPing;
      if (again.isNotEmpty) {
        _window = windowFor(_recon2);
        await _ping(nodes, run, method, order, again);
        if (cancelled()) return;
      }
    }
    if (reconAvailable && (_recon2 ?? 0) < slowKbps) {
      // Too slow for the speed: it waits for the connection. «Автовыбор»
      // does not choose by ping alone: an «Авария» if the node in use does
      // not work (notes п. 46); the decision after the speed is that of a
      // first check.
      if (kind == FreedoomCheckKind.auto) {
        _first = true;
        _lowLink.add(reconAvailable ? _recon2 : null);
      }
      _set(state.value.copyWith(waiting: true));
      final kbps = await waitLink(
        every: slowWait,
        ok: (kbps) => (kbps ?? 0) >= slowKbps,
        cancelled: cancelled,
        stage: '2',
      );
      if (kbps == null || cancelled()) return;
      _recon2 = kbps;
      _set(state.value.copyWith(waiting: false));
    }
    _worseAt = null;
    await _speeds(nodes, run, kind);
    if (cancelled()) return;
    // «Разведка» 3.
    await _gate();
    final recon3 = await reconNow(stage: '3');
    if (cancelled()) return;
    await _finish(run, decide: kind == FreedoomCheckKind.auto);
    if (reconAvailable && (recon3 ?? 0) < poorKbps) {
      unawaited(_remeasureLater(nodes, run, kind));
    }
  }

  /// The ping of [names] in [order] as a sliding window.
  Future<void> _ping(
    FreedoomNodesService nodes,
    int run,
    FreedoomPingMethod method,
    List<String> order,
    List<String> names,
  ) async {
    _set(state.value.copyWith(pinging: true));
    await FreedoomNodesService.foreground(
      () => nodes.quickTest(
        method: method,
        names: names,
        order: order,
        window: () => _window,
        gate: _gate,
        isCancelled: () => run != _run,
        onProgress: (delays) {
          if (run != _run) return;
          final now = _now();
          final merged = {...state.value.delays};
          for (final entry in delays.entries) {
            if (merged[entry.key] != entry.value ||
                !merged.containsKey(entry.key)) {
              _resultAt[entry.key] = now;
            }
            merged[entry.key] = entry.value;
          }
          _set(state.value.copyWith(delays: merged));
        },
      ),
    );
    if (run == _run) _set(state.value.copyWith(pinging: false));
  }

  /// The speed, one node at a time: the node in use first, then the others
  /// by ping (of the current mode unless «Пинг и скорость»). Android's
  /// «стало хуже» pauses it for a «разведка»; nodes measured after that
  /// signal are measured again once the connection is back.
  Future<void> _speeds(
    FreedoomNodesService nodes,
    int run,
    FreedoomCheckKind kind,
  ) async {
    bool cancelled() => run != _run;
    final queue = _answered(all: kind == FreedoomCheckKind.pingAndSpeed);
    final inUse = kind == FreedoomCheckKind.auto ? _inUse : null;
    if (inUse != null && queue.remove(inUse)) queue.insert(0, inUse);
    final measuredAt = <String, DateTime>{};
    while (queue.isNotEmpty && !cancelled()) {
      await _gate();
      if (cancelled()) return;
      final worse = _worseAt;
      if (worse != null && reconAvailable) {
        _worseAt = null;
        var kbps = await reconNow(stage: 'хуже');
        if (cancelled()) return;
        final keep = (_recon2 ?? 0) * keepShare;
        if ((kbps ?? 0) < keep) {
          _set(state.value.copyWith(waiting: true, speedNode: () => null));
          kbps = await waitLink(
            every: slowWait,
            ok: (kbps) => (kbps ?? 0) >= keep,
            cancelled: cancelled,
            stage: 'хуже',
          );
          if (kbps == null || cancelled()) return;
          _set(state.value.copyWith(waiting: false));
        }
        // Measured after «стало хуже»: again.
        final again = [
          for (final entry in measuredAt.entries)
            if (!entry.value.isBefore(worse)) entry.key,
        ];
        for (final name in again.reversed) {
          if (!queue.contains(name)) queue.insert(0, name);
        }
        continue;
      }
      final name = queue.removeAt(0);
      await _measure(nodes, run, [name]);
      measuredAt[name] = _now();
    }
  }

  /// «Разведка» 3 was below [poorKbps]: when the connection is at least
  /// [remeasureShare] of the best node's speed, nodes of [poorKbps] and
  /// less are measured again (n/a nodes are not).
  Future<void> _remeasureLater(
    FreedoomNodesService nodes,
    int run,
    FreedoomCheckKind kind,
  ) async {
    bool cancelled() => run != _run;
    final speeds = state.value.speeds;
    final top = speeds.values.fold<int>(0, (a, b) => math.max(a, b.kbps));
    final poor = [
      for (final entry in speeds.entries)
        if (entry.value.kbps <= poorKbps &&
            state.value.delays[entry.key] != null)
          entry.key,
    ];
    if (poor.isEmpty || top <= 0) return;
    final kbps = await waitLink(
      every: poorWait,
      ok: (kbps) => (kbps ?? 0) >= top * remeasureShare,
      cancelled: cancelled,
      stage: '3',
    );
    if (kbps == null || cancelled()) return;
    _set(state.value.copyWith(measuring: true, kind: () => kind));
    await _measure(nodes, run, poor);
    if (cancelled()) return;
    await _finish(run, decide: kind == FreedoomCheckKind.auto);
  }

  /// Nodes that answered the ping (of the current mode unless [all]), the
  /// best ping first.
  List<String> _answered({required bool all}) {
    final delays = state.value.delays;
    return [
      for (final entry in delays.entries)
        if (entry.value != null && (all || inMode(entry.key))) entry.key,
    ]..sort((a, b) => delays[a]!.compareTo(delays[b]!));
  }

  Future<void> _measure(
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
    if (run == _run) _set(state.value.copyWith(speedNode: () => null));
  }

  /// A quick ping of [names] outside a check (the search of a live node,
  /// notes п. 46): the results go to the list as well. [reconKbps] sizes the
  /// window.
  Future<Map<String, int?>> pingNodes(
    List<String> names, {
    int? reconKbps,
  }) async {
    if (names.isEmpty) return {};
    final nodes = _nodes();
    final result = <String, int?>{};
    final window = windowFor(reconKbps);
    await FreedoomNodesService.foreground(
      () => nodes.quickTest(
        method: autoPingMethod,
        names: names,
        order: names,
        window: () => window,
        onProgress: (delays) {
          result.addAll(delays);
          _set(
            state.value.copyWith(delays: {...state.value.delays, ...delays}),
          );
        },
      ),
    );
    return result;
  }

  /// The node in use carries traffic (owner, 28.12.2026): in this zone it
  /// works. An old «нет ответа» or «ограничен» of it gives way to a fresh
  /// ping; its speed stays when it worked.
  Future<void> markWorking(String name) async {
    final value = state.value;
    final speed = value.speeds[name];
    final ok = value.delays[name] != null && (speed == null || speed.works);
    if (ok || running != null) return;
    final delay = (await pingNodes([name]))[name];
    if (delay == null || running != null) return;
    final speeds = {...state.value.speeds};
    if (speeds[name]?.works == false) speeds.remove(name);
    _set(state.value.copyWith(speeds: speeds));
    _log('auto_working', {'node': name, 'delay': delay});
    await _save();
  }

  /// «Автовыбор» decides now: the first decision of a first check uses the
  /// best node whatever the gain.
  void _decide() {
    final first = _first;
    _first = false;
    _autoDone.add(first);
  }

  /// A measurement of the node in use while it works (notes п. 40): it
  /// counts as a normal result of that node — its speed, place, score and
  /// the network's history.
  Future<void> record(String name, FreedoomProbeResult result) async {
    _set(state.value.copyWith(speeds: {...state.value.speeds, name: result}));
    try {
      await _history.record({
        name: FreedoomNodeQuality(
          measured: true,
          delayMs: state.value.delays[name],
          download: result,
        ),
      }, _settings);
    } on Exception {
      // The history is a hint.
    }
    await _save();
  }

  /// Test build: bytes and time of each check, in the journal (notes п. 36).
  DateTime? _startedAt;
  int? _startBytes;

  Future<void> _startTraffic() async {
    _startedAt = _now();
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
            : _now().difference(started).inSeconds,
        'pinged': value.delays.length,
        'speeds': value.speeds.length,
        'window': _window,
        'recon1': _recon1,
        'recon2': _recon2,
      });
    } on Object {
      // The journal is a hint.
    }
  }

  Future<void> _finish(int run, {bool decide = false}) async {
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
    unawaited(_background.release());
    _set(
      state.value.copyWith(
        measuring: false,
        pinging: false,
        waiting: false,
        speedNode: () => null,
        kind: () => null,
        finishedAt: _now,
      ),
    );
    await _save();
    if (decide && run == _run) _decide();
  }

  Future<Map<String, dynamic>> _readNetworks() async {
    final raw = await _store?.read(networksKey);
    if (raw == null) return {};
    return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  /// The results of the network now, with the «разведка» of their check.
  Future<void> _save() async {
    final store = _store;
    final value = state.value;
    if (store == null || value.delays.isEmpty) return;
    try {
      final key = await _networkKey();
      if (key == null) return;
      final all = await _readNetworks();
      all[key] = {
        'delays': value.delays,
        'speeds': {
          for (final entry in value.speeds.entries)
            entry.key: entry.value.toJson(),
        },
        'recon': _recon2 ?? _recon1 ?? (all[key] as Map?)?['recon'],
        'at': (value.finishedAt ?? _now()).millisecondsSinceEpoch,
      };
      if (all.length > keptNetworks) {
        final oldest = all.entries.toList()
          ..sort(
            (a, b) => ((a.value as Map)['at'] as num).compareTo(
              (b.value as Map)['at'] as num,
            ),
          );
        for (final entry in oldest.take(all.length - keptNetworks)) {
          all.remove(entry.key);
        }
      }
      await store.write(networksKey, jsonEncode(all));
    } on Object {
      // Kept in memory.
    }
  }

  /// Saved results of [key]: (state, «разведка», when).
  Future<({FreedoomServersCheckState state, int? recon, DateTime at})?> _saved(
    String key,
  ) async {
    try {
      final entry = (await _readNetworks())[key];
      if (entry is! Map) return null;
      final delays = {
        for (final item in (entry['delays'] as Map).entries)
          item.key as String: (item.value as num?)?.toInt(),
      };
      final speeds = {
        for (final item in ((entry['speeds'] as Map?) ?? const {}).entries)
          item.key as String: FreedoomProbeResult.fromJson(
            Map<String, dynamic>.from(item.value as Map),
          ),
      };
      final at = DateTime.fromMillisecondsSinceEpoch(
        (entry['at'] as num).toInt(),
      );
      return (
        state: FreedoomServersCheckState(
          delays: delays,
          speeds: speeds,
          finishedAt: at,
        ),
        recon: (entry['recon'] as num?)?.toInt(),
        at: at,
      );
    } on Object {
      return null;
    }
  }

  Future<void> _loadContext() async {
    final nodes = _nodes();
    _settings = await nodes.settings();
    _groups = await nodes.serverGroups();
    _mode = await nodes.mode();
  }

  /// The results saved for the network now, shown again after the App
  /// restarted; nothing when a check runs or results are on the screen.
  Future<void> restore() async {
    if (_store == null || hasResults) return;
    try {
      final key = await _networkKey();
      if (key == null) return;
      final saved = await _saved(key);
      if (saved == null || hasResults) return;
      await _loadContext();
      if (hasResults) return;
      _set(saved.state);
    } on Object {
      // Nothing saved: the next check fills the list.
    }
  }

  /// The VPN connected or the network changed in «Автовыбор» (owner,
  /// 25.12.2026, scheme 2): results of [key] younger than [freshAge] are
  /// taken as they are; up to [usableAge] when a «разведка» shows at least
  /// [sameShare] of the one saved with them; else a whole first check. The
  /// taken results decide as a first check.
  /// [allowFull]: `false` returns [FreedoomNetworkCheck.deferred] instead of
  /// a whole check (at most one per 3 minutes for a change of network).
  /// [decide]: `false` takes saved results without a decision (the VPN
  /// runs: it moves only to a node alive now, notes п. 44).
  Future<FreedoomNetworkCheck> networkCheck(
    String key, {
    String? inUse,
    bool allowFull = true,
    bool decide = true,
  }) async {
    final saved = await _saved(key);
    final age = saved == null ? null : _now().difference(saved.at);
    if (saved != null && age! <= usableAge) {
      var take = age <= freshAge;
      if (!take) {
        final kbps = await reconNow(stage: 'сеть');
        final before = saved.recon;
        take =
            !reconAvailable ||
            (kbps != null && before != null && kbps >= before * sameShare);
      }
      if (take) {
        stop();
        await _loadContext();
        var state = saved.state;
        final speed = inUse == null ? null : state.speeds[inUse];
        if (inUse != null &&
            state.delays.containsKey(inUse) &&
            (state.delays[inUse] == null || speed?.works == false)) {
          // The node in use: its live state, not an old failure (owner,
          // 28.12.2026, notes п. 46).
          state = FreedoomServersCheckState(
            delays: {...state.delays}..remove(inUse),
            speeds: {...state.speeds}..remove(inUse),
            finishedAt: state.finishedAt,
          );
        }
        _set(state);
        _log('network_results', {'network': key, 'age_s': age.inSeconds});
        if (decide) {
          _first = true;
          _decide();
        }
        return age <= freshAge
            ? FreedoomNetworkCheck.fresh
            : FreedoomNetworkCheck.confirmed;
      }
    }
    if (!allowFull) return FreedoomNetworkCheck.deferred;
    unawaited(autoCheck(first: true, inUse: inUse));
    return FreedoomNetworkCheck.full;
  }

  /// App start (owner, 21–22.12.2026). The last mode decides:
  /// - «Автовыбор»: nothing;
  /// - «Ручной выбор»: «Пинг», but only while no other app's VPN runs.
  Future<void> startupCheck({Future<String?> Function()? choice}) async {
    try {
      final node = await (choice ?? _nodes().choice)();
      final names = await _nodes().names();
      if (names.isEmpty) return;
      if (node == null) return;
      if (!_ownVpnRunning() && await _guard.vpnActive()) return;
      await _check(FreedoomCheckKind.ping, clearForeign: false);
    } on Object {
      // The person can still press «Пинг».
    }
  }

  /// Stops the check (a new subscription, tests).
  void reset() {
    stop();
    _set(const FreedoomServersCheckState());
  }

  @visibleForTesting
  void dispose() => reset();
}
