import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/traffic_watch.dart';
import 'package:onexray/service/freedoom/node_watch_service.dart';

Map<String, dynamic> _vars(int up, int down) => {
  'stats': {
    'inbound': {
      'tunIn': {'uplink': up * 2, 'downlink': down * 2},
    },
    'outbound': {
      'fv-n0-0': {'uplink': up, 'downlink': down},
      'fv-n0-c0': {'uplink': up, 'downlink': down},
      'direct': {'uplink': 999, 'downlink': 999},
    },
  },
};

class _Harness {
  _Harness() {
    service = FreedoomNodeWatchService(
      metrics: (_) async => _vars(up, down),
      check: () async => checks++,
      choice: () async => choice,
      confirm: (node) async => confirmed.add(node),
      onEvent: events.add,
      now: () => now,
      supported: true,
    );
  }

  late final FreedoomNodeWatchService service;
  var now = DateTime.utc(2026, 12, 17, 12);
  var up = 0;
  var down = 0;
  var checks = 0;
  String? choice;
  final confirmed = <String>[];
  final events = <FreedoomWatchEvent>[];

  /// [seconds] of samples every 2 s with the given byte rates.
  Future<void> run(int seconds, {int upRate = 0, int downRate = 0}) async {
    for (var t = 0; t < seconds; t += 2) {
      now = now.add(const Duration(seconds: 2));
      up += upRate * 2;
      down += downRate * 2;
      await service.sample();
    }
  }
}

void main() {
  test('counts only node proxy outbounds', () {
    expect(FreedoomNodeWatchService.nodeTraffic(_vars(5, 7)), (
      uplink: 5,
      downlink: 7,
    ));
    expect(
      FreedoomNodeWatchService.nodeTraffic({
        'stats': {
          'outbound': {
            'direct': {'uplink': 1},
          },
        },
      }),
      isNull,
    );
    expect(FreedoomNodeWatchService.nodeTraffic({}), isNull);
  });

  test('a stall starts one check per cooldown', () async {
    final h = _Harness();
    h.service.debugWatch(port: 1);
    await h.run(10, upRate: 1024, downRate: 50000);
    await h.run(60, upRate: 1024);
    expect(h.checks, 1);
    await h.run(80, upRate: 1024);
    expect(h.checks, 2);
  });

  test('a manual limited node is confirmed by 2 MB in 2 minutes', () async {
    final h = _Harness()..choice = 'Frankfurt';
    h.service.debugWatch(port: 1);
    await h.run(124, upRate: 512, downRate: 30000);
    expect(h.confirmed, ['Frankfurt']);
    expect(h.checks, 0);
  });

  test('automatic mode confirms nothing', () async {
    final h = _Harness();
    h.service.debugWatch(port: 1);
    await h.run(124, upRate: 512, downRate: 30000);
    expect(h.confirmed, isEmpty);
  });
}
