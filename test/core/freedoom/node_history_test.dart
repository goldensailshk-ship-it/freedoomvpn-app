import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';

const _settings = FreedoomProbeSettings();
final _t0 = DateTime.utc(2026, 12, 16, 10);

FreedoomProbeResult _download({required bool works, int kbps = 10000}) =>
    FreedoomProbeResult(
      firstByteMs: 100,
      bytes: works ? 393216 : 4096,
      durationMs: 400,
      kbps: kbps,
      complete: works,
      cutOff: !works,
      stalled: !works,
    );

FreedoomNodeQuality _q(int? delay, [FreedoomProbeResult? download]) =>
    FreedoomNodeQuality(measured: true, delayMs: delay, download: download);

void main() {
  test('scores are smoothed per network with the history weight', () {
    var history = const FreedoomNodeHistory().record(
      'wifi:a',
      {'A': _q(100, _download(works: true))},
      _settings,
      _t0,
    );
    final first = history.nodes('wifi:a')['A']!.score!;
    history = history.record(
      'wifi:a',
      {'A': _q(null)},
      _settings,
      _t0.add(const Duration(minutes: 1)),
    );
    expect(history.nodes('wifi:a')['A']!.score, closeTo(first * 0.7, 1e-9));
    expect(history.nodes('mobile:25001'), isEmpty);
  });

  test('limited nodes retry 5, 10, 20, then every 30 minutes', () {
    var now = _t0;
    var history = const FreedoomNodeHistory().record(
      'mobile:25001',
      {'A': _q(80, _download(works: false))},
      _settings,
      now,
    );
    final waits = <int>[];
    for (var i = 0; i < 5; i++) {
      final record = history.nodes('mobile:25001')['A']!;
      expect(record.limited, isTrue);
      waits.add(record.nextRetryAt!.difference(now).inMinutes);
      expect(history.due('mobile:25001', now), isEmpty);
      now = record.nextRetryAt!;
      expect(history.due('mobile:25001', now), ['A']);
      history = history.recordRetries(
        'mobile:25001',
        {'A': _download(works: false)},
        _settings,
        now,
      );
    }
    expect(waits, [5, 10, 20, 30, 30]);

    history = history.recordRetries(
      'mobile:25001',
      {'A': _download(works: true)},
      _settings,
      now,
    );
    final record = history.nodes('mobile:25001')['A']!;
    expect(record.limited, isFalse);
    expect(record.nextRetryAt, isNull);
  });

  test('a network change makes its limited nodes due at once', () {
    var history = const FreedoomNodeHistory().record(
      'wifi:home',
      {'A': _q(80, _download(works: false)), 'B': _q(90)},
      _settings,
      _t0,
    );
    final later = _t0.add(const Duration(minutes: 1));
    expect(history.due('wifi:home', later), isEmpty);
    history = history.networkChanged('wifi:home', later);
    expect(history.due('wifi:home', later), ['A']);
  });

  test('at most 20 networks, the least recently used dropped', () {
    var history = const FreedoomNodeHistory();
    for (var i = 0; i < 22; i++) {
      history = history.record(
        'net:$i',
        {'A': _q(100)},
        _settings,
        _t0.add(Duration(minutes: i)),
      );
    }
    expect(history.networks, hasLength(20));
    expect(history.networks, isNot(contains('net:0')));
    expect(history.networks, contains('net:21'));
  });

  test('JSON round trip keeps records', () {
    final history = const FreedoomNodeHistory().record(
      'wifi:a',
      {'A': _q(80, _download(works: false)), 'B': _q(60)},
      _settings,
      _t0,
    );
    final copy = FreedoomNodeHistory.fromJson(history.toJson());
    expect(copy.nodes('wifi:a')['A']!.limited, isTrue);
    expect(
      copy.nodes('wifi:a')['A']!.nextRetryAt,
      _t0.add(const Duration(minutes: 5)),
    );
    expect(
      copy.nodes('wifi:a')['B']!.score,
      history.nodes('wifi:a')['B']!.score,
    );
    expect(FreedoomNodeHistory.fromJson('junk').networks, isEmpty);
  });

  test('real traffic removes the limited mark of a node', () {
    final history = const FreedoomNodeHistory().record(
      'mobile:25001',
      {'A': _q(100, _download(works: false))},
      _settings,
      _t0,
    );
    expect(history.nodes('mobile:25001')['A']!.limited, isTrue);
    final confirmed = history.confirmed('mobile:25001', 'A', _t0);
    expect(confirmed.nodes('mobile:25001')['A']!.limited, isFalse);
    expect(
      confirmed.due('mobile:25001', _t0.add(const Duration(hours: 1))),
      isEmpty,
    );
    expect(
      identical(confirmed.confirmed('mobile:25001', 'A', _t0), confirmed),
      isTrue,
    );
  });
}
