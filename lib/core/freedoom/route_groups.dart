import 'dart:convert';

import 'package:collection/collection.dart';

/// Builds runnable Xray configurations from the per-node Xray JSON that
/// Remnawave sends (one configuration per host).
///
/// Rules (decision of 13.12.2026): `routing` and `dns` come from the panel
/// unchanged. The only rewrite is the proxy outbound of a node: every rule
/// that leads to it leads to the auto-select balancer [balancerTag] instead,
/// so the App can move new connections to another node without a restart.
/// Nodes whose remaining configuration is equal share one configuration
/// ("group"); different panel rules give separate groups.
abstract final class FreedoomRouteGroups {
  static const balancerTag = 'fv-auto';

  /// Protocols of outbounds that carry traffic to a node.
  static const proxyProtocols = {
    'vless',
    'vmess',
    'trojan',
    'shadowsocks',
    'hysteria',
    'hysteria2',
    'wireguard',
    'socks',
    'http',
  };

  /// Catch-all rule appended when the panel's default route (the first
  /// outbound) is the proxy: Xray sends unmatched traffic to the first
  /// outbound and has no default balancer.
  static const catchAllRule = {
    'type': 'field',
    'network': 'tcp,udp',
    'balancerTag': balancerTag,
  };

  /// Tag of the private Xray API used to switch nodes without a restart.
  static const apiTag = 'fv-api';

  /// Adds the private Xray API (RoutingService only) listening on [socket],
  /// unless the panel configures its own `api`. Only for automatic groups:
  /// a pinned node has nothing to switch.
  static Map<String, dynamic> withApi(
    Map<String, dynamic> config,
    String socket,
  ) {
    final balancers =
        ((config['routing'] as Map?)?['balancers'] as List?) ?? const [];
    final automatic = balancers.any(
      (b) =>
          b is Map &&
          b['tag'] == balancerTag &&
          ((b['selector'] as List?)?.length ?? 0) > 1,
    );
    if (!automatic || config.containsKey('api')) return config;
    return {
      ...config,
      'api': {
        'tag': apiTag,
        'listen': socket,
        'services': ['RoutingService'],
      },
    };
  }

  /// Whether [config] routes through the FreedoomVPN balancer.
  static bool hasBalancer(Map<String, dynamic> config) {
    final balancers =
        ((config['routing'] as Map?)?['balancers'] as List?) ?? const [];
    return balancers.any((b) => b is Map && b['tag'] == balancerTag);
  }

  /// Whether [tag] is a node proxy outbound (`fv-n<node>-<k>`), not a
  /// dialer chain (`fv-n<node>-c<k>`).
  static bool isNodeTag(String tag) => _nodeTag.hasMatch(tag);

  static final _nodeTag = RegExp(r'^fv-n\d+-\d+$');

  /// Default address for the latency samples of automatic choice.
  static const defaultProbeUrl = 'https://cp.cloudflare.com/';

  /// Groups [nodes] (the `xray` array of the signed configuration, in panel
  /// order). Throws [FormatException] when a node has no proxy outbound.
  ///
  /// Automatic choice: with several nodes the balancer uses Xray's
  /// `leastPing` with a `burstObservatory` over its nodes (samples to
  /// [probeUrl] through each node), falling back to the first node.
  /// [pinned]: the user's manual choice by node name; only the group with
  /// that node is returned, limited to it. Unknown names mean automatic.
  static List<FreedoomRouteGroup> build(
    List<Map<String, dynamic>> nodes, {
    String? pinned,
    String probeUrl = defaultProbeUrl,
  }) {
    final groups = <String, _GroupBuilder>{};
    for (var index = 0; index < nodes.length; index++) {
      final node = _NodeParts.split(nodes[index], index);
      groups.putIfAbsent(node.key, () => _GroupBuilder(node)).add(node);
    }
    if (pinned != null) {
      for (final group in groups.values) {
        if (group.hasNode(pinned)) {
          return [group.build(only: pinned, probeUrl: probeUrl)];
        }
      }
    }
    return [for (final group in groups.values) group.build(probeUrl: probeUrl)];
  }

  /// [FreedoomServerGroup] of each node name.
  static Map<String, String> serverGroups(List<Map<String, dynamic>> nodes) => {
    for (var index = 0; index < nodes.length; index++)
      _NodeParts.split(nodes[index], index).name: FreedoomServerGroup.of(
        nodes[index],
      ),
  };

