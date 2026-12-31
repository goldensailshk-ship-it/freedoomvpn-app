import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/freedoom/recon.dart';
import 'package:onexray/service/freedoom/link_service.dart';

class _Client extends FreedoomBackgroundClient {
  final controller = StreamController<Map<String, Object?>>.broadcast();

  @override
  bool get supported => true;

  @override
  Stream<Map<String, Object?>> get links => controller.stream;

  @override
  Future<Map<String, Object?>?> link() async => null;
}

void main() {
  test('Android\'s message in words and numbers', () {
    const info = FreedoomLinkInfo(
      kind: 'mobile',
      validated: true,
      metered: true,
      downKbps: 30000,
      upKbps: 5000,
    );
    expect(
      info.text(),
      'Сеть Android: Мобильная · интернет проверен · оценка: загрузка '
      '3,8 МБ/с, отдача 625 КБ/с · не роуминг · с тарификацией',
    );
    expect(
      const FreedoomLinkInfo(kind: 'none', lost: true).text(),
      'Сеть Android: сети нет',
    );
  });

  test(
    '«стало лучше / хуже» against the estimate at the last «разведка»',
    () async {
      var now = DateTime(2026, 12, 25, 12);
      final client = _Client();
      final link = FreedoomLinkService(
        client: client,
        now: () => now,
        log: false,
      );
      final signals = <FreedoomLinkSignal>[];
      link.signals.listen(signals.add);
      link.receive({'kind': 'mobile', 'validated': true, 'downKbps': 10000});
      link.markReference();
      link.receive({'kind': 'mobile', 'validated': true, 'downKbps': 14000});
      link.receive({'kind': 'mobile', 'validated': true, 'downKbps': 4000});
      expect(link.worseWithin(const Duration(seconds: 30)), isTrue);
      now = now.add(const Duration(minutes: 1));
      expect(link.worseWithin(const Duration(seconds: 30)), isFalse);
      link.receive({'kind': 'mobile', 'validated': true, 'downKbps': 9000});
      link.receive({'kind': 'none', 'lost': true});
      await Future<void>.delayed(Duration.zero);
      expect(signals, [
        FreedoomLinkSignal.worse,
        FreedoomLinkSignal.better,
        FreedoomLinkSignal.lost,
      ]);
    },
  );

  test('«разведка» speed: after the ramp-up, else over the whole download', () {
    const recon = FreedoomRecon();
    // 128 КБ after the ramp-up in 0.5 s: 2097 kbit/s.
    expect(recon.rate(262144, 500000, 1000000), 2097);
    // Less than the ramp-up in 4 s: over the whole time.
    expect(recon.rate(65536, null, 4000000), 131);
    expect(recon.rate(0, null, 4000000), isNull);
  });
}
