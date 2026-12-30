import 'dart:typed_data';

import 'package:onexray/core/freedoom/ed25519.dart';
import 'package:onexray/core/freedoom/stage_build.dart';

/// Public Ed25519 keys that verify configurations and endpoint lists signed by
/// the FreedoomVPN backend (envelope format: `SignedPayload`).
///
/// Up to two production keys are built in, so the backend can rotate its key
/// without breaking installed versions. The private keys live only on the web
/// server.
class FreedoomSigningKeys {
  FreedoomSigningKeys._();

  /// Production keys by `kid`, as 64-character hex. Empty until the backend key
  /// exists (chat 1 sends the public key; it is not a secret).
  static const Map<String, String> productionHex = {};

  /// `kid` of the test key used by `tools/mock_api`.
  static const mockKid = 'mock';

  /// Public test key of `tools/mock_api` (its private seed is published there).
  /// Accepted only in builds made with `--dart-define=FREEDOOM_MOCK_API=true`,
  /// never in release builds from CI.
  static const mockPublicKeyHex =
      'f5e62dcd32934575cf84e686af649dc2a5ec6585f546fc2d8b62449379b79393';

  static const bool mockApiEnabled = bool.fromEnvironment('FREEDOOM_MOCK_API');

  /// Keys this build accepts.
  static Map<String, Uint8List> get active => build(
    production: freedoomStageBuild
        ? const {FreedoomStageBuild.kid: FreedoomStageBuild.publicKeyHex}
        : productionHex,
    includeMock: mockApiEnabled,
  );

  /// Decodes [production] keys and, if [includeMock], adds the mock key.
  /// Invalid entries are skipped.
  static Map<String, Uint8List> build({
    required Map<String, String> production,
    required bool includeMock,
  }) {
    final keys = <String, Uint8List>{};
    production.forEach((kid, hex) {
      final key = Ed25519.hexToBytes(hex);
      if (key != null && key.length == Ed25519.publicKeyLength) {
        keys[kid] = key;
      }
    });
    if (includeMock) {
      keys[mockKid] = Ed25519.hexToBytes(mockPublicKeyHex)!;
    }
    return keys;
  }
}
