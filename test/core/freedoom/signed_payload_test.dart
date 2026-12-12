import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signed_payload.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';

// Fixtures are signed by tools/mock_api/make_fixtures.py with the mock key.
Object? _fixture(String name) =>
    jsonDecode(File('test/fixtures/freedoom/$name').readAsStringSync());

void main() {
  final keys = FreedoomSigningKeys.build(production: {}, includeMock: true);

  SignedPayloadError? errorOf(Object? envelope) {
    try {
      SignedPayload.open(envelope, keys);
      return null;
    } on SignedPayloadException catch (exception) {
      return exception.error;
    }
  }

  test('opens a configuration signed by the mock key', () {
    final payload = SignedPayload.open(_fixture('config_signed.json'), keys);
    final config = ConfigPayload.fromJson(payload);
    expect(config.hwid, 'a1b2c3d4e5f60718293a4b5c6d7e8f90');
    expect(config.scope, ConfigScope.device);
    expect(config.state, SubscriptionState.active);
    expect(config.xray, hasLength(2));
    expect(config.expiresAt, DateTime.utc(2026, 12, 20));
  });

  test('refuses tampered, foreign-key and unknown-kid envelopes', () {
    expect(
      errorOf(_fixture('config_tampered.json')),
      SignedPayloadError.badSignature,
    );
    expect(
      errorOf(_fixture('config_other_key.json')),
      SignedPayloadError.badSignature,
    );
    expect(
      errorOf(_fixture('config_unknown_kid.json')),
      SignedPayloadError.unknownKey,
    );
  });

  test('refuses malformed envelopes and unknown versions', () {
    final good = _fixture('config_signed.json')! as Map<String, dynamic>;
    expect(errorOf(null), SignedPayloadError.malformed);
    expect(errorOf('text'), SignedPayloadError.malformed);
    expect(errorOf({...good, 'sig': 42}), SignedPayloadError.malformed);
    expect(errorOf({...good, 'sig': '%%%'}), SignedPayloadError.malformed);
    expect(errorOf({...good, 'v': 2}), SignedPayloadError.unsupportedVersion);
  });

  test('without the mock key the mock envelope is refused', () {
    final production = FreedoomSigningKeys.build(
      production: {},
      includeMock: false,
    );
    expect(
      () => SignedPayload.open(_fixture('config_signed.json'), production),
      throwsA(isA<SignedPayloadException>()),
    );
  });

  test('opens a signed endpoint list', () {
    final payload = SignedPayload.open(_fixture('endpoints_signed.json'), keys);
    final endpoints = FreedoomEndpoints.fromJson(payload);
    expect(endpoints.api.map((uri) => uri.host), [
      'api.freedoomnetwork.org',
      'api2.freedoomnetwork.org',
    ]);
    expect(endpoints.issuedAt, DateTime.utc(2026, 12, 14));
  });
}