  /// Names of all nodes in panel order (one per node, as shown to users).
  static List<String> nodeNames(List<Map<String, dynamic>> nodes) => [
    for (var index = 0; index < nodes.length; index++)
      _NodeParts.split(nodes[index], index).name,
  ];

  /// Minimal configuration to measure [member] alone: its proxy and the
  /// outbounds it dials through. No inbounds, routing or DNS.
  static Map<String, dynamic> probeConfig(
    FreedoomRouteGroup group,
    FreedoomRouteMember member,
  ) {
    final outbounds = [
      for (final value in group.config['outbounds'] as List? ?? const [])
        if (value is Map<String, dynamic>) value,
    ];
    final picked = <Map<String, dynamic>>[];
    String? tag = member.tag;
    while (tag != null && picked.every((o) => o['tag'] != tag)) {
      final current = tag;
      final outbound = outbounds.where((o) => o['tag'] == current).firstOrNull;
      if (outbound == null) break;
      picked.add(_copy(outbound));
      final dialer =
          ((outbound['streamSettings'] as Map?)?['sockopt']
              as Map?)?['dialerProxy'];
      tag = dialer is String ? dialer : null;
    }
    return {'outbounds': picked};
  }

  /// Whether [compiled] keeps [panel]'s `routing` and `dns`: equal except the
  /// proxy tag replaced with the balancer (and the catch-all rule when the
  /// panel's default route was the proxy). Used by tests and e2e.
  static bool keepsPanelRouting(
    Map<String, dynamic> panel,
    Map<String, dynamic> compiled,
  ) {
    final node = _NodeParts.split(panel, 0);
    final expected = _routing(node.routing, catchAll: node.defaultIsProxy);
    final actual = Map<String, dynamic>.from(
      compiled['routing'] as Map? ?? const {},
    )..remove('balancers');
    final panelBalancers = (node.routing['balancers'] as List?) ?? const [];
    final compiledBalancers =
        ((compiled['routing'] as Map?)?['balancers'] as List?) ?? const [];
    final otherBalancers = [
      for (final balancer in compiledBalancers)
        if (balancer is Map && balancer['tag'] != balancerTag) balancer,
    ];
    expected.remove('balancers');
    return _canonical(expected) == _canonical(actual) &&
        _canonical(panelBalancers) == _canonical(otherBalancers) &&
        _canonical(panel['dns']) == _canonical(compiled['dns']);
  }

  static Map<String, dynamic> _routing(
    Map<String, dynamic> routing, {
    required bool catchAll,
  }) {
    final rules = [...(routing['rules'] as List? ?? const [])];
    if (catchAll) {
      rules.add(Map<String, dynamic>.of(catchAllRule));
    }
    return {...routing, 'rules': rules};
  }
}

/// Server group of a node (owner decision of 17.12.2026): the backend marks
/// each node of the signed `xray` array with `"group": "ru"` for hosts
/// tagged `RUS` in the panel, otherwise `"foreign"`. Missing or unknown
/// values mean [foreign]. Nodes of different groups never share a balancer.
abstract final class FreedoomServerGroup {
  static const foreign = 'foreign';
  static const ru = 'ru';

  static String of(Map<String, dynamic> node) {
    final value = node['group'];
    return value is String && value.trim().toLowerCase() == ru ? ru : foreign;
  }
}

/// One runnable configuration and the nodes its balancer chooses from.
class FreedoomRouteGroup {
  const FreedoomRouteGroup({
    required this.config,
    required this.members,
    this.serverGroup = FreedoomServerGroup.foreign,
  });

  /// [FreedoomServerGroup] of all its nodes.
  final String serverGroup;

  /// The server address of the outbound [tag] in [xrayJson] (vnext,
  /// servers or address/port settings); `null` when there is none.
  static ({String host, int port})? serverAddress(String xrayJson, String tag) {
    try {
      final config = jsonDecode(xrayJson) as Map<String, dynamic>;
      for (final outbound in (config['outbounds'] as List? ?? const [])) {
        if (outbound is! Map || outbound['tag'] != tag) continue;
        final settings = outbound['settings'];
        if (settings is! Map) return null;
        Map? first(Object? list) =>
            list is List && list.isNotEmpty && list.first is Map
            ? list.first as Map
            : null;
        final server =
            first(settings['vnext']) ?? first(settings['servers']) ?? settings;
        final host = server['address'];
        final port = server['port'];
        if (host is String && host.isNotEmpty && port is num) {
          return (host: host, port: port.toInt());
        }
        return null;
      }
    } on Object {
      return null;
    }
    return null;
  }

