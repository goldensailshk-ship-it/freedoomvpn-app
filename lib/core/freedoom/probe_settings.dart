/// Node check methodology (plan п. 7.2–7.3). Every value can come from the
/// signed `probe` object of `GET /app/config`; a missing, malformed or
/// out-of-range value keeps its default, unknown fields are ignored.
class FreedoomProbeSettings {
  const FreedoomProbeSettings({
    this.pingUrls = defaultPingUrls,
    this.downloadUrls = defaultDownloadUrls,
    this.pingTimeoutMs = 4000,
    this.pingSamples = 3,
    this.downloadBytes = 262144,
    this.retryBytes = 65536,
    this.topN = 3,
    this.timeoutMs = 15000,
    this.stallMs = 2500,
    this.stallAfterMinBytes = 1024,
    this.stallAfterMaxBytes = 32768,
    this.dropRatio = 0.2,
    this.fastKbps = 5000,
    this.fastPingMs = 300,
    this.minKbps = 1000,
    this.slowPingMs = 800,
    this.retryMinutes = const [5, 10, 20, 30],
    this.backgroundMinutes = const [10, 15],
    this.switchGain = 0.3,
    this.switchChecks = 3,
    this.switchMinMinutes = 3,
    this.switchBackMinutes = 15,
    this.speedWeight = 0.6,
    this.pingWeight = 0.25,
    this.stabilityWeight = 0.15,
    this.historyWeight = 0.3,
  });

  static const defaultPingUrls = [
    'https://api.freedoomnetwork.org/speedtest/204',
    'https://cp.cloudflare.com/',
  ];
  static const defaultDownloadUrls = [
    'https://api.freedoomnetwork.org/speedtest/file?size={bytes}',
    'https://speed.cloudflare.com/__down?bytes={bytes}',
  ];

  /// The first bytes of a download, while the connection speeds up, are not
  /// counted in its speed (owner, 21.12.2026: 256 KB, the first 128 KB
  /// skipped). Only for downloads of at least twice this size.
  static const rampBytes = 128 * 1024;

  /// Bytes of a download of [bytes] left out of its speed.
  static int skipBytes(int bytes) => bytes >= 2 * rampBytes ? rampBytes : 0;

  /// Speed of the first bytes compared with the end (`drop_ratio`).
  static const startWindowBytes = 32 * 1024;
  static const endWindowBytes = 128 * 1024;

  final List<String> pingUrls;
  final List<String> downloadUrls;
  final int pingTimeoutMs;
  final int pingSamples;
  final int downloadBytes;
  final int retryBytes;
  final int topN;
  final int timeoutMs;
  final int stallMs;
  final int stallAfterMinBytes;
  final int stallAfterMaxBytes;
  final double dropRatio;
  final int fastKbps;
  final int fastPingMs;
  final int minKbps;
  final int slowPingMs;
  final List<int> retryMinutes;
  final List<int> backgroundMinutes;
  final double switchGain;
  final int switchChecks;
  final int switchMinMinutes;
  final int switchBackMinutes;
  final double speedWeight;
  final double pingWeight;
  final double stabilityWeight;
  final double historyWeight;

  /// «Проба жизни» (owner, 28.12.2026, notes п. 46): a node is alive when
  /// [aliveBytes] come within [aliveTimeoutMs]; it asks «жив», not «быстр».
  static const aliveBytes = 16 * 1024;
  static const aliveTimeoutMs = 8000;

  /// These settings for a «проба жизни»: [aliveTimeoutMs], no stall and
  /// no drop rule (a slow node that answers is alive).
  FreedoomProbeSettings forAlive() => FreedoomProbeSettings(
    pingUrls: pingUrls,
    downloadUrls: downloadUrls,
    pingTimeoutMs: pingTimeoutMs,
    pingSamples: pingSamples,
    downloadBytes: downloadBytes,
    retryBytes: retryBytes,
    topN: topN,
    timeoutMs: aliveTimeoutMs,
    stallMs: aliveTimeoutMs,
    stallAfterMinBytes: stallAfterMinBytes,
    stallAfterMaxBytes: stallAfterMaxBytes,
    dropRatio: 0,
    fastKbps: fastKbps,
    fastPingMs: fastPingMs,
    minKbps: minKbps,
    slowPingMs: slowPingMs,
    retryMinutes: retryMinutes,
    backgroundMinutes: backgroundMinutes,
    switchGain: switchGain,
    switchChecks: switchChecks,
    switchMinMinutes: switchMinMinutes,
    switchBackMinutes: switchBackMinutes,
    speedWeight: speedWeight,
    pingWeight: pingWeight,
    stabilityWeight: stabilityWeight,
    historyWeight: historyWeight,
  );

