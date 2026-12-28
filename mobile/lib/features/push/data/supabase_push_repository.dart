import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/push.dart';
import '../../../core/security/app_secure_storage.dart';

class SupabasePushRepository implements PushRepository {
  SupabasePushRepository(this._client);

  final sb.SupabaseClient _client;

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> register(String token) => _guard(
    () => _client.rpc(
      'register_device_token',
      params: {
        'p_token': token,
        'p_platform': Platform.isIOS ? 'ios' : 'android',
      },
    ),
  );

  @override
  Future<void> unregister(String token) => _guard(
    () => _client.rpc('unregister_device_token', params: {'p_token': token}),
  );
}

/// The choice is kept in the platform keystore with the other small per-phone settings.
class SecurePushChoiceStore implements PushChoiceStore {
  SecurePushChoiceStore({FlutterSecureStorage? storage})
    : _storage = storage ?? appSecureStorage;

  static const _name = 'finpilot.push.enabled';
  final FlutterSecureStorage _storage;

  @override
  Future<bool> read() async {
    try {
      return (await _storage.read(key: _name)) == '1';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> write(bool enabled) async {
    try {
      await _storage.write(key: _name, value: enabled ? '1' : '0');
    } catch (_) {
      // A choice that cannot be saved is asked for again next time; nothing else depends on it.
    }
  }
}
