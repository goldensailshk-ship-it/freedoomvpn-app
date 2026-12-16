import 'package:onexray/core/freedoom/probe_settings.dart';

/// Memory of the automatic choice between checks (plan п. 7.3).
class FreedoomSwitchState {
  const FreedoomSwitchState({
    this.lastSwitchAt,
    this.leftNode,
    this.leftAt,
    this.betterNode,
    this.betterStreak = 0,
  });

  final DateTime? lastSwitchAt;

  /// The node switched away from, and when: no way back for
  /// `switch_back_minutes`.
  final String? leftNode;
  final DateTime? leftAt;

  /// A node better by `switch_gain` in consecutive checks.
  final String? betterNode;
  final int betterStreak;
}

/// Outcome of one check: switch or stay, and the memory for the next one.
class FreedoomSwitchDecision {
  const FreedoomSwitchDecision(this.target, this.state);

  /// Node to switch to; `null` = stay.
  final String? target;
  final FreedoomSwitchState state;
}

/// Plan п. 7.3: switch when the current node is limited (cut-off), or when
/// another node is better by `switch_gain` in `switch_checks` checks in a
/// row; not more often than `switch_min_minutes`, never back to the node
/// just left before `switch_back_minutes`.
abstract final class FreedoomSwitchPolicy {
  static FreedoomSwitchDecision decide({
    required String current,
    required bool currentLimited,
    required Map<String, double> scores,
    required FreedoomSwitchState state,
    required FreedoomProbeSettings settings,
    required DateTime now,
  }) {
    bool blocked(String node) =>
        node == state.leftNode &&
        state.leftAt != null &&
        now.difference(state.leftAt!) <
            Duration(minutes: settings.switchBackMinutes);

    final candidates = [
      for (final entry in scores.entries)
        if (entry.key != current && entry.value > 0 && !blocked(entry.key))
          entry,
    ]..sort((a, b) => b.value.compareTo(a.value));
    final best = candidates.isEmpty ? null : candidates.first;

    final tooSoon =
        state.lastSwitchAt != null &&
        now.difference(state.lastSwitchAt!) <
            Duration(minutes: settings.switchMinMinutes);

    FreedoomSwitchDecision switchTo(String node) => FreedoomSwitchDecision(
      node,
      FreedoomSwitchState(lastSwitchAt: now, leftNode: current, leftAt: now),
    );

    // A limited node is left at once, if anything better works and the
    // minimum interval allows.
    if (currentLimited && best != null && !tooSoon) {
      return switchTo(best.key);
    }

    final currentScore = scores[current] ?? 0;
    final better =
        best != null &&
        best.value > 0 &&
        (currentScore <= 0 ||
            best.value >= currentScore * (1 + settings.switchGain));
    if (!better) {
      return FreedoomSwitchDecision(
        null,
        FreedoomSwitchState(
          lastSwitchAt: state.lastSwitchAt,
          leftNode: state.leftNode,
          leftAt: state.leftAt,
        ),
      );
    }
    final streak = state.betterNode == best.key ? state.betterStreak + 1 : 1;
    if (streak >= settings.switchChecks && !tooSoon) {
      return switchTo(best.key);
    }
    return FreedoomSwitchDecision(
      null,
      FreedoomSwitchState(
        lastSwitchAt: state.lastSwitchAt,
        leftNode: state.leftNode,
        leftAt: state.leftAt,
        betterNode: best.key,
        betterStreak: streak,
      ),
    );
  }
}
