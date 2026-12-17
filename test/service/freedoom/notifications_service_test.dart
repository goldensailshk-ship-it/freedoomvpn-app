import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/freedoom/notifications_service.dart';
import 'package:onexray/service/freedoom/store.dart';

void main() {
  late List<(String, String, Map<String, dynamic>?, Map<String, dynamic>?)>
  calls;
  late List<Map<String, Object?>> inbox;
  late List<FreedoomMessage> shown;
  late DateTime now;
  late bool session;

  FreedoomNotificationsService service(FreedoomStore store) =>
      FreedoomNotificationsService(
        store: store,
        call: (method, path, {query, body}) async {
          calls.add((method, path, query, body));
          return path == '/notifications' ? {'notifications': inbox} : {};
        },
        hasSession: () async => session,
        heartbeatBody: () async => {'install_id': 'i1', 'platform': 'android'},
        show: (message) async => shown.add(message),
        now: () => now,
      );

  setUp(() {
    calls = [];
    inbox = [];
    shown = [];
    now = DateTime.utc(2026, 12, 17, 10);
    session = true;
  });

  test('heartbeat once a day and only with a session', () async {
    final store = MemoryFreedoomStore();
    final s = service(store);
    expect(await s.heartbeat(), isTrue);
    expect(calls.single.$2, '/app/heartbeat');
    expect(calls.single.$4, {'install_id': 'i1', 'platform': 'android'});
    now = now.add(const Duration(hours: 23));
    expect(await s.heartbeat(), isFalse);
    now = now.add(const Duration(hours: 2));
    expect(await s.heartbeat(), isTrue);
    session = false;
    now = now.add(const Duration(days: 2));
    expect(await s.heartbeat(), isFalse);
  });

  test('new messages are shown once and marked read', () async {
    final store = MemoryFreedoomStore();
    final s = service(store);
    inbox = [
      {'id': 1, 'title': 'Подписка заканчивается', 'text': 'Осталось 3 дня'},
      {'id': 2, 'title': 'Старое', 'read': true},
      {'id': 3, 'title': ''},
    ];
    final fresh = await s.poll();
    expect(fresh.map((m) => m.id), [1]);
    expect(shown.single.text, 'Осталось 3 дня');
    expect(calls.last.$2, '/notifications/read');
    expect(calls.last.$4, {
      'ids': [1],
    });

    calls.clear();
    shown.clear();
    inbox = [
      ...inbox,
      {'id': 4, 'title': 'Пауза подписки'},
    ];
    await s.poll();
    expect(calls.first.$3, {'since': 2});
    expect(shown.map((m) => m.id), [4]);
  });

  test('signed out: no requests', () async {
    session = false;
    final s = service(MemoryFreedoomStore());
    expect(await s.poll(), isEmpty);
    expect(calls, isEmpty);
  });
}
