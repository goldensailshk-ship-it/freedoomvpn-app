import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/ed25519.dart';
import 'package:onexray/core/freedoom/signed_payload.dart';

// A configuration of the test backend's size (about 137 KB): 22 nested
// Xray objects, escaped Cyrillic and emoji, 1.0 and a 20-digit number, so
// JSON decoded and encoded again would not give the signed bytes back.
// Key: Ed25519 seed 00 01 … 1f (test only).
const _publicHex =
    '03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8';

void main() {
  final envelope = jsonDecode(
    File('test/fixtures/freedoom/config_large_signed.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final keys = {'k1': Ed25519.hexToBytes(_publicHex)!};

  test('a large configuration verifies over the raw payload bytes', () {
    final raw = base64Url.decode(
      base64Url.normalize(envelope['payload'] as String),
    );
    expect(raw.length, greaterThan(130000));
    final payload = SignedPayload.open(envelope, keys);
    // Re-encoding changes the bytes, yet the signature was accepted.
    expect(utf8.encode(jsonEncode(payload)), isNot(equals(raw)));
    final config = ConfigPayload.fromJson(payload);
    expect(config.xray, hasLength(22));
    expect(config.hwid, 'a69cd7test');
  });

  test('one changed byte of a large payload is refused', () {
    final raw = base64Url.decode(
      base64Url.normalize(envelope['payload'] as String),
    );
    raw[raw.length ~/ 2] ^= 1;
    final changed = {...envelope, 'payload': base64Url.encode(raw)};
    expect(
      () => SignedPayload.open(changed, keys),
      throwsA(
        isA<SignedPayloadException>().having(
          (e) => e.error,
          'error',
          SignedPayloadError.badSignature,
        ),
      ),
    );
  });
}
