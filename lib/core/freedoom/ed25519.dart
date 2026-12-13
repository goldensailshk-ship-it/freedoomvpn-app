import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Ed25519 signature verification (RFC 8032, section 5.1.7).
///
/// FreedoomVPN only verifies signatures: the backend signs configurations and
/// endpoint lists, the app checks them with public keys built into it. Pure
/// Dart on top of `crypto` (SHA-512), so no new dependency is needed. It is
/// not constant-time, which is fine for verification of public data.
class Ed25519 {
  Ed25519._();

  static const publicKeyLength = 32;
  static const signatureLength = 64;

  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l =
      (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d =
      (-BigInt.from(121665) * BigInt.from(121666).modInverse(_p)) % _p;
  static final BigInt _sqrtM1 = BigInt.two.modPow((_p - BigInt.one) >> 2, _p);
  static final List<BigInt> _base = _basePoint();
  static final _hex = RegExp(r'^[0-9a-fA-F]*$');
  static final List<BigInt> _zero = [
    BigInt.zero,
    BigInt.one,
    BigInt.one,
    BigInt.zero,
  ];

  /// Whether [signature] is a valid Ed25519 signature of [message] by
  /// [publicKey]. Malformed keys or signatures give `false`, never throw.
  static bool verify({
    required List<int> publicKey,
    required List<int> message,
    required List<int> signature,
  }) {
    if (publicKey.length != publicKeyLength ||
        signature.length != signatureLength) {
      return false;
    }
    final rBytes = signature.sublist(0, 32);
    final a = _decode(publicKey);
    final r = _decode(rBytes);
    if (a == null || r == null) {
      return false;
    }
    final s = _littleEndian(signature.sublist(32));
    if (s >= _l) {
      return false;
    }
    final digest = sha512.convert([...rBytes, ...publicKey, ...message]);
    final k = _littleEndian(digest.bytes) % _l;
    return _equal(_multiply(s, _base), _add(r, _multiply(k, a)));
  }

  static BigInt _littleEndian(List<int> bytes) {
    var value = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      value = (value << 8) | BigInt.from(bytes[i]);
    }
    return value;
  }

  static BigInt? _recoverX(BigInt y, int sign) {
    if (y >= _p) {
      return null;
    }
    final y2 = y * y % _p;
    final x2 = (y2 - BigInt.one) * (_d * y2 + BigInt.one).modInverse(_p) % _p;
    if (x2 == BigInt.zero) {
      return sign == 0 ? BigInt.zero : null;
    }
    var x = x2.modPow((_p + BigInt.from(3)) >> 3, _p);
    if ((x * x - x2) % _p != BigInt.zero) {
      x = x * _sqrtM1 % _p;
    }
    if ((x * x - x2) % _p != BigInt.zero) {
      return null;
    }
    if ((x & BigInt.one).toInt() != sign) {
      x = _p - x;
    }
    return x;
  }

  static List<BigInt>? _decode(List<int> bytes) {
    var y = _littleEndian(bytes);
    final sign = (y >> 255).toInt();
    y &= (BigInt.one << 255) - BigInt.one;
    final x = _recoverX(y, sign);
    if (x == null) {
      return null;
    }
    return [x, y, BigInt.one, x * y % _p];
  }

  static List<BigInt> _basePoint() {
    final y = BigInt.from(4) * BigInt.from(5).modInverse(_p) % _p;
    final x = _recoverX(y, 0)!;
    return [x, y, BigInt.one, x * y % _p];
  }

  static List<BigInt> _add(List<BigInt> p, List<BigInt> q) {
    final a = (p[1] - p[0]) * (q[1] - q[0]) % _p;
    final b = (p[1] + p[0]) * (q[1] + q[0]) % _p;
    final c = BigInt.two * p[3] * q[3] * _d % _p;
    final d = BigInt.two * p[2] * q[2] % _p;
    final e = b - a;
    final f = d - c;
    final g = d + c;
    final h = b + a;
    return [e * f % _p, g * h % _p, f * g % _p, e * h % _p];
  }

  static List<BigInt> _multiply(BigInt scalar, List<BigInt> point) {
    var result = _zero;
    var addend = point;
    var s = scalar;
    while (s > BigInt.zero) {
      if ((s & BigInt.one) == BigInt.one) {
        result = _add(result, addend);
      }
      addend = _add(addend, addend);
      s >>= 1;
    }
    return result;
  }

  static bool _equal(List<BigInt> p, List<BigInt> q) =>
      (p[0] * q[2] - q[0] * p[2]) % _p == BigInt.zero &&
      (p[1] * q[2] - q[1] * p[2]) % _p == BigInt.zero;

  /// Hex (case-insensitive) to bytes; `null` for odd length or a bad digit.
  static Uint8List? hexToBytes(String hex) {
    if (hex.length.isOdd || !_hex.hasMatch(hex)) {
      return null;
    }
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }
}
