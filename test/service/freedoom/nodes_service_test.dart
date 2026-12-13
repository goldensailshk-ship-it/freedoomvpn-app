import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/constants.dart';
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
}
