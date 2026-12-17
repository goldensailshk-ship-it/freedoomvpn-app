import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/shared/ping/batch.dart';

Map<String, dynamic> _node(String name, {bool direct = false, String? group}) =>
    {
      'remarks': name,
      'group': ?group,
      'outbounds': [
        {
          'tag': 'proxy',
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {'address': '$name.example.org', 'port': 443},
            ],
          },
        },
        if (direct) {'tag': 'direct', 'protocol': 'freedom'},
      ],
      'routing': {
        'rules': [
          if (direct)
            {
              'domain': ['geosite:category-ru'],
              'outboundTag': 'direct',
            },
        ],
      },
    };

String _address(String xrayJson) =>
    ((jsonDecode(xrayJson) as Map)['outbounds'] as List)
            .first['settings']['vnext'][0]['address']
        as String;

class _Harness {
  _Harness({this.groups = false, this.russianC = false}) {
    final core = FreedoomCoreClient(supported: true, invoke: _invoke);
    nodes = () => FreedoomNodesService(
      xray: () async => [
        _node('A'),
        _node('B'),
        _node('C', direct: groups, group: russianC ? 'RU' : null),
      ],
      settings: () async => const FreedoomProbeSettings(),
      store: store,
      ping: (sources, _, _) async => [
        for (final s in sources)
          PingBatchResult(true, delays[_address(s.xrayJson)] ?? 100, ''),
      ],
      core: core,
    );
    history = FreedoomNodeHistoryService(
      store: store,
      network: () async => (kind: 'wifi', key: 'wifi:home'),
      changes: const Stream.empty(),
      nodes: nodes,
      now: () => now,
    );
    service = FreedoomAutoSwitchService(
      nodes: nodes,
      history: history,
      core: core,
      socket: () async => '/data/fv-api.sock',
      moveToGroup: (node) async => moves.add(node),
      connection: connection,
      now: () => now,
    );
  }

  final bool groups;
  final bool russianC;
  final moves = <String>[];
  final store = MemoryFreedoomStore();
  final connection = ValueNotifier(const ConnectionView());
  var now = DateTime.utc(2026, 12, 16, 12);
  final delays = <String, int>{};
  final kbps = <String, int>{};
  final cut = <String>{};
  String principle = 'fv-n0-0';
  final overrides = <String>[];
  final probed = <String>[];
  late final FreedoomNodesService Function() nodes;
  late final FreedoomNodeHistoryService history;
  late final FreedoomAutoSwitchService service;

  Future<String> _invoke(String request) async {
    final json = jsonDecode(request) as Map<String, dynamic>;
    final payload = json['payload'] as Map<String, dynamic>;
    switch (json['method']) {
      case 'balancerInfo':
        return jsonEncode({
          'success': true,
          'data': {
            'override': overrides.isEmpty ? '' : overrides.last,
            'principle': [principle],
          },
        });
      case 'overrideBalancer':
        overrides.add(payload['target'] as String);
        return jsonEncode({'success': true, 'data': {}});
      default:
        final address = _address(payload['xrayJson'] as String);
        final name = address.split('.').first;
        probed.add(name);
        return jsonEncode({
          'success': true,
          'data': cut.contains(name)
              ? {
                  'bytes': 4096,
                  'complete': false,
                  'cutOff': true,
                  'stalled': true,
                }
              : {'bytes': 393216, 'kbps': kbps[name] ?? 5000, 'complete': true},
        });
    }
  }
}

void main() {
  test('a cut-off current node is left without a restart', () async {
    final h = _Harness();
    h.cut.add('A');
    h.kbps['C'] = 20000;
    await h.service.check();
    expect(h.overrides, ['fv-n2-0']);
  });

  test('on connect the best node of this network by history is used', () async {
    final h = _Harness();
    h.kbps
      ..['A'] = 2000
      ..['B'] = 30000;
    await h.service.check();
    h.overrides.clear();
    h.principle = 'fv-n0-0';
    await h.service.check(initial: true);
    expect(h.overrides, ['fv-n1-0']);
  });

  test('manual mode only suggests another node', () async {
    final h = _Harness();
    await h.store.write(FreedoomSubscriptionSource.choiceKey, 'A');
    h.cut.add('A');
    final suggestions = <FreedoomSwitchSuggestion>[];
    final sub = h.service.suggestions.listen(suggestions.add);
    addTearDown(sub.cancel);
    await h.service.check();
    await Future<void>.delayed(Duration.zero);
    expect(h.overrides, isEmpty);
    expect(suggestions.single.current, 'A');
  });

  test('a traffic alarm checks the current node and the 2 best', () async {
    final h = _Harness();
    h.delays
      ..['A.example.org'] = 400
      ..['B.example.org'] = 100
      ..['C.example.org'] = 200;
    h.cut.add('A');
    await h.service.checkNow();
    expect(h.probed.toSet(), {'A', 'B', 'C'});
    expect(h.overrides, ['fv-n1-0']);
  });

  test('a better node in another group moves the App there', () async {
    final h = _Harness(groups: true);
    h.cut.addAll(['A', 'B']);
    h.kbps['C'] = 20000;
    await h.service.check();
    expect(h.moves, ['C']);
    expect(h.overrides, isEmpty);
  });

  test('group moves wait; a limited node is left within its group', () async {
    final h = _Harness(groups: true);
    h.cut.addAll(['A', 'B']);
    h.kbps['C'] = 20000;
    await h.service.check();
    expect(h.moves, ['C']);
    // 5 minutes later, still in the first group: A is cut, B works again.
    h.now = h.now.add(const Duration(minutes: 5));
    h.cut.remove('B');
    await h.service.check();
    expect(h.moves, ['C']);
    expect(h.overrides, ['fv-n1-0']);
  });

  test('«Зарубежный интернет» never moves to a Russian node', () async {
    final h = _Harness(russianC: true);
    h.cut.addAll(['A', 'B']);
    h.kbps['C'] = 50000;
    for (var i = 0; i < 4; i++) {
      await h.service.check();
      h.now = h.now.add(const Duration(minutes: 20));
    }
    expect(h.moves, isEmpty);
    expect(h.overrides, isEmpty);
    expect(h.probed, isNot(contains('C')));
  });

  test('«Российские сервисы» runs within Russian nodes', () async {
    final h = _Harness(russianC: true);
    await h.store.write(FreedoomSubscriptionSource.modeKey, 'ru');
    h.kbps['A'] = 50000;
    await h.service.check();
    expect(h.probed.toSet(), {'C'});
    expect(h.moves, isEmpty);
  });
}
