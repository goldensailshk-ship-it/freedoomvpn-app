import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/route_groups.dart';

/// Shape of a Remnawave per-host Xray JSON (proxy first, direct, block).
Map<String, dynamic> _node(
  String name, {
  String address = 'n1.example.org',
  List<Map<String, dynamic>>? rules,
  Map<String, dynamic>? dns,
  bool directFirst = false,
  bool fragment = false,
}) {
  final proxy = {
    'tag': 'proxy',
    'protocol': 'vless',
    'settings': {
      'vnext': [
        {'address': address, 'port': 443},
      ],
    },
    'streamSettings': {
      'network': 'tcp',
      'security': 'reality',
      if (fragment) 'sockopt': {'dialerProxy': 'fragment'},
    },
  };
  final direct = {'tag': 'direct', 'protocol': 'freedom'};
  return {
    'remarks': name,
    'log': {'loglevel': 'warning'},
    'dns':
        dns ??
        {
          'servers': ['1.1.1.1', 'localhost'],
        },
    'inbounds': [
      {'tag': 'socks', 'protocol': 'socks', 'port': 10808},
    ],
    'outbounds': [
      if (directFirst) direct,
      proxy,
      if (!directFirst) direct,
      {'tag': 'block', 'protocol': 'blackhole'},
      if (fragment)
        {
          'tag': 'fragment',
          'protocol': 'freedom',
          'settings': {
            'fragment': {'packets': 'tlshello', 'length': '100-200'},
          },
        },
    ],
    'routing': {
      'domainStrategy': 'IPIfNonMatch',
      'rules':
          rules ??
          [
            {
              'type': 'field',
              'domain': ['geosite:category-ads-all'],
              'outboundTag': 'block',
            },
            {
              'type': 'field',
              'domain': ['geosite:category-ru'],
              'outboundTag': 'proxy',
            },
            {
              'type': 'field',
              'ip': ['geoip:private'],
              'outboundTag': 'direct',
            },
          ],
    },
  };
}

