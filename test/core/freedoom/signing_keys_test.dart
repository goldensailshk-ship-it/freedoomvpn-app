import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';

void main() {
  test('the mock key is never a production key', () {
    const production = FreedoomSigningKeys.productionHex;
    expect(production.containsKey(FreedoomSigningKeys.mockKid), isFalse);
    expect(
      production.values,
      isNot(contains(FreedoomSigningKeys.mockPublicKeyHex)),
    );
  });

  test('tests run without the mock build flag', () {
    // Release builds from CI never pass FREEDOOM_MOCK_API.
    expect(FreedoomSigningKeys.mockApiEnabled, isFalse);
    expect(
      FreedoomSigningKeys.active.containsKey(FreedoomSigningKeys.mockKid),
      isFalse,
    );
  });

  test('skips invalid production entries', () {
    final keys = FreedoomSigningKeys.build(
      production: {'k1': 'zz', 'k2': '00'},
      includeMock: false,
    );
    expect(keys, isEmpty);
  });
}
