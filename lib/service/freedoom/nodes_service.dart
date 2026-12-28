import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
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
    FreedoomProbeUrls? urls,
    FreedoomTcpConnect? tcpConnect,
  }) : _urls = urls ?? FreedoomProbeUrls.shared,
       _tcpConnect = tcpConnect ?? _socketConnect,
       _core = core ?? FreedoomCoreClient(),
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
  final FreedoomProbeUrls _urls;
  final FreedoomTcpConnect _tcpConnect;

  /// TCP handshake time with [host]:[port]; `null` = no answer.
  static Future<int?> _socketConnect(
    String host,
    int port,
    Duration timeout,
  ) async {
    final watch = Stopwatch()..start();
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      final elapsed = watch.elapsedMilliseconds;
      socket.destroy();
      return elapsed;
    } on Object {
      return null;
    }
  }

  static int _foreground = 0;

  /// A check the person started (the servers screen) is running: the
  /// background checks stand aside, they share one Xray lock with it.
  static bool get foregroundBusy => _foreground > 0;

  /// Runs [check] as a check the person waits for.
  static Future<T> foreground<T>(Future<T> Function() check) async {
    _foreground++;
    try {
      return await check();
    } finally {
      _foreground--;
    }
  }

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
  /// `null` = no answer. A sliding window (owner, 25.12.2026, notes п. 41):
  /// [window] nodes at a time (read again before each start, so it can
  /// shrink), and as soon as one is done the next one starts; [onProgress]
  /// gets every result at once. [order]: these names first, in this order.
  /// [gate] is awaited before each start (a paused check). [isCancelled]
  /// stops starting new nodes. [names]: only these nodes (all when `null`).
  /// [enough]: no new node starts once it is true.
  Future<Map<String, int?>> quickTest({
    void Function(Map<String, int?> delays)? onProgress,
    bool Function()? isCancelled,
    FreedoomPingMethod method = FreedoomPingMethod.classic,
    Iterable<String>? names,
    bool Function(Map<String, int?> delays)? enough,
    int Function()? window,
    List<String>? order,
    Future<void> Function()? gate,
  }) async {
    final settings = await _settings();
    final wanted = names?.toSet();
    final probes = [
      for (final p in await _probes())
        if (wanted == null || wanted.contains(p.name)) p,
    ];
    if (probes.isEmpty) return {};
    if (order != null) {
      final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
      final position = {for (var i = 0; i < probes.length; i++) probes[i]: i};
      probes.sort((a, b) {
        final byOrder = (rank[a.name] ?? order.length).compareTo(
          rank[b.name] ?? order.length,
        );
        return byOrder != 0 ? byOrder : position[a]!.compareTo(position[b]!);
      });
    }
    final result = <String, int?>{};
    var confirmed = false;
    var enoughNow = false;

    Future<void> one(_Probe p) async {
      int? delay;
      for (final url in _urls.order(settings.pingUrls, ping: true)) {
        if (confirmed && url != _urls.ping) continue;
        final samples = await _sample([p], url, settings, method);
        _onTraffic(settings.pingSamples * stepOneBytesPerSample);
        delay = medianDelay(samples[p]!);
        // TCP needs no address: one pass.
        if (method == FreedoomPingMethod.tcp) break;
        // An address that answers through no node is the address's fault:
        // the next one is tried. Once one answered in this check, silence
        // is the node's fault.
        if (delay != null) {
          confirmed = true;
          _urls.ping = url;
          break;
        }
        if (confirmed) break;
      }
      final previous = result[p.name];
      if (!result.containsKey(p.name) ||
          (delay != null && (previous == null || delay < previous))) {
        result[p.name] = delay;
      }
      onProgress?.call(Map.unmodifiable(result));
      if (enough?.call(result) ?? false) enoughNow = true;
    }

    final running = <Future<void>>{};
    var next = 0;
    bool stopped() => enoughNow || (isCancelled?.call() ?? false);
    while (true) {
      while (!stopped() &&
          next < probes.length &&
          running.length < math.max(1, window?.call() ?? defaultWindow)) {
        if (gate != null) await gate();
        if (stopped()) break;
        final probe = probes[next++];
        late final Future<void> task;
        task = one(probe).whenComplete(() => running.remove(task));
        running.add(task);
      }
      if (running.isEmpty) break;
      await Future.any(running);
    }
    return result;
  }

  /// Nodes pinged at a time when the speed of the connection is not known.
  static const defaultWindow = 5;

  /// [FreedoomProbeSettings.pingSamples] delays per probe of [batch].
  Future<Map<_Probe, List<int?>>> _sample(
    List<_Probe> batch,
    String url,
    FreedoomProbeSettings settings,
    FreedoomPingMethod method,
  ) async {
    final count = settings.pingSamples;
    final timeout = Duration(milliseconds: settings.pingTimeoutMs);
    switch (method) {
      case FreedoomPingMethod.tcp:
        final answers = await Future.wait([
          for (final p in batch) _tcpSamples(p, count, timeout),
        ]);
        return {for (var i = 0; i < batch.length; i++) batch[i]: answers[i]};
      case FreedoomPingMethod.freedoom:
      case FreedoomPingMethod.get:
      case FreedoomPingMethod.head:
        final answers = await _core.probePing(
          items: [for (final p in batch) (xrayJson: p.xrayJson, tag: p.tag)],
          url: url,
          mode: method.name,
          samples: count,
          timeoutMs: settings.pingTimeoutMs,
        );
        return {
          for (var i = 0; i < batch.length; i++)
            batch[i]: i < answers.length
                ? answers[i]
                : List<int?>.filled(count, null),
        };
      case FreedoomPingMethod.classic:
        final samples = {for (final p in batch) p: <int?>[]};
        for (var round = 0; round < count; round++) {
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
        return samples;
    }
  }

  Future<List<int?>> _tcpSamples(_Probe p, int count, Duration timeout) async {
    final target = FreedoomRouteGroup.serverAddress(p.xrayJson, p.tag);
    if (target == null) return List<int?>.filled(count, null);
    return [
      for (var i = 0; i < count; i++)
        await _tcpConnect(target.host, target.port, timeout),
    ];
  }

  /// Step 2 for [names] (all nodes when `null`), one node at a time.
  /// Nodes sharing a name report their best working result. [onStart]
  /// names the node being measured; [isCancelled] stops between nodes.
  Future<Map<String, FreedoomProbeResult>> speedTest({
    Iterable<String>? names,
    bool retry = false,
    void Function(String name, FreedoomProbeResult result)? onResult,
    void Function(String name)? onStart,
    bool Function()? isCancelled,
  }) async {
    final settings = await _settings();
    final wanted = names?.toSet();
    final order = wanted?.toList();
    final probes = [
      for (final p in await _probes())
        if (wanted == null || wanted.contains(p.name)) p,
    ];
    if (order != null) {
      // In the order asked (the best first).
      probes.sort(
        (a, b) => order.indexOf(a.name).compareTo(order.indexOf(b.name)),
      );
    }
    final bytes = retry ? settings.retryBytes : settings.downloadBytes;
    final result = <String, FreedoomProbeResult>{};
    var confirmed = false;
    for (final p in probes) {
      if (isCancelled?.call() ?? false) break;
      onStart?.call(p.name);
      FreedoomProbeResult? probe;
      for (final url in _urls.order(settings.downloadUrls, ping: false)) {
        if (confirmed && url != _urls.download) continue;
        probe = await _core.probeDownload(
          xrayJson: p.xrayJson,
          outboundTag: p.tag,
          url: FreedoomProbeSettings.downloadUrl(url, bytes),
          bytes: bytes,
          settings: settings,
        );
        _onTraffic(probe.bytes);
        // Not one byte: the address may be at fault, try the next one,
        // until one address has given data in this check.
        if (!probe.noData) {
          confirmed = true;
          _urls.download = url;
          break;
        }
        if (confirmed) break;
      }
      if (probe == null) continue;
      final previous = result[p.name];
      if (previous == null ||
          (probe.works && (!previous.works || probe.kbps > previous.kbps))) {
        result[p.name] = probe;
        onResult?.call(p.name, probe);
      }
    }
    return result;
  }

  /// «Проба жизни» of [name] (owner, 28.12.2026, notes п. 46): 16 КБ within
  /// 8 s through the node, no stall rule; `null` when the node is unknown.
  /// Once a test address gave data, only that one is tried, so a dead node
  /// costs at most 8 s.
  Future<FreedoomProbeResult?> aliveTest(String name) async {
    final settings = (await _settings()).forAlive();
    const bytes = FreedoomProbeSettings.aliveBytes;
    final probe = [
      for (final p in await _probes())
        if (p.name == name) p,
    ].firstOrNull;
    if (probe == null) return null;
    FreedoomProbeResult? result;
    for (final url in _urls.order(settings.downloadUrls, ping: false)) {
      final known = _urls.download;
      if (known != null && url != known) continue;
      result = await _core.probeDownload(
        xrayJson: probe.xrayJson,
        outboundTag: probe.tag,
        url: FreedoomProbeSettings.downloadUrl(url, bytes),
        bytes: bytes,
        settings: settings,
      );
      _onTraffic(result.bytes);
      if (!result.noData) {
        _urls.download = url;
        break;
      }
    }
    return result;
  }

  /// The «проба жизни» passed: [FreedoomProbeSettings.aliveBytes] came.
  static bool isAlive(FreedoomProbeResult? result) =>
      result != null && result.bytes >= FreedoomProbeSettings.aliveBytes;

  /// Step 2 for [names] as a job for the Android speed service (notes
  /// п. 37: the speed of «Пинг» is measured even when the App is closed):
  /// for each node, in the order asked, its fcore requests for every test
  /// address in turn. The service runs them as [speedTest] does.
  Future<Map<String, Object?>> speedJob(List<String> names) async {
    final settings = await _settings();
    final probes = [
      for (final p in await _probes())
        if (names.contains(p.name)) p,
    ]..sort((a, b) => names.indexOf(a.name).compareTo(names.indexOf(b.name)));
    final bytes = settings.downloadBytes;
    final urls = _urls.order(settings.downloadUrls, ping: false);
    return {
      'nodes': [
        for (final p in probes)
          {
            'name': p.name,
            'requests': [
              for (final url in urls)
                {
                  'url': url,
                  'request': FreedoomCoreClient.probeRequest(
                    xrayJson: p.xrayJson,
                    outboundTag: p.tag,
                    url: FreedoomProbeSettings.downloadUrl(url, bytes),
                    bytes: bytes,
                    settings: settings,
                  ),
                },
            ],
          },
      ],
    };
  }

  /// A test address gave data in a job of the speed service.
  void confirmDownloadUrl(String url) => _urls.download = url;

  /// Bytes of a job of the speed service, for the traffic counter.
  void countTraffic(int bytes) => _onTraffic(bytes);
}

/// Test addresses that answered last (process memory): later checks start
/// with them instead of waiting for a dead address to time out first. The
/// test build has no backend, so its own `/speedtest` addresses go last.
class FreedoomProbeUrls {
  String? ping;
  String? download;

  static final shared = FreedoomProbeUrls();

  List<String> order(List<String> urls, {required bool ping}) {
    final known = ping ? this.ping : download;
    final list = [...urls];
    if (freedoomTestBuild) {
      final ours = [
        for (final url in list)
          if (url.contains('freedoomnetwork.org')) url,
      ];
      list
        ..removeWhere(ours.contains)
        ..addAll(ours);
    }
    if (known != null && list.remove(known)) list.insert(0, known);
    return list;
  }
}

/// TCP handshake time with a server; `null` = no answer.
typedef FreedoomTcpConnect = Future<int?> Function(
  String host,
  int port,
  Duration timeout,
);

class _Probe {
  _Probe(this.name, this.xrayJson, this.tag);

  final String name;
  final String xrayJson;
  final String tag;
}
