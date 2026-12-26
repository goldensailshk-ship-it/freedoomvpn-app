import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/background/ask.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/alert.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/theme/color.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';

/// Colour of a server (owner, trial run 20.12.2026): green the best, yellow
/// middle, orange worse, red n/a, grey not checked yet. By ping alone until
/// the speed is known, then by the full score (speed, ping, stability).
enum FreedoomServerTone { best, medium, worse, na, unknown }

class FreedoomServersState {
  const FreedoomServersState({
    this.names = const [],
    this.groups = const {},
    this.mode = FreedoomServerGroup.foreign,
    this.choice,
    this.manual,
    this.sort = FreedoomServerSort.ping,
    this.pingMethod = FreedoomPingMethod.freedoom,
    this.delays = const {},
    this.speeds = const {},
    this.records = const {},
    this.traffic = const FreedoomProbeTraffic(),
    this.settings = const FreedoomProbeSettings(),
    this.canTestSpeed = false,
    this.loaded = false,
    this.measuring = false,
    this.pinging = false,
    this.waiting = false,
    this.reconning = false,
    this.speedNode,
    this.checkKind,
    this.active,
    this.predicted,
    this.connected = false,
    this.scores = const {},
    this.applying = false,
    this.refreshing = false,
    this.error,
  });

  /// Node names in panel order.
  final List<String> names;

  /// [FreedoomServerGroup] of each node.
  final Map<String, String> groups;

  /// Server mode: automatic checks run within its group.
  final String mode;

  bool get hasRussian => groups.values.contains(FreedoomServerGroup.ru);

  String groupOf(String name) => groups[name] ?? FreedoomServerGroup.foreign;

  /// Within the current mode (all nodes when the configuration has no
  /// Russian ones).
  bool inMode(String name) => !hasRussian || groupOf(name) == mode;

  /// Manual choice; `null` = «Автовыбор».
  final String? choice;

  bool get automatic => choice == null;

  /// The last server chosen by hand (kept during «Автовыбор»).
  final String? manual;

  /// List order in «Ручной выбор».
  final FreedoomServerSort sort;

  /// How «Ручной выбор» measures the ping.
  final FreedoomPingMethod pingMethod;

  /// Step 1 medians; a present key with `null` = no answer.
  final Map<String, int?> delays;

  /// Step 2 downloads (Android).
  final Map<String, FreedoomProbeResult> speeds;

  /// History of the current network (smoothed scores, limited marks).
  final Map<String, FreedoomNodeRecord> records;

  /// Bytes spent on checks today and this month.
  final FreedoomProbeTraffic traffic;
  final FreedoomProbeSettings settings;
  final bool canTestSpeed;
  final bool loaded;

  /// A check runs (ping, then speed).
  final bool measuring;

  /// Step 1 runs: rows without a delay yet show «пинг…».
  final bool pinging;

  /// The connection is slow: the speed waits for it (notes п. 41).
  final bool waiting;

  /// A «разведка» (the connection without the VPN) runs.
  final bool reconning;

  /// The node whose speed is measured now.
  final String? speedNode;

  /// The running check (its button is green in «Ручной выбор»).
  final FreedoomCheckKind? checkKind;

  /// The node the VPN uses now.
  final String? active;

  /// «Автовыбор» with the VPN off: the node it would choose.
  final String? predicted;

  /// The VPN is connected: [active] (or «определяется…») instead of
  /// [predicted].
  final bool connected;

  /// «Автовыбор»: the score of each node by the last check.
  final Map<String, double> scores;

  /// «Автовыбор»: the node in use (VPN on), else the one it would choose.
  String? get autoMarked => connected ? active : predicted;

  /// «Будет выбран» is shown only while the VPN is off.
  String? get willChoose => automatic && !connected ? predicted : null;
  final bool applying;

  /// The subscription is being loaded again (button ↻).
  final bool refreshing;
  final Object? error;

  FreedoomNodeQuality quality(String name) => FreedoomNodeQuality(
    measured: delays.containsKey(name),
    delayMs: delays[name],
    download: speeds[name],
  );

  /// Limited in this network by history and not proven working since.
  bool limitedByHistory(String name) =>
      !quality(name).measured && (records[name]?.limited ?? false);

  FreedoomServerTone tone(String name) {
    if (limitedByHistory(name)) return FreedoomServerTone.na;
    return switch (quality(name).grade(settings)) {
      FreedoomNodeGrade.fast => FreedoomServerTone.best,
      FreedoomNodeGrade.medium => FreedoomServerTone.medium,
      FreedoomNodeGrade.slow => FreedoomServerTone.worse,
      FreedoomNodeGrade.limited ||
      FreedoomNodeGrade.unavailable => FreedoomServerTone.na,
      FreedoomNodeGrade.unknown => FreedoomServerTone.unknown,
    };
  }

