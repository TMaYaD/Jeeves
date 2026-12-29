import 'package:flutter/services.dart';
import 'package:jeeves/services/auth_service.dart';

/// What the Linux storage plugin throws for a missing or locked keyring.
PlatformException keyringLocked() =>
    PlatformException(code: 'KeyringLocked', message: 'not for showing');

/// Secure storage behind a keyring that can be locked. While [locked], every
/// call throws as the Linux plugin does and changes nothing.
class LockableSecureStorage implements SecureStorage {
  final Map<String, String> entries = {};
  bool locked = false;
  int readCount = 0;

  void _open() {
    if (locked) throw keyringLocked();
  }

  @override
  Future<String?> read(String key) async {
    readCount++;
    _open();
    return entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _open();
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _open();
    entries.remove(key);
  }
}
