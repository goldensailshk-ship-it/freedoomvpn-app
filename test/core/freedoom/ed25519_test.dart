import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/ed25519.dart';

List<int> _hex(String value) => Ed25519.hexToBytes(value)!;

void main() {
  // RFC 8032, section 7.1, tests 1-3.
  const vectors = [
    (
      key: 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      message: '',
      signature:
          'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
          '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
    ),
    (
      key: '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
      message: '72',
      signature:
          '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
          '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
    ),
    (
      key: 'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
      message: 'af82',
      signature:
          '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
          '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
    ),
  ];

  test('accepts the RFC 8032 test vectors', () {
    for (final vector in vectors) {
      expect(
        Ed25519.verify(
          publicKey: _hex(vector.key),
          message: _hex(vector.message),
          signature: _hex(vector.signature),
        ),
        isTrue,
      );
    }
  });

  test('rejects a changed message, signature or key', () {
    final vector = vectors[1];
    final signature = _hex(vector.signature);
    final flipped = [...signature]..[10] ^= 1;
    final otherKey = _hex(vectors[0].key);
    expect(
      Ed25519.verify(
        publicKey: _hex(vector.key),
        message: utf8.encode('s'),
        signature: signature,
      ),
      isFalse,
    );
    expect(
      Ed25519.verify(
        publicKey: _hex(vector.key),
        message: _hex(vector.message),
        signature: flipped,
      ),
      isFalse,
    );
    expect(
      Ed25519.verify(
        publicKey: otherKey,
        message: _hex(vector.message),
        signature: signature,
      ),
      isFalse,
    );
  });

  test('rejects malformed input without throwing', () {
    final vector = vectors[0];
    final key = _hex(vector.key);
    final signature = _hex(vector.signature);
    // S is set to all ones, which is larger than the group order L.
    final bigS = [...signature.sublist(0, 32), ...List.filled(32, 0xff)];
    expect(
      Ed25519.verify(publicKey: key, message: [], signature: bigS),
      isFalse,
    );
    expect(
      Ed25519.verify(publicKey: key.sublist(1), message: [], signature: []),
      isFalse,
    );
    expect(
      Ed25519.verify(
        publicKey: List.filled(32, 0xff),
        message: [],
        signature: signature,
      ),
      isFalse,
    );
  });

  test('parses hex and refuses bad hex', () {
    expect(Ed25519.hexToBytes('00ff10'), [0, 255, 16]);
    expect(Ed25519.hexToBytes('0'), isNull);
    expect(Ed25519.hexToBytes('zz'), isNull);
    expect(Ed25519.hexToBytes('+1'), isNull);
  });
}