void main() {
  test('equal panel rules give one group with every node', () {
    final nodes = [
      _node('🇷🇺 Moscow', address: 'n1.example.org'),
      _node('🇩🇪 Berlin', address: 'n2.example.org'),
    ];
    final groups = FreedoomRouteGroups.build(nodes);
    expect(groups, hasLength(1));
    final group = groups.single;
    expect(group.members.map((m) => m.tag), ['fv-n0-0', 'fv-n1-0']);
    expect(group.members.map((m) => m.name), ['🇷🇺 Moscow', '🇩🇪 Berlin']);

    final config = group.config;
    final outbounds = config['outbounds'] as List;
    expect(outbounds.map((o) => o['tag']), [
      'fv-n0-0',
      'fv-n1-0',
      'direct',
      'block',
    ]);
    expect(
      ((outbounds[1] as Map)['settings'] as Map)['vnext'][0]['address'],
      'n2.example.org',
    );
    final routing = config['routing'] as Map;
    final rules = routing['rules'] as List;
    expect(rules[0]['outboundTag'], 'block');
    expect(rules[1]['balancerTag'], FreedoomRouteGroups.balancerTag);
    expect(rules[1].containsKey('outboundTag'), isFalse);
    expect(rules[2]['outboundTag'], 'direct');
    expect(rules.last, FreedoomRouteGroups.catchAllRule);
    expect(routing['balancers'], [
      {
        'tag': 'fv-auto',
        'selector': ['fv-n0-0', 'fv-n1-0'],
        'strategy': {'type': 'leastPing'},
        'fallbackTag': 'fv-n0-0',
      },
    ]);
    expect(config['burstObservatory'], {
      'subjectSelector': ['fv-n0-0', 'fv-n1-0'],
      'pingConfig': {
        'destination': FreedoomRouteGroups.defaultProbeUrl,
        'interval': '1m',
        'sampling': 3,
        'timeout': '5s',
      },
    });
    expect(config.containsKey('remarks'), isFalse);
    expect(config['dns'], nodes.first['dns']);
    // The panel's loopback proxy (10808) is dropped: the App adds its own.
    expect(config.containsKey('inbounds'), isFalse);
    for (final node in nodes) {
      expect(FreedoomRouteGroups.keepsPanelRouting(node, config), isTrue);
    }
  });

  test('different panel rules keep separate groups', () {
    final ruRules = [
      {
        'type': 'field',
        'domain': ['geosite:category-ru'],
        'outboundTag': 'direct',
      },
    ];
    final nodes = [
      _node('A'),
      _node('B', rules: ruRules),
      _node('C', address: 'n3.example.org'),
      _node(
        'D',
        dns: {
          'servers': ['8.8.8.8'],
        },
      ),
    ];
    final groups = FreedoomRouteGroups.build(nodes);
    expect(groups.map((g) => [for (final m in g.members) m.node]), [
      [0, 2],
      [1],
      [3],
    ]);
    expect(
      FreedoomRouteGroups.keepsPanelRouting(nodes[1], groups[1].config),
      isTrue,
    );
    expect(
      FreedoomRouteGroups.keepsPanelRouting(nodes[1], groups[0].config),
      isFalse,
    );
    expect(groups[2].config['dns'], {
      'servers': ['8.8.8.8'],
    });
  });

  test('a direct default route stays first and adds no catch-all', () {
    final node = _node('A', directFirst: true);
    final config = FreedoomRouteGroups.build([node]).single.config;
    expect((config['outbounds'] as List).first['tag'], 'direct');
    final rules = (config['routing'] as Map)['rules'] as List;
    expect(rules, hasLength(3));
    expect(FreedoomRouteGroups.keepsPanelRouting(node, config), isTrue);
  });

  test('dialer chains stay with their node', () {
    final nodes = [
      _node('A', fragment: true),
      _node('B', address: 'n2.example.org', fragment: true),
    ];
    final config = FreedoomRouteGroups.build(nodes).single.config;
    final outbounds = (config['outbounds'] as List).cast<Map>();
    expect(outbounds.map((o) => o['tag']), [
      'fv-n0-0',
      'fv-n0-c0',
      'fv-n1-0',
      'fv-n1-c0',
      'direct',
      'block',
    ]);
    expect(
      outbounds[2]['streamSettings']['sockopt']['dialerProxy'],
      'fv-n1-c0',
    );
    expect((config['routing'] as Map)['balancers'][0]['selector'], [
      'fv-n0-0',
      'fv-n1-0',
    ]);
  });

  test('the panel source is not modified', () {
    final node = _node('A');
    final before = jsonEncode(node);
    FreedoomRouteGroups.build([node]);
    expect(jsonEncode(node), before);
  });

  test('a changed dns or rule fails the panel check', () {
    final node = _node('A');
    final config = FreedoomRouteGroups.build([node]).single.config;
    final changedDns = jsonDecode(jsonEncode(config)) as Map<String, dynamic>
      ..['dns'] = {
        'servers': ['8.8.8.8'],
      };
    expect(FreedoomRouteGroups.keepsPanelRouting(node, changedDns), isFalse);
    final extraRule = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
    ((extraRule['routing'] as Map)['rules'] as List).insert(0, {
      'type': 'field',
      'domain': ['geosite:ru'],
      'outboundTag': 'direct',
    });
    expect(FreedoomRouteGroups.keepsPanelRouting(node, extraRule), isFalse);
  });

  test('a node without a proxy outbound is rejected', () {
    expect(
      () => FreedoomRouteGroups.build([
        {
          'outbounds': [
            {'tag': 'direct', 'protocol': 'freedom'},
          ],
        },
      ]),
      throwsFormatException,
    );
  });

  test('a pinned node keeps only its group and outbound', () {
    final nodes = [
      _node('A', fragment: true),
      _node('B', address: 'n2.example.org', fragment: true),
      _node(
        'C',
        address: 'n3.example.org',
        rules: [
          {
            'type': 'field',
            'domain': ['geosite:category-ru'],
            'outboundTag': 'direct',
          },
        ],
      ),
    ];
    final pinned = FreedoomRouteGroups.build(nodes, pinned: 'B');
    expect(pinned, hasLength(1));
    final config = pinned.single.config;
    expect(pinned.single.members.map((m) => m.name), ['B']);
    expect((config['outbounds'] as List).map((o) => o['tag']), [
      'fv-n1-0',
      'fv-n1-c0',
      'direct',
      'block',
    ]);
    expect((config['routing'] as Map)['balancers'], [
      {
        'tag': 'fv-auto',
        'selector': ['fv-n1-0'],
      },
    ]);
    expect(config.containsKey('burstObservatory'), isFalse);
    expect(FreedoomRouteGroups.keepsPanelRouting(nodes[1], config), isTrue);

    final other = FreedoomRouteGroups.build(nodes, pinned: 'C').single;
    expect(other.members.single.node, 2);
    expect(FreedoomRouteGroups.build(nodes, pinned: 'gone'), hasLength(2));
    expect(FreedoomRouteGroups.nodeNames(nodes), ['A', 'B', 'C']);
  });

  test('a probe config holds the node and its dialer chain only', () {
    final group = FreedoomRouteGroups.build([
      _node('A', fragment: true),
      _node('B', address: 'n2.example.org'),
    ]).single;
    final probe = FreedoomRouteGroups.probeConfig(group, group.members.first);
    expect(probe.keys, ['outbounds']);
    expect((probe['outbounds'] as List).map((o) => o['tag']), [
      'fv-n0-0',
      'fv-n0-c0',
    ]);
    final second = FreedoomRouteGroups.probeConfig(group, group.members.last);
    expect((second['outbounds'] as List).single['tag'], 'fv-n1-0');
  });

  test('a panel observatory is left alone', () {
    final nodes = [
      _node('A')
        ..['observatory'] = {
          'subjectSelector': ['proxy'],
        },
      _node('B', address: 'n2.example.org')
        ..['observatory'] = {
          'subjectSelector': ['proxy'],
        },
    ];
    final config = FreedoomRouteGroups.build(nodes).single.config;
    expect(config['observatory'], {
      'subjectSelector': ['proxy'],
    });
    expect(config.containsKey('burstObservatory'), isFalse);
    expect(
      ((config['routing'] as Map)['balancers'] as List).single.containsKey(
        'strategy',
      ),
      isFalse,
    );
  });

  test('the private API is added only to automatic groups', () {
    final auto = FreedoomRouteGroups.build([
      _node('A'),
      _node('B', address: 'n2.example.org'),
    ]).single.config;
    final withApi = FreedoomRouteGroups.withApi(auto, '/data/fv-api.sock');
    expect(withApi['api'], {
      'tag': 'fv-api',
      'listen': '/data/fv-api.sock',
      'services': ['RoutingService'],
    });
    expect(withApi['routing'], auto['routing']);
    final pinned = FreedoomRouteGroups.build([
      _node('A'),
      _node('B', address: 'n2.example.org'),
    ], pinned: 'A').single.config;
    expect(
      FreedoomRouteGroups.withApi(pinned, '/s').containsKey('api'),
      isFalse,
    );
    final panelApi = {
      ...auto,
      'api': {'tag': 'panel'},
    };
    expect(FreedoomRouteGroups.withApi(panelApi, '/s')['api'], {
      'tag': 'panel',
    });
  });

  test('node proxy tags are told from chains', () {
    expect(FreedoomRouteGroups.isNodeTag('fv-n0-0'), isTrue);
    expect(FreedoomRouteGroups.isNodeTag('fv-n12-3'), isTrue);
    expect(FreedoomRouteGroups.isNodeTag('fv-n0-c0'), isFalse);
    expect(FreedoomRouteGroups.isNodeTag('direct'), isFalse);
    expect(
      FreedoomRouteGroups.hasBalancer({
        'routing': {
          'balancers': [
            {'tag': FreedoomRouteGroups.balancerTag},
          ],
        },
      }),
      isTrue,
    );
    expect(FreedoomRouteGroups.hasBalancer({'routing': {}}), isFalse);
  });

  test('server groups never share a balancer; the mark is not passed on', () {
    final ru = {..._node('Moscow', address: 'm.example.org'), 'group': 'RU'};
    final groups = FreedoomRouteGroups.build([
      _node('A', address: 'a.example.org'),
      ru,
      {..._node('B', address: 'b.example.org'), 'group': 'foreign'},
    ]);
    expect(groups.map((g) => g.serverGroup), ['foreign', 'ru']);
    expect(groups.first.members.map((m) => m.name), ['A', 'B']);
    expect(groups.last.members.map((m) => m.name), ['Moscow']);
    for (final group in groups) {
      expect(group.config.containsKey('group'), isFalse);
    }
    expect(
      FreedoomRouteGroups.serverGroups([
        _node('A', address: 'a.example.org'),
        ru,
      ]),
      {'A': 'foreign', 'Moscow': 'ru'},
    );
    expect(
      FreedoomRouteGroups.keepsPanelRouting(ru, groups.last.config),
      isTrue,
    );
  });
}
