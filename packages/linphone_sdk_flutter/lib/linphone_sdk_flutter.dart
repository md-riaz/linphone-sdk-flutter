import 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart';

import 'src/session_mode.dart';

export 'package:linphone_sdk_flutter_platform_interface/linphone_sdk_flutter_platform_interface.dart'
    show SipEvent, SipEventKind, SipTransport;

/// Controls the host's foreground Liblinphone core.
///
/// Subscribe to [events] before issuing commands. Command completion means
/// the native SDK accepted the request; events describe the SIP outcome.
final class LinphoneSdk {
  const LinphoneSdk();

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
    linphoneSdkMode.claimManaged();
    await _platform.register(
      identity: identity,
      registrar: registrar,
      username: username,
      password: password,
      transport: transport,
    );
  }

  Future<void> unregister() => _usingManaged(_platform.unregister);

  /// Call before dialing or answering. The operating system may show a prompt.
  Future<bool> requestMicrophonePermission() =>
      _platform.requestMicrophonePermission();

  Future<void> dial(String sipUri) =>
      _usingManaged(() => _platform.dial(sipUri));
  Future<void> answer() => _usingManaged(_platform.answer);
  Future<void> hangUp() => _usingManaged(_platform.hangUp);
  Future<void> setMicrophoneMuted(bool muted) =>
      _usingManaged(() => _platform.setMicrophoneMuted(muted));

  Future<void> _usingManaged(Future<void> Function() command) async {
    linphoneSdkMode.requireManagedAvailable();
    await command();
  }

  /// Dispose of the native core and in-memory SIP configuration.
  Future<void> shutdown() async {
    final generation = linphoneSdkMode.beginManagedShutdown();
    await _platform.shutdown();
    linphoneSdkMode.managedShutdownCompleted(generation);
  }
}
