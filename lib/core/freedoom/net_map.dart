/// Map of working servers by network, zone and protocol (answer of the main
/// chat, 27.12.2026): `GET /app/net-map` and the signed `net_map`
/// thresholds of `GET /app/config`.
///
/// The app never switches by the map alone: the map only sets the check
/// order and may let a check skip a measurement in this zone; a switch still
/// needs the life probe.
library;

/// Signed `net_map` object of `GET /app/config`.
class FreedoomNetMapSettings {
  const FreedoomNetMapSettings({
    this.okMinutes = 15,
    this.failMinutes = 30,
    this.staleMinutes = 60,
    this.minDevices = 1,
  });

  factory FreedoomNetMapSettings.fromJson(Object? json) {
    if (json is! Map) return const FreedoomNetMapSettings();
    int read(String key, int fallback) {
      final value = json[key];
      return value is num && value > 0 ? value.toInt() : fallback;
    }

    return FreedoomNetMapSettings(
      okMinutes: read('ok_minutes', 15),
      failMinutes: read('fail_minutes', 30),
      staleMinutes: read('stale_minutes', 60),
      minDevices: read('min_devices', 1),
    );
  }

  /// `ok` = at least one success within this many minutes.
  final int okMinutes;

  /// `limited` / `blocked` = failures from [minDevices] devices within this
  /// many minutes and no success after them.
  final int failMinutes;

  /// Older data is `unknown`.
  final int staleMinutes;
  final int minDevices;

  Map<String, dynamic> toJson() => {
    'ok_minutes': okMinutes,
    'fail_minutes': failMinutes,
    'stale_minutes': staleMinutes,
    'min_devices': minDevices,
  };
}

/// State of a node in a zone: `ok`, `limited`, `blocked` or `unknown`.
abstract final class FreedoomNetMapState {
  static const ok = 'ok';
  static const limited = 'limited';
  static const blocked = 'blocked';
  static const unknown = 'unknown';

  static const all = {ok, limited, blocked, unknown};
}

class FreedoomNetMapNode {
  const FreedoomNetMapNode({
    required this.remarks,
    required this.state,
    this.group = 'foreign',
    this.protocol,
    this.lastOkAt,
    this.devices = 0,
  });

  factory FreedoomNetMapNode.fromJson(Map<String, dynamic> json) {
    final state = json['state'];
    final lastOk = json['last_ok_at'];
    return FreedoomNetMapNode(
      remarks: json['remarks'] as String,
      state: state is String && FreedoomNetMapState.all.contains(state)
          ? state
          : FreedoomNetMapState.unknown,
      group: json['group'] as String? ?? 'foreign',
      protocol: json['protocol'] as String?,
      lastOkAt: lastOk is String ? DateTime.tryParse(lastOk) : null,
      devices: (json['devices'] as num?)?.toInt() ?? 0,
    );
  }

  /// Host name from the panel (the app matches nodes by it).
  final String remarks;
  final String state;
  final String group;
  final String? protocol;
  final DateTime? lastOkAt;
  final int devices;
}

/// Payload of the signed `GET /app/net-map` answer.
class FreedoomNetMap {
  const FreedoomNetMap({
    required this.scope,
    required this.generatedAt,
    this.ttlS = 300,
    this.nodes = const [],
    this.protocolOrder = const [],
  });

  factory FreedoomNetMap.fromJson(Map<String, dynamic> json) {
    final nodes = json['nodes'];
    final order = json['protocol_order'];
    final ttl = json['ttl_s'];
    return FreedoomNetMap(
      scope: json['scope'] as String,
      generatedAt: DateTime.parse(json['generated_at'] as String),
      ttlS: ttl is num && ttl > 0 ? ttl.toInt() : 300,
      nodes: [
        if (nodes is List)
          for (final node in nodes)
            if (node is Map<String, dynamic> && node['remarks'] is String)
              FreedoomNetMapNode.fromJson(node),
      ],
      protocolOrder: [
        if (order is List)
          for (final item in order)
            if (item is String) item,
      ],
    );
  }

  /// `mobile:25001:12345` or `wifi:AS12389`.
  final String scope;
  final DateTime generatedAt;
  final int ttlS;
  final List<FreedoomNetMapNode> nodes;
  final List<String> protocolOrder;

  bool freshAt(DateTime now) =>
      now.difference(generatedAt) < Duration(seconds: ttlS);

  /// State of the node with these remarks; `unknown` when the map has none.
  String stateOf(String remarks) {
    for (final node in nodes) {
      if (node.remarks == remarks) return node.state;
    }
    return FreedoomNetMapState.unknown;
  }

  /// [names] in check order: `ok` first, then `unknown`, `limited`,
  /// `blocked`; within a state by [protocolOrder]; otherwise as given.
  List<String> order(List<String> names) {
    const rank = {
      FreedoomNetMapState.ok: 0,
      FreedoomNetMapState.unknown: 1,
      FreedoomNetMapState.limited: 2,
      FreedoomNetMapState.blocked: 3,
    };
    final byName = {for (final node in nodes) node.remarks: node};
    int protocolRank(String name) {
      final index = protocolOrder.indexOf(byName[name]?.protocol ?? '');
      return index < 0 ? protocolOrder.length : index;
    }

    final indexed = names.indexed.toList()
      ..sort((a, b) {
        final state = rank[stateOf(a.$2)]!.compareTo(rank[stateOf(b.$2)]!);
        if (state != 0) return state;
        final protocol = protocolRank(a.$2).compareTo(protocolRank(b.$2));
        return protocol != 0 ? protocol : a.$1.compareTo(b.$1);
      });
    return [for (final item in indexed) item.$2];
  }
}

/// Query of `GET /app/net-map` for a network key of the app
/// (`mobile:25001`, `mobile:25001:tac12345`, `wifi:...`); `null` for other
/// networks. The zone goes only when the key has it (location permission).
Map<String, String>? netMapQuery(String networkKey) {
  final mobile = RegExp(r'^mobile:(\d{5,6})(?::(?:tac|lac)(\d+))?$')
      .firstMatch(networkKey);
  if (mobile != null) {
    return {
      'net': 'mobile',
      'mcc_mnc': mobile.group(1)!,
      if (mobile.group(2) != null) 'zone': mobile.group(2)!,
    };
  }
  if (networkKey == 'wifi' || networkKey.startsWith('wifi:')) {
    return {'net': 'wifi'};
  }
  return null;
}
