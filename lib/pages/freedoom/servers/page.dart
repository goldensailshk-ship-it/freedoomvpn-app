import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/shared.dart';
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/shared/alert.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

class FreedoomServersState {
  const FreedoomServersState({
    this.names = const [],
    this.choice,
    this.delays = const {},
    this.speeds = const {},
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
  final Map<String, int> delays;

  /// Real download results (Android).
  final Map<String, FreedoomProbeResult> speeds;
  final bool canTestSpeed;
  final bool loaded;
  final bool measuring;
  final bool applying;
  final Object? error;

  /// Working downloads by speed, then answering nodes by latency, then
  /// unmeasured, then throttled or silent ones; panel order inside each part.
  List<String> get sorted {
    int rank(String name) {
      final speed = speeds[name];
      if (speed != null) return speed.works ? 0 : 3;
      final delay = delays[name];
      if (delay == null) return 2;
      return PingDelayConstants.isSuccessful(delay) ? 1 : 3;
    }

    final order = {for (var i = 0; i < names.length; i++) names[i]: i};
    return [...names]..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      if (byRank != 0) return byRank;
      if (rank(a) == 0) {
        final bySpeed = speeds[b]!.kbps.compareTo(speeds[a]!.kbps);
        if (bySpeed != 0) return bySpeed;
      }
      if (rank(a) == 1) {
        final byDelay = delays[a]!.compareTo(delays[b]!);
        if (byDelay != 0) return byDelay;
      }
      return order[a]!.compareTo(order[b]!);
    });
  }

  FreedoomServersState copyWith({
    List<String>? names,
    String? Function()? choice,
    Map<String, int>? delays,
    Map<String, FreedoomProbeResult>? speeds,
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
  }) : super(const FreedoomServersState()) {
    _load();
  }

  final FreedoomNodesService nodes;
  final Future<void> Function(String? node) _choose;

  Future<void> _load() async {
    try {
      final names = await nodes.names();
      final choice = await nodes.choice();
      emit(
        state.copyWith(
          names: names,
          choice: () =>
              choice != null && names.contains(choice) ? choice : null,
          canTestSpeed: nodes.canTestSpeed,
          loaded: true,
        ),
      );
      if (names.isNotEmpty) await measure();
    } on Exception catch (error) {
      emit(state.copyWith(loaded: true, error: () => error));
    }
  }

  /// Latency for all nodes; [withSpeed] then downloads through each node.
  Future<void> measure({bool withSpeed = false}) async {
    if (state.measuring || state.names.isEmpty) return;
    emit(state.copyWith(measuring: true));
    try {
      final delays = await nodes.measure();
      emit(state.copyWith(delays: delays));
      if (withSpeed && state.canTestSpeed) {
        emit(state.copyWith(speeds: const {}));
        await nodes.testSpeed(
          onResult: (name, result) =>
              emit(state.copyWith(speeds: {...state.speeds, name: result})),
        );
      }
      emit(state.copyWith(measuring: false));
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

/// FreedoomVPN servers: automatic choice or one node, with latency.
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
          onRefresh: () => controller.measure(withSpeed: true),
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
                subtitle: Text(_delayText(l, state, name)),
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

  static String _delayText(
    AppLocalizations l,
    FreedoomServersState state,
    String name,
  ) {
    final delay = state.delays[name];
    final parts = <String>[
      if (delay == null)
        state.measuring ? '…' : ''
      else if (PingDelayConstants.isSuccessful(delay))
        l.fvServersDelay(delay)
      else
        l.fvServersNoAnswer,
    ];
    final speed = state.speeds[name];
    if (speed != null) {
      parts.add(
        speed.cutOff
            ? l.fvServersCutOff
            : speed.works
            ? l.fvServersSpeed(speed.mbps.toStringAsFixed(1))
            : l.fvServersNoDownload,
      );
    }
    return parts.where((part) => part.isNotEmpty).join(' · ');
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
