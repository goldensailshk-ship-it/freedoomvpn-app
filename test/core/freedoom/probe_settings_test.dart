import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';

void main() {
  test('defaults follow the agreed plan', () {
    const s = FreedoomProbeSettings();
    expect(s.pingUrls.first, 'https://api.freedoomnetwork.org/speedtest/204');
    expect(s.downloadUrls.last, contains('speed.cloudflare.com'));
    expect(s.stallMs, 2500);
    expect(s.downloadBytes, 393216);
    expect(s.retryMinutes, [5, 10, 20, 30]);
    expect(s.speedWeight + s.pingWeight + s.stabilityWeight, closeTo(1, 1e-9));
    expect(
      FreedoomProbeSettings.downloadUrl(s.downloadUrls.first, 65536),
      'https://api.freedoomnetwork.org/speedtest/file?size=65536',
    );
  });

  test('values from the API replace defaults one by one', () {
    final s = FreedoomProbeSettings.fromJson({
      'ping_urls': ['https://probe.example.org/204'],
      'download_bytes': 262144,
      'stall_ms': 3000,
      'stall_after_bytes': [2048, 16384],
      'drop_ratio': 0.25,
      'fast_kbps': 8000,
      'min_kbps': 1500,
      'retry_minutes': [3, 6],
      'weights': {'speed': 0.5, 'ping': 0.3, 'stability': 0.2},
      'history_weight': 0.5,
      'unknown_field': 'ignored',
    });
    expect(s.pingUrls, ['https://probe.example.org/204']);
    expect(s.downloadUrls, FreedoomProbeSettings.defaultDownloadUrls);
    expect(s.downloadBytes, 262144);
    expect(s.stallMs, 3000);
    expect([s.stallAfterMinBytes, s.stallAfterMaxBytes], [2048, 16384]);
    expect(s.dropRatio, 0.25);
    expect([s.fastKbps, s.minKbps], [8000, 1500]);
    expect(s.retryMinutes, [3, 6]);
    expect([s.speedWeight, s.pingWeight, s.stabilityWeight], [0.5, 0.3, 0.2]);
    expect(s.historyWeight, 0.5);
  });

  test('out-of-range or malformed values keep the defaults', () {
    const d = FreedoomProbeSettings();
    final s = FreedoomProbeSettings.fromJson({
      'ping_urls': ['http://insecure.example.org/'],
      'download_urls': <String>[],
      'download_bytes': 5 * 1024 * 1024,
      'ping_samples': 2.5,
      'stall_after_bytes': [32768, 1024],
      'drop_ratio': 2,
      'fast_kbps': 500,
      'min_kbps': 900,
      'fast_ping_ms': 900,
      'slow_ping_ms': 800,
      'retry_minutes': [5, -1],
      'weights': {'speed': 0.9, 'ping': 0.9, 'stability': 0.9},
    });
    expect(s.pingUrls, d.pingUrls);
    expect(s.downloadUrls, d.downloadUrls);
    expect(s.downloadBytes, d.downloadBytes);
    expect(s.pingSamples, d.pingSamples);
    expect([s.stallAfterMinBytes, s.stallAfterMaxBytes], [1024, 32768]);
    expect(s.dropRatio, d.dropRatio);
    expect([s.fastKbps, s.minKbps], [d.fastKbps, d.minKbps]);
    expect([s.fastPingMs, s.slowPingMs], [d.fastPingMs, d.slowPingMs]);
    expect(s.retryMinutes, d.retryMinutes);
    expect(s.speedWeight, d.speedWeight);
    expect(FreedoomProbeSettings.fromJson('nope').topN, d.topN);
  });
}
