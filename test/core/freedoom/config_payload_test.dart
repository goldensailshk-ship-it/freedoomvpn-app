import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/config_payload.dart';

final _node = {'remarks': 'n1', 'outbounds': <Object>[]};

Map<String, dynamic> _json() => {
  'hwid': 'h1',
  'scope': 'link',
  'link_n': 2,
  'issued_at': '2026-12-13T00:00:00Z',
  'expires_at': '2026-12-20T00:00:00Z',
  'sub_status': 'paused',
  'xray': [_node],
};

void main() {
  test('parses every field', () {
    final config = ConfigPayload.fromJson(_json());
    expect(config.scope, ConfigScope.link);
    expect(config.linkNumber, 2);
    expect(config.state, SubscriptionState.paused);
    expect(config.issuedAt, DateTime.utc(2026, 12, 13));
  });

  test('is usable only on its device and before expiry', () {
    final config = ConfigPayload.fromJson(_json());
    final before = DateTime.utc(2026, 12, 19);
    final after = DateTime.utc(2026, 12, 20, 0, 0, 1);
    expect(config.isUsableOn('h1', before), isTrue);
    expect(config.isUsableOn('h2', before), isFalse);
    expect(config.isUsableOn('h1', after), isFalse);
  });

  test('refuses missing or unknown values', () {
    final changes = <(String, Object)>[
      ('hwid', ''),
      ('scope', 'admin'),
      ('sub_status', 'unknown'),
      ('expires_at', 'tomorrow'),
      ('xray', <Object>[]),
      ('xray', 'none'),
      ('link_n', '2'),
    ];
    for (final (field, value) in changes) {
      final json = _json()..[field] = value;
      expect(
        () => ConfigPayload.fromJson(json),
        throwsFormatException,
        reason: '$field: $value',
      );
    }
  });
}
