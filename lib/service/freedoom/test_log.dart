import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';

/// FreedoomVPN Test only: a journal of decisions for the debug screen and
/// the export (automatic switching, the node watch, the country check).
/// Measurements themselves are the probe records of the telemetry queue.
/// Callers guard every call with [freedoomTestBuild], so the working build
/// carries none of it.
class FreedoomTestLog {
  FreedoomTestLog({this._store, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static final instance = FreedoomTestLog();

  static const storeKey = 'test_log';
  static const maxEntries = 1500;

  final FreedoomStore? _store;
  final DateTime Function() _now;
  Future<void> _last = Future.value();

  FreedoomStore get _storage => _store ?? FreedoomServices.instance.store;

  /// Adds one entry; never throws.
  Future<void> add(String kind, Map<String, Object?> data) {
    if (!freedoomTestBuild && _store == null) return Future.value();
    final entry = {
      'at': _now().toUtc().toIso8601String(),
      'kind': kind,
      ...data,
    };
    return _last = _last.then((_) async {
      try {
        final list = await read();
        list.add(entry);
        final kept = list.length > maxEntries
            ? list.sublist(list.length - maxEntries)
            : list;
        await _storage.write(storeKey, jsonEncode(kept));
      } on Object {
        // The journal is best effort.
      }
    });
  }

  Future<List<Map<String, dynamic>>> read() async {
    try {
      final raw = jsonDecode(await _storage.read(storeKey) ?? '[]');
      return [
        if (raw is List)
          for (final item in raw)
            if (item is Map<String, dynamic>) item,
      ];
    } on FormatException {
      return [];
    }
  }

  Future<void> clear() => _storage.write(storeKey, null);
}
