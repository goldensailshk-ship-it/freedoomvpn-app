import 'package:flutter/foundation.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

/// Server mode on the main screen (owner decision of 17.12.2026).
class FreedoomModeState {
  const FreedoomModeState({
    this.available = false,
    this.mode = FreedoomServerGroup.foreign,
    this.automatic = true,
  });

  /// The configuration has Russian nodes; otherwise the switch is hidden.
  final bool available;

  /// [FreedoomServerGroup.foreign] («Зарубежный интернет») or
  /// [FreedoomServerGroup.ru] («Российские сервисы»).
  final String mode;

  /// «Выбирать режим автоматически» (by country).
  final bool automatic;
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

  final FreedoomStore _store;
  final FreedoomNodesService Function() _nodes;
  final Future<void> Function({bool reconnect}) _rebuild;
  final Future<void> Function(String? node) _choose;

  /// Last known state; screens listen to it.
  final state = ValueNotifier(const FreedoomModeState());

  static Future<void> _defaultRebuild({bool reconnect = false}) =>
      FreedoomSubscriptionSource.rebuild(reconnect: reconnect);

  Future<FreedoomModeState> load() async {
    final groups = await _nodes().serverGroups();
    final next = FreedoomModeState(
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
    await _choose(node);
    await load();
  }

  /// «Выбирать режим автоматически».
  Future<void> setAutomatic(bool value) async {
    await _store.write(automaticKey, value ? null : 'off');
    await load();
  }
}
