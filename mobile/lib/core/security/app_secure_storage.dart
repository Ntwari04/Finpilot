import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The one keystore configuration FinPilot uses.
///
/// Android uses the plugin's defaults (Keystore backed, and the app opts out of backup). On iOS, items stay on
/// this device (never copied to another phone through a backup or iCloud) and are readable after the first unlock,
/// so a session can still be refreshed while the screen is locked.
const appSecureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
