import 'dart:convert';

import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/platform.dart';

typedef FreedoomCoreInvoke = Future<String> Function(String request);

/// Calls FreedoomVPN fcore (Go, bound with libXray). Android only for now;
/// Windows follows with the desktop library.
class FreedoomCoreClient {
  FreedoomCoreClient({FreedoomCoreInvoke? invoke, bool? supported})
    : _invoke = invoke ?? FreedoomCoreHostApi().invoke,
      supported = supported ?? AppPlatform.isAndroid;

  final FreedoomCoreInvoke _invoke;
  final bool supported;

  /// Downloads [url] through [outboundTag] of [xrayJson] (outbounds only).
  Future<FreedoomProbeResult> probeDownload({
    required String xrayJson,
    required String outboundTag,
    String url = FreedoomProbeDefaults.url,
    int maxBytes = FreedoomProbeDefaults.maxBytes,
    int timeoutMs = FreedoomProbeDefaults.timeoutMs,
    int stallMs = FreedoomProbeDefaults.stallMs,
  }) async {
    if (!supported) {
      return const FreedoomProbeResult.failed('unsupported platform');
    }
    try {
      final raw = await _invoke(
        jsonEncode({
          'method': 'probeDownload',
          'payload': {
            'xrayJson': xrayJson,
            'outboundTag': outboundTag,
            'url': url,
            'maxBytes': maxBytes,
            'timeoutMs': timeoutMs,
            'stallMs': stallMs,
          },
        }),
      );
      final response = jsonDecode(raw) as Map<String, dynamic>;
      if (response['success'] != true) {
        return FreedoomProbeResult.failed(
          response['error'] as String? ?? 'fcore error',
        );
      }
      return FreedoomProbeResult.fromJson(
        response['data'] as Map<String, dynamic>,
      );
    } on Exception catch (error) {
      return FreedoomProbeResult.failed(error.toString());
    }
  }
}
