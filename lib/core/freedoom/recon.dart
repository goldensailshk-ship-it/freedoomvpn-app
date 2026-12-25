import 'dart:async';
import 'dart:io';

/// «Разведка» (owner, 25.12.2026, notes п. 41): the speed of the phone's own
/// connection, measured without the VPN (the App is excluded from its
/// tunnel). The same way as a node's speed probe, so the numbers compare:
/// up to [maxBytes] or [timeout], whichever comes first; the first
/// [skipBytes] are the connection's ramp-up and do not count.
class FreedoomRecon {
  const FreedoomRecon({
    this.urls = defaultUrls,
    this.maxBytes = 262144,
    this.skipBytes = 131072,
    this.timeout = const Duration(seconds: 4),
    this._client,
  });

  /// Large files in Russia, asked for their first [maxBytes] only (Range).
  /// Yandex's CDN first; Selectel's public speed test file if it fails.
  static const defaultUrls = [
    'https://download.yandex.ru/browser/redos/red-os/yandex-browser-stable.rpm',
    'https://speedtest.selectel.ru/10MB',
  ];

  final List<String> urls;
  final int maxBytes;
  final int skipBytes;
  final Duration timeout;
  final HttpClient Function()? _client;

  /// Kilobits per second (as node probes); `null` when no data came (no
  /// connection). [bytes]: what was downloaded, for the check traffic.
  Future<({int? kbps, int bytes})> measure() async {
    var spent = 0;
    for (final url in urls) {
      final result = await _one(Uri.parse(url));
      spent += result.bytes;
      if (result.kbps != null) return (kbps: result.kbps, bytes: spent);
    }
    return (kbps: null, bytes: spent);
  }

  Future<({int? kbps, int bytes})> _one(Uri uri) async {
    final client = (_client ?? HttpClient.new)()
      ..connectionTimeout = timeout
      ..autoUncompress = false;
    final started = Stopwatch()..start();
    var total = 0;
    int? skipAt;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${maxBytes - 1}');
      final left = timeout - started.elapsed;
      if (left <= Duration.zero) return (kbps: null, bytes: 0);
      final response = await request.close().timeout(left);
      if (response.statusCode >= 400) {
        await response.drain<void>().catchError((Object _) {});
        return (kbps: null, bytes: 0);
      }
      final done = Completer<void>();
      late final StreamSubscription<List<int>> subscription;
      subscription = response.listen(
        (chunk) {
          total += chunk.length;
          if (skipAt == null && total >= skipBytes) {
            skipAt = started.elapsedMicroseconds;
          }
          if (total >= maxBytes && !done.isCompleted) done.complete();
        },
        onError: (Object _) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      final rest = timeout - started.elapsed;
      if (rest > Duration.zero) {
        await done.future.timeout(rest, onTimeout: () {});
      }
      final end = started.elapsedMicroseconds;
      await subscription.cancel();
      return (kbps: rate(total, skipAt, end), bytes: total);
    } on Object {
      return (kbps: null, bytes: total);
    } finally {
      client.close(force: true);
    }
  }

  /// Kilobits per second: after the ramp-up when it ended in time, else
  /// over the whole download; `null` without data.
  int? rate(int total, int? skipAtMicros, int endMicros) {
    if (total <= 0 || endMicros <= 0) return null;
    final skipped = skipAtMicros;
    if (skipped != null && total > skipBytes && endMicros > skipped) {
      return ((total - skipBytes) * 8 * 1000 / (endMicros - skipped)).round();
    }
    return (total * 8 * 1000 / endMicros).round();
  }
}
