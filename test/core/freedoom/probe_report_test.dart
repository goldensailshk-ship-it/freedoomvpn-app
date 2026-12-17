import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/probe_report.dart';

void main() {
  test('time is rounded down to 10 minutes in UTC', () {
    expect(
      FreedoomProbeRecord.roundTime(DateTime.utc(2026, 12, 16, 12, 37, 59)),
      DateTime.utc(2026, 12, 16, 12, 30),
    );
  });

  test('protocol description from an outbound', () {
    expect(
      describeProtocol({
        'protocol': 'vless',
        'streamSettings': {'network': 'xhttp', 'security': 'reality'},
      }),
      'vless/xhttp/reality',
    );
    expect(describeProtocol({'protocol': 'hysteria'}), 'hysteria');
    expect(
      describeProtocol({
        'protocol': 'trojan',
        'streamSettings': {'network': 'tcp', 'security': 'none'},
      }),
      'trojan/tcp',
    );
    expect(describeProtocol(null), isNull);
  });

  test('records carry no device data and round-trip', () {
    final record = FreedoomProbeRecord(
      node: 'Moscow',
      group: 'ru',
      connection: 'mobile',
      at: DateTime.utc(2026, 12, 16, 12, 30),
      operatorCode: '25001',
      operatorName: 'MTS',
      protocol: 'vless/tcp/reality',
      delayMs: 80,
      kbps: 9000,
    );
    final json = record.toJson();
    expect(json['group'], 'ru');
    expect(json.keys.toSet(), {
      'node',
      'group',
      'connection',
      'at',
      'operator_code',
      'operator_name',
      'protocol',
      'delay_ms',
      'kbps',
      'cut_off',
      'limited',
    });
    expect(FreedoomProbeRecord.fromJson(json).toJson(), json);
  });

  test('traffic counters restart each day and month', () {
    final d1 = DateTime.utc(2026, 12, 31, 23);
    var t = const FreedoomProbeTraffic().add(1000, d1).add(500, d1);
    expect([t.dayBytes, t.monthBytes], [1500, 1500]);
    final d2 = DateTime.utc(2027, 1, 1, 1);
    expect([t.at(d2).dayBytes, t.at(d2).monthBytes], [0, 0]);
    t = t.add(200, DateTime.utc(2026, 12, 31, 23, 30));
    expect(FreedoomProbeTraffic.fromJson(t.toJson()).dayBytes, 1700);
  });
}
