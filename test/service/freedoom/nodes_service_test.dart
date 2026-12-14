import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/shared/ping/batch.dart';

Map<String, dynamic> _node(String name, String address) => {
  'remarks': name,
  'outbounds': [
    {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': address, 'port': 443},
        ],
      },
    },
    {'tag': 'direct', 'protocol': 'freedom'},
  ],
  'routing': {'rules': <Object>[]},
};

void main() {
  test('names, choice and latency per node, in batches of five', () async {
    final nodes = [
      for (var i = 0; i < 6; i++) _node('N$i', 'n$i.example.org'),
      _node('N0', 'backup.example.org'),
    ];
    final store = MemoryFreedoomStore();
    await store.write(FreedoomSubscriptionSource.choiceKey, 'N2');
    final batches = <List<PingBatchSource>>[];
    final service = FreedoomNodesService(
      xray: () async => nodes,
      store: store,
      ping: (sources) async {
        batches.add(sources);
        return [
          for (final source in sources)
            switch (((jsonDecode(source.xrayJson) as Map)['outbounds'] as List)
                .single['settings']['vnext'][0]['address']) {
              'n0.example.org' => const PingBatchResult(true, 300, ''),
              'backup.example.org' => const PingBatchResult(true, 120, ''),
              'n3.example.org' => PingBatchResult.failed('timeout'),
              _ => const PingBatchResult(true, 200, ''),
            },
        ];
      },
    );
    expect(await service.names(), ['N0', 'N1', 'N2', 'N3', 'N4', 'N5']);
    expect(await service.choice(), 'N2');
    final delays = await service.measure();
    expect(batches.map((b) => b.length), [5, 2]);
    expect(batches.first.first.outboundTag, 'fv-n0-0');
    expect(delays['N0'], 120);
    expect(delays['N1'], 200);
    expect(delays['N3'], PingDelayConstants.error);
  });

  test('no configuration means no nodes', () async {
    final service = FreedoomNodesService(
      xray: () async => const [],
      store: MemoryFreedoomStore(),
      ping: (_) async => throw StateError('no probe'),
    );
    expect(await service.names(), isEmpty);
    expect(await service.measure(), isEmpty);
  });

  test('speed tests run one node at a time and keep the best', () async {
    final requests = <String>[];
    final service = FreedoomNodesService(
      xray: () async => [
        _node('A', 'a.example.org'),
        _node('B', 'b.example.org'),
        _node('A', 'a2.example.org'),
      ],
      store: MemoryFreedoomStore(),
      ping: (_) async => const [],
      core: FreedoomCoreClient(
        supported: true,
        invoke: (request) async {
          final payload =
              (jsonDecode(request) as Map<String, dynamic>)['payload'] as Map;
          final address =
              ((jsonDecode(payload['xrayJson'] as String) as Map)['outbounds']
                      as List)
                  .single['settings']['vnext'][0]['address'];
          requests.add(address as String);
          return jsonEncode({
            'success': true,
            'data': switch (address) {
              'a.example.org' => {
                'bytes': 4096,
                'kbps': 50,
                'complete': false,
                'cutOff': true,
              },
              'a2.example.org' => {
                'bytes': 524288,
                'kbps': 9000,
                'complete': true,
              },
              _ => {'bytes': 524288, 'kbps': 20000, 'complete': true},
            },
          });
        },
      ),
    );
    final seen = <String>[];
    final speeds = await service.testSpeed(
      onResult: (name, _) => seen.add(name),
    );
    expect(requests, ['a.example.org', 'b.example.org', 'a2.example.org']);
    expect(speeds['A']!.kbps, 9000);
    expect(speeds['B']!.works, isTrue);
    expect(seen, ['A', 'B', 'A']);
  });
}
