import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/alert.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

class FreedoomServersState {
  const FreedoomServersState({
    this.names = const [],
    this.choice,
    this.delays = const {},
    this.speeds = const {},
    this.records = const {},
    this.settings = const FreedoomProbeSettings(),
    this.canTestSpeed = false,
    this.loaded = false,
    this.measuring = false,
    this.applying = false,
    this.error,
  });

  /// Node names in panel order.
  final List<String> names;

  /// Manual choice; `null` = automatic.
  final String? choice;

  /// Step 1 medians; a present key with `null` = no answer.
  final Map<String, int?> delays;

  /// Step 2 downloads (Android).
  final Map<String, FreedoomProbeResult> speeds;

  /// History of the current network (smoothed scores, limited marks).
  final Map<String, FreedoomNodeRecord> records;
  final FreedoomProbeSettings settings;
  final bool canTestSpeed;
  final bool loaded;
  final bool measuring;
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
    String? Function()? choice,
    Map<String, int?>? delays,
    Map<String, FreedoomProbeResult>? speeds,
    Map<String, FreedoomNodeRecord>? records,
    FreedoomProbeSettings? settings,
    bool? canTestSpeed,
    bool? loaded,
    bool? measuring,
    bool? applying,
    Object? Function()? error,
  }) => FreedoomServersState(
    names: names ?? this.names,
    choice: choice == null ? this.choice : choice(),
    delays: delays ?? this.delays,
    speeds: speeds ?? this.speeds,
    records: records ?? this.records,
    settings: settings ?? this.settings,
    canTestSpeed: canTestSpeed ?? this.canTestSpeed,
    loaded: loaded ?? this.loaded,
    measuring: measuring ?? this.measuring,
    applying: applying ?? this.applying,
    error: error == null ? this.error : error(),
  );
}

class FreedoomServersController extends PageCubit<FreedoomServersState> {
  FreedoomServersController(
    this.nodes, {
    this._choose = FreedoomSubscriptionSource.choose,
    FreedoomNodeHistoryService? history,
  }) : _history = history ?? FreedoomNodeHistoryService.instance,
       super(const FreedoomServersState()) {
    _load();
  }

  final FreedoomNodesService nodes;
  final Future<void> Function(String? node) _choose;
  final FreedoomNodeHistoryService _history;

  Future<void> _load() async {
    try {
      final names = await nodes.names();
      final choice = await nodes.choice();
      final settings = await nodes.settings();
      final records = await _history.current();
      emit(
        state.copyWith(
          names: names,
          choice: () =>
              choice != null && names.contains(choice) ? choice : null,
          settings: settings,
          records: records,
          canTestSpeed: nodes.canTestSpeed,
          loaded: true,
        ),
      );
      if (names.isNotEmpty) await check();
    } on Exception catch (error) {
      emit(state.copyWith(loaded: true, error: () => error));
    }
  }

  /// Step 1 for all nodes, then step 2 for the best `top_n` (or for all
  /// with [all], the "Check servers" button).
  Future<void> check({bool all = false}) async {
    if (state.measuring || state.names.isEmpty) return;
    emit(state.copyWith(measuring: true, error: () => null));
    try {
      final delays = await nodes.quickTest();
      emit(state.copyWith(delays: delays, speeds: const {}));
      if (state.canTestSpeed) {
        final candidates = [
          for (final name in state.sorted)
            if (state.quality(name).score(state.settings) > 0) name,
        ];
        await nodes.speedTest(
          names: all ? null : candidates.take(state.settings.topN),
          onResult: (name, result) =>
              emit(state.copyWith(speeds: {...state.speeds, name: result})),
        );
      }
      final records = await _history.record({
        for (final name in state.names) name: state.quality(name),
      }, state.settings);
      emit(state.copyWith(measuring: false, records: records));
    } on Exception catch (error) {
      emit(state.copyWith(measuring: false, error: () => error));
    }
  }

  /// Returns whether the choice was saved.
  Future<bool> select(String? node) async {
    if (state.applying || node == state.choice) return false;
    emit(state.copyWith(applying: true, error: () => null));
    try {
      await _choose(node);
      emit(state.copyWith(applying: false, choice: () => node));
      return true;
    } on Exception catch (error) {
      emit(state.copyWith(applying: false, error: () => error));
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
          onRefresh: () => controller.check(all: true),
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
    required this.onRefresh,
    required this.onSelect,
  });

  final FreedoomServersState state;
  final VoidCallback onRefresh;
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
          Card(
            child: ListTile(
              key: const ValueKey('freedoom-server-auto'),
              leading: const Icon(LucideIcons.zap),
              title: Text(l.fvServersAuto),
              subtitle: Text(l.fvServersAutoHint),
              trailing: _Mark(selected: state.choice == null),
              enabled: enabled,
              onTap: () => onSelect(null),
            ),
          ),
          const SizedBox(height: 8),
          for (final name in state.sorted)
            Card(
              child: ListTile(
                key: ValueKey('freedoom-server-$name'),
                title: Text(name),
                subtitle: Text(_details(l, state, name)),
                trailing: _Mark(selected: state.choice == name),
                enabled: enabled,
                onTap: () => onSelect(name),
              ),
            ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            key: const ValueKey('freedoom-servers-refresh'),
            onPressed: state.measuring ? null : onRefresh,
            icon: state.measuring
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.gauge),
            label: Text(l.fvServersRefresh),
          ),
        ],
        FreedoomErrorText(error == null ? null : freedoomErrorText(l, error)),
      ],
    );
  }

  /// "Быстрый · 90 мс · 31.2 Мбит/с", "Средний · 120 мс · по пингу",
  /// "Ограничен · 40 мс · обрезается", "Недоступен".
  static String _details(
    AppLocalizations l,
    FreedoomServersState state,
    String name,
  ) {
    final quality = state.quality(name);
    if (state.limitedByHistory(name)) return l.fvGradeLimited;
    final grade = quality.grade(state.settings);
    if (grade == FreedoomNodeGrade.unknown) {
      return state.measuring ? '…' : '';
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
      if (delay != null) parts.add(l.fvByPing);
    } else if (download.works) {
      parts.add(l.fvServersSpeed(download.mbps.toStringAsFixed(1)));
    } else {
      parts.add(
        download.cutOff || download.stalled
            ? l.fvServersCutOff
            : download.drop
            ? l.fvServersDrop
            : l.fvServersNoDownload,
      );
    }
    return parts.join(' · ');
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
