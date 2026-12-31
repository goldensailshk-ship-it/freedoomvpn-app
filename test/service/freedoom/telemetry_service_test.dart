import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';

FreedoomProbeRecord _record(int i) => FreedoomProbeRecord(
  node: 'N$i',
  connection: 'wifi',
  at: DateTime.utc(2026, 12, 16, 12),
);

void main() {
  test('traffic is counted per day and month', () async {
    var now = DateTime.utc(2026, 12, 16, 10);
    final service = FreedoomTelemetryService(
      store: MemoryFreedoomStore(),
      send: (_, _) async {},
      ticket: () async => 'rt_x',
      now: () => now,
    );
    await Future.wait([service.countBytes(5000), service.countBytes(1000)]);
    expect((await service.traffic()).dayBytes, 6000);
    now = DateTime.utc(2026, 12, 17, 1);
    await service.countBytes(100);
    final traffic = await service.traffic();
    expect([traffic.dayBytes, traffic.monthBytes], [100, 6100]);
  });

  test('reports go in batches of 100, at most every 5 minutes', () async {
    var now = DateTime.utc(2026, 12, 16, 10);
    final sent = <int>[];
    var fail = false;
    String? ticket;
    final passes = <String>[];
    final service = FreedoomTelemetryService(
      store: MemoryFreedoomStore(),
      ticket: () async => ticket,
      send: (records, pass) async {
        passes.add(pass);
        if (fail) throw const FreedoomUnreachableException();
        sent.add(records.length);
      },
      now: () => now,
    );
    expect(await service.flush(), isFalse);
    await service.report([for (var i = 0; i < 150; i++) _record(i)]);
    // No daily pass from /app/config yet: nothing is sent.
    expect(await service.flush(), isFalse);
    ticket = 'rt_day1';
    expect(await service.flush(), isTrue);
    expect(await service.flush(), isFalse);
    now = now.add(const Duration(minutes: 5));
    fail = true;
    expect(await service.flush(), isFalse);
    fail = false;
    expect(await service.flush(), isTrue);
    expect(sent, [100, 50]);
    expect(passes, everyElement('rt_day1'));
    now = now.add(const Duration(minutes: 10));
    expect(await service.flush(), isFalse);
  });

  test('the queue keeps the newest 500 records', () async {
    final sent = <List<Map<String, dynamic>>>[];
    final service = FreedoomTelemetryService(
      store: MemoryFreedoomStore(),
      send: (records, _) async => sent.add(records),
      ticket: () async => 'rt_x',
    );
    await service.report([for (var i = 0; i < 520; i++) _record(i)]);
    await service.flush();
    expect(sent.single.first['node'], 'N20');
  });

  test('traffic is counted by hour, the last 48 hours kept', () async {
    final store = MemoryFreedoomStore();
    var now = DateTime(2026, 12, 22, 21, 10);
    final telemetry = FreedoomTelemetryService(
      store: store,
      now: () => now,
      send: (_, _) async {},
      ticket: () async => 'rt_x',
    );
    await telemetry.countBytes(1000);
    await telemetry.countBytes(500);
    now = now.add(const Duration(hours: 1));
    await telemetry.countBytes(200);
    expect(await telemetry.hours(), {
      '2026-12-22 21': 1500,
      '2026-12-22 22': 200,
    });
    for (var i = 0; i < 50; i++) {
      now = now.add(const Duration(hours: 1));
      await telemetry.countBytes(1);
    }
    final hours = await telemetry.hours();
    expect(hours, hasLength(FreedoomTelemetryService.keepHours));
    expect(hours.keys.first, isNot('2026-12-22 21'));
  });
}
