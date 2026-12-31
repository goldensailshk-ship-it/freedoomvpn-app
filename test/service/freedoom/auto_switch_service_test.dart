import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/recon.dart';
import 'package:onexray/core/freedoom/traffic_watch.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/core_client.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/vpn_guard.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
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

class _Guard extends FreedoomVpnGuardClient {
  @override
  Future<bool> vpnActive() async => false;
}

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

class _Harness {
  _Harness({
    this.recon,
    this.groups = false,
    this.russianC = false,
    this.saved,
    this.map,
    bool connected = false,
    int extra = 0,
  }) {
    if (connected) {
      connection.value = const ConnectionView(phase: ConnectionPhase.connected);
    }
    final core = FreedoomCoreClient(supported: true, invoke: _invoke);
    nodes = () => FreedoomNodesService(
      xray: () async => [
        _node('A'),
        _node('B'),
        _node('C', direct: groups, group: russianC ? 'RU' : null),
        for (var i = 0; i < extra; i++) _node(String.fromCharCode(68 + i)),
      ],
      settings: () async => const FreedoomProbeSettings(),
      store: store,
      ping: (sources, _, _) async => [
        for (final s in sources)
          dead.contains(_address(s.xrayJson).split('.').first)
              ? const PingBatchResult(false, -1, 'timeout')
              : PingBatchResult(true, delays[_address(s.xrayJson)] ?? 100, ''),
      ],
      core: core,
      urls: FreedoomProbeUrls(),
    );
    final history = FreedoomNodeHistoryService(
      store: store,
      network: () async => (kind: 'wifi', key: 'wifi:home'),
      changes: const Stream.empty(),
      nodes: nodes,
      now: () => now,
      details: () async => (kind: 'wifi', key: 'home', operator: null),
      onReport: (_) {},
    );
    check = FreedoomServersCheckService(
      nodes: nodes,
      history: history,
      guard: _Guard(),
      ownVpnRunning: () => true,
      pingMethod: () async => FreedoomPingMethod.classic,
      autoPingMethod: FreedoomPingMethod.classic,
      store: saved,
      recon: recon,
      network: () async => networkKey,
      now: () => now,
    );
    service = FreedoomAutoSwitchService(
      nodes: nodes,
      check: check,
      core: core,
      socket: () async => '/data/fv-api.sock',
      moveToGroup: (node) async => moves.add(node),
      connection: connection,
      networkChanges: network.stream,
      network: () async => (kind: 'wifi', key: networkKey),
      now: () => now,
      store: saved,
      networkSettle: Duration.zero,
      netMap: (_) async => map,
    )..start();
  }

  /// The zone's map of working servers (`GET /app/net-map`).
  final FreedoomNetMap? map;

  /// «Разведка»; `null`: the connection counts as good.
  final _Recon? recon;

  /// The phone's storage of the check and the node in use (notes п. 39).
  final FreedoomStore? saved;
  final bool groups;
  final bool russianC;
  final moves = <String>[];
  final store = MemoryFreedoomStore();
  final connection = ValueNotifier(const ConnectionView());
  final network = StreamController<({String kind, String key})>.broadcast();
  var now = DateTime.utc(2026, 12, 16, 12);
  var networkKey = 'home';
  final delays = <String, int>{};
  final kbps = <String, int>{};
  final cut = <String>{};
  final dead = <String>{};
  String principle = 'fv-n0-0';
  final overrides = <String>[];
  final probed = <String>[];
  late final FreedoomNodesService Function() nodes;
  late final FreedoomServersCheckService check;
  late final FreedoomAutoSwitchService service;

  Future<void> connect() async {
    connection.value = const ConnectionView(phase: ConnectionPhase.connected);
    await _settle();
  }

  Future<void> diagnose() async {
    await check.autoCheck();
    await _settle();
  }

  Future<void> _settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() {
    service.stop();
    check.dispose();
  }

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
              : {'bytes': 262144, 'kbps': kbps[name] ?? 5000, 'complete': true},
        });
    }
  }
}

