import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/family_input.dart';

void main() {
  FamilyInput parse(String raw) =>
      FamilyInput.parse(raw, FreedoomEndpoints.production);

  test('codes, our deep links and our subscription links', () {
    expect((parse(' FAMILY-0001 ') as AccessCode).code, 'FAMILY-0001');
    expect(
      (parse('freedoomvpn://access?code=ABC123') as AccessCode).code,
      'ABC123',
    );
    expect(
      (parse(
        'https://panel.freedoomnetwork.org/api/sub/AbCd1234',
      ) as SubscriptionLinkInput).link,
      'https://panel.freedoomnetwork.org/api/sub/AbCd1234',
    );
    expect(parse('   '), isA<EmptyInput>());
  });

  test('foreign links and configs are refused', () {
    for (final raw in [
      'vless://00000000-0000-0000-0000-000000000000@host:443',
      'ss://YWVzLTI1Ni1nY206cGFzcw@host:8388',
      'https://example.com/api/sub/AbCd1234',
      'hiddify://import/https://x.y',
      'freedoomvpn://access',
      '{"outbounds": []}',
    ]) {
      expect(parse(raw), isA<ForeignInput>(), reason: raw);
    }
  });
}
