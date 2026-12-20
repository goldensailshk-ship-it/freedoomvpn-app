import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

/// List order in «Ручной выбор» (owner, trial run 20.12.2026).
enum FreedoomServerSort {
  /// «По пингу»: the lowest ping first, n/a last.
  ping,

  /// «Умный»: the score of speed, ping and stability, n/a last.
  smart,

  /// «Как в сети»: the panel order.
  panel;

  static FreedoomServerSort of(String? name) =>
      values.firstWhere((value) => value.name == name, orElse: () => ping);
}

/// Server mode on the main screen (owner decision of 17.12.2026).
class FreedoomModeState {
  const FreedoomModeState({
    this.available = false,
    this.mode = FreedoomServerGroup.foreign,
    this.automatic = true,
    this.node,
  });

  /// The configuration has Russian nodes; otherwise the switch is hidden.
  final bool available;

  /// [FreedoomServerGroup.foreign] («Зарубежный интернет») or
  /// [FreedoomServerGroup.ru] («Российские сервисы»).
  final String mode;

  /// «Выбирать режим автоматически» (by country).
  final bool automatic;

  /// The server chosen by hand; `null` = «Автовыбор».
  final String? node;
}

/// Server modes «Зарубежный интернет» / «Российские сервисы»: automatic
/// choice stays within the mode's server group. Switching by hand (main
/// screen, or a manual server of the other group) turns automatic mode
/// choice off until it is turned on again in settings.
class FreedoomModeService {
  FreedoomModeService({
    FreedoomStore? store,
    FreedoomNodesService Function()? nodes,
    Future<void> Function({bool reconnect})? rebuild,
    Future<void> Function(String? node)? choose,
  }) : _store = store ?? FreedoomServices.instance.store,
       _nodes = nodes ?? FreedoomNodesService.new,
       _rebuild = rebuild ?? _defaultRebuild,
       _choose = choose ?? FreedoomSubscriptionSource.choose;

  static final instance = FreedoomModeService();

  /// Store key: `off` when automatic mode choice is turned off.
  static const automaticKey = 'mode_auto';

  /// Store key: the last server chosen by hand. It outlives «Автовыбор»
  /// and restarts: back in «Ручной выбор» the mark returns to it.
  static const manualKey = 'node_manual';

  /// Store key: list order in «Ручной выбор» ([FreedoomServerSort]).
  static const sortKey = 'server_sort';

  final FreedoomStore _store;
  final FreedoomNodesService Function() _nodes;
  final Future<void> Function({bool reconnect}) _rebuild;
  final Future<void> Function(String? node) _choose;

  /// Last known state; screens listen to it.
  final state = ValueNotifier(const FreedoomModeState());

  static Future<void> _defaultRebuild({bool reconnect = false}) =>
      FreedoomSubscriptionSource.rebuild(reconnect: reconnect);

  Future<FreedoomModeState> load() async {
    final nodes = _nodes();
    final groups = await nodes.serverGroups();
    final next = FreedoomModeState(
      node: await nodes.choice(),
      available: groups.values.contains(FreedoomServerGroup.ru),
      mode: FreedoomSubscriptionSource.modeOf(
        await _store.read(FreedoomSubscriptionSource.modeKey),
      ),
      automatic: await _store.read(automaticKey) != 'off',
    );
    state.value = next;
    return next;
  }

  /// Switches to [mode]. [manual]: chosen by the person, which turns
  /// automatic mode choice off. A manual server of the other group is
  /// dropped (automatic choice within the new mode). Reconnects when
  /// connected.
  Future<void> setMode(String mode, {bool manual = true}) async {
    mode = FreedoomSubscriptionSource.modeOf(mode);
    final nodes = _nodes();
    final choice = await nodes.choice();
    if (choice != null) {
      final groups = await nodes.serverGroups();
      if (groups[choice] != null && groups[choice] != mode) {
        await _store.write(FreedoomSubscriptionSource.choiceKey, null);
      }
    }
    await _store.write(FreedoomSubscriptionSource.modeKey, mode);
    if (manual) await _store.write(automaticKey, 'off');
    await load();
    await _rebuild(reconnect: true);
  }

  /// A manual server (or automatic with `null`) from the servers screen. A
  /// server of the other group switches the mode to its group and turns
  /// automatic mode choice off.
  Future<void> chooseNode(String? node) async {
    if (node != null) {
      final group = (await _nodes().serverGroups())[node];
      final mode = FreedoomSubscriptionSource.modeOf(
        await _store.read(FreedoomSubscriptionSource.modeKey),
      );
      if (group != null && group != mode) {
        await _store.write(FreedoomSubscriptionSource.modeKey, group);
        await _store.write(automaticKey, 'off');
      }
    }
    if (node != null) await _store.write(manualKey, node);
    await _choose(node);
    await load();
  }

  /// The last server chosen by hand, if any.
  Future<String?> lastManual() => _store.read(manualKey);

  Future<FreedoomServerSort> sort() async =>
      FreedoomServerSort.of(await _store.read(sortKey));

  Future<void> setSort(FreedoomServerSort sort) =>
      _store.write(sortKey, sort.name);

  /// «Выбирать режим автоматически».
  Future<void> setAutomatic(bool value) async {
    await _store.write(automaticKey, value ? null : 'off');
    await load();
  }
}
