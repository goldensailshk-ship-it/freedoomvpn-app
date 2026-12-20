import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/alert.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';

class FreedoomServersState {
  const FreedoomServersState({
    this.names = const [],
    this.groups = const {},
    this.mode = FreedoomServerGroup.foreign,
    this.choice,
    this.delays = const {},
    this.speeds = const {},
    this.records = const {},
    this.traffic = const FreedoomProbeTraffic(),
    this.settings = const FreedoomProbeSettings(),
    this.canTestSpeed = false,
    this.loaded = false,
    this.measuring = false,
    this.pinging = false,
    this.speedNode,
    this.active,
    this.applying = false,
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

  /// Manual choice; `null` = automatic.
  final String? choice;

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

  /// The node whose speed is measured now.
  final String? speedNode;

  /// The node the VPN uses now (marked in the list and the auto card).
  final String? active;
  final bool applying;
  final Object? error;

  FreedoomNodeQuality quality(String name) => FreedoomNodeQuality(
    measured: delays.containsKey(name),
    delayMs: delays[name],
    download: speeds[name],
  );

  /// Limited in this network by history and not proven working since.
  bool limitedByHistory(String name) =>
      !quality(name).measured && (records[name]?.limited ?? false);

  /// Ranking score: the network's history when known, else this check.
  double rank(String name) {
    final q = quality(name);
    final record = records[name];
    if (q.measured && q.score(settings) == 0) return 0;
    return record?.score ?? q.score(settings);
  }

  /// Nodes by score (history of this network first), then unchecked, then
  /// unavailable or limited; panel order inside equal places.
  List<String> get sorted {
    int part(String name) {
      final q = quality(name);
      if (limitedByHistory(name)) return 2;
      if (!q.measured) return records[name]?.score != null ? 0 : 1;
      return q.score(settings) > 0 ? 0 : 2;
    }

    final order = {for (var i = 0; i < names.length; i++) names[i]: i};
    return [...names]..sort((a, b) {
      final byPart = part(a).compareTo(part(b));
      if (byPart != 0) return byPart;
      if (part(a) == 0) {
        final byScore = rank(b).compareTo(rank(a));
        if (byScore != 0) return byScore;
      }
      return order[a]!.compareTo(order[b]!);
    });
  }

  FreedoomServersState copyWith({
    List<String>? names,
    Map<String, String>? groups,
    String? mode,
    String? Function()? choice,
    Map<String, int?>? delays,
    Map<String, FreedoomProbeResult>? speeds,
    Map<String, FreedoomNodeRecord>? records,
    FreedoomProbeTraffic? traffic,
    FreedoomProbeSettings? settings,
    bool? canTestSpeed,
    bool? loaded,
    bool? measuring,
    bool? pinging,
    String? Function()? speedNode,
    String? Function()? active,
    bool? applying,
    Object? Function()? error,
  }) => FreedoomServersState(
    names: names ?? this.names,
    groups: groups ?? this.groups,
    mode: mode ?? this.mode,
    choice: choice == null ? this.choice : choice(),
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    records: records ?? this.records,
    traffic: traffic ?? this.traffic,
    settings: settings ?? this.settings,
    canTestSpeed: canTestSpeed ?? this.canTestSpeed,
    loaded: loaded ?? this.loaded,
    measuring: measuring ?? this.measuring,
    pinging: pinging ?? this.pinging,
    speedNode: speedNode == null ? this.speedNode : speedNode(),
    active: active == null ? this.active : active(),
    applying: applying ?? this.applying,
    error: error == null ? this.error : error(),
  );
}

class FreedoomServersController extends PageCubit<FreedoomServersState> {
  FreedoomServersController(
    this.nodes, {
    Future<void> Function(String? node)? choose,
    FreedoomNodeHistoryService? history,
    Future<FreedoomProbeTraffic> Function()? traffic,
    ValueListenable<String?>? active,
    Future<String?> Function()? readActive,
  }) : _choose = choose ?? FreedoomModeService.instance.chooseNode,
       _history = history ?? FreedoomNodeHistoryService.instance,
       _traffic = traffic ?? FreedoomTelemetryService.instance.traffic,
       _active = active ?? FreedoomAutoSwitchService.instance.active,
       _readActive =
           readActive ?? FreedoomAutoSwitchService.instance.readActive,
       super(const FreedoomServersState()) {
    _active.addListener(_onActive);
    _load();
  }

  final FreedoomNodesService nodes;
  final Future<void> Function(String? node) _choose;
  final FreedoomNodeHistoryService _history;
  final Future<FreedoomProbeTraffic> Function() _traffic;
  final ValueListenable<String?> _active;
  final Future<String?> Function() _readActive;

  void _onActive() {
    if (!isClosed) emit(state.copyWith(active: () => _active.value));
  }

  @override
  Future<void> close() {
    _active.removeListener(_onActive);
    return super.close();
  }

  void _emit(FreedoomServersState next) {
    if (!isClosed) emit(next);
  }

  bool _cancelled() => isClosed;

  Future<FreedoomProbeTraffic> _readTraffic() async {
    try {
      return await _traffic();
    } on Object {
      return state.traffic;
    }
  }

  Future<void> _load() async {
    try {
      final names = await nodes.names();
      final groups = await nodes.serverGroups();
      final mode = await nodes.mode();
      final choice = await nodes.choice();
      final settings = await nodes.settings();
      final records = await _history.current();
      _emit(
        state.copyWith(
          names: names,
          groups: groups,
          mode: mode,
          choice: () =>
              choice != null && names.contains(choice) ? choice : null,
          settings: settings,
          records: records,
          traffic: await _readTraffic(),
          canTestSpeed: nodes.canTestSpeed,
          active: () => _active.value,
          loaded: true,
        ),
      );
      unawaited(_readActive().catchError((Object _) => null));
      if (names.isNotEmpty) await ping();
    } on Exception catch (error) {
      _emit(state.copyWith(loaded: true, error: () => error));
    }
  }

  /// «Пинг»: step 1 for all nodes, row by row as batches answer; then, in
  /// the background, the speed of the best `top_n` of the current mode.
  Future<void> ping() => _check(all: false);

  /// «Пинг и скорость»: step 1 for all, then the speed of every node.
  Future<void> pingAndSpeed() => _check(all: true);

  /// The former single button: [all] = speed of every node.
  Future<void> check({bool all = false}) => _check(all: all);

  Future<void> _check({required bool all}) async {
    if (state.measuring || state.names.isEmpty) return;
    _emit(
      state.copyWith(
        measuring: true,
        pinging: true,
        delays: const {},
        speeds: const {},
        speedNode: () => null,
        error: () => null,
      ),
    );
    try {
      await FreedoomNodesService.foreground(() async {
        final delays = await nodes.quickTest(
          onProgress: (delays) => _emit(state.copyWith(delays: delays)),
          isCancelled: _cancelled,
        );
        _emit(state.copyWith(delays: delays, pinging: false));
        if (state.canTestSpeed && !isClosed) {
          final candidates = [
            for (final name in state.sorted)
              if (state.quality(name).score(state.settings) > 0 &&
                  (all || state.inMode(name)))
                name,
          ];
          await nodes.speedTest(
            names: all ? candidates : candidates.take(state.settings.topN),
            onStart: (name) => _emit(state.copyWith(speedNode: () => name)),
            onResult: (name, result) =>
                _emit(state.copyWith(speeds: {...state.speeds, name: result})),
            isCancelled: _cancelled,
          );
        }
      });
      if (isClosed) return;
      final records = await _history.record({
        for (final name in state.names) name: state.quality(name),
      }, state.settings);
      _emit(
        state.copyWith(
          measuring: false,
          pinging: false,
          speedNode: () => null,
          records: records,
          traffic: await _readTraffic(),
        ),
      );
      unawaited(_readActive().catchError((Object _) => null));
    } on Exception catch (error) {
      _emit(
        state.copyWith(
          measuring: false,
          pinging: false,
          speedNode: () => null,
          error: () => error,
        ),
      );
    }
  }

  /// Returns whether the choice was saved.
  Future<bool> select(String? node) async {
    if (state.applying || node == state.choice) return false;
    _emit(state.copyWith(applying: true, error: () => null));
    try {
      await _choose(node);
      _emit(
        state.copyWith(
          applying: false,
          choice: () => node,
          mode: await nodes.mode(),
        ),
      );
      return true;
    } on Exception catch (error) {
      _emit(state.copyWith(applying: false, error: () => error));
      return false;
    }
  }
}

/// FreedoomVPN servers: automatic choice or one node, with quality grades.
class FreedoomServersPage extends StatelessWidget {
  const FreedoomServersPage({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => FreedoomServersController(FreedoomNodesService()),
    child: BlocBuilder<FreedoomServersController, FreedoomServersState>(
      builder: (context, state) {
        final controller = context.read<FreedoomServersController>();
        return FreedoomServersView(
          state: state,
          onPing: controller.ping,
          onPingAndSpeed: controller.pingAndSpeed,
          onSelect: (node) async {
            final l = AppLocalizations.of(context)!;
            if (await controller.select(node) && context.mounted) {
              ContextAlert.showToast(context, l.fvServersApplied);
            }
          },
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
    required this.onSelect,
  });

  final FreedoomServersState state;
  final VoidCallback onPing;
  final VoidCallback onPingAndSpeed;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final error = state.error;
    final enabled = !state.applying;
    return FreedoomScaffold(
      title: l.fvServersTitle,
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
          _Checks(state: state, onPing: onPing, onPingAndSpeed: onPingAndSpeed),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              key: const ValueKey('freedoom-server-auto'),
              leading: const Icon(LucideIcons.zap),
              title: Text(l.fvServersAuto),
              subtitle: Text(
                state.choice == null && state.active != null
                    ? '${l.fvServersAutoHint}\n'
                          '${l.fvServersAutoActive(state.active!)}'
                    : l.fvServersAutoHint,
              ),
              trailing: _Mark(selected: state.choice == null),
              enabled: enabled,
              onTap: () => onSelect(null),
            ),
          ),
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
                Card(
                  child: ListTile(
                    key: ValueKey('freedoom-server-$name'),
                    leading: _RowState(state: state, name: name),
                    title: Text(name),
                    subtitle: Text(_details(l, state, name)),
                    trailing: _Mark(selected: state.choice == name),
                    enabled: enabled,
                    onTap: () => onSelect(name),
                  ),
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
    if (!state.hasRussian) {
      return [
        (group: FreedoomServerGroup.foreign, title: null, names: state.sorted),
      ];
    }
    List<String> of(String group) => [
      for (final name in state.sorted)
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

  /// "Быстрый · 90 мс · 3.9 МБ/с · сейчас используется",
  /// "Средний · 120 мс · скорость…", "пинг…", "Недоступен".
  static String _details(
    AppLocalizations l,
    FreedoomServersState state,
    String name,
  ) {
    final parts = <String>[..._quality(l, state, name)];
    if (state.active == name) parts.add(l.fvServersActive);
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
    final parts = <String>[
      switch (grade) {
        FreedoomNodeGrade.fast => l.fvGradeFast,
        FreedoomNodeGrade.medium => l.fvGradeMedium,
        FreedoomNodeGrade.slow => l.fvGradeSlow,
        FreedoomNodeGrade.limited => l.fvGradeLimited,
        FreedoomNodeGrade.unavailable => l.fvGradeUnavailable,
        FreedoomNodeGrade.unknown => '',
      },
    ];
    final delay = quality.delayMs;
    if (delay != null) parts.add(l.fvServersDelay(delay));
    final download = quality.download;
    if (download == null) {
      if (state.speedNode == name) {
        parts.add(l.fvServersSpeedWait);
      } else if (delay != null) {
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

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final busy = state.measuring;
    final total = state.names.toSet().length;
    final status = state.pinging
        ? l.fvServersPinging(state.delays.length, total)
        : state.speedNode != null
        ? l.fvServersMeasuring(state.speedNode!)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                key: const ValueKey('freedoom-servers-ping'),
                onPressed: busy ? null : onPing,
                icon: const Icon(LucideIcons.activity),
                label: Text(l.fvServersPing),
              ),
            ),
            if (state.canTestSpeed) ...[
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const ValueKey('freedoom-servers-ping-speed'),
                  onPressed: busy ? null : onPingAndSpeed,
                  icon: const Icon(LucideIcons.gauge),
                  label: Text(l.fvServersPingSpeed),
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
              const SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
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

/// A spinner on the row being checked, a mark on the node in use.
class _RowState extends StatelessWidget {
  const _RowState({required this.state, required this.name});

  final FreedoomServersState state;
  final String name;

  @override
  Widget build(BuildContext context) {
    final checking =
        state.speedNode == name ||
        (state.pinging && !state.delays.containsKey(name));
    if (checking) {
      return const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (state.active == name) {
      return Icon(
        LucideIcons.wifi,
        key: ValueKey('freedoom-server-active-$name'),
        color: Theme.of(context).colorScheme.primary,
      );
    }
    return const Icon(LucideIcons.server);
  }
}

class _Mark extends StatelessWidget {
  const _Mark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) => Icon(
    selected ? LucideIcons.circleCheck : LucideIcons.circle,
    color: selected ? Theme.of(context).colorScheme.primary : null,
  );
}