  /// Ranking score: the network's history when known, else this check.
  double rank(String name) {
    final q = quality(name);
    final record = records[name];
    if (q.measured && q.score(settings) == 0) return 0;
    return record?.score ?? q.score(settings);
  }

  Map<String, int> get _panelOrder => {
    for (var i = 0; i < names.length; i++) names[i]: i,
  };

  /// The group of [name] in «Автовыбор» and «Умный» (owner, 24.12.2026,
  /// notes п. 38): 0 — ping and a working speed (or, before any check of
  /// this session, a score in the network's history); 1 — ping, but the
  /// speed failed («Ограничен по скорости») or is not measured yet; 2 —
  /// not checked; 3 — not checked, limited here by history; 4 — n/a (no
  /// ping), always last.
  int group(String name) {
    final q = quality(name);
    if (!q.measured) {
      if (limitedByHistory(name)) return 3;
      return records[name]?.score != null ? 0 : 2;
    }
    if (q.delayMs == null) return 4;
    final download = q.download;
    return download != null && download.works ? 0 : 1;
  }

  /// Three groups (see [group]); inside group 0 by [first] (the better one
  /// first), inside group 1 by ping; panel order among equals.
  List<String> _grouped(double Function(String name) first) {
    final order = _panelOrder;
    return [...names]..sort((a, b) {
      final byGroup = group(a).compareTo(group(b));
      if (byGroup != 0) return byGroup;
      switch (group(a)) {
        case 0:
          final byScore = first(b).compareTo(first(a));
          if (byScore != 0) return byScore;
        case 1:
          final byDelay = delays[a]!.compareTo(delays[b]!);
          if (byDelay != 0) return byDelay;
      }
      return order[a]!.compareTo(order[b]!);
    });
  }

  /// «Умный»: three groups; group 0 by the network's history (notes п. 18:
  /// the score of several last checks), else this check.
  List<String> get sorted => _grouped(rank);

  /// «По пингу»: the lowest ping first (a speed-limited node too: it
  /// answered), then unchecked, then n/a.
  List<String> get byPing {
    int part(String name) {
      if (!delays.containsKey(name)) return 1;
      return delays[name] == null ? 2 : 0;
    }

    final order = _panelOrder;
    return [...names]..sort((a, b) {
      final byPart = part(a).compareTo(part(b));
      if (byPart != 0) return byPart;
      if (part(a) == 0) {
        final byDelay = delays[a]!.compareTo(delays[b]!);
        if (byDelay != 0) return byDelay;
      }
      return order[a]!.compareTo(order[b]!);
    });
  }

  /// «Автовыбор»: three groups as «Умный» — group 0 by the network's
  /// history (owner, 24.12.2026, variant B: only the order; the node to use
  /// is still chosen by the last check); the node in use stays at its
  /// place, marked.
  List<String> get byScore =>
      _grouped((name) => records[name]?.score ?? scores[name] ?? rank(name));

  /// The list as shown. «Автовыбор»: [byScore]. «Ручной выбор»: by
  /// [sort]. Re-sorted as results arrive.
  List<String> get ordered {
    if (automatic) return byScore;
    return switch (sort) {
      FreedoomServerSort.ping => byPing,
      FreedoomServerSort.smart => sorted,
      FreedoomServerSort.panel => [...names],
    };
  }

  /// Back in «Ручной выбор»: the last manual server, or the top one of the
  /// manual list when it left the subscription.
  String? get manualTarget {
    final last = manual;
    if (last != null && names.contains(last)) return last;
    final list = copyWith(choice: () => '').ordered;
    return list.isEmpty ? null : list.first;
  }

