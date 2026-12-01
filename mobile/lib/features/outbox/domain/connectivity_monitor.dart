/// Whether the phone has a network connection. A hint only: being "online" does not guarantee the server is
/// reachable, and a failed request is still what decides that.
abstract class ConnectivityMonitor {
  Future<bool> isOnline();

  /// Emits whenever the connection goes up or down.
  Stream<bool> get onlineChanges;
}
