import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Key-value storage for FreedoomVPN tokens and signed data.
abstract class FreedoomStore {
  Future<String?> read(String key);

  /// Writes [value]; `null` deletes the key.
  Future<void> write(String key, String? value);
}

/// Encrypted storage: Android Keystore (RSA OAEP + AES-GCM), Windows DPAPI,
/// macOS Keychain, Linux libsecret. Android backups exclude it (manifest).
class SecureFreedoomStore implements FreedoomStore {
  SecureFreedoomStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _prefix = 'freedoom.';

  @override
  Future<String?> read(String key) => _storage.read(key: '$_prefix$key');

  @override
  Future<void> write(String key, String? value) => value == null
      ? _storage.delete(key: '$_prefix$key')
      : _storage.write(key: '$_prefix$key', value: value);
}

/// In-memory storage for tests and platforms without a secure store.
class MemoryFreedoomStore implements FreedoomStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}
