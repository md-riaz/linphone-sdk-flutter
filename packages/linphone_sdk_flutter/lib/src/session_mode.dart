/// Liblinphone's Flutter-managed core and an advanced FFI core must not run
/// concurrently in one engine. This gate coordinates the main Dart isolate.
/// Raw loaders and other isolates are the embedder's responsibility.
final class NativeSdkModeGate {
  bool _managed = false;
  bool _advanced = false;
  int _managedGeneration = 0;

  void requireManagedAvailable() {
    if (_advanced) {
      throw StateError(
        'This Flutter engine is reserved for advanced Liblinphone access. '
        'Use a fresh app process to switch back to the managed client.',
      );
    }
  }

  void claimManaged() {
    requireManagedAvailable();
    _managed = true;
    _managedGeneration++;
  }

  int beginManagedShutdown() {
    requireManagedAvailable();
    return _managedGeneration;
  }

  void managedShutdownCompleted(int generation) {
    if (_managedGeneration == generation) _managed = false;
  }

  void claimAdvanced() {
    if (_managed) {
      throw StateError(
        'The managed SIP core may still be active. Await LinphoneSdk.shutdown() '
        'before using the native API.',
      );
    }
    _advanced = true;
  }
}

final linphoneSdkMode = NativeSdkModeGate();
