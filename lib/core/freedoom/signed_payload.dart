import 'dart:convert';
import 'dart:typed_data';

import 'package:onexray/core/freedoom/ed25519.dart';

/// Why a signed envelope was refused.
enum SignedPayloadError {
  /// Not a JSON object with `v`, `kid`, `payload` and `sig`.
  malformed,

  /// Envelope version this app does not know.
  unsupportedVersion,

  /// `kid` is not among the keys built into the app.
  unknownKey,

  /// The signature does not match the payload.
  badSignature,

  /// The signed payload is not a JSON object.
  badPayload,
}

class SignedPayloadException implements Exception {
  const SignedPayloadException(this.error);

  final SignedPayloadError error;

  @override
  String toString() => 'SignedPayloadException(${error.name})';
}

/// Envelope signed by the FreedoomVPN backend (agreed 12.12.2026):
///
/// ```json
/// {"v": 1, "kid": "k1", "payload": "<base64url>", "sig": "<base64url>"}
/// ```
///
/// `sig` is the Ed25519 signature of the raw `payload` bytes, so no JSON
/// canonicalization is involved. The payload itself is a JSON object.
class SignedPayload {
  SignedPayload._();

  static const version = 1;

  /// Verifies [envelope] with [keys] (by `kid`) and returns the payload object.
  /// Throws [SignedPayloadException] when anything does not check out.
  static Map<String, dynamic> open(
    Object? envelope,
    Map<String, Uint8List> keys,
  ) {
    if (envelope is! Map) {
      throw const SignedPayloadException(SignedPayloadError.malformed);
    }
    final v = envelope['v'];
    final kid = envelope['kid'];
    final payload = envelope['payload'];
    final sig = envelope['sig'];
    if (v is! int || kid is! String || payload is! String || sig is! String) {
      throw const SignedPayloadException(SignedPayloadError.malformed);
    }
    if (v != version) {
      throw const SignedPayloadException(SignedPayloadError.unsupportedVersion);
    }
    final key = keys[kid];
    if (key == null) {
      throw const SignedPayloadException(SignedPayloadError.unknownKey);
    }
    final payloadBytes = _base64Url(payload);
    final signature = _base64Url(sig);
    if (payloadBytes == null || signature == null) {
      throw const SignedPayloadException(SignedPayloadError.malformed);
    }
    final valid = Ed25519.verify(
      publicKey: key,
      message: payloadBytes,
      signature: signature,
    );
    if (!valid) {
      throw const SignedPayloadException(SignedPayloadError.badSignature);
    }
    try {
      final decoded = jsonDecode(utf8.decode(payloadBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } on FormatException {
      // Reported below as a bad payload.
    }
    throw const SignedPayloadException(SignedPayloadError.badPayload);
  }

  static Uint8List? _base64Url(String value) {
    try {
      return base64Url.decode(base64Url.normalize(value));
    } on FormatException {
      return null;
    }
  }
}
