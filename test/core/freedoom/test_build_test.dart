import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/test_build.dart';

void main() {
  test('the working build has no test code switched on', () {
    // `flutter test` without --dart-define=FREEDOOM_TEST=true.
    expect(freedoomTestBuild, isFalse);
  });

  test('Russian hosts: the flag or the word RUS', () {
    expect(FreedoomTestBuild.looksRussian('🇷🇺 Москва'), isTrue);
    expect(FreedoomTestBuild.looksRussian('Moscow RUS'), isTrue);
    expect(FreedoomTestBuild.looksRussian('rus-1'), isTrue);
    expect(FreedoomTestBuild.looksRussian('🇩🇪 Germ'), isFalse);
    expect(FreedoomTestBuild.looksRussian('Prussia'), isFalse);
    expect(FreedoomTestBuild.looksRussian('RUSSIA'), isFalse);
  });

  test('panel configs become the agreed payload with groups', () {
    final envelope = FreedoomTestBuild.envelope(
      xray: [
        {'remarks': '🇷🇺 Москва', 'outbounds': <Object>[]},
        {'remarks': '🇩🇪 Germ', 'outbounds': <Object>[]},
        {'remarks': 'Riga', 'outbounds': <Object>[]},
      ],
      hwid: 'h1',
      now: DateTime.utc(2026, 12, 18),
      marks: {'Riga': true, '🇷🇺 Москва': false},
    );
    expect(FreedoomTestBuild.isEnvelope(envelope), isTrue);
    expect(FreedoomTestBuild.isEnvelope({'v': 1}), isFalse);
    final payload = ConfigPayload.fromJson(
      Map<String, dynamic>.from(envelope['payload']! as Map),
    );
    expect(payload.hwid, 'h1');
    expect(payload.scope, ConfigScope.link);
    expect(payload.expiresAt, DateTime.utc(2026, 12, 25));
    expect(payload.xray.map((n) => n['group']), ['foreign', 'foreign', 'ru']);
  });
}