  FreedoomServersState copyWith({
    List<String>? names,
    Map<String, String>? groups,
    String? mode,
    String? Function()? choice,
    String? Function()? manual,
    FreedoomServerSort? sort,
    FreedoomPingMethod? pingMethod,
    Map<String, int?>? delays,
    Map<String, FreedoomProbeResult>? speeds,
    Map<String, FreedoomNodeRecord>? records,
    FreedoomProbeTraffic? traffic,
    FreedoomProbeSettings? settings,
    bool? canTestSpeed,
    bool? loaded,
    bool? measuring,
    bool? pinging,
    bool? waiting,
    bool? reconning,
    String? Function()? speedNode,
    FreedoomCheckKind? Function()? checkKind,
    String? Function()? active,
    String? Function()? predicted,
    bool? connected,
    Map<String, double>? scores,
    bool? applying,
    bool? refreshing,
    Object? Function()? error,
  }) => FreedoomServersState(
    names: names ?? this.names,
    groups: groups ?? this.groups,
    mode: mode ?? this.mode,
    choice: choice == null ? this.choice : choice(),
    manual: manual == null ? this.manual : manual(),
    sort: sort ?? this.sort,
    pingMethod: pingMethod ?? this.pingMethod,
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    records: records ?? this.records,
    traffic: traffic ?? this.traffic,
    settings: settings ?? this.settings,
    canTestSpeed: canTestSpeed ?? this.canTestSpeed,
    loaded: loaded ?? this.loaded,
    measuring: measuring ?? this.measuring,
    pinging: pinging ?? this.pinging,
    waiting: waiting ?? this.waiting,
    reconning: reconning ?? this.reconning,
    speedNode: speedNode == null ? this.speedNode : speedNode(),
    checkKind: checkKind == null ? this.checkKind : checkKind(),
    active: active == null ? this.active : active(),
    predicted: predicted == null ? this.predicted : predicted(),
    connected: connected ?? this.connected,
    scores: scores ?? this.scores,
    applying: applying ?? this.applying,
    refreshing: refreshing ?? this.refreshing,
    error: error == null ? this.error : error(),
  );
}

class FreedoomServersController extends PageCubit<FreedoomServersState> {
  FreedoomServersController(
    this.nodes, {
    FreedoomModeService? modes,
    FreedoomServersCheckService? check,
    FreedoomNodeHistoryService? history,
    Future<FreedoomProbeTraffic> Function()? traffic,
    ValueListenable<String?>? active,
    ValueListenable<bool>? connected,
    Future<String?> Function()? readActive,
    Future<void> Function(String node)? useNode,
    Future<void> Function()? refresh,
    this._autoCheck = true,
  }) : _modes = modes ?? FreedoomModeService.instance,
       _check = check ?? FreedoomServersCheckService.instance,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _traffic = traffic ?? FreedoomTelemetryService.instance.traffic,
       _active = active ?? FreedoomAutoSwitchService.instance.active,
       _connected = connected ?? FreedoomAutoSwitchService.instance.connected,
       _useNode = useNode ?? FreedoomAutoSwitchService.instance.useNode,
       _readActive =
           readActive ?? FreedoomAutoSwitchService.instance.readActive,
       _refresh = refresh ?? FreedoomSubscriptionSource.refresh,
       super(const FreedoomServersState()) {
    _active.addListener(_onActive);
    _connected.addListener(_onActive);
    _modes.state.addListener(_onMode);
    _check.state.addListener(_onCheck);
    _check.predicted.addListener(_onPredicted);
    _onCheck();
    _load();
  }

  final FreedoomNodesService nodes;
  final FreedoomModeService _modes;
  final FreedoomServersCheckService _check;
  final FreedoomNodeHistoryService _history;
  final Future<FreedoomProbeTraffic> Function() _traffic;
  final ValueListenable<String?> _active;
  final ValueListenable<bool> _connected;
  final Future<void> Function(String node) _useNode;
  final Future<String?> Function() _readActive;
  final Future<void> Function() _refresh;
  final bool _autoCheck;
  DateTime? _finishedAt;

  void _emit(FreedoomServersState next) {
    if (!isClosed) emit(next);
  }

  void _onActive() => _emit(
    state.copyWith(active: () => _active.value, connected: _connected.value),
  );

  /// One source of the mode for every screen and the widget (notes п. 26):
  /// a change made elsewhere (the widget, a restore) shows here at once.
  void _onMode() {
    if (!state.loaded || state.applying) return;
    final node = _modes.state.value.node;
    if (node == state.choice) return;
    _emit(
      state.copyWith(
        choice: () => node,
        manual: node == null ? null : () => node,
      ),
    );
  }

  void _onPredicted() =>
      _emit(state.copyWith(predicted: () => _check.predicted.value));

  void _onCheck() {
    final check = _check.state.value;
    _emit(
      state.copyWith(
        delays: check.delays,
        speeds: check.speeds,
        measuring: check.measuring,
        pinging: check.pinging,
        waiting: check.waiting,
        reconning: check.reconning,
        speedNode: () => check.speedNode,
        checkKind: () => check.kind,
        scores: _check.scores(),
        error: check.error == null ? null : () => check.error,
      ),
    );
    if (check.finishedAt != null && check.finishedAt != _finishedAt) {
      _finishedAt = check.finishedAt;
      unawaited(_afterCheck());
    }
  }

  Future<void> _afterCheck() async {
    try {
      final records = await _history.current();
      _emit(state.copyWith(records: records, traffic: await _readTraffic()));
    } on Exception {
      // The marks on the screen stay.
    }
    unawaited(_readActive().catchError((Object _) => null));
  }

