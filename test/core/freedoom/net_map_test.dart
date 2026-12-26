import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';

void main() {
  test('query by network key: operator, zone only when known', () {
    expect(netMapQuery('mobile:25001:tac12345'), {
      'net': 'mobile',
      'mcc_mnc': '25001',
      'zone': '12345',
    });
    expect(netMapQuery('mobile:25099:lac77'), {
      'net': 'mobile',
      'mcc_mnc': '25099',
      'zone': '77',
    });
    expect(netMapQuery('mobile:25001'), {'net': 'mobile', 'mcc_mnc': '25001'});
    expect(netMapQuery('wifi:ab12'), {'net': 'wifi'});
    expect(netMapQuery('mobile:unknown'), isNull);
    expect(netMapQuery('default'), isNull);
  });

  test('thresholds: defaults and signed values', () {
    const defaults = FreedoomNetMapSettings();
    expect(
      [defaults.okMinutes, defaults.failMinutes, defaults.staleMinutes],
      [15, 30, 60],
    );
    expect(defaults.minDevices, 1);
    final read = FreedoomNetMapSettings.fromJson({
      'ok_minutes': 10,
      'min_devices': 3,
      'stale_minutes': -1,
    });
    expect(read.okMinutes, 10);
    expect(read.minDevices, 3);
    expect(read.staleMinutes, 60);
  });

  test('map orders nodes: ok, unknown, limited, blocked; then protocol', () {
    final map = FreedoomNetMap.fromJson({
      'scope': 'mobile:25001:12345',
      'generated_at': '2026-12-27T10:00:00Z',
      'ttl_s': 300,
      'nodes': [
        {'remarks': 'A', 'protocol': 'vless/xhttp/reality', 'state': 'ok'},
        {'remarks': 'B', 'protocol': 'vless/tcp/reality', 'state': 'ok'},
        {'remarks': 'C', 'state': 'blocked'},
        {'remarks': 'D', 'state': 'limited'},
        {'remarks': 'E', 'state': 'strange'},
      ],
      'protocol_order': ['vless/tcp/reality', 'vless/xhttp/reality'],
    });
    expect(map.stateOf('E'), FreedoomNetMapState.unknown);
    expect(map.stateOf('Z'), FreedoomNetMapState.unknown);
    expect(map.order(['C', 'D', 'Z', 'A', 'E', 'B']), [
      'B',
      'A',
      'Z',
      'E',
      'D',
      'C',
    ]);
    final at = DateTime.utc(2026, 12, 27, 10);
    expect(map.freshAt(at.add(const Duration(seconds: 299))), isTrue);
    expect(map.freshAt(at.add(const Duration(seconds: 300))), isFalse);
  });

  test('probe report carries network, zone, first byte and status', () {
    final record = FreedoomProbeRecord(
      node: 'UK',
      connection: 'mobile',
      at: DateTime.utc(2026, 12, 27, 10),
      net: 'mobile',
      mccMnc: '25001',
      zone: '12345',
      ttfbMs: 320,
      status: 'ok',
    );
    final json = record.toJson();
    expect(json['net'], 'mobile');
    expect(json['mcc_mnc'], '25001');
    expect(json['zone'], '12345');
    expect(json['ttfb_ms'], 320);
    expect(json['status'], 'ok');
    expect(FreedoomProbeRecord.fromJson(json).zone, '12345');
    final bare = FreedoomProbeRecord(
      node: 'UK',
      connection: 'wifi',
      at: DateTime.utc(2026, 12, 27, 10),
    ).toJson();
    expect(bare.keys, isNot(contains('zone')));
    expect(bare.keys, isNot(contains('status')));
  });

  test('report status: na without ping, ok / limited by download', () {
    FreedoomProbeResult download(int kbps) => FreedoomProbeResult(
      firstByteMs: 300,
      bytes: 262144,
      durationMs: 1000,
      kbps: kbps,
      complete: kbps > 0,
      cutOff: false,
    );
    String? status(FreedoomNodeQuality quality) =>
        FreedoomNodeHistoryService.reportStatus(quality);
    expect(status(const FreedoomNodeQuality(measured: true)), 'na');
    expect(
      status(const FreedoomNodeQuality(measured: true, delayMs: 100)),
      isNull,
    );
    final ok = FreedoomNodeQuality(
      measured: true,
      delayMs: 100,
      download: download(9000),
    );
    expect(status(ok), 'ok');
    final dead = FreedoomNodeQuality(
      measured: true,
      delayMs: 100,
      download: download(0),
    );
    expect(status(dead), 'limited');
  });
}
