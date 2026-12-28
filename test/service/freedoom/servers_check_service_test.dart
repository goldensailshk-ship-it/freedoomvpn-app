import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/recon.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/service/freedoom/link_service.dart';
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

/// The keep-alive service, faked.
class _Background extends FreedoomBackgroundClient {
  final calls = <String>[];

  @override
  bool get supported => true;

  @override
  Future<bool> keepAlive() async {
    calls.add('keep');
    return true;
  }

  @override
  Future<void> release() async => calls.add('release');

  @override
  Future<Map<String, Object?>?> link() async => null;
}

/// «Разведка», faked: the next answers in turn (the last one repeats).
class _Recon extends FreedoomRecon {
  _Recon(this.answers);

  final List<int?> answers;
  var calls = 0;

  @override
  Future<({int? kbps, int bytes})> measure() async {
    final answer = answers[calls < answers.length ? calls : answers.length - 1];
    calls++;
    return (kbps: answer, bytes: 1000);
  }
}

class _LinkClient extends FreedoomBackgroundClient {
  final controller = StreamController<Map<String, Object?>>.broadcast();

  @override
  bool get supported => true;

  @override
  Stream<Map<String, Object?>> get links => controller.stream;

  @override
  Future<Map<String, Object?>?> link() async => null;
}