  @override
  Future<void> close() {
    _active.removeListener(_onActive);
    _connected.removeListener(_onActive);
    _modes.state.removeListener(_onMode);
    _check.state.removeListener(_onCheck);
    _check.predicted.removeListener(_onPredicted);
    return super.close();
  }

  Future<FreedoomProbeTraffic> _readTraffic() async {
    try {
      return await _traffic();
    } on Object {
      return state.traffic;
    }
  }

  Future<void> _readList() async {
    final names = await nodes.names();
    _emit(
      state.copyWith(
        names: names,
        groups: await nodes.serverGroups(),
        mode: await nodes.mode(),
        choice: () => _known(names, state.choice),
        settings: await nodes.settings(),
        records: await _history.current(),
        canTestSpeed: nodes.canTestSpeed,
      ),
    );
  }

  static String? _known(List<String> names, String? node) =>
      node == null || names.contains(node) ? node : null;

  Future<void> _load() async {
    try {
      // «Ручной выбор» stays until the person changes it (owner, 21.12.2026).
      final choice = await _modes.ensureChoice();
      _emit(
        state.copyWith(
          choice: () => choice,
          predicted: () => _check.predicted.value,
          manual: () => null,
          sort: await _modes.sort(),
          pingMethod: await _modes.pingMethod(),
          active: () => _active.value,
          connected: _connected.value,
        ),
      );
      final manual = await _modes.lastManual();
      _emit(state.copyWith(manual: () => manual));
      await _readList();
      _emit(state.copyWith(loaded: true, traffic: await _readTraffic()));
      await _keepManual(choice);
      unawaited(_readActive().catchError((Object _) => null));
      // No check on entering the screen (owner, 21–22.12.2026): «Ручной
      // выбор» checks by «Пинг» / «Пинг и скорость», «Автовыбор» by its
      // events (a press of «Автовыбор», connecting, a change of network).
    } on Exception catch (error) {
      _emit(state.copyWith(loaded: true, error: () => error));
    }
  }

  /// A manual server that left the subscription gives way to the top one.
  Future<void> _keepManual(String? stored) async {
    if (stored == null || state.names.contains(stored)) return;
    final target = state.manualTarget;
    if (target != null) await select(target);
  }

  /// «Пинг».
  Future<void> ping() => _check.ping();

  /// «Пинг и скорость».
  Future<void> pingAndSpeed() => _check.pingAndSpeed();

  /// «Автовыбор» ([value] true) or «Ручной выбор» (back to the last manual
  /// server).
  Future<bool> setAutomatic(bool value) async {
    if (value == state.automatic) {
      // «Автовыбор» pressed while on: the diagnostics run again (owner,
      // 22.12.2026: any press of «Автовыбор»).
      if (value && _autoCheck) {
        _check.stop();
        unawaited(_check.autoCheck(first: true));
        return true;
      }
      return false;
    }
    if (value) {
      // «Автовыбор» pressed: a check of «Ручной выбор» stops, the
      // diagnostics always run (owner, 21.12.2026).
      _check.stop();
      if (_autoCheck) unawaited(_check.autoCheck(first: true));
      return _apply(null);
    }
    // «Ручной выбор»: the check of «Автовыбор» stops.
    _check.stop();
    final target = state.manualTarget;
    return target == null ? false : _apply(target);
  }

  Future<void> setPingMethod(FreedoomPingMethod method) async {
    _emit(state.copyWith(pingMethod: method));
    await _modes.setPingMethod(method);
  }

  Future<void> setSort(FreedoomServerSort sort) async {
    _emit(state.copyWith(sort: sort));
    await _modes.setSort(sort);
  }

  /// A server tapped in the list: «Ручной выбор» — it becomes the manual
  /// choice; «Автовыбор» — it is used as if chosen automatically, and the
  /// mode stays (owner, 21.12.2026).
  Future<bool> select(String node) async {
    if (state.automatic) {
      if (node == state.autoMarked) return false;
      await _useNode(node);
      return true;
    }
    if (node == state.choice) return false;
    return _apply(node);
  }

  /// A choice pressed while the previous one still applies (a VPN restart):
  /// the last one pressed is applied next.
  ({String? node})? _queued;

