import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

import 'src/session_mode.dart';

export 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show SipEvent, SipEventKind, SipTransport;

/// Controls the host's foreground Liblinphone core.
///
/// Subscribe to [events] before issuing commands. Command completion means
/// the native SDK accepted the request; events describe the SIP outcome.
/// The adapter drives Core iteration. Facade instances in an engine share
/// its managed Core; creating a facade does not create another SIP session.
final class LinphoneSdk {
  const LinphoneSdk();

  static Future<void>? _shutdownInFlight;

  LinphonePlatform get _platform => LinphonePlatform.instance;

  Stream<SipEvent> get events {
    linphoneSdkMode.requireManagedAvailable();
    return _platform.events;
  }

  /// `username` is the Digest login, which may differ from the identity URI user.
  Future<void> register({
    required String identity,
    required String registrar,
    required String username,
    required String password,
    SipTransport transport = SipTransport.tls,
  }) async {
    final platform = _managedPlatform();
    linphoneSdkMode.claimManaged();
    await platform.register(
      identity: identity,
      registrar: registrar,
      username: username,
      password: password,
      transport: transport,
    );
  }

  Future<void> unregister() =>
      _usingManaged((platform) => platform.unregister());

  /// Call before dialing or answering. The operating system may show a prompt.
  Future<bool> requestMicrophonePermission() =>
      _usingManaged((platform) => platform.requestMicrophonePermission());

  Future<void> dial(String sipUri) =>
      _usingManaged((platform) => platform.dial(sipUri));
  Future<void> answer() => _usingManaged((platform) => platform.answer());
  Future<void> hangUp() => _usingManaged((platform) => platform.hangUp());
  Future<void> setMicrophoneMuted(bool muted) =>
      _usingManaged((platform) => platform.setMicrophoneMuted(muted));

  LinphonePlatform _managedPlatform() {
    linphoneSdkMode.requireManagedAvailable();
    if (_shutdownInFlight != null) {
      throw StateError(
        'The SIP core is stopping. Await LinphoneSdk.shutdown().',
      );
    }
    return _platform;
  }

  Future<T> _usingManaged<T>(
    Future<T> Function(LinphonePlatform) command,
  ) async => command(_managedPlatform());

  /// Disposes of the native core and its in-memory SIP configuration.
  ///
  /// Concurrent callers share one shutdown. Await success before registering
  /// again or opening the expert SDK. Retry shutdown if the native stop fails.
  Future<void> shutdown() {
    final active = _shutdownInFlight;
    if (active != null) return active;
    try {
      final platform = _platform;
      linphoneSdkMode.claimManaged();
      final generation = linphoneSdkMode.beginManagedShutdown();
      final closing = Future<void>.microtask(() async {
        try {
          await platform.shutdown();
          linphoneSdkMode.managedShutdownCompleted(generation);
        } finally {
          _shutdownInFlight = null;
        }
      });
      _shutdownInFlight = closing;
      return closing;
    } on Object catch (error, stack) {
      return Future<void>.error(error, stack);
    }
  }
}
