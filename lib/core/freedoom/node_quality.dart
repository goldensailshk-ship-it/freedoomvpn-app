import 'dart:math' as math;

import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';

/// Node grade shown in the server list (plan п. 7.2).
enum FreedoomNodeGrade { fast, medium, slow, limited, unavailable, unknown }

/// What the App knows about one node now: step 1 latency (median, ms, or
/// `null` = no answer) and the step 2 download, if it ran.
class FreedoomNodeQuality {
  const FreedoomNodeQuality({
    required this.measured,
    this.delayMs,
    this.download,
  });

  /// Step 1 ran for this node.
  final bool measured;
  final int? delayMs;
  final FreedoomProbeResult? download;

  /// Grade only from latency ("по пингу").
  bool get byPingOnly => download == null;

  FreedoomNodeGrade grade(FreedoomProbeSettings s) {
    if (!measured) return FreedoomNodeGrade.unknown;
    final delay = delayMs;
    if (delay == null) return FreedoomNodeGrade.unavailable;
    final probe = download;
    if (probe == null) {
      if (delay <= s.fastPingMs) return FreedoomNodeGrade.fast;
      if (delay <= s.slowPingMs) return FreedoomNodeGrade.medium;
      return FreedoomNodeGrade.slow;
    }
    if (!probe.works) return FreedoomNodeGrade.limited;
    if (probe.kbps >= s.fastKbps && delay <= s.fastPingMs) {
      return FreedoomNodeGrade.fast;
    }
    if (probe.kbps >= s.minKbps || delay <= s.slowPingMs) {
      return FreedoomNodeGrade.medium;
    }
    return FreedoomNodeGrade.slow;
  }

  /// Score 0–1: weighted speed, latency and stability, each scaled to 0–1.
  /// Unavailable and limited nodes score 0; without a download the speed
  /// part is estimated from latency.
  double score(FreedoomProbeSettings s) {
    final delay = delayMs;
    if (!measured || delay == null) return 0;
    final probe = download;
    if (probe != null && !probe.works) return 0;
    double clamp(double v) => math.min(1, math.max(0, v));
    final ping = clamp(1 - delay / (2 * s.slowPingMs));
    final speed = probe == null ? ping : clamp(probe.kbps / (2 * s.fastKbps));
    const stability = 1.0;
    return s.speedWeight * speed +
        s.pingWeight * ping +
        s.stabilityWeight * stability;
  }
}

/// Median of the successful samples; `null` when none succeeded.
int? medianDelay(Iterable<int?> samples) {
  final ok = [for (final value in samples) ?value]..sort();
  if (ok.isEmpty) return null;
  final mid = ok.length ~/ 2;
  return ok.length.isOdd ? ok[mid] : ((ok[mid - 1] + ok[mid]) / 2).round();
}
