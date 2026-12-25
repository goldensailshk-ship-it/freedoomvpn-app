import 'dart:convert';
import 'dart:io';

import 'package:onexray/core/freedoom/country_watch.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/country_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/network_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';
import 'package:onexray/service/freedoom/test_log.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// One server on the debug screen.
class FreedoomTestNode {
  const FreedoomTestNode({
    required this.name,
    required this.russian,
    required this.automatic,
    this.manual,
  });

  final String name;

  /// As used now (`group: ru`).
  final bool russian;

  /// By the 🇷🇺 flag or the word RUS in the name.
  final bool automatic;

  /// Set by hand on the debug screen; `null` = automatic.
  final bool? manual;
}

class FreedoomTestDebugState {
  const FreedoomTestDebugState({
    this.network = '',
    this.operatorName,
    this.ipCountry,
    this.watch = const FreedoomCountryWatch(),
    this.mode = const FreedoomModeState(),
    this.nodes = const [],
    this.log = const [],
    this.probes = 0,
    this.trafficHours = const {},
  });

  final String network;
  final String? operatorName;

  /// Set by hand for Wi-Fi (no backend to tell it).
  final String? ipCountry;
  final FreedoomCountryWatch watch;
  final FreedoomModeState mode;
  final List<FreedoomTestNode> nodes;

  /// Journal, newest first.
  final List<Map<String, dynamic>> log;

  /// Measurements kept on the phone.
  final int probes;

  /// Bytes of node checks by hour (local), newest first (notes п. 36).
  final Map<String, int> trafficHours;
}

/// FreedoomVPN Test only: data and actions of the debug screen.
class FreedoomTestDebugService {
  FreedoomTestDebugService({
    this._store,
    FreedoomNodesService Function()? nodes,
    FreedoomTestLog? log,
  }) : _nodes = nodes ?? FreedoomNodesService.new,
       _log = log ?? FreedoomTestLog.instance;

  static final instance = FreedoomTestDebugService();

  final FreedoomStore? _store;
  final FreedoomNodesService Function() _nodes;
  final FreedoomTestLog _log;

  FreedoomStore get _storage => _store ?? FreedoomServices.instance.store;

  Future<FreedoomTestDebugState> load() async {
    final network = await FreedoomNetworkService.instance.details();
    final xray = await _nodes().xray();
    final groups = FreedoomRouteGroups.serverGroups(xray);
    final marks = await _marks();
    final queue = _decode(
      await _storage.read(FreedoomTelemetryService.queueKey),
    );
    final country = await _storage.read(FreedoomCountryService.testCountryKey);
    return FreedoomTestDebugState(
      network: network.key,
      operatorName: network.operator,
      ipCountry: country == null || country.isEmpty ? null : country,
      watch: FreedoomCountryWatch.fromJson(
        _decode(await _storage.read(FreedoomCountryService.watchKey)),
      ),
      mode: await FreedoomModeService.instance.load(),
      nodes: [
        for (final name in FreedoomRouteGroups.nodeNames(xray))
          FreedoomTestNode(
            name: name,
            russian: groups[name] == FreedoomServerGroup.ru,
            automatic: FreedoomTestBuild.looksRussian(name),
            manual: marks[name],
          ),
      ],
      log: (await _log.read()).reversed.take(300).toList(),
      probes: queue is List ? queue.length : 0,
      trafficHours: Map.fromEntries(
        _hours(_decode(await _storage.read(FreedoomTelemetryService.hoursKey))),
      ),
    );
  }

  static List<MapEntry<String, int>> _hours(Object? json) {
    final entries = [
      if (json is Map<String, dynamic>)
        for (final entry in json.entries)
          if (entry.value is num)
            MapEntry(entry.key, (entry.value as num).toInt()),
    ]..sort((a, b) => b.key.compareTo(a.key));
    return entries;
  }

  Future<Map<String, bool>> _marks() async {
    final raw = _decode(await _storage.read(FreedoomTestBuild.marksKey));
    return {
      if (raw is Map)
        for (final entry in raw.entries)
          if (entry.key is String && entry.value is bool)
            entry.key as String: entry.value as bool,
    };
  }

  /// «Россия» by hand ([value]) or automatic (`null`); the subscription is
  /// read from the panel again with the new marks.
  Future<void> setMark(String node, bool? value) async {
    final marks = await _marks();
    if (value == null) {
      marks.remove(node);
    } else {
      marks[node] = value;
    }
    await _storage.write(FreedoomTestBuild.marksKey, jsonEncode(marks));
    await FreedoomSubscriptionSource.sync();
  }

  /// The IP country for Wi-Fi (`null` = unknown), then a country check.
  Future<void> setIpCountry(String? code) async {
    await _storage.write(FreedoomCountryService.testCountryKey, code ?? '');
    await FreedoomCountryService.instance.check();
  }

  Future<void> clearLog() => _log.clear();

  /// Everything the test run measured, as one JSON file for the developer.
  Future<String> exportFile() async {
    final info = await PackageInfo.fromPlatform();
    final network = await FreedoomNetworkService.instance.details();
    final xray = await _nodes().xray();
    final data = {
      'app': '${info.version}+${info.buildNumber}',
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'network': {
        'kind': network.kind,
        'key': network.key,
        'operator': network.operator,
      },
      'mode': {
        'mode': (await FreedoomModeService.instance.load()).mode,
        'automatic': (await FreedoomModeService.instance.load()).automatic,
      },
      'ip_country_by_hand': await _storage.read(
        FreedoomCountryService.testCountryKey,
      ),
      'country_watch': _decode(
        await _storage.read(FreedoomCountryService.watchKey),
      ),
      'nodes': FreedoomRouteGroups.serverGroups(xray),
      'marks': await _marks(),
      'history': _decode(
        await _storage.read(FreedoomNodeHistoryService.storeKey),
      ),
      'probe_traffic': _decode(
        await _storage.read(FreedoomTelemetryService.trafficKey),
      ),
      'probe_traffic_hours': _decode(
        await _storage.read(FreedoomTelemetryService.hoursKey),
      ),
      'probes': _decode(await _storage.read(FreedoomTelemetryService.queueKey)),
      'log': await _log.read(),
    };
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp('[^0-9]'), '')
        .substring(0, 12);
    final file = File('${dir.path}/freedoomvpn-test-$stamp.json');
    await file.writeAsString(const JsonEncoder.withIndent(' ').convert(data));
    return file.path;
  }

  /// Exports and opens the system share sheet (Telegram, mail…).
  Future<void> share() async {
    final path = await exportFile();
    await SharePlus.instance.share(
      ShareParams(files: [XFile(path)], subject: 'FreedoomVPN Test'),
    );
  }

  static Object? _decode(String? raw) {
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return raw;
    }
  }
}