class _Harness {
  _Harness({
    bool ownVpn = false,
    List<int?>? recon,
    FreedoomStore? saved,
    this.speedKbps = const {'A': 9000, 'B': 9000},
    DateTime Function()? now,
  }) : recon = recon == null ? null : _Recon(recon) {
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
          final name = (payload['xrayJson'] as String).contains('A.example')
              ? 'A'
              : 'B';
          downloads.add(name);
          return jsonEncode({
            'success': true,
            'data': {
              'bytes': 262144,
              'kbps': speedKbps[name] ?? 9000,
              'complete': true,
            },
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
      guard: guard,
      ownVpnRunning: () => ownVpn,
      pingMethod: () async => FreedoomPingMethod.classic,
      autoPingMethod: FreedoomPingMethod.classic,
      background: background,
      store: saved,
      recon: this.recon,
      link: link,
      network: () async => 'wifi:home',
      now: now,
    );
  }

  final background = _Background();
  final linkClient = _LinkClient();
  late final link = FreedoomLinkService(client: linkClient, log: false);
  final _Recon? recon;
  final Map<String, int> speedKbps;
  final guard = _Guard();
  final store = MemoryFreedoomStore();
  final downloads = <String>[];
  late final FreedoomServersCheckService service;

  void android(int downKbps) => linkClient.controller.add({
    'kind': 'mobile',
    'validated': true,
    'downKbps': downKbps,
  });
}

void main() {
  test('«Пинг»: «разведка» 1 sizes the window, ping only, no speed', () {
    fakeAsync((async) {
      final h = _Harness(recon: [8000]);
      unawaited(h.service.ping());
      async.flushMicrotasks();
      final state = h.service.state.value;
      expect(state.delays, {'A': 80, 'B': 40, 'C': null});
      expect(state.measuring, isFalse);
      expect(h.downloads, isEmpty);
      expect(h.recon!.calls, 1);
      expect(h.background.calls, ['keep', 'release']);
    });
  });

  test('the ping window follows the connection', () {
    expect(FreedoomServersCheckService.windowFor(null), 5);
    expect(FreedoomServersCheckService.windowFor(100), 2);
    expect(FreedoomServersCheckService.windowFor(640), 7);
    expect(FreedoomServersCheckService.windowFor(100000), 16);
  });

  test('«Пинг и скорость»: three «разведки», the speed by ping', () {
    fakeAsync((async) {
      final h = _Harness(recon: [8000]);
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      expect(h.recon!.calls, 3);
      expect(h.service.state.value.measuring, isFalse);
      h.service.reset();
      expect(h.service.state.value.delays, isEmpty);
    });
  });

  test('«разведка» 2 below 500 КБ/с: «Автовыбор» hears it (an «Авария» if '
      'needed), the speed waits for «стало лучше» or 2 minutes, then a first '
      'decision (notes п. 46)', () {
    fakeAsync((async) {
      final h = _Harness(recon: [8000, 1000, 1000, 8000]);
      final done = <bool>[];
      final low = <int?>[];
      h.service.autoDone.listen(done.add);
      h.service.lowLink.listen(low.add);
      unawaited(h.service.autoCheck());
      async.flushMicrotasks();
      expect(h.downloads, isEmpty);
      expect(h.service.state.value.waiting, isTrue);
      // No choice by ping alone: «Автовыбор» is told the connection.
      expect(low, [1000]);
      expect(done, isEmpty);
      // With the VPN off, the node that would be used is the best ping.
      expect(h.service.predicted.value, 'B');
      // 2 minutes: still slow.
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(h.downloads, isEmpty);
      // Another 2 minutes: good — the speed, then a second decision.
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      expect(h.service.state.value.waiting, isFalse);
      // Not a first check, but it decides as one.
      expect(done, [true]);
    });
  });

  test('waiting: Android\'s «стало лучше» brings the «разведка» sooner, '
      'not more often than every 30 seconds', () {
    fakeAsync((async) {
      final h = _Harness(recon: [8000, 1000, 1000, 8000]);
      h.link.start();
      h.android(1000);
      async.flushMicrotasks();
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(h.service.state.value.waiting, isTrue);
      final before = h.recon!.calls;
      // Better at once, but within 30 s of the last «разведка»: waits.
      h.android(4000);
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();
      expect(h.recon!.calls, before);
      async.elapse(const Duration(seconds: 30));
      async.flushMicrotasks();
      expect(h.recon!.calls, before + 1);
    });
  });

  test('«разведка» 3 below 300 КБ/с: nodes of 300 КБ/с and less are '
      'measured again when the connection reaches 75 % of the best node', () {
    fakeAsync((async) {
      final h = _Harness(
        recon: [8000, 8000, 1000, 1000, 8000],
        speedKbps: {'A': 2000, 'B': 9000},
      );
      unawaited(h.service.autoCheck(first: true));
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
      async.elapse(const Duration(minutes: 3));
      async.flushMicrotasks();
      // 1000 < 75 % of 9000: not yet.
      expect(h.downloads, ['B', 'A']);
      async.elapse(const Duration(minutes: 3));
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A', 'A']);
    });
  });

  test('«Автовыбор»: the node in use is measured first', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.autoCheck(first: true, inUse: 'A'));
      async.flushMicrotasks();
      expect(h.downloads, ['A', 'B']);
      expect(h.service.predicted.value, 'B');
      expect(h.service.hasResults, isTrue);
    });
  });

  test('a paused check waits; resumed it goes on', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.pingAndSpeed());
      h.service.pause();
      async.flushMicrotasks();
      expect(h.service.state.value.delays, isEmpty);
      h.service.resume();
      async.flushMicrotasks();
      expect(h.downloads, ['B', 'A']);
    });
  });

  test('scheme 2: fresh results are taken, older ones after a «разведка», '
      'old ones mean a whole check', () {
    fakeAsync((async) {
      var now = DateTime(2026, 12, 25, 12);
      final phone = MemoryFreedoomStore();
      final first = _Harness(saved: phone, recon: [8000], now: () => now);
      unawaited(first.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(first.downloads, ['B', 'A']);

      // 4 minutes later: taken as they are.
      now = now.add(const Duration(minutes: 4));
      final h = _Harness(saved: phone, recon: [8000], now: () => now);
      final done = <bool>[];
      h.service.autoDone.listen(done.add);
      late FreedoomNetworkCheck how;
      unawaited(h.service.networkCheck('wifi:home').then((v) => how = v));
      async.flushMicrotasks();
      expect(how, FreedoomNetworkCheck.fresh);
      expect(h.service.state.value.speeds.keys, containsAll(['A', 'B']));
      expect(done, [true]);
      expect(h.downloads, isEmpty);
      expect(h.recon!.calls, 0);

      // 20 minutes: a «разведка» as good as then — taken.
      now = now.add(const Duration(minutes: 16));
      final later = _Harness(saved: phone, recon: [7000], now: () => now);
      unawaited(later.service.networkCheck('wifi:home').then((v) => how = v));
      async.flushMicrotasks();
      expect(how, FreedoomNetworkCheck.confirmed);
      expect(later.downloads, isEmpty);

      // A much slower connection now: a whole check.
      final slower = _Harness(saved: phone, recon: [2000], now: () => now);
      unawaited(slower.service.networkCheck('wifi:home').then((v) => how = v));
      async.flushMicrotasks();
      expect(how, FreedoomNetworkCheck.full);

      // Not allowed now: deferred.
      now = now.add(const Duration(hours: 1));
      final old = _Harness(saved: phone, recon: [8000], now: () => now);
      unawaited(
        old.service
            .networkCheck('wifi:home', allowFull: false)
            .then((v) => how = v),
      );
      async.flushMicrotasks();
      expect(how, FreedoomNetworkCheck.deferred);
      expect(old.downloads, isEmpty);
    });
  });

  test('a measurement while in use counts as a normal result', () {
    fakeAsync((async) {
      final h = _Harness();
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(h.service.best(), 'B');
      unawaited(
        h.service.record(
          'B',
          const FreedoomProbeResult(
            firstByteMs: 100,
            bytes: 262144,
            durationMs: 1000,
            kbps: 100,
            complete: true,
            cutOff: false,
          ),
        ),
      );
      async.flushMicrotasks();
      expect(h.service.state.value.speeds['B']!.kbps, 100);
      expect(h.service.best(), 'A');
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
      unawaited(h.service.pingAndSpeed());
      h.service.stop();
      async.flushMicrotasks();
      expect(h.service.state.value.measuring, isFalse);
      expect(h.downloads, isEmpty);
      unawaited(h.service.ping());
      unawaited(h.service.pingAndSpeed());
      async.flushMicrotasks();
      expect(kinds.last, isNull);
      expect(h.downloads, ['B', 'A']);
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
      expect(h.downloads, isEmpty);
    });
  });
}
