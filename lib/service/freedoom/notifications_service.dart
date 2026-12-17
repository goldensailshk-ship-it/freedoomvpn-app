import 'dart:async';
import 'dart:convert';

import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/shared/notification/service.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// A message from the service (`GET /notifications`).
class FreedoomMessage {
  const FreedoomMessage({required this.id, required this.title, this.text});

  static FreedoomMessage? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final title = json['title'];
    if (id is! int || title is! String || title.isEmpty) return null;
    final text = json['text'];
    return FreedoomMessage(
      id: id,
      title: title,
      text: text is String && text.isNotEmpty ? text : null,
    );
  }

  final int id;
  final String title;
  final String? text;
}

typedef FreedoomShowMessage = Future<void> Function(FreedoomMessage message);

/// Heartbeat and service messages (plan п. 8): `POST /app/heartbeat` at
/// start and once a day; `GET /notifications` at start and every 5 minutes
/// while the VPN is connected. New messages are shown as system
/// notifications once and marked read (`POST /notifications/read`). Push
/// (FCM) and checks from the VPN process when the App is closed come later.
class FreedoomNotificationsService {
  FreedoomNotificationsService({
    FreedoomStore? store,
    Future<Map<String, dynamic>> Function(
      String method,
      String path, {
      Map<String, dynamic>? query,
      Map<String, dynamic>? body,
    })?
    call,
    Future<bool> Function()? hasSession,
    Future<Map<String, Object?>> Function()? heartbeatBody,
    FreedoomShowMessage? show,
    DateTime Function()? now,
  }) : _store = store ?? FreedoomServices.instance.store,
       _call = call ?? FreedoomServices.instance.session.call,
       _hasSession = hasSession ?? _storedSession,
       _heartbeatBody = heartbeatBody ?? _defaultHeartbeat,
       _show = show ?? _notify,
       _now = now ?? DateTime.now;

  static final instance = FreedoomNotificationsService();

  static const seenKey = 'notifications_seen';
  static const heartbeatKey = 'heartbeat_at';
  static const pollInterval = Duration(minutes: 5);
  static const heartbeatInterval = Duration(hours: 24);

  final FreedoomStore _store;
  final Future<Map<String, dynamic>> Function(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
  })
  _call;
  final Future<bool> Function() _hasSession;
  final Future<Map<String, Object?>> Function() _heartbeatBody;
  final FreedoomShowMessage _show;
  final DateTime Function() _now;

  Timer? _poll;
  Timer? _daily;

  static Future<bool> _storedSession() async =>
      !(await FreedoomServices.instance.session.load()).isEmpty;

  static Future<Map<String, Object?>> _defaultHeartbeat() async {
    final identity = await FreedoomServices.instance.device.identity();
    final info = await PackageInfo.fromPlatform();
    return {
      'install_id': identity.installId,
      'platform': AppPlatform.isAndroid ? 'android' : 'windows',
      'version': info.version,
      'push_token': null,
      'notifications_allowed': await NotificationService().enabled(),
    };
  }

  static Future<void> _notify(FreedoomMessage message) => NotificationService()
      .showMessage(id: message.id, title: message.title, body: message.text);

  void start() {
    if (_daily != null) return;
    unawaited(_safe(heartbeat));
    unawaited(_safe(poll));
    _daily = Timer.periodic(
      const Duration(hours: 1),
      (_) => unawaited(_safe(heartbeat)),
    );
    final connection = ConnectionCoordinator.instance.state;
    void onConnection() {
      final connected = connection.value.phase == ConnectionPhase.connected;
      if (connected && _poll == null) {
        _poll = Timer.periodic(pollInterval, (_) => unawaited(_safe(poll)));
      } else if (!connected) {
        _poll?.cancel();
        _poll = null;
      }
    }

    connection.addListener(onConnection);
    onConnection();
  }

  static Future<void> _safe(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      // Offline or signed out: the next timer tick retries.
    }
  }

  /// At most once a day (checked hourly while the App runs).
  Future<bool> heartbeat() async {
    if (!await _hasSession()) return false;
    final last = int.tryParse(await _store.read(heartbeatKey) ?? '');
    final now = _now();
    if (last != null &&
        now.difference(DateTime.fromMillisecondsSinceEpoch(last)) <
            heartbeatInterval) {
      return false;
    }
    await _call('POST', '/app/heartbeat', body: await _heartbeatBody());
    await _store.write(heartbeatKey, '${now.millisecondsSinceEpoch}');
    return true;
  }

  /// Shows new unread messages once and marks them read. Returns them.
  Future<List<FreedoomMessage>> poll() async {
    if (!await _hasSession()) return const [];
    final seen = _seen(await _store.read(seenKey));
    final since = seen.isEmpty ? null : seen.reduce((a, b) => a > b ? a : b);
    final response = await _call(
      'GET',
      '/notifications',
      query: {'since': ?since},
    );
    final fresh = <FreedoomMessage>[];
    for (final item in response['notifications'] as List? ?? const []) {
      final message = FreedoomMessage.fromJson(item);
      if (message == null || seen.contains(message.id)) continue;
      if (item is Map && item['read'] == true) {
        seen.add(message.id);
        continue;
      }
      fresh.add(message);
    }
    for (final message in fresh) {
      await _show(message);
      seen.add(message.id);
    }
    final kept = (seen.toList()..sort());
    await _store.write(
      seenKey,
      jsonEncode(kept.length > 200 ? kept.sublist(kept.length - 200) : kept),
    );
    if (fresh.isNotEmpty) {
      await _call(
        'POST',
        '/notifications/read',
        body: {
          'ids': [for (final m in fresh) m.id],
        },
      );
    }
    return fresh;
  }

  static Set<int> _seen(String? raw) {
    if (raw == null) return {};
    try {
      return {
        for (final id in jsonDecode(raw) as List)
          if (id is int) id,
      };
    } on Object {
      return {};
    }
  }
}
