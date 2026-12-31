import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/security/app_secure_storage.dart';
import '../domain/intro_store.dart';

class SecureIntroStore implements IntroStore {
  SecureIntroStore({FlutterSecureStorage? storage})
    : _storage = storage ?? appSecureStorage;

  static const _name = 'finpilot.intro.seen';
  final FlutterSecureStorage _storage;

  @override
  Future<bool> read() async {
    try {
      return (await _storage.read(key: _name)) == '1';
    } catch (_) {
      // An unreadable keystore only means the introduction is shown again.
      return false;
    }
  }

  @override
  Future<void> markSeen() async {
    try {
      await _storage.write(key: _name, value: '1');
    } catch (_) {}
  }
}