  Future<bool> _apply(String? node) async {
    // The screen shows the choice at once.
    _emit(
      state.copyWith(
        choice: () => node,
        manual: node == null ? null : () => node,
        error: () => null,
      ),
    );
    if (state.applying) {
      _queued = (node: node);
      return true;
    }
    _emit(state.copyWith(applying: true));
    var target = node;
    try {
      while (true) {
        try {
          await _modes.chooseNode(target);
        } on Exception catch (error) {
          // A restart cut short by the next one is not a failure (notes
          // п. 27): only a real error is shown.
          if (!isCancelled(error)) rethrow;
        }
        final next = _queued;
        _queued = null;
        if (next == null || next.node == target) break;
        target = next.node;
      }
      _emit(
        state.copyWith(
          applying: false,
          choice: () => target,
          manual: target == null ? null : () => target,
          mode: await nodes.mode(),
        ),
      );
      unawaited(_readActive().catchError((Object _) => null));
      return true;
    } on Exception catch (error) {
      _queued = null;
      _emit(state.copyWith(applying: false, error: () => error));
      return false;
    }
  }

  /// A VPN start or restart replaced by a newer one.
  static bool isCancelled(Object error) =>
      error.toString().toLowerCase().contains('cancelled');

  /// Button ↻: loads the subscription again and checks the new list.
  Future<bool> refresh() async {
    if (state.refreshing) return false;
    _emit(state.copyWith(refreshing: true, error: () => null));
    try {
      await _refresh();
      final choice = await nodes.choice();
      await _readList();
      _emit(state.copyWith(refreshing: false));
      await _keepManual(choice);
      _check.reset();
      if (_autoCheck && state.names.isNotEmpty) {
        unawaited(state.automatic ? _check.autoCheck() : _check.ping());
      }
      return true;
    } on Exception catch (error) {
      _emit(state.copyWith(refreshing: false, error: () => error));
      return false;
    }
  }
}

class FreedoomServersPage extends StatelessWidget {
  const FreedoomServersPage({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => FreedoomServersController(FreedoomNodesService()),
    child: BlocBuilder<FreedoomServersController, FreedoomServersState>(
      builder: (context, state) {
        final controller = context.read<FreedoomServersController>();
        final l = AppLocalizations.of(context)!;
        Future<void> toast(Future<bool> action, String text) async {
          if (await action && context.mounted) {
            ContextAlert.showToast(context, text);
          }
        }

        return FreedoomServersView(
          state: state,
          // The phone must not cut the App's network (notes п. 37).
          onPing: () {
            unawaited(freedoomAskBackground(context));
            unawaited(controller.ping());
          },
          onPingAndSpeed: () {
            unawaited(freedoomAskBackground(context));
            unawaited(controller.pingAndSpeed());
          },
          onAutomatic: (value) {
            if (value) {
              unawaited(freedoomAskBackground(context, location: true));
            }
            unawaited(
              toast(controller.setAutomatic(value), l.fvServersApplied),
            );
          },
          onSort: controller.setSort,
          onPingMethod: controller.setPingMethod,
          onSelect: (node) =>
              toast(controller.select(node), l.fvServersApplied),
          onRefresh: () => toast(controller.refresh(), l.fvServersRefreshed),
        );
      },
    ),
  );
}

class FreedoomServersView extends StatelessWidget {
  const FreedoomServersView({
    super.key,
    required this.state,
    required this.onPing,
    required this.onPingAndSpeed,
    required this.onAutomatic,
    required this.onSort,
    required this.onSelect,
    required this.onRefresh,
    this.onPingMethod,
  });

