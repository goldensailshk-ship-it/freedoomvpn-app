import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';

FreedoomProbeResult _download({
  int kbps = 20000,
  bool complete = true,
  bool cutOff = false,
  bool drop = false,
}) => FreedoomProbeResult(
  firstByteMs: 100,
  bytes: complete ? 393216 : 4096,
  durationMs: 500,
  kbps: kbps,
  complete: complete,
  cutOff: cutOff,
  stalled: cutOff,
  drop: drop,
);

void main() {
  const s = FreedoomProbeSettings();

  test('grades follow the plan thresholds', () {
    FreedoomNodeGrade grade(int? delay, [FreedoomProbeResult? d]) =>
        FreedoomNodeQuality(
          measured: true,
          delayMs: delay,
          download: d,
        ).grade(s);
    expect(
      const FreedoomNodeQuality(measured: false).grade(s),
      FreedoomNodeGrade.unknown,
    );
    expect(grade(null), FreedoomNodeGrade.unavailable);
    expect(grade(200), FreedoomNodeGrade.fast);
    expect(grade(600), FreedoomNodeGrade.medium);
    expect(grade(900), FreedoomNodeGrade.slow);
    expect(grade(200, _download()), FreedoomNodeGrade.fast);
    expect(grade(400, _download()), FreedoomNodeGrade.medium);
    expect(grade(900, _download(kbps: 1500)), FreedoomNodeGrade.medium);
    expect(grade(900, _download(kbps: 500)), FreedoomNodeGrade.slow);
    expect(
      grade(50, _download(complete: false, cutOff: true)),
      FreedoomNodeGrade.limited,
    );
    expect(grade(50, _download(drop: true)), FreedoomNodeGrade.limited);
  });

  test('scores prefer speed and drop limited nodes to zero', () {
    double score(int? delay, [FreedoomProbeResult? d]) => FreedoomNodeQuality(
      measured: true,
      delayMs: delay,
      download: d,
    ).score(s);
    expect(score(null), 0);
    expect(score(50, _download(drop: true)), 0);
    expect(
      score(120, _download(kbps: 30000)),
      greaterThan(score(60, _download(kbps: 3000))),
    );
    expect(
      score(100, _download(kbps: 10000)),
      closeTo(0.6 + 0.25 * (1 - 100 / 1600) + 0.15, 1e-9),
    );
  });

  test('median of successful samples', () {
    expect(medianDelay([null, null]), isNull);
    expect(medianDelay([300, null, 100]), 200);
    expect(medianDelay([300, 100, 200]), 200);
  });
}
