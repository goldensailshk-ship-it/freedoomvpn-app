import 'dart:convert';

import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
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

  /// Pings [items] (xrayJson with outbounds only, and the outbound tag) by
  /// [mode] (`freedoom`, `get`, `head`). Per item, the delay of each sample;
  /// `null` = no answer.
  Future<List<List<int?>>> probePing({
    required List<({String xrayJson, String tag})> items,
    required String url,
    required String mode,
    int samples = 3,
    int timeoutMs = 4000,
  }) async {
    List<List<int?>> none() => [
      for (final _ in items) List<int?>.filled(samples, null),
    ];
    if (!supported || items.isEmpty) return none();
    try {
      final raw = await _invoke(
        jsonEncode({
          'method': 'probePing',
          'payload': {
            'items': [
              for (final item in items)
                {'xrayJson': item.xrayJson, 'tag': item.tag},
            ],
            'url': url,
            'mode': mode,
            'samples': samples,
            'timeoutMs': timeoutMs,
          },
        }),
      );
      final response = jsonDecode(raw) as Map<String, dynamic>;
      if (response['success'] != true) return none();
      final data = response['data'] as Map<String, dynamic>;
      final delays = (data['delays'] as List?) ?? const [];
      return [
        for (var i = 0; i < items.length; i++)
          i < delays.length
              ? [
                  for (final value in delays[i] as List)
                    (value as num) < 0 ? null : value.toInt(),
                ]
              : List<int?>.filled(samples, null),
      ];
    } on Exception {
      return none();
    }
  }

  /// Downloads [url] through [outboundTag] of [xrayJson] (outbounds only)
  /// with the methodology thresholds of [settings].
  /// The fcore request of one download probe (also run by the Android
  /// speed service while the App is closed, notes п. 37).
  static String probeRequest({
    required String xrayJson,
    required String outboundTag,
    required String url,
    required int bytes,
    FreedoomProbeSettings settings = const FreedoomProbeSettings(),
  }) => jsonEncode({
    'method': 'probeDownload',
    'payload': {
      'xrayJson': xrayJson,
      'outboundTag': outboundTag,
      'url': url,
      'maxBytes': bytes,
      'timeoutMs': settings.timeoutMs,
      'stallMs': settings.stallMs,
      'stallAfterMin': settings.stallAfterMinBytes,
      'stallAfterMax': settings.stallAfterMaxBytes,
      'dropRatio': settings.dropRatio,
      'startWindow': FreedoomProbeSettings.startWindowBytes,
      'endWindow': FreedoomProbeSettings.endWindowBytes,
      'skipBytes': FreedoomProbeSettings.skipBytes(bytes),
    },
  });

  /// The result in an fcore response; a failed probe otherwise.
  static FreedoomProbeResult probeResponse(Object? response) {
    if (response is! Map || response['success'] != true) {
      return FreedoomProbeResult.failed(
        (response is Map ? response['error'] as String? : null) ??
            'fcore error',
      );
    }
    return FreedoomProbeResult.fromJson(
      Map<String, dynamic>.from(response['data'] as Map),
    );
  }

  Future<FreedoomProbeResult> probeDownload({
    required String xrayJson,
    required String outboundTag,
    required String url,
    required int bytes,
    FreedoomProbeSettings settings = const FreedoomProbeSettings(),
  }) async {
    if (!supported) {
      return const FreedoomProbeResult.failed('unsupported platform');
    }
    try {
      final raw = await _invoke(
        probeRequest(
          xrayJson: xrayJson,
          outboundTag: outboundTag,
          url: url,
          bytes: bytes,
          settings: settings,
        ),
      );
      return probeResponse(jsonDecode(raw));
    } on Exception catch (error) {
      return FreedoomProbeResult.failed(error.toString());
    }
  }

  /// Balancer state of the running VPN over its private API socket:
  /// (forced target or `null`, the strategy's current choice or `null`).
  Future<({String? override, String? principle})?> balancerInfo({
    required String socket,
    required String tag,
  }) async {
    final data = await _call('balancerInfo', {'socket': socket, 'tag': tag});
    if (data is! Map) return null;
    final override = data['override'];
    final principle = data['principle'];
    return (
      override: override is String && override.isNotEmpty ? override : null,
      principle: principle is List && principle.isNotEmpty
          ? principle.first as String?
          : null,
    );
  }

  /// Moves new connections to [target] (empty: back to the strategy)
  /// without restarting the VPN. Returns whether it worked.
  Future<bool> overrideBalancer({
    required String socket,
    required String tag,
    required String target,
  }) async =>
      await _call('overrideBalancer', {
        'socket': socket,
        'tag': tag,
        'target': target,
      }) !=
      null;

  Future<Object?> _call(String method, Map<String, Object?> payload) async {
    if (!supported) return null;
    try {
      final response = jsonDecode(
        await _invoke(jsonEncode({'method': method, 'payload': payload})),
      ) as Map<String, dynamic>;
      return response['success'] == true ? (response['data'] ?? true) : null;
    } on Exception {
      return null;
    }
  }
}
