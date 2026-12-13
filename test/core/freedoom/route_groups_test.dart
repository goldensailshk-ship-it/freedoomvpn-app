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
      },
    ]);
    expect(config.containsKey('remarks'), isFalse);
    expect(config['dns'], nodes.first['dns']);
    expect(config['inbounds'], nodes.first['inbounds']);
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
}
