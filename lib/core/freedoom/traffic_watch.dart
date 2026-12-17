/// What the traffic of the current node shows (plan п. 7.2, «Наблюдение за
/// текущей нодой»).
enum FreedoomWatchEvent {
  /// Requests go out, nothing comes back for [FreedoomTrafficWatch.silence].
  stall,

  /// The download speed of the last minute is [FreedoomTrafficWatch.dropFactor]
  /// times lower than of the minute before, while requests continue.
  drop,

  /// More than [FreedoomTrafficWatch.healthyBytes] came in during
  /// [FreedoomTrafficWatch.healthyWindow] without a stall: a manually chosen
  /// «limited» node works again (plan п. 7.3).
  healthy,
}

/// Xray byte counters of the node's outbounds at one moment.
class FreedoomTrafficSample {
  const FreedoomTrafficSample(this.at, this.uplink, this.downlink);

  final DateTime at;
  final int uplink;
  final int downlink;
}

/// Watches the counters of the running node. Fed every couple of seconds;
/// returns at most one event per sample. Counters going down (a new core
/// session) start the watch over. Pure, no timers.
class FreedoomTrafficWatch {
  static const silence = Duration(seconds: 8);

  /// Upload during the silence that counts as «requests go out».
  static const minUpload = 1024;

  static const dropWindow = Duration(minutes: 1);
  static const dropFactor = 5;

  /// The minute before a drop must have real use (about 140 kbit/s), and
  /// the last minute still requests.
  static const dropMinBytes = 1024 * 1024;
  static const dropMinUpload = 4 * 1024;

  static const healthyWindow = Duration(minutes: 2);
  static const healthyBytes = 2 * 1024 * 1024;

  final _samples = <FreedoomTrafficSample>[];
  FreedoomTrafficSample? _lastDown;
  DateTime? _cleanSince;
  DateTime? _dropAfter;

  void reset() {
    _samples.clear();
    _lastDown = null;
    _cleanSince = null;
    _dropAfter = null;
  }

  FreedoomWatchEvent? add(FreedoomTrafficSample sample) {
    final last = _samples.isEmpty ? null : _samples.last;
    if (last != null &&
        (sample.uplink < last.uplink ||
            sample.downlink < last.downlink ||
            !sample.at.isAfter(last.at))) {
      reset();
    }
    if (_samples.isEmpty) {
      _samples.add(sample);
      _lastDown = sample;
      _cleanSince = sample.at;
      return null;
    }
    final previous = _samples.last;
    _samples.add(sample);
    final keep = sample.at.subtract(dropWindow * 2 + silence);
    // healthyWindow ≤ 2 × dropWindow, so this also covers it.
    while (_samples.length > 2 && _samples[1].at.isBefore(keep)) {
      _samples.removeAt(0);
    }

    if (sample.downlink > previous.downlink) _lastDown = sample;

    // Stall: uploads keep going, downloads stopped.
    final down = _lastDown!;
    if (sample.at.difference(down.at) >= silence &&
        sample.uplink - down.uplink >= minUpload) {
      _lastDown = sample;
      _cleanSince = sample.at;
      return FreedoomWatchEvent.stall;
    }

    // Drop: compare the last minute with the one before.
    final drop = _drop(sample);
    if (drop) {
      _dropAfter = sample.at.add(dropWindow);
      return FreedoomWatchEvent.drop;
    }

    // Healthy: 2 MB within the last 2 minutes, no stall in them.
    final windowStart = sample.at.subtract(healthyWindow);
    if (!_cleanSince!.isAfter(windowStart)) {
      final start = _at(windowStart);
      if (sample.downlink - start.downlink >= healthyBytes) {
        _cleanSince = sample.at;
        return FreedoomWatchEvent.healthy;
      }
    }
    return null;
  }

  bool _drop(FreedoomTrafficSample now) {
    if (_dropAfter != null && now.at.isBefore(_dropAfter!)) return false;
    final first = _samples.first;
    if (now.at.difference(first.at) < dropWindow * 2) return false;
    final middle = _at(now.at.subtract(dropWindow));
    final start = _at(now.at.subtract(dropWindow * 2));
    final before = middle.downlink - start.downlink;
    final after = now.downlink - middle.downlink;
    final upload = now.uplink - middle.uplink;
    return before >= dropMinBytes &&
        upload >= dropMinUpload &&
        after * dropFactor < before;
  }

  /// The latest sample not after [at].
  FreedoomTrafficSample _at(DateTime at) => _samples.lastWhere(
    (s) => !s.at.isAfter(at),
    orElse: () => _samples.first,
  );
}
