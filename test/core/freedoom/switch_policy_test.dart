import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/switch_policy.dart';

const _s = FreedoomProbeSettings();
final _t0 = DateTime.utc(2026, 12, 16, 12);

FreedoomSwitchDecision _decide(
  Map<String, double> scores, {
  String current = 'A',
  bool limited = false,
  FreedoomSwitchState state = const FreedoomSwitchState(),
  DateTime? now,
}) => FreedoomSwitchPolicy.decide(
  current: current,
  currentLimited: limited,
  scores: scores,
  state: state,
  settings: _s,
  now: now ?? _t0,
);

void main() {
  test('a limited current node is left at once for the best one', () {
    final d = _decide({'A': 0, 'B': 0.5, 'C': 0.7}, limited: true);
    expect(d.target, 'C');
    expect(d.state.leftNode, 'A');
    expect(d.state.lastSwitchAt, _t0);
  });

  test('a node better by 30% needs 3 checks in a row', () {
    var state = const FreedoomSwitchState();
    var now = _t0;
    for (var i = 0; i < 2; i++) {
      final d = _decide({'A': 0.5, 'B': 0.7}, state: state, now: now);
      expect(d.target, isNull);
      state = d.state;
      now = now.add(const Duration(minutes: 10));
    }
    expect(state.betterStreak, 2);
    final d = _decide({'A': 0.5, 'B': 0.7}, state: state, now: now);
    expect(d.target, 'B');
  });

  test('less than 30% better or an interrupted streak does not switch', () {
    expect(_decide({'A': 0.5, 'B': 0.6}).target, isNull);
    var state = _decide({'A': 0.5, 'B': 0.7}).state;
    state = _decide({'A': 0.5, 'B': 0.55}, state: state).state;
    expect(state.betterStreak, 0);
  });

  test('not more often than 3 minutes, not back within 15', () {
    final switched = _decide({'A': 0, 'B': 0.8}, limited: true);
    expect(switched.target, 'B');
    final soon = _decide(
      {'B': 0, 'C': 0.9},
      current: 'B',
      limited: true,
      state: switched.state,
      now: _t0.add(const Duration(minutes: 2)),
    );
    expect(soon.target, isNull);
    final back = _decide(
      {'B': 0, 'A': 0.9},
      current: 'B',
      limited: true,
      state: switched.state,
      now: _t0.add(const Duration(minutes: 5)),
    );
    expect(back.target, isNull);
    final later = _decide(
      {'B': 0, 'A': 0.9},
      current: 'B',
      limited: true,
      state: switched.state,
      now: _t0.add(const Duration(minutes: 16)),
    );
    expect(later.target, 'A');
  });

  test('nothing better that works means stay', () {
    expect(_decide({'A': 0, 'B': 0}, limited: true).target, isNull);
  });
}
