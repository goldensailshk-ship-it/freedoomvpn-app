import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/traffic_watch.dart';

void main() {
  final start = DateTime.utc(2026, 12, 17, 12);
  const kb = 1024;

  /// Feeds a sample every 2 s; [up] and [down] give the counters at second t.
  List<FreedoomWatchEvent?> feed(
    FreedoomTrafficWatch watch,
    int seconds,
    int Function(int t) up,
    int Function(int t) down, {
    int from = 0,
  }) => [
    for (var t = from; t <= from + seconds; t += 2)
      watch.add(
        FreedoomTrafficSample(start.add(Duration(seconds: t)), up(t), down(t)),
      ),
  ];

  test('requests without answers for 8 s are a stall, once', () {
    final watch = FreedoomTrafficWatch();
    final events = feed(
      watch,
      30,
      (t) => t * kb,
      (t) => t <= 10 ? t * 10 * kb : 100 * kb,
    );
    expect(events.where((e) => e == FreedoomWatchEvent.stall), hasLength(2));
    final first = events.indexOf(FreedoomWatchEvent.stall);
    // Last answer at 10 s: stall at 18 s (sample 9), then again 8 s later.
    expect(first, 9);
    expect(events[13], FreedoomWatchEvent.stall);
  });

  test('idle (no requests, no answers) is not a stall', () {
    final watch = FreedoomTrafficWatch();
    final events = feed(watch, 60, (t) => 5 * kb + (t > 0 ? 200 : 0), (t) => 0);
    expect(events.whereType<FreedoomWatchEvent>(), isEmpty);
  });

  test('a 5x speed drop with requests going on is a drop', () {
    final watch = FreedoomTrafficWatch();
    // 3 MB in the first minute, 300 KB in the second; requests go on.
    final events = feed(
      watch,
      120,
      (t) => t * kb,
      (t) => t <= 60 ? t * 50 * kb : 3000 * kb + (t - 60) * 5 * kb,
    );
    expect(events.last, FreedoomWatchEvent.drop);
    expect(events.where((e) => e == FreedoomWatchEvent.drop), hasLength(1));
  });

  test('stopping use is not a drop', () {
    final watch = FreedoomTrafficWatch();
    final events = feed(
      watch,
      120,
      (t) => t <= 60 ? t * kb : 60 * kb,
      (t) => t <= 60 ? t * 50 * kb : 3000 * kb,
    );
    expect(events, isNot(contains(FreedoomWatchEvent.drop)));
    expect(events, isNot(contains(FreedoomWatchEvent.stall)));
  });

  test('2 MB in 2 minutes without stalls is healthy', () {
    final watch = FreedoomTrafficWatch();
    final events = feed(watch, 120, (t) => t * kb, (t) => t * 20 * kb);
    expect(events.last, FreedoomWatchEvent.healthy);
    expect(events.where((e) => e == FreedoomWatchEvent.healthy), hasLength(1));
  });

  test('a stall restarts the healthy window', () {
    final watch = FreedoomTrafficWatch();
    final events = feed(
      watch,
      120,
      (t) => t * kb,
      (t) => t < 40 || t >= 50 ? t * 20 * kb : 40 * 20 * kb,
    );
    expect(events, contains(FreedoomWatchEvent.stall));
    expect(events, isNot(contains(FreedoomWatchEvent.healthy)));
  });

  test('counters going down start over', () {
    final watch = FreedoomTrafficWatch();
    feed(watch, 6, (t) => t * kb, (t) => 0);
    // A new core session: counters from zero, no stall carried over.
    final events = feed(watch, 6, (t) => 0, (t) => 0, from: 8);
    expect(events.whereType<FreedoomWatchEvent>(), isEmpty);
  });
}
