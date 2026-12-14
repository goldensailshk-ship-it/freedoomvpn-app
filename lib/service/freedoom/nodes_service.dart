import 'dart:convert';

import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/shared/ping/batch.dart';
import 'package:onexray/service/shared/ping/state.dart';

typedef FreedoomPingRunner = Future<List<PingBatchResult>> Function(
  List<PingBatchSource> sources,
);

/// Nodes of the current FreedoomVPN configuration for the server screen:
/// names in panel order, latency measured outside the tunnel (the App is
/// excluded from the VPN), and the manual choice.
class FreedoomNodesService {
  FreedoomNodesService({
    Future<List<Map<String, dynamic>>> Function()? xray,
    FreedoomStore? store,
    FreedoomPingRunner? ping,
  }) : _xray = xray ?? _storedXray,
       _store = store ?? FreedoomServices.instance.store,
       _ping = ping ?? _defaultPing;

  /// Node configurations of the last verified configuration.
  final Future<List<Map<String, dynamic>>> Function() _xray;
  final FreedoomStore _store;
  final FreedoomPingRunner _ping;

  static Future<List<PingBatchResult>> _defaultPing(
    List<PingBatchSource> sources,
  ) async {
    final state = PingState();
    await state.readFromPreferences();
    return PingBatchRunner.run(sources, state);
  }

  static Future<List<Map<String, dynamic>>> _storedXray() async =>
      (await FreedoomServices.instance.session.load()).config?.xray ?? const [];

  /// Distinct node names in panel order; empty without a configuration.
  Future<List<String>> names() async {
    final seen = <String>{};
    return [
      for (final name in FreedoomRouteGroups.nodeNames(await _xray()))
        if (seen.add(name)) name,
    ];
  }

  /// Manual choice; `null` = automatic.
  Future<String?> choice() => _store.read(FreedoomSubscriptionSource.choiceKey);

  /// Latency per node name in milliseconds, or [PingDelayConstants.error].
  /// Nodes sharing a name report their best result.
  Future<Map<String, int>> measure() async {
    final groups = FreedoomRouteGroups.build(await _xray());
    final probes = [
      for (final group in groups)
        for (final member in group.members)
          (
            name: member.name,
            source: PingBatchSource(
              jsonEncode(FreedoomRouteGroups.probeConfig(group, member)),
              outboundTag: member.tag,
            ),
          ),
    ];
    final result = <String, int>{};
    for (
      var start = 0;
      start < probes.length;
      start += PingBatchRunner.maxBatchSize
    ) {
      final batch = probes.skip(start).take(PingBatchRunner.maxBatchSize);
      final answers = await _ping([for (final probe in batch) probe.source]);
      var index = 0;
      for (final probe in batch) {
        final answer = answers[index++];
        final delay =
            answer.success && PingDelayConstants.isSuccessful(answer.delay)
            ? answer.delay
            : PingDelayConstants.error;
        final previous = result[probe.name];
        if (previous == null ||
            (PingDelayConstants.isSuccessful(delay) &&
                (!PingDelayConstants.isSuccessful(previous) ||
                    delay < previous))) {
          result[probe.name] = delay;
        }
      }
    }
    return result;
  }
}
