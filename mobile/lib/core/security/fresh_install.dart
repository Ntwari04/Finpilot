import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// iOS keeps Keychain items when an app is deleted, so a reinstall would still be signed in. A marker file, which
/// is deleted with the app, tells a fresh install apart: without it, FinPilot's Keychain items are removed.
///
/// Call before anything reads the Keychain. If clearing fails (for example before the first unlock), the marker is
/// not written, so it is tried again at the next start.
Future<void> clearKeychainAfterReinstall({
  required Directory directory,
  required FlutterSecureStorage storage,
}) async {
  final marker = File('${directory.path}${Platform.pathSeparator}installed');
  try {
    if (await marker.exists()) return;
    await storage.deleteAll();
    await marker.create(recursive: true);
  } catch (_) {
    // Starting the app matters more than this cleanup.
  }
}
