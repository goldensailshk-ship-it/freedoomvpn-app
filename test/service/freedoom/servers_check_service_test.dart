import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/shared/ping/batch.dart';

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

class _Guard extends FreedoomVpnGuardClient {
  bool foreign = false;
  int clears = 0;

  @override
  Future<bool> vpnActive() async => foreign;

  @override
  Future<bool> clearForeignVpn() async {
    clears++;
    foreign = false;
    return true;
  }
}

class _Harness {
  _Harness({bool ownVpn = false}) {
    FreedoomNodesService nodes() => FreedoomNodesService(
      xray: () async => [_node('A'), _node('B'), _node('C')],
      settings: () async => const FreedoomProbeSettings(),
      store: store,
      ping: (sources, _, _) async => [
        for (final source in sources)
          source.xrayJson.contains('C.example')
              ? const PingBatchResult(false, -1, 'timeout')
              : PingBatchResult(
                  true,
                  source.xrayJson.contains('A.example') ? 80 : 40,
                  '',
                ),
      ],
      core: FreedoomCoreClient(
        supported: true,
        invoke: (request) async {
          final payload =
              (jsonDecode(request) as Map<String, dynamic>)['payload'] as Map;
          downloads.add(
            (payload['xrayJson'] as String).contains('A.example') ? 'A' : 'B',
          );
          return jsonEncode({
            'success': true,
            'data': {'bytes': 262144, 'kbps': 9000, 'complete': true},
          });
        },
      ),
      urls: FreedoomProbeUrls(),
    );
    service = FreedoomServersCheckService(
      nodes: nodes,
      history: FreedoomNodeHistoryService(
        store: store,
        network: () async => (kind: 'wifi', key: 'home'),
        changes: const Stream.empty(),
        nodes: nodes,
        details: () async => (kind: 'wifi', key: 'home', operator: null),
        onReport: (_) {},
      ),
      listenLifecycle: false,
      guard: guard,
      ownVpnRunning: () => ownVpn,
      pingMethod: () async => FreedoomPingMethod.classic,
      autoPingMethod: FreedoomPingMethod.classic,
    );
  }

  final guard = _Guard();
  final store = MemoryFreedoomStore();
  final downloads = <String>[];
  late final FreedoomServersCheckService service;
}

void main() {
  test('«Пинг»: the speed waits 20 seconds, the best ping first', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.ping());
      async.flushMicrotasks();
      final state = h.service.state.value;
      expect(state.delays, {'A': 80, 'B': 40, 'C': null});
      expect(state.speedPending, isTrue);
      expect(state.measuring, isFalse);
      expect(h.downloads, isEmpty);
      async.elapse(const Duration(seconds: 19));
      expect(h.downloads, isEmpty);
      async.elapse(const Duration(seconds: 2));
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      expect(h.service.state.value.speeds.keys, containsAll(['A', 'B']));
      expect(h.service.state.value.measuring, isFalse);
      expect(h.service.state.value.finishedAt, isNotNull);
      expect(h.service.hasResults, isTrue);
    });
  });

  test('the App in the background starts the waiting speed at once', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.ping());
      async.flushMicrotasks();
      unawaited(h.service.startPendingSpeed());
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      // The timer does not measure twice.
      async.elapse(const Duration(seconds: 30));
      expect(h.downloads, ['B', 'A']);
    });
  });

  test('«Пинг и скорость» measures at once; reset drops it', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      expect(h.service.state.value.speedPending, isFalse);
      h.service.reset();
      expect(h.service.state.value.delays, isEmpty);
    });
  });

  test('«Автовыбор»: ping and at once the speed; the best is predicted', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.autoCheck());
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      expect(h.service.state.value.speedPending, isFalse);
      expect(h.service.state.value.kind, isNull);
      expect(h.service.predicted.value, 'B');
      expect(h.service.hasResults, isTrue);
    });
  });

  test('the running check is known while it runs', () {
    fakeAsync((async) {
      final h = _Harness();
      final kinds = <FreedoomCheckKind?>[];
      h.service.state.addListener(() => kinds.add(h.service.state.value.kind));
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(kinds.first, FreedoomCheckKind.pingAndSpeed);
      expect(kinds.last, isNull);
    });
  });

  test("another app's VPN is stopped before «Пинг», never over ours", () {
    fakeAsync((async) {
      final h = _Harness()..guard.foreign = true;
      unawaited(h.service.ping());
      async.flushMicrotasks();
      expect(h.guard.clears, 1);
      final ours = _Harness(ownVpn: true)..guard.foreign = true;
      unawaited(ours.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(ours.guard.clears, 0);
    });
  });

  test('the green button stops its check; the other one replaces it', () {
    fakeAsync((async) {
      final h = _Harness();
      final kinds = <FreedoomCheckKind?>[];
      h.service.state.addListener(() => kinds.add(h.service.state.value.kind));
      // Started and pressed again while it runs: stopped, results kept.
      unawaited(h.service.pingAndSpeed());
      h.service.stop();
      async.flushMicrotasks();
      expect(h.service.state.value.measuring, isFalse);
      expect(h.downloads, isEmpty);
      // «Пинг и скорость» while «Пинг» runs: «Пинг» gives way.
      unawaited(h.service.ping());
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(kinds.last, isNull);
      expect(h.downloads, ['B', 'A']);
      expect(h.service.state.value.speedPending, isFalse);
    });
  });

  test('the App start: «Автовыбор» checks nothing (owner, 22.12.2026)', () {
    fakeAsync((async) {
      final h = _Harness()..guard.foreign = true;
      unawaited(h.service.startupCheck(choice: () async => null));
      async.flushMicrotasks();
      expect(h.guard.clears, 0);
      expect(h.downloads, isEmpty);
      expect(h.service.state.value.delays, isEmpty);
    });
  });

  test("the App start: «Ручной выбор» leaves another app's VPN alone", () {
    fakeAsync((async) {
      final h = _Harness()..guard.foreign = true;
      unawaited(h.service.startupCheck(choice: () async => 'A'));
      async.flushMicrotasks();
      expect(h.guard.clears, 0);
      expect(h.service.state.value.delays, isEmpty);
      h.guard.foreign = false;
      unawaited(h.service.startupCheck(choice: () async => 'A'));
      async.flushMicrotasks();
      expect(h.service.state.value.delays, hasLength(3));
      expect(h.service.state.value.speedPending, isTrue);
    });
  });
}
