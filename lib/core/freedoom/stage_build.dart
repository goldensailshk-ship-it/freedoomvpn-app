/// FreedoomVPN Stage (owner, 30.12.2026): the working App against the test
/// environment of the backend.
///
/// `--dart-define=FREEDOOM_STAGE=true` builds `org.freedoomvpn.app.stage`:
/// the code of the working App (no test-only code of FreedoomVPN Test), the
/// test API `https://api-test.freedoomnetwork.org` and the public key of the
/// test environment. A compile-time constant: in the working build it is
/// `false`, the compiler drops the test key, and the build fails if the key
/// is found in a working APK (build_scripts/app/android.py).
const freedoomStageBuild = bool.fromEnvironment('FREEDOOM_STAGE');

abstract final class FreedoomStageBuild {
  /// `kid` of the test environment's key.
  static const kid = 'k1';

  /// Public Ed25519 key of the test environment (chat «Инфраструктура и
  /// сторожа», 29.12.2026). Not a secret; never in a working build.
  static const publicKeyHex =
      'd2f7e9fe6076711540145d2500cc54ae6e3a738c82fa942e383009bb80897d71';
}
