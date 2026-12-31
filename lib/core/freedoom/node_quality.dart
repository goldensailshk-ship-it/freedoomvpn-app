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

  /// The bytes of the typical page in [seconds].
  static const pageBytes = 1000000;

  /// How long a typical page takes through the node (owner, 25.12.2026,
  /// notes п. 43): the time to the first byte of the speed probe (the real
  /// exchanges through the node: connection, encryption, request) plus
  /// [pageBytes] at its speed. No ceiling: any difference in speed or in
  /// ping counts. `null` without a working speed probe.
  double? seconds() {
    final probe = download;
    final delay = delayMs;
    if (!measured || delay == null || probe == null || !probe.works) {
      return null;
    }
    if (probe.kbps <= 0) return null;
    final firstByte = probe.firstByteMs > 0 ? probe.firstByteMs : delay;
    return firstByte / 1000 + pageBytes * 8 / 1000 / probe.kbps;
  }

  /// Score: 1 / [seconds] — higher is better, 25 % higher = a page 20 %
  /// faster. 0 without a working speed probe: nodes known by ping only are
  /// compared by ping among themselves, and a speed-limited node is the
  /// worst.
  double score(FreedoomProbeSettings s) {
    final time = seconds();
    return time == null || time <= 0 ? 0 : 1 / time;
  }
}

/// Median of the successful samples; `null` when none succeeded.
int? medianDelay(Iterable<int?> samples) {
  final ok = [for (final value in samples) ?value]..sort();
  if (ok.isEmpty) return null;
  final mid = ok.length ~/ 2;
  return ok.length.isOdd ? ok[mid] : ((ok[mid - 1] + ok[mid]) / 2).round();
}
