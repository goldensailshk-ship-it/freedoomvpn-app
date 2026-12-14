/// Result of fcore `probeDownload`: real download through one node.
class FreedoomProbeResult {
  const FreedoomProbeResult({
    required this.firstByteMs,
    required this.bytes,
    required this.durationMs,
    required this.kbps,
    required this.complete,
    required this.cutOff,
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
        error: json['error'] as String?,
      );

  /// A failed probe (fcore error or unsupported platform).
  const FreedoomProbeResult.failed(String this.error)
    : firstByteMs = -1,
      bytes = 0,
      durationMs = 0,
      kbps = 0,
      complete = false,
      cutOff = false;

  /// Request start to the first body byte; -1 = none.
  final int firstByteMs;
  final int bytes;
  final int durationMs;

  /// Kilobits per second over the body transfer.
  final int kbps;
  final bool complete;

  /// Bytes arrived, then the flow stalled: DPI-style throttling.
  final bool cutOff;
  final String? error;

  /// Usable for traffic: the download finished without a cut-off.
  bool get works => complete && !cutOff && error == null;

  /// Megabits per second with one decimal, for display.
  double get mbps => (kbps / 100).round() / 10;
}

/// Download test settings. Owner-tunable values belong in `GET /app/config`
/// (requested from the backend); these are the App's fallbacks.
abstract final class FreedoomProbeDefaults {
  static const url = 'https://speed.cloudflare.com/__down?bytes=524288';
  static const maxBytes = 512 * 1024;
  static const timeoutMs = 15000;
  static const stallMs = 3000;
}
