import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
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

String _address(String xrayJson) =>
    ((jsonDecode(xrayJson) as Map)['outbounds'] as List)
            .first['settings']['vnext'][0]['address']
        as String;

FreedoomNodesService _service(
  List<Map<String, dynamic>> nodes, {
  FreedoomPingRunner? ping,
  FreedoomCoreInvoke? invoke,
  FreedoomStore? store,
  FreedoomTcpConnect? tcp,
}) => FreedoomNodesService(
  tcpConnect: tcp,
  xray: () async => nodes,
  settings: () async => const FreedoomProbeSettings(),
  store: store ?? MemoryFreedoomStore(),
  ping: ping ?? (_, _, _) async => const [],
  core: FreedoomCoreClient(
    supported: true,
    invoke: invoke ?? (_) async => throw StateError('no probe'),
  ),
  urls: FreedoomProbeUrls(),
);

void main() {
  test('step 1: median of samples, one node per call, best per name', () async {
    final nodes = [
      for (var i = 0; i < 6; i++) _node('N$i', 'n$i.example.org'),
      _node('N0', 'backup.example.org'),
    ];
    final store = MemoryFreedoomStore();
    await store.write(FreedoomSubscriptionSource.choiceKey, 'N2');
    final calls = <(int, String, int)>[];
    var round = 0;
    final service = _service(
      nodes,
      store: store,
      ping: (sources, url, timeout) async {
        calls.add((sources.length, url, timeout));
        round++;
        return [
          for (final source in sources)
            switch (_address(source.xrayJson)) {
              'n0.example.org' => const PingBatchResult(true, 300, ''),
              'backup.example.org' => PingBatchResult(true, 100 + round, ''),
              'n3.example.org' => PingBatchResult.failed('timeout'),
              _ => const PingBatchResult(true, 200, ''),
            },
        ];
      },
    );
    expect(await service.names(), ['N0', 'N1', 'N2', 'N3', 'N4', 'N5']);
    expect(await service.choice(), 'N2');
    final delays = await service.quickTest();
    // A sliding window: each node on its own, 3 samples each.
    expect(calls.map((c) => c.$1).toSet(), {1});
    expect(calls, hasLength(7 * 3));
    expect(calls.first.$2, FreedoomProbeSettings.defaultPingUrls.first);
    expect(calls.first.$3, 4000);
    // The better of the two N0 nodes (the backup answers in 100+ ms).
    expect(delays['N0'], inInclusiveRange(101, 130));
    expect(delays['N1'], 200);
    expect(delays.containsKey('N3'), isTrue);
    expect(delays['N3'], isNull);
  });

  test('step 1 moves to the next address when none answers', () async {
    final urls = <String>{};
    final service = _service(
      [_node('A', 'a.example.org')],
      ping: (sources, url, _) async {
        urls.add(url);
        return [
          for (final _ in sources)
            url.contains('freedoomnetwork')
                ? PingBatchResult.failed('blocked')
                : const PingBatchResult(true, 80, ''),
        ];
      },
    );
    expect(await service.quickTest(), {'A': 80});
    expect(urls, FreedoomProbeSettings.defaultPingUrls.toSet());
  });

  test('step 2: one node at a time, best per name, address fallback', () async {
    final requests = <(String, String, int)>[];
    final service = _service(
      [
        _node('A', 'a.example.org'),
        _node('B', 'b.example.org'),
        _node('A', 'a2.example.org'),
      ],
      invoke: (request) async {
        final payload =
            (jsonDecode(request) as Map<String, dynamic>)['payload'] as Map;
        final address = _address(payload['xrayJson'] as String);
        final url = payload['url'] as String;
        requests.add((address, url, payload['maxBytes'] as int));
        if (url.contains('freedoomnetwork')) {
          return jsonEncode({
            'success': true,
            'data': {'bytes': 0, 'error': 'status 502'},
          });
        }
        return jsonEncode({
          'success': true,
          'data': switch (address) {
            'a.example.org' => {
              'bytes': 4096,
              'kbps': 50,
              'complete': false,
              'cutOff': true,
              'stalled': true,
            },
            'a2.example.org' => {
              'bytes': 393216,
              'kbps': 9000,
              'complete': true,
            },
            _ => {'bytes': 393216, 'kbps': 20000, 'complete': true},
          },
        });
      },
    );
    final seen = <String>[];
    final speeds = await service.speedTest(
      onResult: (name, _) => seen.add(name),
    );
    // A: our address gives nothing, Cloudflare does; then Cloudflare only.
    expect(requests, hasLength(4));
    expect(requests.first.$2, contains('size=262144'));
    expect(requests.last.$2, contains('speed.cloudflare.com'));
    expect(speeds['A']!.kbps, 9000);
    expect(speeds['B']!.works, isTrue);

    requests.clear();
    await service.speedTest(names: ['B'], retry: true);
    expect(requests.map((r) => r.$1).toSet(), {'b.example.org'});
    expect(requests.first.$3, 65536);
  });

  test('step 1: every result at once, a window of nodes; cancelled stops '
      'new starts', () async {
    final nodes = [
      for (var i = 0; i < 12; i++) _node('N$i', 'n$i.example.org'),
    ];
    final progress = <int>[];
    final service = _service(
      nodes,
      ping: (sources, _, _) async => [
        for (final _ in sources) const PingBatchResult(true, 100, ''),
      ],
    );
    await service.quickTest(onProgress: (d) => progress.add(d.length));
    expect(progress, [for (var i = 1; i <= 12; i++) i]);
    progress.clear();
    final partial = await service.quickTest(
      window: () => 3,
      onProgress: (d) => progress.add(d.length),
      isCancelled: () => progress.isNotEmpty,
    );
    // The first window of 3 finishes; nothing new starts.
    expect(partial, hasLength(3));
  });

  test('the address that answered goes first next time', () async {
    final urls = FreedoomProbeUrls();
    final order = FreedoomProbeSettings.defaultPingUrls;
    expect(urls.order(order, ping: true), order);
    urls.ping = order.last;
    expect(urls.order(order, ping: true).first, order.last);
    expect(urls.order(order, ping: true), hasLength(order.length));
  });

  test('no configuration means no nodes', () async {
    final service = _service(const []);
    expect(await service.names(), isEmpty);
    expect(await service.quickTest(), isEmpty);
  });

  test('«Ping Freedoom»: fcore pings each node, the median per node', () async {
    final requests = <Map<String, dynamic>>[];
    final service = _service(
      [_node('A', 'a.example.org'), _node('B', 'b.example.org')],
      invoke: (raw) async {
        final request = jsonDecode(raw) as Map<String, dynamic>;
        requests.add(request);
        final items = request['payload']['items'] as List;
        return jsonEncode({
          'success': true,
          'data': {
            'delays': [
              for (final item in items)
                _address(item['xrayJson'] as String) == 'a.example.org'
                    ? [140, 120, 160]
                    : [-1, -1, -1],
            ],
          },
        });
      },
    );
    final delays = await service.quickTest(method: FreedoomPingMethod.freedoom);
    expect(delays, {'A': 140, 'B': null});
    expect(requests.first['method'], 'probePing');
    expect(requests.first['payload']['mode'], 'freedoom');
    expect(requests.first['payload']['items'], hasLength(1));
    expect(requests, hasLength(2));
  });

  test('TCP: the handshake with the server address, no fcore', () async {
    final targets = <String>[];
    final service = _service(
      [_node('A', 'a.example.org'), _node('B', 'b.example.org')],
      tcp: (host, port, _) async {
        targets.add('$host:$port');
        return host.startsWith('a') ? 90 : null;
      },
    );
    final delays = await service.quickTest(method: FreedoomPingMethod.tcp);
    expect(delays, {'A': 90, 'B': null});
    expect(targets.toSet(), {'a.example.org:443', 'b.example.org:443'});
  });

  test('the server address of an outbound', () {
    final config = jsonEncode({
      'outbounds': [
        {
          'tag': 'v',
          'settings': {
            'vnext': [
              {'address': 'v.example.org', 'port': 443},
            ],
          },
        },
        {
          'tag': 'h',
          'settings': {'address': 'h.example.org', 'port': 8443},
        },
      ],
    });
    expect(FreedoomRouteGroup.serverAddress(config, 'v'), (
      host: 'v.example.org',
      port: 443,
    ));
    expect(FreedoomRouteGroup.serverAddress(config, 'h')?.port, 8443);
    expect(FreedoomRouteGroup.serverAddress(config, 'x'), isNull);
  });
}