  /// [url] with `{bytes}` replaced.
  static String downloadUrl(String url, int bytes) =>
      url.replaceAll('{bytes}', '$bytes');

  factory FreedoomProbeSettings.fromJson(Object? json) {
    const d = FreedoomProbeSettings();
    if (json is! Map) return d;
    int integer(String key, int fallback, int min, int max) {
      final value = json[key];
      return value is num && value == value.roundToDouble()
          ? (value >= min && value <= max ? value.toInt() : fallback)
          : fallback;
    }

    double real(String key, double fallback, double min, double max) {
      final value = json[key];
      return value is num && value >= min && value <= max
          ? value.toDouble()
          : fallback;
    }

    List<String> urls(String key, List<String> fallback) {
      final value = json[key];
      if (value is! List || value.isEmpty || value.length > 5) return fallback;
      final list = <String>[];
      for (final item in value) {
        final uri = item is String ? Uri.tryParse(item) : null;
        if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
          return fallback;
        }
        list.add(item as String);
      }
      return List.unmodifiable(list);
    }

    List<int> minutes(String key, List<int> fallback, int length) {
      final value = json[key];
      if (value is! List || value.isEmpty || value.length > length) {
        return fallback;
      }
      final list = <int>[];
      for (final item in value) {
        if (item is! int || item < 1 || item > 240) return fallback;
        list.add(item);
      }
      return List.unmodifiable(list);
    }

    var stallMin = d.stallAfterMinBytes;
    var stallMax = d.stallAfterMaxBytes;
    final range = json['stall_after_bytes'];
    if (range is List &&
        range.length == 2 &&
        range[0] is int &&
        range[1] is int &&
        (range[0] as int) >= 1 &&
        (range[0] as int) < (range[1] as int) &&
        (range[1] as int) <= 262144) {
      stallMin = range[0] as int;
      stallMax = range[1] as int;
    }

    var speed = d.speedWeight;
    var ping = d.pingWeight;
    var stability = d.stabilityWeight;
    final weights = json['weights'];
    if (weights is Map) {
      final s = weights['speed'];
      final p = weights['ping'];
      final st = weights['stability'];
      if (s is num && p is num && st is num && s >= 0 && p >= 0 && st >= 0) {
        final sum = s + p + st;
        if ((sum - 1).abs() <= 0.01) {
          speed = s.toDouble();
          ping = p.toDouble();
          stability = st.toDouble();
        }
      }
    }

    final fast = integer('fast_kbps', d.fastKbps, 100, 1000000);
    final min = integer('min_kbps', d.minKbps, 10, 1000000);
    final fastPing = integer('fast_ping_ms', d.fastPingMs, 10, 10000);
    final slowPing = integer('slow_ping_ms', d.slowPingMs, 10, 10000);
    return FreedoomProbeSettings(
      pingUrls: urls('ping_urls', d.pingUrls),
      downloadUrls: urls('download_urls', d.downloadUrls),
      pingTimeoutMs: integer('ping_timeout_ms', d.pingTimeoutMs, 1000, 8000),
      pingSamples: integer('ping_samples', d.pingSamples, 1, 5),
      downloadBytes: integer('download_bytes', d.downloadBytes, 32768, 1048576),
      retryBytes: integer('retry_bytes', d.retryBytes, 8192, 1048576),
      topN: integer('top_n', d.topN, 1, 10),
      timeoutMs: integer('timeout_ms', d.timeoutMs, 3000, 60000),
      stallMs: integer('stall_ms', d.stallMs, 500, 15000),
      stallAfterMinBytes: stallMin,
      stallAfterMaxBytes: stallMax,
      dropRatio: real('drop_ratio', d.dropRatio, 0.01, 0.9),
      fastKbps: fast > min ? fast : d.fastKbps,
      fastPingMs: fastPing < slowPing ? fastPing : d.fastPingMs,
      minKbps: fast > min ? min : d.minKbps,
      slowPingMs: fastPing < slowPing ? slowPing : d.slowPingMs,
      retryMinutes: minutes('retry_minutes', d.retryMinutes, 8),
      backgroundMinutes: minutes('background_minutes', d.backgroundMinutes, 2),
      switchGain: real('switch_gain', d.switchGain, 0.05, 5),
      switchChecks: integer('switch_checks', d.switchChecks, 1, 10),
      switchMinMinutes: integer(
        'switch_min_minutes',
        d.switchMinMinutes,
        1,
        60,
      ),
      switchBackMinutes: integer(
        'switch_back_minutes',
        d.switchBackMinutes,
        1,
        240,
      ),
      speedWeight: speed,
      pingWeight: ping,
      stabilityWeight: stability,
      historyWeight: real('history_weight', d.historyWeight, 0.05, 1),
    );
  }
}
