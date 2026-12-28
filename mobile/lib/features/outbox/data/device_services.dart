import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/connectivity_monitor.dart';
import '../domain/outbox_store.dart';
import '../../../core/security/app_secure_storage.dart';

/// Keeps the outbox encryption key in the platform keystore (Android Keystore-backed storage).
class SecureOutboxKeyStore implements OutboxKeyStore {
  SecureOutboxKeyStore({FlutterSecureStorage? storage})
    : _storage = storage ?? appSecureStorage;

  static const _name = 'finpilot.outbox.key';
  final FlutterSecureStorage _storage;

  @override
  Future<List<int>?> read() async {
    final value = await _storage.read(key: _name);
    if (value == null) return null;
    try {
      return base64Decode(value);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(List<int> key) =>
      _storage.write(key: _name, value: base64Encode(key));

  @override
  Future<void> delete() => _storage.delete(key: _name);
}

class ConnectivityPlusMonitor implements ConnectivityMonitor {
  ConnectivityPlusMonitor({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  static bool _online(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  @override
  Future<bool> isOnline() async {
    try {
      return _online(await _connectivity.checkConnectivity());
    } catch (_) {
      return true; // if the platform cannot tell us, try anyway; a failed request is the real answer
    }
  }

  @override
  Stream<bool> get onlineChanges =>
      _connectivity.onConnectivityChanged.map(_online).distinct();
}
