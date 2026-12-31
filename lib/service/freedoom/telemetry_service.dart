import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/core/freedoom/probe_report.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';

typedef FreedoomReportSender = Future<void> Function(
  List<Map<String, dynamic>> records,
  String ticket,
);

/// Node check traffic counter and the anonymous `POST /app/probe-report`
/// queue (plan п. 7.4): batches of up to 100 records every 10 minutes, never
/// more often than every 5; sent without HWID, install id or account.
class FreedoomTelemetryService {
  FreedoomTelemetryService({
    FreedoomStore? store,
    FreedoomReportSender? send,
    Future<String?> Function()? ticket,
    DateTime Function()? now,
  }) : _store = store ?? FreedoomServices.instance.store,
       _send = send ?? _defaultSend,
       _ticket = ticket ?? FreedoomServices.instance.session.reportTicket,
       _now = now ?? DateTime.now;

  static final instance = FreedoomTelemetryService();

  static const trafficKey = 'probe_traffic';

  /// Bytes of node checks by hour (local time, the last [keepHours]):
  /// the debug screen of the test build shows them (notes п. 36).
  static const hoursKey = 'probe_traffic_hours';
  static const keepHours = 48;
  static const queueKey = 'probe_queue';
  static const sentKey = 'probe_sent_at';

  /// The test build keeps more: it never sends and its measurements are
  /// exported from the debug screen.
  static const maxQueue = freedoomTestBuild ? 5000 : 500;
  static const batch = 100;
  static const minInterval = Duration(minutes: 5);
  static const interval = Duration(minutes: 10);

  final FreedoomStore _store;
  final FreedoomReportSender _send;

  /// The daily pass of `GET /app/config` (`X-Report-Ticket`).
  final Future<String?> Function() _ticket;
  final DateTime Function() _now;
  Timer? _timer;
  Future<void> _chain = Future.value();

  static Future<void> _defaultSend(
    List<Map<String, dynamic>> records,
    String ticket,
  ) => FreedoomServices.instance.api.send(
    'POST',
    '/app/probe-report',
    body: {'reports': records},
    anonymous: true,
    headers: {'X-Report-Ticket': ticket},
  );

  /// Serializes store updates (counters and queue are read-modify-write).
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _chain.then((_) => action());
    _chain = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<FreedoomProbeTraffic> traffic() async {
    final raw = await _store.read(trafficKey);
    final traffic = raw == null
        ? const FreedoomProbeTraffic()
        : FreedoomProbeTraffic.fromJson(_decode(raw));
    return traffic.at(_now());
  }

  Future<void> countBytes(int bytes) => _locked(() async {
    if (bytes <= 0) return;
    final next = (await traffic()).add(bytes, _now());
    await _store.write(trafficKey, jsonEncode(next.toJson()));
    final hours = await this.hours();
    final hour = hourOf(_now());
    hours[hour] = (hours[hour] ?? 0) + bytes;
    final kept = hours.keys.toList()..sort();
    if (kept.length > keepHours) {
      for (final old in kept.take(kept.length - keepHours)) {
        hours.remove(old);
      }
    }
    await _store.write(hoursKey, jsonEncode(hours));
  });

  /// «2026-12-22 21»: the local hour a byte count belongs to.
  static String hourOf(DateTime time) {
    final t = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}';
  }

  /// Bytes of node checks by hour, oldest first.
  Future<Map<String, int>> hours() async {
    final raw = await _store.read(hoursKey);
    final json = raw == null ? null : _decode(raw);
    final result = <String, int>{
      if (json is Map<String, dynamic>)
        for (final entry in json.entries)
          if (entry.value is num) entry.key: (entry.value as num).toInt(),
    };
    final keys = result.keys.toList()..sort();
    return {for (final key in keys) key: result[key]!};
  }

  Future<List<Map<String, dynamic>>> _queue() async {
    final raw = await _store.read(queueKey);
    final list = raw == null ? null : _decode(raw);
    return [
      if (list is List)
        for (final item in list)
          if (item is Map<String, dynamic>) item,
    ];
  }

  Future<void> report(Iterable<FreedoomProbeRecord> records) =>
      _locked(() async {
        final queue = [
          ...await _queue(),
          for (final record in records) record.toJson(),
        ];
        final kept = queue.length > maxQueue
            ? queue.sublist(queue.length - maxQueue)
            : queue;
        await _store.write(queueKey, jsonEncode(kept));
      });

  /// Sends the oldest batch if the minimum interval has passed.
  Future<bool> flush() => _locked(() async {
    // FreedoomVPN Test: no backend; the queue is the measurement log.
    if (freedoomTestBuild) return false;
    final queue = await _queue();
    if (queue.isEmpty) return false;
    final last = int.tryParse(await _store.read(sentKey) ?? '');
    final now = _now();
    if (last != null &&
        now.difference(DateTime.fromMillisecondsSinceEpoch(last)) <
            minInterval) {
      return false;
    }
    // No daily pass yet: the queue waits for the next config.
    final ticket = await _ticket();
    if (ticket == null) return false;
    final part = queue.take(batch).toList();
    try {
      await _send(part, ticket);
    } on FreedoomApiException {
      return false;
    } on FreedoomUnreachableException {
      return false;
    }
    await _store.write(sentKey, '${now.millisecondsSinceEpoch}');
    await _store.write(queueKey, jsonEncode(queue.skip(part.length).toList()));
    return true;
  });

  void start() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(flush()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  static Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }
}
