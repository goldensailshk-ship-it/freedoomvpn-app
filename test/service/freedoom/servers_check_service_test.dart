import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/background.dart';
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

/// The Android speed service, faked: the test writes its progress.
class _Background extends FreedoomBackgroundClient {
  final calls = <String>[];
  Map<String, Object?>? job;
  Map<String, Object?>? progress;

  @override
  bool get supported => true;

  @override
  Future<bool> speedPrepare() async {
    calls.add('prepare');
    return true;
  }

  @override
  Future<bool> speedStart(Map<String, Object?> job) async {
    calls.add('start');
    this.job = job;
    return true;
  }

  @override
  Future<void> speedNow() async => calls.add('now');

  @override
  Future<void> speedStop() async => calls.add('stop');

  @override
  Future<Map<String, Object?>?> speedRead() async => progress;

  List<String> get names => [
    for (final node in job!['nodes']! as List) (node as Map)['name'] as String,
  ];

  Map<String, Object?> result(String name, int kbps) => {
    'name': name,
    'url': 'https://speed.example/{bytes}',
    'response': {
      'success': true,
      'data': {'bytes': 262144, 'kbps': kbps, 'complete': true},
    },
  };
}

class _Harness {
  _Harness({bool ownVpn = false, this.background, FreedoomStore? saved}) {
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
      background: background,
      store: saved,
    );
  }

  final _Background? background;
  final guard = _Guard();
  final store = MemoryFreedoomStore();
  final downloads = <String>[];
  late final FreedoomServersCheckService service;
}

void main() {
  test('«Пинг» on Android: the speed goes to the speed service, which goes '
      'on when the App is minimized or closed (notes п. 37)', () {
    fakeAsync((async) {
      final background = _Background();
      final h = _Harness(background: background);
      unawaited(h.service.ping());
      async.flushMicrotasks();
      expect(background.calls, ['prepare', 'start']);
      expect(background.names, ['B', 'A']);
      expect(background.job!['delayMs'], 20000);
      final id = background.job!['id'];
      expect(h.service.state.value.speedPending, isTrue);
      // The App goes to the background: the job starts now.
      h.service.startPendingSpeed();
      async.flushMicrotasks();
      expect(background.calls.last, 'now');
      background.progress = {
        'id': id,
        'started': true,
        'done': false,
        'current': 'A',
        'results': [background.result('B', 9000)],
      };
      async.elapse(const Duration(seconds: 1));
      var state = h.service.state.value;
      expect(state.measuring, isTrue);
      expect(state.speedPending, isFalse);
      expect(state.speedNode, 'A');
      expect(state.speeds['B']?.kbps, 9000);
      background.progress = {
        'id': id,
        'started': true,
        'done': true,
        'results': [background.result('B', 9000), background.result('A', 3000)],
      };
      async.elapse(const Duration(seconds: 1));
      state = h.service.state.value;
      expect(state.measuring, isFalse);
      expect(state.speeds['A']?.kbps, 3000);
      // The App measured nothing itself.
      expect(h.downloads, isEmpty);
    });
  });

  test('the App reopened after it was closed: the results of the speed '
      'service and the rest as it goes on', () {
    fakeAsync((async) {
      final phone = MemoryFreedoomStore();
      final background = _Background();
      final first = _Harness(background: background, saved: phone);
      unawaited(first.service.ping());
      async.flushMicrotasks();
      final id = background.job!['id'];
      background.progress = {
        'id': id,
        'started': true,
        'done': false,
        'current': 'A',
        'results': [background.result('B', 9000)],
        'at': DateTime.now().millisecondsSinceEpoch,
      };
      // Closed: a new App process.
      final h = _Harness(background: background, saved: phone);
      unawaited(h.service.restore());
      async.flushMicrotasks();
      var state = h.service.state.value;
      expect(state.delays, {'A': 80, 'B': 40, 'C': null});
      expect(state.speeds['B']?.kbps, 9000);
      expect(state.measuring, isTrue);
      background.progress = {
        ...background.progress!,
        'done': true,
        'results': [background.result('B', 9000), background.result('A', 3000)],
      };
      async.elapse(const Duration(seconds: 1));
      state = h.service.state.value;
      expect(state.measuring, isFalse);
      expect(state.speeds['A']?.kbps, 3000);
      first.service.dispose();
      h.service.dispose();
    });
  });

  test('stopping «Пинг» stops the speed service', () {
    fakeAsync((async) {
      final background = _Background();
      final h = _Harness(background: background);
      unawaited(h.service.ping());
      async.flushMicrotasks();
      h.service.stop();
      async.flushMicrotasks();
      expect(background.calls.last, 'stop');
    });
  });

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
