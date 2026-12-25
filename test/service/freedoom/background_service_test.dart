import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/service/freedoom/background_service.dart';
import 'package:onexray/service/freedoom/store.dart';

class _Client extends FreedoomBackgroundClient {
  bool free = false;
  bool phone = false;
  int asked = 0;
  int opened = 0;

  @override
  bool get supported => true;

  @override
  Future<bool> unrestricted() async => free;

  @override
  Future<bool> askUnrestricted() async {
    asked++;
    return true;
  }

  @override
  Future<bool> xiaomi() async => phone;

  @override
  Future<bool> openPhoneSettings() async {
    opened++;
    return true;
  }
}

void main() {
  test('the exemption is asked once a day while not granted', () async {
    final client = _Client();
    var now = DateTime(2026, 12, 24, 10);
    final service = FreedoomBackgroundService(
      client: client,
      store: MemoryFreedoomStore(),
      now: () => now,
    );
    expect(await service.askIfNeeded(), isTrue);
    now = now.add(const Duration(hours: 5));
    expect(await service.askIfNeeded(), isFalse);
    now = now.add(const Duration(hours: 20));
    expect(await service.askIfNeeded(), isTrue);
    client.free = true;
    now = now.add(const Duration(days: 2));
    expect(await service.askIfNeeded(), isFalse);
    expect(client.asked, 2);
  });

  test('Xiaomi: the hint once; settings open the phone screen', () async {
    final client = _Client()
      ..phone = true
      ..free = true;
    final service = FreedoomBackgroundService(
      client: client,
      store: MemoryFreedoomStore(),
    );
    expect(await service.needsPhoneHint(), isTrue);
    await service.hintShown();
    expect(await service.needsPhoneHint(), isFalse);
    await service.openSettings();
    expect(client.opened, 1);
    expect(client.asked, 0);
  });
}