  final FreedoomServersState state;
  final VoidCallback onPing;
  final VoidCallback onPingAndSpeed;
  final ValueChanged<bool> onAutomatic;
  final ValueChanged<FreedoomServerSort> onSort;
  final ValueChanged<FreedoomPingMethod>? onPingMethod;
  final ValueChanged<String> onSelect;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final error = state.error;
    return FreedoomScaffold(
      title: l.fvServersTitle,
      actions: [
        if (state.refreshing)
          const Padding(
            padding: EdgeInsets.all(14),
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          IconButton(
            key: const ValueKey('freedoom-servers-refresh'),
            tooltip: l.fvServersRefresh,
            icon: const Icon(LucideIcons.refreshCw),
            onPressed: onRefresh,
          ),
      ],
      children: [
        if (!state.loaded)
          const Center(child: CircularProgressIndicator())
        else if (state.names.isEmpty)
          Text(
            l.fvServersEmpty,
            key: const ValueKey('freedoom-servers-empty'),
            textAlign: TextAlign.center,
          )
        else ...[
          SegmentedButton<bool>(
            key: const ValueKey('freedoom-servers-choice'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: true,
                label: Text(
                  l.fvServersAuto,
                  key: const ValueKey('freedoom-server-auto'),
                ),
              ),
              ButtonSegment(
                value: false,
                label: Text(
                  l.fvServersManual,
                  key: const ValueKey('freedoom-server-manual'),
                ),
              ),
            ],
            selected: {state.automatic},
            // A press on the chosen side arrives as an empty selection:
            // «Автовыбор» pressed again checks again.
            emptySelectionAllowed: true,
            // The chosen side in the accent colour (trial run 21.12.2026:
            // the dark side read as the chosen one).
            style: SegmentedButton.styleFrom(
              selectedBackgroundColor: ColorManager.palette(context)
                  .primarySolid,
              selectedForegroundColor: ColorManager.palette(context)
                  .primaryForeground,
              foregroundColor: FreedoomColors.outlineText,
              side: const BorderSide(color: FreedoomColors.outline, width: 1.5),
            ),
            // Pressed while a choice applies: the last press is applied next.
            onSelectionChanged: (value) =>
                onAutomatic(value.isEmpty ? state.automatic : value.single),
          ),
          const SizedBox(height: 8),
          if (state.automatic)
            Text(
              state.connected
                  ? '${l.fvServersAutoHint}\n'
                        '${l.fvServersAutoActive(state.active ?? l.fvActiveDetecting)}'
                  : state.predicted != null
                  ? '${l.fvServersAutoHint}\n'
                        '${l.fvServersAutoPredicted(state.predicted!)}'
                  : l.fvServersAutoHint,
              key: const ValueKey('freedoom-servers-auto-hint'),
              style: Theme.of(context).textTheme.bodySmall,
            )
          else
            Wrap(
              spacing: 8,
              children: [
                for (final sort in FreedoomServerSort.values)
                  ChoiceChip(
                    key: ValueKey('freedoom-servers-sort-${sort.name}'),
                    label: Text(switch (sort) {
                      FreedoomServerSort.ping => l.fvSortPing,
                      FreedoomServerSort.smart => l.fvSortSmart,
                      FreedoomServerSort.panel => l.fvSortPanel,
                    }),
                    selected: state.sort == sort,
                    onSelected: (_) => onSort(sort),
                  ),
              ],
            ),
          if (!state.automatic) ...[
            const SizedBox(height: 4),
            _PingMethodRow(state: state, onChanged: onPingMethod),
          ],
          const SizedBox(height: 12),
          // «Пинг» / «Пинг и скорость» only in «Ручной выбор» (owner,
          // 21.12.2026); «Автовыбор» measures by itself.
          if (!state.automatic)
            _Checks(
              state: state,
              onPing: onPing,
              onPingAndSpeed: onPingAndSpeed,
            )
          else
            _CheckStatus(state: state),
          const SizedBox(height: 8),
          for (final section in _sections(l))
            if (section.names.isNotEmpty) ...[
              if (section.title != null)
                Padding(
                  key: ValueKey('freedoom-servers-section-${section.group}'),
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                  child: Text(
                    section.title!,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              for (final name in section.names)
                _ServerRow(
                  key: ValueKey('freedoom-server-$name'),
                  state: state,
                  name: name,
                  details: _details(l, state, name),
                  enabled: true,
                  onTap: () => onSelect(name),
                ),
            ],
          const SizedBox(height: 16),
          Text(
            l.fvProbeTraffic(
              _size(l, state.traffic.dayBytes),
              _size(l, state.traffic.monthBytes),
            ),
            key: const ValueKey('freedoom-probe-traffic'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }

  /// «Зарубежные» and «Россия» when there are Russian nodes, else one
  /// untitled list.
  List<({String group, String? title, List<String> names})> _sections(
    AppLocalizations l,
  ) {
    final ordered = state.ordered;
    if (!state.hasRussian) {
      return [
        (group: FreedoomServerGroup.foreign, title: null, names: ordered),
      ];
    }
    List<String> of(String group) => [
      for (final name in ordered)
        if (state.groupOf(name) == group) name,
    ];
    return [
      (
        group: FreedoomServerGroup.foreign,
        title: l.fvServersForeign,
        names: of(FreedoomServerGroup.foreign),
      ),
      (
        group: FreedoomServerGroup.ru,
        title: l.fvServersRussia,
        names: of(FreedoomServerGroup.ru),
      ),
    ];
  }

  /// "850 КБ", "12.4 МБ" (decimal units, as operators bill).
  static String _size(AppLocalizations l, int bytes) => bytes < 1000 * 1000
      ? l.fvSizeKb('${(bytes / 1000).round()}')
      : l.fvSizeMb((bytes / 1000000).toStringAsFixed(1));

  /// "Быстрый · 3.9 МБ/с · сейчас используется", "Средний · скорость…",
  /// "пинг…", "Недоступен". The ping stands on the right of the row.
  static String _details(
    AppLocalizations l,
    FreedoomServersState state,
    String name,
  ) {
    final parts = <String>[..._quality(l, state, name)];
    if (state.connected && state.active == name) {
      parts.add(l.fvServersActive);
    } else if (state.willChoose == name) {
      parts.add(l.fvServersPredicted);
    }
    return parts.join(' · ');
  }

  static List<String> _quality(
    AppLocalizations l,
    FreedoomServersState state,
    String name,
  ) {
    final quality = state.quality(name);
    if (state.limitedByHistory(name)) return [l.fvGradeLimited];
    final grade = quality.grade(state.settings);
    if (grade == FreedoomNodeGrade.unknown) {
      return [if (state.pinging) l.fvServersPingWait];
    }
    if (grade == FreedoomNodeGrade.limited) {
      // It answered the ping, its speed failed (owner, 24.12.2026, notes
      // п. 37): «Ограничен по скорости», with the kind of cut when known.
      final download = quality.download!;
      return [
        l.fvLimitedBySpeed,
        if (download.cutOff || download.stalled)
          l.fvServersCutOff
        else if (download.drop)
          l.fvServersDrop,
      ];
    }
    final parts = <String>[
      switch (grade) {
        FreedoomNodeGrade.fast => l.fvGradeFast,
        FreedoomNodeGrade.medium => l.fvGradeMedium,
        FreedoomNodeGrade.slow => l.fvGradeSlow,
        FreedoomNodeGrade.limited => l.fvLimitedBySpeed,
        FreedoomNodeGrade.unavailable => l.fvGradeUnavailable,
        FreedoomNodeGrade.unknown => '',
      },
    ];
    final download = quality.download;
    if (download == null) {
      if (state.speedNode == name) {
        parts.add(l.fvServersSpeedWait);
      } else if (quality.delayMs != null) {
        parts.add(l.fvByPing);
      }
    } else if (download.works) {
      parts.add(speed(l, download.kbps));
    } else {
      parts.add(
        download.cutOff || download.stalled
            ? l.fvServersCutOff
            : download.drop
            ? l.fvServersDrop
            : l.fvServersNoDownload,
      );
    }
    return parts;
  }

  /// Download speed in bytes per second: "850 Б/с", "420 КБ/с", "3.9 МБ/с",
  /// "1.2 ГБ/с" (fcore reports kilobits per second; decimal units).
  static String speed(AppLocalizations l, int kbps) {
    final bytes = kbps * 1000 / 8;
    String one(double v) =>
        v >= 100 ? v.round().toString() : v.toStringAsFixed(1);
    if (bytes < 1000) return l.fvServersSpeedB(bytes.round().toString());
    if (bytes < 1000 * 1000) return l.fvServersSpeedKb(one(bytes / 1000));
    if (bytes < 1000 * 1000 * 1000) {
      return l.fvServersSpeedMb(one(bytes / 1000000));
    }
    return l.fvServersSpeedGb(one(bytes / 1000000000));
  }

  /// The colour of [tone]: fixed signal colours, the same in every theme.
  static Color toneColor(BuildContext context, FreedoomServerTone tone) =>
      switch (tone) {
        FreedoomServerTone.best => const Color(0xFF3DDC84),
        FreedoomServerTone.medium => const Color(0xFFF2C94C),
        FreedoomServerTone.worse => const Color(0xFFF2994A),
        FreedoomServerTone.na => const Color(0xFFEB5757),
        FreedoomServerTone.unknown => Theme.of(
          context,
        ).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
      };
}

/// One server: name and details, a coloured dot with the ping on the right,
/// the manual mark in «Ручной выбор»; the node in use is framed.
class _ServerRow extends StatelessWidget {
  const _ServerRow({
    super.key,
    required this.state,
    required this.name,
    required this.details,
    required this.enabled,
    required this.onTap,
  });

  final FreedoomServersState state;
  final String name;
  final String details;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final inUse = state.connected && state.active == name;
    final willUse = state.willChoose == name;
    final selected = !state.automatic && state.choice == name;
    final tone = state.tone(name);
    final delay = state.delays[name];
    final checking =
        state.speedNode == name ||
        (state.pinging && !state.delays.containsKey(name));
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: inUse || selected || willUse
            ? BorderSide(color: scheme.primary, width: 1.5)
            : BorderSide.none,
      ),
      child: ListTile(
        leading: inUse
            ? Icon(
                LucideIcons.wifi,
                key: ValueKey('freedoom-server-active-$name'),
                color: scheme.primary,
              )
            : willUse
            ? Icon(
                LucideIcons.star,
                key: ValueKey('freedoom-server-predicted-$name'),
                color: scheme.primary,
              )
            : null,
        title: Text(name),
        subtitle: details.isEmpty ? null : Text(details),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (checking)
              const SizedBox.square(
                dimension: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Container(
                key: ValueKey('freedoom-server-tone-$name-${tone.name}'),
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: FreedoomServersView.toneColor(context, tone),
                  shape: BoxShape.circle,
                ),
              ),
            const SizedBox(width: 6),
            Text(
              delay != null
                  ? l.fvServersDelay(delay)
                  : tone == FreedoomServerTone.na
                  ? l.fvServersNa
                  : '',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (!state.automatic) ...[
              const SizedBox(width: 8),
              Icon(
                selected ? LucideIcons.circleCheck : LucideIcons.circle,
                color: selected ? scheme.primary : null,
              ),
            ],
          ],
        ),
        enabled: enabled,
        onTap: onTap,
      ),
    );
  }
}

/// «Пинг» and «Пинг и скорость» at the top, with what is checked now.
class _Checks extends StatelessWidget {
  const _Checks({
    required this.state,
    required this.onPing,
    required this.onPingAndSpeed,
  });

  final FreedoomServersState state;
  final VoidCallback onPing;
  final VoidCallback onPingAndSpeed;

  static String? status(AppLocalizations l, FreedoomServersState state) =>
      state.pinging
      ? l.fvServersPinging(state.delays.length, state.names.toSet().length)
      : state.speedNode != null
      ? l.fvServersMeasuring(state.speedNode!)
      : state.reconning
      ? l.fvServersRecon
      : state.waiting
      ? l.fvServersWaitingLink
      : null;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    // The green button of the running check stops it; the other one stops
    // it and starts its own (owner, 21.12.2026): both stay enabled.
    final busy = state.measuring;
    final status = _Checks.status(l, state);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                key: const ValueKey('freedoom-servers-ping'),
                style: AppTheme.freedoomCheckButton(
                  context,
                  on: state.checkKind == FreedoomCheckKind.ping,
                ),
                onPressed: onPing,
                icon: const Icon(LucideIcons.activity),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(l.fvServersPing, maxLines: 1),
                ),
              ),
            ),
            if (state.canTestSpeed) ...[
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const ValueKey('freedoom-servers-ping-speed'),
                  style: AppTheme.freedoomCheckButton(
                    context,
                    on: state.checkKind == FreedoomCheckKind.pingAndSpeed,
                  ),
                  onPressed: onPingAndSpeed,
                  icon: const Icon(LucideIcons.gauge),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(l.fvServersPingSpeed, maxLines: 1),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (status != null) ...[
          const SizedBox(height: 8),
          Row(
            key: const ValueKey('freedoom-servers-status'),
            children: [
              if (busy) ...[
                const SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  status,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// «Автовыбор»: what is measured now, without the buttons.
class _CheckStatus extends StatelessWidget {
  const _CheckStatus({required this.state});

  final FreedoomServersState state;

  @override
  Widget build(BuildContext context) {
    final status = _Checks.status(AppLocalizations.of(context)!, state);
    if (status == null) return const SizedBox.shrink();
    return Row(
      key: const ValueKey('freedoom-servers-status'),
      children: [
        if (state.measuring) ...[
          const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(status, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    );
  }
}

/// «Ручной выбор»: how the ping is measured (owner, 21.12.2026).
class _PingMethodRow extends StatelessWidget {
  const _PingMethodRow({required this.state, required this.onChanged});

  final FreedoomServersState state;
  final ValueChanged<FreedoomPingMethod>? onChanged;

  static String label(AppLocalizations l, FreedoomPingMethod method) =>
      switch (method) {
        FreedoomPingMethod.freedoom => l.fvPingFreedoom,
        FreedoomPingMethod.tcp => l.fvPingTcp,
        FreedoomPingMethod.get => l.fvPingGet,
        FreedoomPingMethod.head => l.fvPingHead,
        FreedoomPingMethod.classic => l.fvPingGet,
      };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return PopupMenuButton<FreedoomPingMethod>(
      key: const ValueKey('freedoom-servers-ping-method'),
      enabled: onChanged != null && !state.measuring,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final method in FreedoomPingMethod.choosable)
          PopupMenuItem(
            key: ValueKey('freedoom-servers-ping-method-${method.name}'),
            value: method,
            child: Row(
              children: [
                Expanded(child: Text(label(l, method))),
                if (method == state.pingMethod)
                  const Icon(LucideIcons.check, size: 18),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Text(
              '${l.fvPingMethod}: ',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              label(l, state.pingMethod),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            ),
            const Icon(LucideIcons.chevronDown, size: 16),
          ],
        ),
      ),
    );
  }
}
