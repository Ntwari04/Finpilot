import 'dart:io';

import 'package:finpilot/core/security/fresh_install.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

void main() {
  late Directory directory;
  late _MockStorage storage;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('finpilot_install');
    storage = _MockStorage();
    when(() => storage.deleteAll()).thenAnswer((_) async {});
  });
  tearDown(() => directory.delete(recursive: true));

  Future<void> start() =>
      clearKeychainAfterReinstall(directory: directory, storage: storage);

  test('clears the keychain on the first start only', () async {
    await start();
    await start();

    verify(() => storage.deleteAll()).called(1);
  });

  test('clears again after the app was deleted', () async {
    await start();
    await directory.delete(recursive: true);
    await start();

    verify(() => storage.deleteAll()).called(2);
  });

  test('tries again next start when clearing fails', () async {
    when(() => storage.deleteAll()).thenThrow(Exception('locked'));
    await start();
    when(() => storage.deleteAll()).thenAnswer((_) async {});
    await start();
    await start();

    verify(() => storage.deleteAll()).called(2);
  });
}
