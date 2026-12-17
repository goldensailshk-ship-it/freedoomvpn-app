import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';
import 'package:onexray/service/shared/ping/batch.dart';
import 'package:onexray/service/shared/ping/state.dart';

typedef FreedoomPingRunner = Future<List<PingBatchResult>> Function(
  List<PingBatchSource> sources,
  String url,
  int timeoutMs,
);

/// Node checks for the server screen (plan п. 7.2). Step 1: latency through
/// each whole node, median of several samples. Step 2: a real download
/// through the best nodes with stall and drop detection. Both run outside
/// the tunnel (the App is excluded from the VPN; fcore uses its own Xray
/// instance). A test address that fails through every node is skipped for
/// the next one, and nodes are not marked unavailable because of it.
class FreedoomNodesService {
  FreedoomNodesService({
    Future<List<Map<String, dynamic>>> Function()? xray,
    Future<FreedoomProbeSettings> Function()? settings,
    FreedoomStore? store,
    FreedoomPingRunner? ping,
    FreedoomCoreClient? core,
    void Function(int bytes)? onTraffic,
  }) : _core = core ?? FreedoomCoreClient(),
       _onTraffic = onTraffic ?? _countTraffic,
       _xray = xray ?? _storedXray,
       _settings = settings ?? _storedSettings,
       _store = store ?? FreedoomServices.instance.store,
       _ping = ping ?? _defaultPing;

  /// Node configurations of the last verified configuration.
  final Future<List<Map<String, dynamic>>> Function() _xray;
  final Future<FreedoomProbeSettings> Function() _settings;
  final FreedoomStore _store;
  final FreedoomCoreClient _core;
  final FreedoomPingRunner _ping;
  final void Function(int bytes) _onTraffic;

  /// Step 1 costs about 5 KB per node for 3 samples (plan п. 7.4).
  static const stepOneBytesPerSample = 1700;

  static void _countTraffic(int bytes) => unawaited(
    FreedoomTelemetryService.instance.countBytes(bytes).catchError((_) {}),
  );

  /// Whether real download tests run on this platform.
  bool get canTestSpeed => _core.supported;

  Future<FreedoomProbeSettings> settings() => _settings();

  /// Node configurations of the last verified configuration.
  Future<List<Map<String, dynamic>>> xray() => _xray();

  static Future<List<Map<String, dynamic>>> _storedXray() async =>
      (await FreedoomServices.instance.session.load()).config?.xray ?? const [];

  static Future<FreedoomProbeSettings> _storedSettings() =>
      FreedoomServices.instance.session.probeSettings();

  static Future<List<PingBatchResult>> _defaultPing(
    List<PingBatchSource> sources,
    String url,
    int timeoutMs,
  ) {
    final state = PingState()
      ..url = PingUrl.custom
      ..customUrl = url
      ..timeout = (timeoutMs / 1000).clamp(PingTimeout.min, PingTimeout.max);
    return PingBatchRunner.run(sources, state);
  }

  /// Distinct node names in panel order; empty without a configuration.
  Future<List<String>> names() async {
    final seen = <String>{};
    return [
      for (final name in FreedoomRouteGroups.nodeNames(await _xray()))
        if (seen.add(name)) name,
    ];
  }

  /// [FreedoomServerGroup] of each node name.
  Future<Map<String, String>> serverGroups() async =>
      FreedoomRouteGroups.serverGroups(await _xray());

  /// Manual choice; `null` = automatic.
  Future<String?> choice() => _store.read(FreedoomSubscriptionSource.choiceKey);

  /// Server mode ([FreedoomSubscriptionSource.modeKey]).
  Future<String> mode() async => FreedoomSubscriptionSource.modeOf(
    await _store.read(FreedoomSubscriptionSource.modeKey),
  );

  /// A node of the running group in automatic mode (see
  /// [FreedoomSubscriptionSource.groupKey]).
  Future<String?> groupChoice() =>
      _store.read(FreedoomSubscriptionSource.groupKey);

  Future<List<_Probe>> _probes() async => [
    for (final group in FreedoomRouteGroups.build(await _xray()))
      for (final member in group.members)
        _Probe(
          member.name,
          jsonEncode(FreedoomRouteGroups.probeConfig(group, member)),
          member.tag,
        ),
  ];

  /// Step 1: median latency per node name (best of nodes sharing a name);
  /// `null` = no answer.
  Future<Map<String, int?>> quickTest() async {
    final settings = await _settings();
    final probes = await _probes();
    if (probes.isEmpty) return {};
    Map<String, int?> result = {for (final p in probes) p.name: null};
    for (final url in settings.pingUrls) {
      final samples = {for (final p in probes) p: <int?>[]};
      for (var round = 0; round < settings.pingSamples; round++) {
        for (
          var start = 0;
          start < probes.length;
          start += PingBatchRunner.maxBatchSize
        ) {
          final batch = probes
              .skip(start)
              .take(PingBatchRunner.maxBatchSize)
              .toList();
          final answers = await _ping(
            [
              for (final p in batch)
                PingBatchSource(p.xrayJson, outboundTag: p.tag),
            ],
            url,
            settings.pingTimeoutMs,
          );
          for (var i = 0; i < batch.length; i++) {
            final answer = i < answers.length ? answers[i] : null;
            samples[batch[i]]!.add(
              answer != null &&
                      answer.success &&
                      PingDelayConstants.isSuccessful(answer.delay)
                  ? answer.delay
                  : null,
            );
          }
        }
      }
      result = {};
      for (final p in probes) {
        final delay = medianDelay(samples[p]!);
        final previous = result[p.name];
        if (!result.containsKey(p.name) ||
            (delay != null && (previous == null || delay < previous))) {
          result[p.name] = delay;
        }
      }
      _onTraffic(probes.length * settings.pingSamples * stepOneBytesPerSample);
      // An address that answers through no node is the address's fault.
      if (result.values.any((delay) => delay != null)) break;
    }
    return result;
  }

  /// Step 2 for [names] (all nodes when `null`), one node at a time.
  /// Nodes sharing a name report their best working result.
  Future<Map<String, FreedoomProbeResult>> speedTest({
    Iterable<String>? names,
    bool retry = false,
    void Function(String name, FreedoomProbeResult result)? onResult,
  }) async {
    final settings = await _settings();
    final wanted = names?.toSet();
    final probes = [
      for (final p in await _probes())
        if (wanted == null || wanted.contains(p.name)) p,
    ];
    final bytes = retry ? settings.retryBytes : settings.downloadBytes;
    var result = <String, FreedoomProbeResult>{};
    for (final url in settings.downloadUrls) {
      result = {};
      for (final p in probes) {
        final probe = await _core.probeDownload(
          xrayJson: p.xrayJson,
          outboundTag: p.tag,
          url: FreedoomProbeSettings.downloadUrl(url, bytes),
          bytes: bytes,
          settings: settings,
        );
        _onTraffic(probe.bytes);
        final previous = result[p.name];
        if (previous == null ||
            (probe.works && (!previous.works || probe.kbps > previous.kbps))) {
          result[p.name] = probe;
          onResult?.call(p.name, probe);
        }
      }
      // Not one byte through any node: try the next test address.
      if (result.values.any((probe) => !probe.noData)) break;
    }
    return result;
  }
}

class _Probe {
  _Probe(this.name, this.xrayJson, this.tag);

  final String name;
  final String xrayJson;
  final String tag;
}
