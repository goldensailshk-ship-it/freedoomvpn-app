/// Result of fcore `probeDownload`: real download through one node.
class FreedoomProbeResult {
  const FreedoomProbeResult({
    required this.firstByteMs,
    required this.bytes,
    required this.durationMs,
    required this.kbps,
    required this.complete,
    required this.cutOff,
    this.stalled = false,
    this.drop = false,
    this.startKbps = 0,
    this.endKbps = 0,
    this.error,
  });

  factory FreedoomProbeResult.fromJson(Map<String, dynamic> json) =>
      FreedoomProbeResult(
        firstByteMs: (json['firstByteMs'] as num?)?.toInt() ?? -1,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        kbps: (json['kbps'] as num?)?.toInt() ?? 0,
        complete: json['complete'] == true,
        cutOff: json['cutOff'] == true,
        stalled: json['stalled'] == true,
        drop: json['drop'] == true,
        startKbps: (json['startKbps'] as num?)?.toInt() ?? 0,
        endKbps: (json['endKbps'] as num?)?.toInt() ?? 0,
        error: json['error'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'firstByteMs': firstByteMs,
    'bytes': bytes,
    'durationMs': durationMs,
    'kbps': kbps,
    'complete': complete,
    'cutOff': cutOff,
    'stalled': stalled,
    'drop': drop,
    'startKbps': startKbps,
    'endKbps': endKbps,
    'error': ?error,
  };

  /// A failed probe (fcore error or unsupported platform).
  const FreedoomProbeResult.failed(String this.error)
    : firstByteMs = -1,
      bytes = 0,
      durationMs = 0,
      kbps = 0,
      complete = false,
      cutOff = false,
      stalled = false,
      drop = false,
      startKbps = 0,
      endKbps = 0;

  /// Request start to the first body byte; -1 = none.
  final int firstByteMs;
  final int bytes;
  final int durationMs;

  /// Kilobits per second over the body transfer.
  final int kbps;
  final bool complete;

  /// The stall came after the first 1–32 KB: DPI-style cut-off.
  final bool cutOff;

  /// Bytes arrived, then no progress for the stall time.
  final bool stalled;

  /// The end of the transfer was far slower than its start.
  final bool drop;
  final int startKbps;
  final int endKbps;
  final String? error;

  /// Usable for traffic: finished, no stall, no drop.
  bool get works => complete && !stalled && !cutOff && !drop && error == null;

  /// Not one byte came back: the test address, not the node, may be at
  /// fault (try the next address).
  bool get noData => bytes == 0;

  /// Megabits per second with one decimal, for display.
  double get mbps => (kbps / 100).round() / 10;
}