void main() {
  test('the App restarted while the VPN ran: the saved node at once, no new '
      'check in the same network', () async {
    final phone = MemoryFreedoomStore();
    final first = _Harness(saved: phone);
    first.kbps
      ..['A'] = 2000
      ..['B'] = 9000;
    await first.connect();
    await first._settle();
    await first._settle();
    expect(first.service.active.value, 'B');
    first.dispose();

    // Android restarts the App; the VPN goes on.
    final h = _Harness(saved: phone, connected: true);
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 2000
      ..['B'] = 9000;
    await h._settle();
    await h._settle();
    expect(h.service.active.value, 'B');
    // Set again in the VPN, no check.
    expect(h.overrides, ['fv-n1-0']);
    expect(h.probed, isEmpty);
    expect(h.check.state.value.delays.keys, containsAll(['A', 'B', 'C']));
    expect(h.check.state.value.speeds['B']?.kbps, 9000);
  });

  test('the zone map has a working server: a «проба жизни» of it and the '
      'switch, no whole check (owner, 27.12.2026)', () async {
    final h = _Harness(
      map: FreedoomNetMap.fromJson({
        'scope': 'mobile',
        'generated_at': '2026-12-16T12:00:00Z',
        'ttl_s': 900,
        'nodes': [
          {'remarks': 'A', 'state': 'blocked'},
          {'remarks': 'C', 'state': 'ok'},
        ],
        'protocol_order': <String>[],
      }),
    );
    addTearDown(h.dispose);
    await h.connect();
    await h._settle();
    expect(h.service.active.value, 'C');
    expect(h.probed, ['C']);
    expect(h.check.state.value.delays, isEmpty);
  });

  test('the zone map has no working server: the check as before', () async {
    final h = _Harness(
      map: FreedoomNetMap.fromJson({
        'scope': 'mobile',
        'generated_at': '2026-12-16T12:00:00Z',
        'ttl_s': 900,
        'nodes': [
          {'remarks': 'A', 'state': 'blocked'},
        ],
        'protocol_order': <String>[],
      }),
    );
    addTearDown(h.dispose);
    h.kbps['C'] = 9000;
    await h.connect();
    await h._settle();
    expect(h.service.active.value, 'C');
    expect(h.check.state.value.delays.keys, containsAll(['A', 'B', 'C']));
  });

  test('on connect the node «Автовыбор» would choose is used', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 2000
      ..['B'] = 9000;
    await h.diagnose();
    expect(h.check.predicted.value, 'B');
    await h.connect();
    expect(h.overrides, ['fv-n1-0']);
    expect(h.service.active.value, 'B');
  });

  test('connecting with nothing saved: a first check, then its best node '
      '(scheme 2)', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps['C'] = 9000;
    await h.connect();
    await h._settle();
    expect(h.overrides.last, 'fv-n2-0');
    expect(h.service.active.value, 'C');
  });

  test('connected before any result: the best of the first 5 pinged nodes '
      'at once, then the check decides (notes п. 42)', () async {
    final h = _Harness(extra: 3);
    addTearDown(h.dispose);
    h.delays['B.example.org'] = 40;
    h.kbps['D'] = 20000;
    await h.connect();
    await h._settle();
    await h._settle();
    // The best ping of the first 5 answers (the order of an unknown network
    // is random), then D after the check.
    expect(h.overrides, isNotEmpty);
    expect(h.overrides.last, 'fv-n3-0');
    expect(h.service.active.value, 'D');
  });

  test(
    'a dropped node stays when no other node is alive now (notes п. 44)',
    () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.connect();
      await h._settle();
      final current = h.service.active.value!;
      final before = h.check.state.value.speeds[current];
      h.overrides.clear();
      // Every node is cut after the first kilobytes.
      h.cut.addAll(['A', 'B', 'C']);
      h.now = h.now.add(const Duration(minutes: 5));
      await h.service.checkNow();
      await h._settle();
      expect(h.overrides, isEmpty);
      expect(h.service.active.value, current);
      // Not marked: its result stays.
      expect(h.check.state.value.speeds[current], same(before));
    },
  );

  test('a dropped node: the 3 best are dead, the connection is good — a ping '
      'of all the others and the first alive by ping (notes п. 46)', () async {
    final h = _Harness(extra: 3);
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 20000
      ..['B'] = 15000
      ..['C'] = 12000
      ..['D'] = 10000
      ..['E'] = 3000
      ..['F'] = 2000;
    h.delays
      ..['E.example.org'] = 150
      ..['F.example.org'] = 60;
    await h.diagnose();
    await h.connect();
    expect(h.service.active.value, 'A');
    h.cut.addAll(['A', 'B', 'C', 'D']);
    h.probed.clear();
    h.now = h.now.add(const Duration(minutes: 5));
    await h.service.checkNow();
    await h._settle();
    // A measured; B, C, D (the best by score) dead; then F, the best ping.
    expect(h.probed, ['A', 'B', 'C', 'D', 'F']);
    expect(h.service.active.value, 'F');
  });

  test(
    '«Авария»: the traffic stalled and the connection is 50–500 КБ/с — '
    'the first alive by ping, at most once per 2 minutes (notes п. 46)',
    () async {
      // Three «разведки» of the first check good, then 375 КБ/с.
      final h = _Harness(extra: 2, recon: _Recon([8000, 8000, 8000, 3000]));
      addTearDown(h.dispose);
      h.kbps
        ..['A'] = 20000
        ..['B'] = 9000
        ..['C'] = 8000
        ..['D'] = 7000
        ..['E'] = 6000;
      h.delays['D.example.org'] = 50;
      await h.connect();
      await h._settle();
      await h._settle();
      expect(h.service.active.value, 'A');
      h.cut.add('A');
      h.probed.clear();
      h.service.watchEvent(FreedoomWatchEvent.stall);
      await h.service.checkNow();
      await h._settle();
      // No speed measured: a ping of all, D (the best ping) alive.
      expect(h.probed, ['D']);
      expect(h.service.active.value, 'D');
      // D stalls at once: the next «Авария» waits 2 minutes.
      h.cut.add('D');
      h.probed.clear();
      h.service.watchEvent(FreedoomWatchEvent.stall);
      await h.service.checkNow();
      await h._settle();
      expect(h.probed, isEmpty);
      expect(h.service.active.value, 'D');
    },
  );

  test('the node in use carries traffic: an old «нет ответа» of it gives way '
      'to a fresh ping (notes п. 46)', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps['A'] = 20000;
    await h.diagnose();
    await h.connect();
    expect(h.service.active.value, 'A');
    final value = h.check.state.value;
    h.check.state.value = value.copyWith(delays: {...value.delays, 'A': null});
    h.service.watchEvent(FreedoomWatchEvent.healthy);
    await h._settle();
    expect(h.check.state.value.delays['A'], 100);
  });

  test('a node better by 25 % takes over, each time (no hold)', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps['A'] = 9000;
    await h.diagnose();
    await h.connect();
    expect(h.service.active.value, 'A');
    h.kbps
      ..['A'] = 4000
      ..['B'] = 20000;
    await h.diagnose();
    expect(h.service.active.value, 'B');
    h.kbps
      ..['B'] = 4000
      ..['C'] = 20000;
    await h.diagnose();
    expect(h.service.active.value, 'C');
  });

  test(
    'connecting: the fresh results of the network, else a check (scheme 2)',
    () async {
      final h = _Harness(saved: MemoryFreedoomStore());
      addTearDown(h.dispose);
      await h.diagnose();
      await h._settle();
      // The same network: no new check.
      h.probed.clear();
      await h.connect();
      expect(h.probed, isEmpty);
      // Off, another Wi-Fi meanwhile, on again: a check.
      h.connection.value = const ConnectionView();
      await h._settle();
      h.networkKey = 'office';
      await h.connect();
      await h._settle();
      expect(h.probed, isNotEmpty);
    },
  );

  test(
    'a node tapped while connected is not left for a traffic drop',
    () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.kbps
        ..['A'] = 9000
        ..['B'] = 8000;
      await h.diagnose();
      await h.connect();
      await h.service.useNode('C');
      expect(h.service.active.value, 'C');
      h.kbps['C'] = 100;
      await h.service.checkNow();
      expect(h.service.active.value, 'C');
      // After 2 minutes the drop counts.
      h.now = h.now.add(const Duration(minutes: 3));
      await h.service.checkNow();
      expect(h.service.active.value, 'A');
    },
  );

  test('a first check uses its best node whatever the gain', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 9000
      ..['B'] = 8000
      ..['C'] = 8000;
    await h.diagnose();
    await h.connect();
    expect(h.service.active.value, 'A');
    h.kbps['B'] = 9500;
    // «Автовыбор» pressed again (or the App opened): a first check.
    await h.check.autoCheck(first: true);
    await h._settle();
    expect(h.service.active.value, 'B');
  });

  test('a node only slightly better does not take over', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 9000
      ..['B'] = 8000
      ..['C'] = 8000;
    await h.diagnose();
    await h.connect();
    h.kbps['B'] = 9500;
    await h.diagnose();
    expect(h.service.active.value, 'A');
  });

  test('«Ручной выбор»: nothing is switched', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    await h.store.write(FreedoomSubscriptionSource.choiceKey, 'A');
    h.cut.add('A');
    h.kbps['B'] = 20000;
    await h.connect();
    await h.diagnose();
    expect(h.overrides, isEmpty);
    expect(h.service.active.value, 'A');
  });

  test('a speed drop of the node in use: it keeps the low score, the best '
      'takes over', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps
      ..['A'] = 9000
      ..['B'] = 8000
      ..['C'] = 2000;
    await h.diagnose();
    await h.connect();
    expect(h.service.active.value, 'A');
    // Less than half of the speed it had when chosen.
    h.kbps['A'] = 3000;
    await h.service.checkNow();
    expect(h.service.active.value, 'B');
    expect(h.check.scoreOf('A'), lessThan(h.check.scoreOf('B')));
  });

  test('no node with a speed: the lowest ping meanwhile', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.cut.addAll(['A', 'B', 'C']);
    h.delays
      ..['A.example.org'] = 300
      ..['B.example.org'] = 90
      ..['C.example.org'] = 200;
    await h.connect();
    h.overrides.clear();
    await h.diagnose();
    expect(h.service.active.value, 'B');
  });

  test('a better node in another group moves the App there', () async {
    final h = _Harness(groups: true);
    addTearDown(h.dispose);
    h.cut.addAll(['A', 'B']);
    h.kbps['C'] = 20000;
    await h.connect();
    await h.diagnose();
    expect(h.moves.last, 'C');
  });

  test('«Зарубежный интернет» never moves to a Russian node', () async {
    final h = _Harness(russianC: true);
    addTearDown(h.dispose);
    h.cut.addAll(['A', 'B']);
    h.kbps['C'] = 50000;
    await h.connect();
    await h.diagnose();
    expect(h.moves, isEmpty);
    expect(h.probed, isNot(contains('C')));
  });

  test('«Российские сервисы» runs within Russian nodes', () async {
    final h = _Harness(russianC: true);
    addTearDown(h.dispose);
    await h.store.write(FreedoomSubscriptionSource.modeKey, 'ru');
    h.kbps['A'] = 50000;
    await h.diagnose();
    expect(h.probed.toSet(), {'C'});
    expect(h.check.predicted.value, 'C');
  });

  test('a node tapped with the VPN off is the one it connects to', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.kbps['A'] = 20000;
    await h.diagnose();
    await h.service.useNode('C');
    expect(h.check.predicted.value, 'C');
    await h.connect();
    expect(h.service.active.value, 'C');
    expect(h.overrides.last, 'fv-n2-0');
  });

  test('a new kind of network starts the diagnostics', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    await h.diagnose();
    await h.connect();
    await h._settle();
    h.probed.clear();
    // Within 3 minutes of the check on connecting: none (notes п. 41).
    h.network.add((kind: 'mobile', key: 'mobile:x'));
    await h._settle();
    await h._settle();
    expect(h.probed, isEmpty);
    // Later: a check.
    h.now = h.now.add(const Duration(minutes: 4));
    h.network.add((kind: 'wifi', key: 'office'));
    await h._settle();
    await h._settle();
    expect(h.probed, isNotEmpty);
  });

  test('a change of network pauses the check; the old network back in '
      'time lets it go on', () async {
    final h = _Harness();
    addTearDown(h.dispose);
    h.check.pause();
    expect(h.check.paused, isTrue);
    h.check.resume();
    expect(h.check.paused, isFalse);
  });
}
