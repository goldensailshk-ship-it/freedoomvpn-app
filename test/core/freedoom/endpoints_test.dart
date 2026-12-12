import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/endpoints.dart';

List<String> _one(String value) => [value];

void main() {
  final endpoints = FreedoomEndpoints.production;

  test('accepts only FreedoomVPN subscription links', () {
    const good = 'https://panel.freedoomnetwork.org/api/sub/AbCd_123-x';
    expect(endpoints.isOurSubscriptionLink(good), isTrue);
    expect(endpoints.isOurSubscriptionLink(' $good/xray '), isTrue);
    for (final link in [
      'http://panel.freedoomnetwork.org/api/sub/AbCd123',
      'https://panel.freedoomnetwork.org/api/sub/',
      'https://panel.freedoomnetwork.org/api/sub/ab',
      'https://panel.freedoomnetwork.org/other/AbCd123',
      'https://panel.freedoomnetwork.org:8443/api/sub/AbCd123',
      'https://evil.example/api/sub/AbCd123',
      'https://panel.freedoomnetwork.org.evil.example/api/sub/AbCd123',
      'https://user@panel.freedoomnetwork.org/api/sub/AbCd123',
      'vless://00000000-0000-0000-0000-000000000000@host:443',
      'not a link',
    ]) {
      expect(endpoints.isOurSubscriptionLink(link), isFalse, reason: link);
    }
  });

  test('parses a list and refuses unsafe addresses', () {
    final json = <String, Object>{
      'api': ['https://a.example', 'https://b.example'],
      'subscription': _one('https://s.example/api/sub/'),
      'site': _one('https://site.example'),
      'issued_at': '2026-12-14T00:00:00Z',
    };
    final parsed = FreedoomEndpoints.fromJson(json);
    expect(parsed.api, hasLength(2));
    expect(parsed.isNewerThan(endpoints), isTrue);
    final changes = <(String, Object)>[
      ('api', <String>[]),
      ('api', _one('http://a.example')),
      ('api', _one('https://u:p@a.example')),
      ('subscription', _one('https://s.example/api/sub')),
    ];
    for (final (field, value) in changes) {
      final changed = Map<String, Object>.of(json)..[field] = value;
      expect(
        () => FreedoomEndpoints.fromJson(changed),
        throwsFormatException,
        reason: '$field: $value',
      );
    }
  });

  test('a list is newer only with a later issue time', () {
    FreedoomEndpoints at(String? time) => FreedoomEndpoints.fromJson({
      'api': _one('https://a.example'),
      'subscription': _one('https://s.example/sub/'),
      'site': _one('https://site.example'),
      'issued_at': ?time,
    });
    expect(at('2026-12-14T00:00:00Z').isNewerThan(at(null)), isTrue);
    expect(
      at('2026-12-14T00:00:00Z').isNewerThan(at('2026-12-15T00:00:00Z')),
      isFalse,
    );
    expect(at(null).isNewerThan(endpoints), isFalse);
  });
}