  /// Complete Xray JSON (panel routing and dns, balancer added; no panel
  /// inbounds).
  final Map<String, dynamic> config;

  /// Proxy outbounds in panel order.
  final List<FreedoomRouteMember> members;
}

class FreedoomRouteMember {
  const FreedoomRouteMember({
    required this.node,
    required this.tag,
    required this.name,
  });

  /// Index of the node in the signed `xray` array.
  final int node;

  /// Outbound tag inside [FreedoomRouteGroup.config]; the balancer target.
  final String tag;

  /// Host name from the panel (`remarks`).
  final String name;
}

class _NodeParts {
  _NodeParts({
    required this.index,
    required this.source,
    required this.name,
    required this.proxies,
    required this.chains,
    required this.shared,
    required this.routing,
    required this.defaultIsProxy,
    required this.key,
    required this.group,
  });

  final int index;
  final String group;
  final Map<String, dynamic> source;
  final String name;

  /// Proxy outbounds that rules (or the default route) lead to.
  final List<Map<String, dynamic>> proxies;

  /// Outbounds the proxies dial through (`sockopt.dialerProxy`), node-owned.
  final List<Map<String, dynamic>> chains;

  /// Other outbounds (direct, block, dns...), in panel order.
  final List<Map<String, dynamic>> shared;

  /// Panel routing with proxy tags replaced by the balancer.
  final Map<String, dynamic> routing;
  final bool defaultIsProxy;

  /// Equal for nodes that can share one configuration.
  final String key;

  factory _NodeParts.split(Map<String, dynamic> source, int index) {
    final outbounds = [
      for (final value in source['outbounds'] as List? ?? const [])
        if (value is Map<String, dynamic>) value,
    ];
    final routing = Map<String, dynamic>.from(
      source['routing'] as Map? ?? const {},
    );
    final rules = [
      for (final value in routing['rules'] as List? ?? const [])
        if (value is Map<String, dynamic>) value,
    ];
    bool isProxy(Map<String, dynamic> outbound) =>
        FreedoomRouteGroups.proxyProtocols.contains(outbound['protocol']);

    final proxyTags = <String>{
      for (final rule in rules)
        if (rule['outboundTag'] case final String tag
            when outbounds.any((o) => o['tag'] == tag && isProxy(o)))
          tag,
    };
    final defaultIsProxy = outbounds.isNotEmpty && isProxy(outbounds.first);
    if (defaultIsProxy && outbounds.first['tag'] is String) {
      proxyTags.add(outbounds.first['tag'] as String);
    }
    if (proxyTags.isEmpty) {
      throw FormatException('node $index has no proxy outbound');
    }

    final chainTags = <String>{};
    void collectChains(Map<String, dynamic> outbound) {
      final dialer =
          ((outbound['streamSettings'] as Map?)?['sockopt']
              as Map?)?['dialerProxy'];
      if (dialer is String && chainTags.add(dialer)) {
        for (final next in outbounds.where((o) => o['tag'] == dialer)) {
          collectChains(next);
        }
      }
    }

    final proxies = [
      for (final outbound in outbounds)
        if (proxyTags.contains(outbound['tag'])) outbound,
    ];
    proxies.forEach(collectChains);
    chainTags.removeAll(proxyTags);
    final chains = [
      for (final outbound in outbounds)
        if (chainTags.contains(outbound['tag'])) outbound,
    ];
    final shared = [
      for (final outbound in outbounds)
        if (!proxyTags.contains(outbound['tag']) &&
            !chainTags.contains(outbound['tag']))
          outbound,
    ];

    routing['rules'] = [
      for (final rule in rules)
        if (proxyTags.contains(rule['outboundTag']))
          ({...rule}
            ..remove('outboundTag')
            ..['balancerTag'] = FreedoomRouteGroups.balancerTag)
        else
          rule,
    ];

    final group = FreedoomServerGroup.of(source);
    final rest = Map<String, dynamic>.of(source)
      ..remove('remarks')
      ..remove('group')
      ..remove('outbounds')
      ..['routing'] = routing;
    final key = _canonical({
      'group': group,
      'rest': rest,
      'shared': shared,
      'defaultIsProxy': defaultIsProxy,
    });
    final remarks = source['remarks'];
    return _NodeParts(
      index: index,
      source: source,
      name: remarks is String && remarks.trim().isNotEmpty
          ? remarks.trim()
          : 'Node ${index + 1}',
      proxies: proxies,
      chains: chains,
      shared: shared,
      routing: routing,
      defaultIsProxy: defaultIsProxy,
      key: key,
      group: group,
    );
  }
}

