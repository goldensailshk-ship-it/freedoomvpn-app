import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/store.dart';

Map<String, dynamic> _node(String name) => {
  'remarks': name,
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
  ],
  'routing': {'rules': <Object>[]},
};

void main() {
  test('limited nodes are retried on network change and by time', () async {
    final store = MemoryFreedoomStore();
    var now = DateTime.utc(2026, 12, 16, 10);
    var network = 'mobile:25001';
    var nodeWorks = false;
    final retried = <(String, int)>[];
    final reports = <FreedoomProbeRecord>[];
    final changes = StreamController<({String kind, String key})>();
    addTearDown(changes.close);
    final service = FreedoomNodeHistoryService(
      store: store,
      network: () async => (kind: 'mobile', key: network),
      changes: changes.stream,
      nodes: () => FreedoomNodesService(
        xray: () async => [_node('A'), _node('B')],
        settings: () async => const FreedoomProbeSettings(),
        store: store,
        ping: (_, _, _) async => const [],
        core: FreedoomCoreClient(
          supported: true,
          invoke: (request) async {
            final payload =
                (jsonDecode(request) as Map<String, dynamic>)['payload'] as Map;
            retried.add((
              payload['outboundTag'] as String,
              payload['maxBytes'] as int,
            ));
            return jsonEncode({
              'success': true,
              'data': nodeWorks
                  ? {'bytes': 65536, 'kbps': 8000, 'complete': true}
                  : {'bytes': 2048, 'complete': false, 'cutOff': true},
            });
          },
        ),
      ),
      now: () => now,
      details: () async => (kind: 'mobile', key: network, operator: 'MTS'),
      onReport: reports.addAll,
    );

    await service.record({
      'A': const FreedoomNodeQuality(
        measured: true,
        delayMs: 70,
        download: FreedoomProbeResult(
          firstByteMs: 70,
          bytes: 2048,
          durationMs: 2600,
          kbps: 10,
          complete: false,
          cutOff: true,
        ),
      ),
      'B': const FreedoomNodeQuality(measured: true, delayMs: 90),
    }, const FreedoomProbeSettings());

    expect(reports.map((r) => r.node), ['A', 'B']);
    expect(reports.first.operatorCode, '25001');
    expect(reports.first.operatorName, 'MTS');
    expect(reports.first.protocol, 'vless');
    expect(reports.first.cutOff, isTrue);
    expect(reports.first.at, DateTime.utc(2026, 12, 16, 10));
    expect(reports.last.delayMs, 90);

    await service.retryDue();
    expect(retried, isEmpty);

    now = now.add(const Duration(minutes: 5));
    await service.retryDue();
    expect(retried, [('fv-n0-0', 65536)]);
    expect((await service.current())['A']!.limited, isTrue);

    // A new network: limited nodes there are due at once.
    service.start();
    await Future<void>.delayed(Duration.zero);
    retried.clear();
    nodeWorks = true;
    changes.add((kind: 'mobile', key: network));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await service.retryDue();
    expect(retried.map((r) => r.$1), contains('fv-n0-0'));
    expect((await service.current())['A']!.limited, isFalse);
    await service.stop();

    network = 'wifi:other';
    expect(await service.current(), isEmpty);
  });
}
