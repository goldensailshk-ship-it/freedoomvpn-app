import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/freedoom/core_client.dart';

void main() {
  test('probeDownload sends the payload and reads the result', () async {
    late Map<String, dynamic> sent;
    final client = FreedoomCoreClient(
      supported: true,
      invoke: (request) async {
        sent = jsonDecode(request) as Map<String, dynamic>;
        return jsonEncode({
          'success': true,
          'data': {
            'firstByteMs': 120,
            'bytes': 524288,
            'durationMs': 900,
            'kbps': 23456,
            'complete': true,
            'cutOff': false,
          },
        });
      },
    );
    final result = await client.probeDownload(
      xrayJson: '{"outbounds":[]}',
      outboundTag: 'fv-n0-0',
      url: 'https://probe.example.org/file',
      bytes: 393216,
    );
    expect(sent['method'], 'probeDownload');
    expect(sent['payload']['outboundTag'], 'fv-n0-0');
    expect(sent['payload']['stallMs'], 2500);
    expect(sent['payload']['maxBytes'], 393216);
    // The ramp-up of a big download is left out of its speed.
    expect(sent['payload']['skipBytes'], 131072);
    expect(sent['payload']['stallAfterMax'], 32768);
    expect(sent['payload']['dropRatio'], 0.2);
    expect(result.works, isTrue);
    expect(result.mbps, 23.5);
  });

  test('errors and unsupported platforms become failed results', () async {
    final failing = FreedoomCoreClient(
      supported: true,
      invoke: (_) async => jsonEncode({'success': false, 'error': 'boom'}),
    );
    expect(
      (await failing.probeDownload(
        xrayJson: '{}',
        outboundTag: 't',
        url: 'https://u/',
        bytes: 1,
      )).error,
      'boom',
    );
    final throwing = FreedoomCoreClient(
      supported: true,
      invoke: (_) async => throw Exception('channel'),
    );
    expect(
      (await throwing.probeDownload(
        xrayJson: '{}',
        outboundTag: 't',
        url: 'https://u/',
        bytes: 1,
      )).works,
      isFalse,
    );
    final desktop = FreedoomCoreClient(
      supported: false,
      invoke: (_) async => throw StateError('not called'),
    );
    expect(
      (await desktop.probeDownload(
        xrayJson: '{}',
        outboundTag: 't',
        url: 'https://u/',
        bytes: 1,
      )).error,
      'unsupported platform',
    );
  });

  test('a cut-off download does not count as working', () async {
    final client = FreedoomCoreClient(
      supported: true,
      invoke: (_) async => jsonEncode({
        'success': true,
        'data': {
          'firstByteMs': 80,
          'bytes': 4096,
          'kbps': 900,
          'complete': false,
          'cutOff': true,
          'error': 'transfer stalled',
        },
      }),
    );
    final result = await client.probeDownload(
      xrayJson: '{}',
      outboundTag: 't',
      url: 'https://u/',
      bytes: 1,
    );
    expect(result.cutOff, isTrue);
    expect(result.works, isFalse);
  });
}
