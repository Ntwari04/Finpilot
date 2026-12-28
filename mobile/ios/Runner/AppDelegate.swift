import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeOfflineQueueFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Unsent entries stay on this phone: they are never copied to iCloud or a computer backup.
  // The folder is the one main.dart gives the offline queue (application support/outbox).
  private func excludeOfflineQueueFromBackup() {
    let files = FileManager.default
    guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return }
    var outbox = support.appendingPathComponent("outbox", isDirectory: true)
    try? files.createDirectory(at: outbox, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? outbox.setResourceValues(values)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