class _GroupBuilder {
  _GroupBuilder(this.base);

  final _NodeParts base;
  final _nodes = <_NodeParts>[];

  void add(_NodeParts node) => _nodes.add(node);

  bool hasNode(String name) => _nodes.any((node) => node.name == name);

  FreedoomRouteGroup build({String? only, required String probeUrl}) {
    final members = <FreedoomRouteMember>[];
    final nodeOutbounds = <Map<String, dynamic>>[];
    for (final node in _nodes) {
      if (only != null && node.name != only) continue;
      // Tags are made unique per node; dialerProxy links follow the rename.
      final rename = <String, String>{};
      for (var i = 0; i < node.proxies.length; i++) {
        rename[node.proxies[i]['tag'] as String] = 'fv-n${node.index}-$i';
      }
      for (var i = 0; i < node.chains.length; i++) {
        rename[node.chains[i]['tag'] as String] = 'fv-n${node.index}-c$i';
      }
      for (final outbound in [...node.proxies, ...node.chains]) {
        final copy = _copy(outbound);
        copy['tag'] = rename[outbound['tag']];
        final sockopt = (copy['streamSettings'] as Map?)?['sockopt'] as Map?;
        final dialer = sockopt?['dialerProxy'];
        if (dialer is String && rename.containsKey(dialer)) {
          sockopt!['dialerProxy'] = rename[dialer];
        }
        nodeOutbounds.add(copy);
      }
      for (final proxy in node.proxies) {
        members.add(
          FreedoomRouteMember(
            node: node.index,
            tag: rename[proxy['tag']]!,
            name: node.name,
          ),
        );
      }
    }

    // The panel's own inbounds (Remnawave: socks 127.0.0.1:10808, http
    // 10809) are dropped: the App adds the inbounds it needs. A fixed
    // loopback port clashed with other VPN apps on the same panel ("address
    // already in use", trial run 20.12.2026), and an open proxy without a
    // password lets any app on the phone see the VPN and its server.
    final config = _copy(base.source)
      ..remove('remarks')
      ..remove('group')
      ..remove('inbounds');
    final routing = FreedoomRouteGroups._routing(
      _copy(base.routing),
      catchAll: base.defaultIsProxy,
    );
    final selector = [for (final member in members) member.tag];
    final automatic =
        selector.length > 1 &&
        !config.containsKey('observatory') &&
        !config.containsKey('burstObservatory');
    routing['balancers'] = [
      ...(routing['balancers'] as List? ?? const []),
      {
        'tag': FreedoomRouteGroups.balancerTag,
        'selector': selector,
        if (automatic) ...{
          'strategy': {'type': 'leastPing'},
          'fallbackTag': selector.first,
        },
      },
    ];
    config['routing'] = routing;
    if (automatic) {
      config['burstObservatory'] = {
        'subjectSelector': selector,
        'pingConfig': {
          'destination': probeUrl,
          'interval': '1m',
          'sampling': 3,
          'timeout': '5s',
        },
      };
    }
    final shared = [for (final outbound in base.shared) _copy(outbound)];
    // The panel's first outbound stays first: it is Xray's default route.
    config['outbounds'] = base.defaultIsProxy
        ? [...nodeOutbounds, ...shared]
        : [...shared, ...nodeOutbounds];
    return FreedoomRouteGroup(
      config: config,
      members: List.unmodifiable(members),
      serverGroup: base.group,
    );
  }
}

Map<String, dynamic> _copy(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

/// JSON with sorted map keys, so equal content compares equal.
String _canonical(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) => switch (value) {
  final Map<dynamic, dynamic> map => {
    for (final key in map.keys.map((k) => '$k').toList()..sort())
      key: _sorted(map[key]),
  },
  final List<dynamic> list => [for (final item in list) _sorted(item)],
  _ => value,
};
